///| FaultTrail command line: a manual investigation session over an explicit
/// oldest-first commit list or a read-only Git first-parent range.
///
/// The tool never executes a test command, hook or script in the target
/// repository. It records what the operator observed and answers with the
/// evidence-compatible candidates plus one next step.
///
/// Exit codes:
///   0  command completed; for `next`, a suggestion or a localisation
///   1  input, format, IO, or invalid operation (nothing was written on error)
///   2  usage error
///   3  insufficient evidence (no good or no bad endpoint yet)
///   4  ambiguous candidates (nothing left that may be probed)
///   5  contradictory evidence
///   6  a budget was exhausted
///
/// `explain` reports state and exits 0 when the file was read; use `next` for
/// the state-dependent code.

///|
const EXIT_OK : Int32 = 0

///|
const EXIT_INPUT : Int32 = 1

///|
const EXIT_USAGE : Int32 = 2

///|
const EXIT_INSUFFICIENT : Int32 = 3

///|
const EXIT_AMBIGUOUS : Int32 = 4

///|
const EXIT_CONFLICT : Int32 = 5

///|
const EXIT_BUDGET : Int32 = 6

///|
const EXIT_MISMATCH : Int32 = 7

///|
const EXIT_UNSUPPORTED : Int32 = 8

///|
fn usage_text() -> String {
  let out = StringBuilder::StringBuilder()
  out.write_string(
    "faulttrail - replayable regression localisation over a linear commit list\n",
  )
  out.write_string("\n")
  out.write_string("usage:\n")
  out.write_string(
    "  faulttrail start   --sequence <ids-file> --session <session-file>\n",
  )
  out.write_string(
    "                     [--attempt-limit N] [--max-observations N] [--max-steps N]\n",
  )
  out.write_string(
    "  faulttrail start   --repo <repo> --from <revision> --to <revision> --session <session-file>\n",
  )
  out.write_string(
    "                     [--attempt-limit N] [--max-observations N] [--max-steps N]\n",
  )
  out.write_string(
    "  faulttrail record  --session <session-file> --commit <id>\n",
  )
  out.write_string(
    "                     --probe passed|failed|build-failed|timed-out|skipped|undetermined\n",
  )
  out.write_string("                     [--retry]\n")
  out.write_string(
    "  faulttrail retract --session <session-file> --observation <id>\n",
  )
  out.write_string("  faulttrail next    --session <session-file> [--json]\n")
  out.write_string("  faulttrail explain --session <session-file>\n")
  out.write_string("  faulttrail replay  --session <session-file>\n")
  out.write_string(
    "  faulttrail export  --session <session-file> [--out <report.md>]\n",
  )
  out.write_string(
    "  faulttrail seal    --session <session-file> --out <seal.json>\n",
  )
  out.write_string(
    "  faulttrail verify  --session <session-file> --seal <seal.json>\n",
  )
  out.write_string(
    "                     [--expected-sha256 <64-hex>] [--json]\n",
  )
  out.write_string(
    "  faulttrail analyze --session <session-file> [--json | --markdown] [--out <file>]\n",
  )
  out.write_string("  faulttrail retest  --session <session-file> [--json]\n")
  out.write_string("  faulttrail help | --help | -h\n")
  out.write_string("\n")
  out.write_string("notes:\n")
  out.write_string(
    "  - --sequence and --repo/--from/--to are mutually exclusive.\n",
  )
  out.write_string(
    "  - Use --help after a command for this guide. Duplicate options are errors.\n",
  )
  out.write_string(
    "  - Prefix a path matching a command option with ./ (for example ./--session).\n",
  )
  out.write_string(
    "  - --sequence accepts up to 10000 unique IDs, oldest first, one per line.\n",
  )
  out.write_string(
    "    Use printable ASCII (0x21..0x7E). Only empty lines and lines starting\n",
  )
  out.write_string(
    "    with # are ignored. Spaces are not trimmed. Git endpoints must differ.\n",
  )
  out.write_string(
    "  - --attempt-limit counts active non-conclusive probes per commit.\n",
  )
  out.write_string(
    "  - --repo/--from/--to performs a read-only Git first-parent import, inclusive\n",
  )
  out.write_string(
    "    of both endpoints; it never runs hooks, tests or repository scripts.\n",
  )
  out.write_string(
    "  - next --json prints a single-line JSON object and uses the same exit codes\n",
  )
  out.write_string("    as text mode.\n")
  out.write_string(
    "  - export writes to stdout when --out is omitted; when --out is given, it\n",
  )
  out.write_string(
    "    refuses to overwrite the session file or any existing file or directory.\n",
  )
  out.write_string(
    "  - seal creates a canonical SHA-256 manifest via exclusive creation and\n",
  )
  out.write_string(
    "    refuses to overwrite the session file or any existing file or directory.\n",
  )
  out.write_string(
    "  - verify is read-only; pass --expected-sha256 to anchor against an\n",
  )
  out.write_string(
    "    independently stored digest, and --json for single-line JSON output.\n",
  )
  out.write_string(
    "  - analyze and retest are read-only; --json and --markdown are mutually\n",
  )
  out.write_string(
    "    exclusive, and --out uses exclusive creation (no overwrite).\n",
  )
  out.write_string(
    "  - auto=true describes engine eligibility only. Check next --json for\n",
  )
  out.write_string(
    "    can_record=false and always handle the result of record.\n",
  )
  out.write_string(
    "  - session saves write to a sibling temporary file first so a failed save\n",
  )
  out.write_string(
    "    leaves the previous session intact. Disk CLI is supported on JS only.\n",
  )
  out.write_string("\n")
  out.write_string(
    "exit codes: 0 ok (next: suggestion or located; verify: all checks pass; analyze: no conflict),\n",
  )
  out.write_string(
    "            1 input/io/invalid, 2 usage, 3 insufficient, 4 ambiguous,\n",
  )
  out.write_string(
    "            5 conflict (next/analyze), 6 budget, 7 verify mismatch/changed,\n",
  )
  out.write_string(
    "            8 unsupported version/algorithm or incomplete verify/analyze/retest\n",
  )
  out.write_string(
    "            (explain exits 0 once read; retest exits 0 when complete, 8 if incomplete)\n",
  )
  out.to_string()
}

///|
fn usage() -> Unit {
  print_text(usage_text())
}

///|
priv struct Parsed {
  values : Map[String, String]
  flags : Map[String, Bool]
}

///|
fn contains(items : Array[String], key : String) -> Bool {
  for item in items {
    if item == key {
      return true
    }
  }
  false
}

///|
fn parse_options(
  args : Array[String],
  value_keys : Array[String],
  flag_keys : Array[String],
) -> Result[Parsed, String] {
  let values : Map[String, String] = Map([])
  let flags : Map[String, Bool] = Map([])
  let mut i = 0
  while i < args.length() {
    let token = args[i]
    if token.length() < 3 || token[:2].to_owned() != "--" {
      return Err("unexpected argument: \{token}")
    }
    let name = token[2:].to_owned()
    if contains(value_keys, name) {
      if i + 1 >= args.length() {
        return Err("option --\{name} needs a value")
      }
      match values.get(name) {
        Some(_) => return Err("duplicate option: --\{name}")
        None => ()
      }
      let value = args[i + 1]
      // A missing path must not turn the next option into an output filename.
      // A commit identifier may literally be "--retry".
      if name is ("session" | "sequence" | "repo" | "out" | "seal") {
        let next = if value.has_prefix("--") {
          value[2:].to_owned()
        } else {
          ""
        }
        if value == "-h" ||
          next == "help" ||
          contains(value_keys, next) ||
          contains(flag_keys, next) {
          return Err("option --\{name} needs a path before \{value}")
        }
      }
      values.set(name, value)
      i = i + 2
    } else if contains(flag_keys, name) {
      match flags.get(name) {
        Some(_) => return Err("duplicate option: --\{name}")
        None => ()
      }
      flags.set(name, true)
      i = i + 1
    } else {
      return Err("unknown option: --\{name}")
    }
  }
  Ok({ values, flags, })
}

///|
fn required(parsed : Parsed, key : String) -> Result[String, String] {
  match parsed.values.get(key) {
    Some(value) => Ok(value)
    None => Err("missing required option --\{key}")
  }
}

///|
fn optional_int(
  parsed : Parsed,
  key : String,
  fallback : Int32,
) -> Result[Int32, String] {
  match parsed.values.get(key) {
    None => Ok(fallback)
    Some(text) =>
      match @sessionfile.parse_bounded_int(text, key) {
        Ok(value) => Ok(value)
        Err(_) => Err("option --\{key} is not a bounded integer: \{text}")
      }
  }
}

///|
/// Short form used only in command output; the session keeps full identifiers.
fn short(id : String) -> String {
  if id.length() <= 12 {
    id
  } else {
    id[:12].to_owned()
  }
}

///|
fn strip_trailing_cr(text : String) -> String {
  match text.rev_find("\r") {
    Some(index) =>
      if index == text.length() - 1 {
        text[:index].to_owned()
      } else {
        text
      }
    None => text
  }
}

///|
fn read_ids(path : String) -> Result[Array[String], String] {
  if !exists(path) {
    return Err("commit list not found: \{path}")
  }
  let size = size_checked(stat_sync, path)
  if size < 0 {
    return Err("cannot read \{path}")
  }
  if size > @sessionfile.MAX_FILE_BYTES {
    return Err(
      "commit list is \{size} bytes, above the application limit of \{@sessionfile.MAX_FILE_BYTES}",
    )
  }
  let text = match read_text(path) {
    Err(error) => return Err(error)
    Ok(text) => text
  }
  let ids : Array[String] = []
  for raw in text.split("\n") {
    // Both helpers avoid indexing past a surrogate: the identifier may be
    // invalid, but this reader must classify it, not crash on it.
    let line = strip_trailing_cr(raw.to_owned())
    if line.length() > 0 {
      let comment = match line.get_char(0) {
        Some('#') => true
        _ => false
      }
      if !comment {
        ids.push(line)
      }
    }
  }
  Ok(ids)
}

///|
fn record_error_exit(error : @engine.RecordError) -> Int32 {
  match error {
    @engine.ObservationsExhausted(_) => EXIT_BUDGET
    _ => EXIT_INPUT
  }
}

///|
/// One literal POSIX shell argument, including embedded apostrophes.
fn quote_session_path(path : String) -> String {
  "'" + path.replace_all(old="'", new="'\\''") + "'"
}

///|
fn cmd_start(args : Array[String]) -> Int32 {
  start_with_output(args, println)
}

///|
fn start_with_output(
  args : Array[String],
  write_line : (String) -> Unit,
) -> Int32 {
  let parsed = match
    parse_options(
      args,
      [
        "sequence", "session", "attempt-limit", "max-observations", "max-steps",
        "repo", "from", "to",
      ],
      [],
    ) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(parsed) => parsed
  }
  let session_path = match required(parsed, "session") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let attempt_limit = match optional_int(parsed, "attempt-limit", 1) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let defaults = @engine.Limits::default()
  let max_observations = match
    optional_int(parsed, "max-observations", defaults.max_observations) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let max_steps = match optional_int(parsed, "max-steps", defaults.max_steps) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  // The command must not accept a value the file contract will reject later:
  // check every bound before anything is written.
  if attempt_limit < 1 || attempt_limit > @sessionfile.MAX_ATTEMPT_LIMIT {
    eprintln_stderr(
      "error: --attempt-limit must be in 1..\{@sessionfile.MAX_ATTEMPT_LIMIT}, got \{attempt_limit}",
    )
    return EXIT_USAGE
  }
  if max_observations < 1 ||
    max_observations > @sessionfile.MAX_OBSERVATIONS_LIMIT {
    eprintln_stderr(
      "error: --max-observations must be in 1..\{@sessionfile.MAX_OBSERVATIONS_LIMIT}, got \{max_observations}",
    )
    return EXIT_USAGE
  }
  if max_steps < 1 || max_steps > @sessionfile.MAX_STEPS_LIMIT {
    eprintln_stderr(
      "error: --max-steps must be in 1..\{@sessionfile.MAX_STEPS_LIMIT}, got \{max_steps}",
    )
    return EXIT_USAGE
  }
  // One source per investigation: an explicit commit list, or a read-only Git
  // first-parent import. Mixing them would make the file's provenance ambiguous.
  let sequence_path = parsed.values.get("sequence")
  let from_repo = parsed.values.get("repo")
  let from_rev = parsed.values.get("from")
  let to_rev = parsed.values.get("to")
  let git_mode = from_repo is Some(_) ||
    from_rev is Some(_) ||
    to_rev is Some(_)
  if sequence_path is Some(_) && git_mode {
    eprintln_stderr(
      "error: use either --sequence or --repo/--from/--to, not both",
    )
    return EXIT_USAGE
  }
  if sequence_path is None && !git_mode {
    eprintln_stderr("error: missing --sequence, or --repo with --from and --to")
    return EXIT_USAGE
  }
  let ids : Array[String] = if git_mode {
    let repo = match required(parsed, "repo") {
      Err(error) => {
        eprintln_stderr("error: \{error}")
        return EXIT_USAGE
      }
      Ok(value) => value
    }
    let from = match required(parsed, "from") {
      Err(error) => {
        eprintln_stderr("error: \{error}")
        return EXIT_USAGE
      }
      Ok(value) => value
    }
    let to = match required(parsed, "to") {
      Err(error) => {
        eprintln_stderr("error: \{error}")
        return EXIT_USAGE
      }
      Ok(value) => value
    }
    match @gitio.import_range(repo, from, to, @sessionfile.MAX_SEQUENCE) {
      Err(error) => {
        eprintln_stderr("error: \{error}")
        return EXIT_INPUT
      }
      Ok(range) => range.ids
    }
  } else {
    let path = match sequence_path {
      Some(path) => path
      None => ""
    }
    match read_ids(path) {
      Err(error) => {
        eprintln_stderr("error: \{error}")
        return EXIT_INPUT
      }
      Ok(ids) => ids
    }
  }
  let sequence = match
    @version.Sequence::from_ids(ids, max_commits=@sessionfile.MAX_SEQUENCE) {
    Err(error) => {
      eprintln_stderr("error: \{error.message()}")
      return EXIT_INPUT
    }
    Ok(sequence) => sequence
  }
  let session = match
    @session.Session::start(
      sequence,
      limits=@engine.Limits::new(max_observations, max_steps),
      attempt_limit~,
    ) {
    Err(report) => {
      eprintln_stderr("error: \{report.code}: \{report.detail}")
      return EXIT_INPUT
    }
    Ok(session) => session
  }
  let revision = match create(session_path, session) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
    Ok(revision) => revision
  }
  // A failed create may refer to an unrelated existing session.
  if git_mode {
    let last = ids.length() - 1
    let path = quote_session_path(session_path)
    write_line(
      "imported: \{ids.length()} first-parent commits (\{short(ids[0])}..\{short(ids[last])})",
    )
    write_line("from: \{ids[0]} (position 0)")
    write_line("to:   \{ids[last]} (position \{last})")
    write_line(
      "hint: faulttrail record --session \{path} --commit \{ids[0]} --probe passed",
    )
    write_line(
      "hint: faulttrail record --session \{path} --commit \{ids[last]} --probe failed",
    )
  }
  write_line(
    "started: \{sequence.length()} commits, attempt-limit \{attempt_limit}, limits \{max_observations}/\{max_steps}",
  )
  write_line("session: \{session_path} (revision \{revision})")
  write_line(
    "next: run `faulttrail record` with an observed good and bad commit",
  )
  EXIT_OK
}

///|
fn cmd_record(args : Array[String]) -> Int32 {
  let parsed = match
    parse_options(args, ["session", "commit", "probe"], ["retry"]) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(parsed) => parsed
  }
  let session_path = match required(parsed, "session") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let commit = match required(parsed, "commit") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let probe_text = match required(parsed, "probe") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let probe = match @sessionfile.probe_from_token(probe_text) {
    Some(probe) => probe
    None => {
      eprintln_stderr("error: unknown probe token: \{probe_text}")
      return EXIT_USAGE
    }
  }
  let file = match load(session_path) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
    Ok(file) => file
  }
  let may_retry = match parsed.flags.get("retry") {
    Some(_) => true
    None => false
  }
  let observation = match
    file.session.observe_commit(commit, probe, may_retry~) {
    Err(error) => {
      eprintln_stderr("error: \{error.message()}")
      return record_error_exit(error)
    }
    Ok(observation) => observation
  }
  let revision = match update(session_path, file.session, file.revision) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
    Ok(revision) => revision
  }
  println(
    "recorded: #\{observation.id} \{probe_text} \{commit} (position \{observation.index})",
  )
  println("session: \{session_path} (revision \{revision})")
  EXIT_OK
}

///|
fn cmd_retract(args : Array[String]) -> Int32 {
  let parsed = match parse_options(args, ["session", "observation"], []) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(parsed) => parsed
  }
  let session_path = match required(parsed, "session") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let observation_text = match required(parsed, "observation") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let obs_id = match
    @sessionfile.parse_bounded_int(observation_text, "observation") {
    Ok(value) => value
    Err(_) => {
      eprintln_stderr(
        "error: option --observation is not a bounded integer: \{observation_text}",
      )
      return EXIT_USAGE
    }
  }
  let file = match load(session_path) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
    Ok(file) => file
  }
  match file.session.retract(obs_id) {
    Err(error) =>
      match error {
        @engine.NoSuchObservation(id) => {
          eprintln_stderr("error: no observation #\{id} in this session")
          return EXIT_INPUT
        }
        @engine.AlreadyRetracted(id) => {
          eprintln_stderr("error: observation #\{id} was already retracted")
          return EXIT_INPUT
        }
      }
    Ok(_) => ()
  }
  let revision = match update(session_path, file.session, file.revision) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
    Ok(revision) => revision
  }
  println("retracted: #\{obs_id}")
  println("session: \{session_path} (revision \{revision})")
  EXIT_OK
}

///|
fn cmd_next(args : Array[String]) -> Int32 {
  let parsed = match parse_options(args, ["session"], ["json"]) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(parsed) => parsed
  }
  let session_path = match required(parsed, "session") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let file = match load(session_path) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
    Ok(file) => file
  }
  let outcome = file.session.outcome()
  let as_json = match parsed.flags.get("json") {
    Some(_) => true
    None => false
  }
  if as_json {
    println(@bridge.next_result_json(file, outcome))
  } else {
    print_outcome(outcome, file)
  }
  outcome_exit(outcome)
}

///|
fn cmd_explain(args : Array[String]) -> Int32 {
  let parsed = match parse_options(args, ["session"], []) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(parsed) => parsed
  }
  let session_path = match required(parsed, "session") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let file = match load(session_path) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
    Ok(file) => file
  }
  print_state(session_path, file)
  EXIT_OK
}

///|
fn cmd_replay(args : Array[String]) -> Int32 {
  let parsed = match parse_options(args, ["session"], []) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(parsed) => parsed
  }
  let session_path = match required(parsed, "session") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let file = match load(session_path) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
    Ok(file) => file
  }
  let rebuilt = match
    @session.Session::replay(
      file.session.sequence(),
      file.session.events(),
      limits=file.session.limits(),
      attempt_limit=file.session.attempt_limit(),
    ) {
    Err(error) => {
      eprintln_stderr("replay: failed - \{error.message()}")
      return EXIT_INPUT
    }
    Ok(session) => session
  }
  let same_outcome = rebuilt.outcome() == file.session.outcome()
  let same_events = rebuilt.events() == file.session.events()
  let same_candidates = rebuilt.candidate_span() ==
    file.session.candidate_span()
  if same_outcome && same_events && same_candidates {
    let span = match rebuilt.candidate_span() {
      Some(span) => span_text(span)
      None => "none"
    }
    println(
      "replay: ok (\{rebuilt.events().length()} events, candidates \{span}, outcome \{outcome_name(rebuilt.outcome())})",
    )
    EXIT_OK
  } else {
    eprintln_stderr(
      "replay: mismatch between the stored session and a fresh replay",
    )
    EXIT_INPUT
  }
}

///|
fn cmd_export(args : Array[String]) -> Int32 {
  let parsed = match parse_options(args, ["session", "out"], []) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(parsed) => parsed
  }
  let session_path = match required(parsed, "session") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let file = match load(session_path) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
    Ok(file) => file
  }
  let text = render_report(file)
  match parsed.values.get("out") {
    None => {
      print_text(text)
      EXIT_OK
    }
    Some(path) =>
      match write_report(session_path, path, text) {
        Err(error) => {
          eprintln_stderr("error: \{error}")
          EXIT_INPUT
        }
        Ok(_) => {
          println("report: \{path}")
          EXIT_OK
        }
      }
  }
}

///|
/// Print text without doubling the trailing newline that `println` adds.
fn print_text(text : String) -> Unit {
  match text.rev_find("\n") {
    Some(index) =>
      if index == text.length() - 1 {
        println(text[:index].to_owned())
      } else {
        println(text)
      }
    None => println(text)
  }
}

///|
fn write_report(
  session_path : String,
  out_path : String,
  text : String,
) -> Result[Unit, String] {
  let result = write_report_exclusive_checked(
    stat_bigint_sync,
    bigint_stat_options(),
    lstat_sync,
    realpath_sync,
    open_sync,
    write_fd_sync,
    close_sync,
    unlink_sync,
    session_path,
    out_path,
    text,
  )
  if result.ok() {
    Ok(())
  } else {
    Err(result.message())
  }
}

///|
fn cmd_seal(args : Array[String]) -> Int32 {
  let parsed = match parse_options(args, ["session", "out"], []) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(parsed) => parsed
  }
  let session_path = match required(parsed, "session") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let out_path = match required(parsed, "out") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let (file, bytes) = match load_snapshot(session_path) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
    Ok(snapshot) => snapshot
  }
  let raw_sha = Some(@seal.sha256_bytes(bytes))
  let manifest = match
    @seal.create_seal_from_session_file(file, raw_session_sha256=raw_sha) {
    Ok(m) => m
    Err(error) => {
      eprintln_stderr("error: \{error.message()}")
      return EXIT_INPUT
    }
  }
  let encoded = match @seal.encode_manifest_checked(manifest) {
    Ok(text) => text
    Err(e) => {
      eprintln_stderr("error: \{e.message()}")
      return EXIT_INPUT
    }
  }
  match write_report(session_path, out_path, encoded) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      EXIT_INPUT
    }
    Ok(_) => {
      println("seal: \{out_path}")
      println("seal_sha256: \{manifest.digests.seal_sha256}")
      println("events: \{manifest.events.length()}")
      println("outcome: \{@seal.sealed_outcome_summary(manifest.outcome)}")
      println(
        "note: save seal_sha256 in an independent trusted location to detect joint replacement",
      )
      EXIT_OK
    }
  }
}

///|
fn bool_opt_text(v : Bool?) -> String {
  match v {
    Some(true) => "ok"
    Some(false) => "mismatch"
    None => "unavailable"
  }
}

///|
fn outcome_opt_text(v : @seal.SealedOutcome?) -> String {
  match v {
    Some(o) => @seal.sealed_outcome_summary(o)
    None => "unavailable"
  }
}

///|
fn print_verify_report(report : @seal.VerifyReport) -> Unit {
  println("status: \{report.status.code()}")
  println("layer1.integrity:")
  println("  manifest_valid: \{report.integrity.manifest_valid}")
  println(
    "  digests: sequence=\{bool_opt_text(report.integrity.sequence_digest_ok)} rules=\{bool_opt_text(report.integrity.rules_digest_ok)} events=\{bool_opt_text(report.integrity.events_digest_ok)} outcome=\{bool_opt_text(report.integrity.outcome_digest_ok)} seal=\{bool_opt_text(report.integrity.seal_digest_ok)}",
  )
  println("  expected_anchor: \{report.integrity.expected_anchor.code()}")
  println("  session_valid: \{report.integrity.session_valid}")
  println(
    "  session_matches_seal: \{bool_opt_text(report.integrity.session_matches_seal)}",
  )
  match report.integrity.recomputed_seal_sha256 {
    Some(h) => println("  seal_sha256: \{h}")
    None => ()
  }
  println("layer2.replay:")
  println("  baseline_trusted: \{report.replay.baseline_trusted}")
  println(
    "  baseline_replay_consistent: \{bool_opt_text(report.replay.baseline_replay_consistent)}",
  )
  println("  sealed_outcome: \{outcome_opt_text(report.replay.sealed_outcome)}")
  println(
    "  baseline_replayed_outcome: \{outcome_opt_text(report.replay.baseline_replayed_outcome)}",
  )
  println(
    "  current_outcome: \{outcome_opt_text(report.replay.current_outcome)}",
  )
  println(
    "  outcome_changed: \{match report.replay.outcome_changed { Some(true) => "true"; Some(false) => "false"; None => "unavailable" }}",
  )
  println("layer3.provenance: \{report.provenance}")
  println(
    "diffs: \{report.diffs.length()} (truncated=\{report.diff_truncated})",
  )
  for d in report.diffs {
    let mut line = "  [\{d.kind.code()}] (\{d.section}) \{d.detail}"
    match d.field {
      Some(f) =>
        match (d.old_value, d.new_value) {
          (Some(ov), Some(nv)) =>
            line = "\{line} [field=\{f}, old=\{ov}, new=\{nv}]"
          _ => ()
        }
      None => ()
    }
    println(line)
  }
}

///|
fn verify_status_exit(status : @seal.VerifyStatus) -> Int32 {
  match status {
    @seal.Verified => EXIT_OK
    @seal.ChangedOrMismatch => EXIT_MISMATCH
    @seal.InvalidInput => EXIT_INPUT
    @seal.UnsupportedOrIncomplete => EXIT_UNSUPPORTED
  }
}

///|
fn cmd_verify(args : Array[String]) -> Int32 {
  let parsed = match
    parse_options(args, ["session", "seal", "expected-sha256"], ["json"]) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(parsed) => parsed
  }
  let session_path = match required(parsed, "session") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let seal_path = match required(parsed, "seal") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let expected_sha256 : String? = match parsed.values.get("expected-sha256") {
    None => None
    Some(raw) =>
      match @seal.normalize_expected_sha256(raw) {
        Ok(norm) => Some(norm)
        Err(error) => {
          eprintln_stderr("error: \{error}")
          return EXIT_USAGE
        }
      }
  }
  let as_json = match parsed.flags.get("json") {
    Some(_) => true
    None => false
  }
  let manifest_bytes = match
    read_bytes_bounded(seal_path, @seal.MAX_MANIFEST_BYTES, "seal manifest") {
    Ok(bytes) => bytes
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
  }
  let session_bytes = match
    read_bytes_bounded(
      session_path,
      @sessionfile.MAX_FILE_BYTES,
      "session file",
    ) {
    Ok(bytes) => bytes
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
  }
  let session_text = match @seal.decode_utf8_strict(session_bytes) {
    Ok(text) => text
    Err(detail) => {
      eprintln_stderr("error: session file is not valid UTF-8: \{detail}")
      return EXIT_INPUT
    }
  }
  let report = @seal.verify_raw(manifest_bytes, session_text, expected_sha256~)
  if as_json {
    println(@seal.verify_report_json(report))
  } else {
    print_verify_report(report)
  }
  verify_status_exit(report.status)
}

///|
fn print_analysis_text(report : @analysis.AnalysisReport) -> Unit {
  println(
    "analysis: \{report.analysis_rules} (schema \{report.schema_version})",
  )
  println(
    "commits: \{report.commit_count}, events: \{report.total_events}, active: \{report.active_observations}, retracted: \{report.retracted_observations}",
  )
  println(
    "engine_outcome: \{report.engine_outcome_kind}, monotone_feasible: \{report.monotone_feasible}, has_sufficient_endpoints: \{report.has_sufficient_endpoints}, observation_budget_exhausted: \{report.observation_budget_exhausted}, step_budget_exhausted: \{report.step_budget_exhausted}, incomplete: \{report.incomplete}",
  )
  println("distributions:")
  for d in report.distributions {
    if d.total_observations > 0 {
      let p = d.active_probes
      println(
        "  [\{d.commit_index}] \{d.commit_id} class=\{d.classification.code()} active=\{d.active_observations} retracted=\{d.retracted_observations} (P=\{p.passed} F=\{p.failed} BF=\{p.build_failed} TO=\{p.timed_out} SK=\{p.skipped} UN=\{p.undetermined}) conflict=\{d.has_direct_conflict}",
      )
    }
  }
  println("transitions: \{report.transitions.length()}")
  for t in report.transitions {
    println(
      "  \{t.kind.code()} \{t.from_commit_id}(\{t.from_index}) -> \{t.to_commit_id}(\{t.to_index}) candidate=[\{t.candidate_lo},\{t.candidate_hi}] gap=\{t.gap_unobserved_count}/\{t.gap_inconclusive_count}/\{t.gap_mixed_count}",
    )
  }
  let c = report.conflicts
  println(
    "conflicts: same_commit_commits=\{c.same_commit_conflict_commits} cross_commit_pairs=\{c.cross_commit_conflict_pairs} same_obs_pairs=\{c.same_commit_observation_pairs} cross_obs_pairs=\{c.cross_commit_observation_pairs} total_obs_pairs=\{c.total_observation_pairs} truncated=\{c.witnesses_truncated}",
  )
  match c.primary_witness {
    Some(w) =>
      println(
        "primary_witness: \{w.kind.code()} Failed #\{w.failed.obs_id}(\{w.failed.commit_id}@\{w.failed.commit_index}) vs Passed #\{w.passed.obs_id}(\{w.passed.commit_id}@\{w.passed.commit_index}) dist=\{w.commit_distance}",
      )
    None => println("primary_witness: none")
  }
  println(
    "retest_suggestions: \{report.suggestions.length()} (truncated=\{report.suggestions_truncated})",
  )
  for s in report.suggestions {
    println(
      "  #\{s.rank} [\{s.priority.code()}] \{s.commit_id}@\{s.commit_index} (\{s.retest_guidance}, auto=\{s.engine_auto_testable}): \{s.explanation}",
    )
  }
  println("provenance: \{report.provenance}")
}

///|
fn cmd_analyze(args : Array[String]) -> Int32 {
  let parsed = match
    parse_options(args, ["session", "out"], ["json", "markdown"]) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(parsed) => parsed
  }
  let as_json = parsed.flags.get("json") is Some(_)
  let as_md = parsed.flags.get("markdown") is Some(_)
  if as_json && as_md {
    eprintln_stderr("error: --json and --markdown are mutually exclusive")
    return EXIT_USAGE
  }
  let session_path = match required(parsed, "session") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let file = match load(session_path) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
    Ok(file) => file
  }
  let report = @analysis.analyze_session(file.session)
  match parsed.values.get("out") {
    Some(out_path) => {
      let body = if as_json {
        @analysis.analysis_report_json(report) + "\n"
      } else {
        @analysis.analysis_report_markdown(report)
      }
      match write_report(session_path, out_path, body) {
        Err(error) => {
          eprintln_stderr("error: \{error}")
          return EXIT_INPUT
        }
        Ok(_) =>
          if as_json {
            println(@analysis.analysis_report_json(report))
          } else {
            println("analysis_report: \{out_path}")
          }
      }
    }
    None =>
      if as_json {
        println(@analysis.analysis_report_json(report))
      } else if as_md {
        print_text(@analysis.analysis_report_markdown(report))
      } else {
        print_analysis_text(report)
      }
  }
  if report.incomplete {
    EXIT_UNSUPPORTED
  } else if report.conflicts.has_conflict {
    EXIT_CONFLICT
  } else {
    EXIT_OK
  }
}

///|
fn cmd_retest(args : Array[String]) -> Int32 {
  let parsed = match parse_options(args, ["session"], ["json"]) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(parsed) => parsed
  }
  let as_json = parsed.flags.get("json") is Some(_)
  let session_path = match required(parsed, "session") {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_USAGE
    }
    Ok(value) => value
  }
  let file = match load(session_path) {
    Err(error) => {
      eprintln_stderr("error: \{error}")
      return EXIT_INPUT
    }
    Ok(file) => file
  }
  let report = @analysis.analyze_session(file.session)
  if as_json {
    println(@analysis.retest_suggestions_json(report))
  } else {
    println(
      "retest_suggestions: \{report.suggestions.length()} (monotone_feasible=\{report.monotone_feasible}, truncated=\{report.suggestions_truncated})",
    )
    for s in report.suggestions {
      println(
        "  #\{s.rank} [\{s.priority.code()}] \{s.commit_id}@\{s.commit_index} (\{s.retest_guidance}, auto=\{s.engine_auto_testable}): \{s.explanation}",
      )
    }
    if report.suggestions.length() == 0 {
      println("  none (no conflicting observations or open transition gaps)")
    }
  }
  if report.incomplete {
    EXIT_UNSUPPORTED
  } else {
    EXIT_OK
  }
}

///|
fn dispatch(command : String, args : Array[String]) -> Int32 {
  let handler = match command {
    "start" => cmd_start
    "record" => cmd_record
    "retract" => cmd_retract
    "next" => cmd_next
    "explain" => cmd_explain
    "replay" => cmd_replay
    "export" => cmd_export
    "seal" => cmd_seal
    "verify" => cmd_verify
    "analyze" => cmd_analyze
    "retest" => cmd_retest
    "help" | "--help" | "-h" => {
      usage()
      return EXIT_OK
    }
    _ => {
      eprintln_stderr("error: unknown command: \{command}")
      eprintln_stderr(usage_text())
      return EXIT_USAGE
    }
  }
  if args.length() == 1 && (args[0] == "--help" || args[0] == "-h") {
    usage()
    return EXIT_OK
  }
  handler(args)
}

///|
fn main {
  let args = @env.args()
  // On the JS backend the runtime passes its own program and script paths first.
  let code = if args.length() <= 2 {
    eprintln_stderr(usage_text())
    EXIT_USAGE
  } else {
    let rest : Array[String] = []
    let mut i = 3
    while i < args.length() {
      rest.push(args[i])
      i = i + 1
    }
    dispatch(args[2], rest)
  }
  set_exit_code(code)
}
