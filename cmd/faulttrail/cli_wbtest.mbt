///| White-box regression tests for CLI help, argument parsing, `next --json`
/// parity, exit codes, and Git import option consistency.

///|
extern "js" fn is_valid_single_line_json(text : String) -> Bool =
  #| function(text) {
  #|   if (text.includes("\n") || text.includes("\r")) return false;
  #|   try {
  #|     const parsed = JSON.parse(text);
  #|     return parsed !== null && typeof parsed === "object";
  #|   } catch (_) {
  #|     return false;
  #|   }
  #| }

///|
#external
priv type ExecOptions

///|
extern "js" fn git_exec_options(cwd : String) -> ExecOptions =
  #| (cwd) => ({ cwd, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] })

///|
#module("node:child_process")
extern "js" fn test_exec_file_sync(
  cmd : String,
  args : FixedArray[String],
  options : ExecOptions,
) -> String = "execFileSync"

///|
extern "js" fn run_git_in_dir(
  exec_fn : (String, FixedArray[String], ExecOptions) -> String,
  options : ExecOptions,
  args : FixedArray[String],
) -> OpResult =
  #| function(execFn, options, args) {
  #|   try {
  #|     const out = execFn("git", args, options);
  #|     return { ok: true, message: String(out || "").trim() };
  #|   } catch (error) {
  #|     return { ok: false, message: String((error && error.message) || error) };
  #|   }
  #| }

///|
test "help entrypoints (help, --help, -h) all succeed and list all implemented options" {
  assert_eq(dispatch("help", []), EXIT_OK)
  assert_eq(dispatch("--help", []), EXIT_OK)
  assert_eq(dispatch("-h", []), EXIT_OK)

  let text = usage_text()
  assert_true(
    text.contains("start   --sequence <ids-file> --session <session-file>"),
  )
  assert_true(
    text.contains(
      "start   --repo <repo> --from <revision> --to <revision> --session <session-file>",
    ),
  )
  assert_true(text.contains("--attempt-limit"))
  assert_true(text.contains("--max-observations"))
  assert_true(text.contains("--max-steps"))
  assert_true(text.contains("record  --session <session-file> --commit <id>"))
  assert_true(
    text.contains(
      "--probe passed|failed|build-failed|timed-out|skipped|undetermined",
    ),
  )
  assert_true(text.contains("--retry"))
  assert_true(
    text.contains("retract --session <session-file> --observation <id>"),
  )
  assert_true(text.contains("next    --session <session-file> [--json]"))
  assert_true(text.contains("explain --session <session-file>"))
  assert_true(text.contains("replay  --session <session-file>"))
  assert_true(
    text.contains("export  --session <session-file> [--out <report.md>]"),
  )
  assert_true(
    text.contains("seal    --session <session-file> --out <seal.json>"),
  )
  assert_true(
    text.contains("verify  --session <session-file> --seal <seal.json>"),
  )
  assert_true(text.contains("--expected-sha256"))
  assert_true(
    text.contains(
      "analyze --session <session-file> [--json | --markdown] [--out <file>]",
    ),
  )
  assert_true(text.contains("retest  --session <session-file> [--json]"))
  assert_true(text.contains("help | --help | -h"))
  assert_true(text.contains("mutually exclusive"))
  assert_true(text.contains("first-parent"))
  assert_true(text.contains("single-line JSON"))
  assert_true(text.contains("refuses to overwrite"))
  assert_true(text.contains("JS only"))
  assert_true(text.contains("0 ok"))
  assert_true(text.contains("1 input/io/invalid"))
  assert_true(text.contains("2 usage"))
  assert_true(text.contains("3 insufficient"))
  assert_true(text.contains("4 ambiguous"))
  assert_true(text.contains("5 conflict"))
  assert_true(text.contains("6 budget"))
  assert_true(text.contains("7 verify mismatch/changed"))
  assert_true(text.contains("8 unsupported"))
  assert_true(
    text.contains(
      "explain exits 0 once read; retest exits 0 when complete, 8 if incomplete",
    ),
  )
}

///|
test "all subcommands reject duplicate options before touching session files" {
  for
    name in [
      "start", "record", "retract", "next", "explain", "replay", "export", "seal",
      "verify", "analyze", "retest",
    ] {
    assert_eq(
      dispatch(name, ["--session", "first", "--session", "second"]),
      EXIT_USAGE,
    )
    assert_eq(dispatch(name, ["--help"]), EXIT_OK)
  }
  assert_eq(dispatch("unknown", ["--help"]), EXIT_USAGE)
  assert_eq(
    dispatch("next", ["--session", "a", "--json", "--json"]),
    EXIT_USAGE,
  )
  assert_eq(
    dispatch("record", [
      "--session", "a", "--commit", "v0", "--probe", "passed", "--retry", "--retry",
    ]),
    EXIT_USAGE,
  )
}

///|
test "missing paths do not swallow another option or flag" {
  assert_true(
    parse_options(["--session", "--session"], ["session"], []) is Err(_),
  )
  assert_true(parse_options(["--out", "--json"], ["out"], ["json"]) is Err(_))
  for help in ["-h", "--help"] {
    assert_eq(
      dispatch("export", ["--session", "missing", "--out", help]),
      EXIT_USAGE,
    )
    assert_eq(
      dispatch("seal", ["--session", "missing", "--out", help]),
      EXIT_USAGE,
    )
  }
  assert_eq(dispatch("next", ["--session", "--json"]), EXIT_USAGE)
  assert_eq(
    dispatch("start", ["--sequence", "missing", "--session", "--session"]),
    EXIT_USAGE,
  )
  assert_eq(
    dispatch("analyze", ["--session", "missing", "--out", "--json"]),
    EXIT_USAGE,
  )
  let parsed = parse_options(
    ["--session", "./--session", "--commit", "--retry", "--retry"],
    ["session", "commit"],
    ["retry"],
  ).unwrap()
  assert_eq(parsed.values.get("session"), Some("./--session"))
  assert_eq(parsed.values.get("commit"), Some("--retry"))
  assert_eq(parsed.flags.get("retry"), Some(true))
}

///|
test "next --json emits valid single-line JSON and matches text exit codes across all outcomes" {
  let dir = make_export_scratch("next_json")

  // 1. Insufficient (exit 3)
  let s_ins = "\{dir}/ins.session"
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2", "v3"]).unwrap()
  let ins = @session.Session::start(seq).unwrap()
  let _ = ins.observe(0, @engine.Passed).unwrap()
  let _ = create(s_ins, ins).unwrap()
  assert_true(is_valid_single_line_json(outcome_json(ins.outcome())))
  assert_eq(cmd_next(["--session", s_ins]), EXIT_INSUFFICIENT)
  assert_eq(cmd_next(["--session", s_ins, "--json"]), EXIT_INSUFFICIENT)
  assert_eq(cmd_explain(["--session", s_ins]), EXIT_OK)

  // 2. NeedObservation (exit 0)
  let s_need = "\{dir}/need.session"
  let need = @session.Session::start(seq).unwrap()
  let _ = need.observe(0, @engine.Passed).unwrap()
  let _ = need.observe(3, @engine.Failed).unwrap()
  let _ = create(s_need, need).unwrap()
  assert_true(is_valid_single_line_json(outcome_json(need.outcome())))
  assert_eq(cmd_next(["--session", s_need]), EXIT_OK)
  assert_eq(cmd_next(["--session", s_need, "--json"]), EXIT_OK)

  // 3. Located (exit 0)
  let s_loc = "\{dir}/loc.session"
  let loc = @session.Session::start(seq).unwrap()
  let _ = loc.observe(1, @engine.Passed).unwrap()
  let _ = loc.observe(2, @engine.Failed).unwrap()
  let _ = create(s_loc, loc).unwrap()
  assert_true(is_valid_single_line_json(outcome_json(loc.outcome())))
  assert_eq(cmd_next(["--session", s_loc]), EXIT_OK)
  assert_eq(cmd_next(["--session", s_loc, "--json"]), EXIT_OK)

  // 4. Ambiguous (exit 4)
  let s_amb = "\{dir}/amb.session"
  let amb = @session.Session::start(seq).unwrap()
  let _ = amb.observe(0, @engine.Passed).unwrap()
  let _ = amb.observe(1, @engine.Skipped).unwrap()
  let _ = amb.observe(2, @engine.Skipped).unwrap()
  let _ = amb.observe(3, @engine.Failed).unwrap()
  let _ = create(s_amb, amb).unwrap()
  assert_true(is_valid_single_line_json(outcome_json(amb.outcome())))
  assert_eq(cmd_next(["--session", s_amb]), EXIT_AMBIGUOUS)
  assert_eq(cmd_next(["--session", s_amb, "--json"]), EXIT_AMBIGUOUS)

  // 5. Conflict (exit 5), while explain still returns 0
  let s_conf = "\{dir}/conf.session"
  let conf = @session.Session::start(seq).unwrap()
  let _ = conf.observe(2, @engine.Passed).unwrap()
  let _ = conf.observe(1, @engine.Failed).unwrap()
  let _ = create(s_conf, conf).unwrap()
  assert_true(is_valid_single_line_json(outcome_json(conf.outcome())))
  assert_eq(cmd_next(["--session", s_conf]), EXIT_CONFLICT)
  assert_eq(cmd_next(["--session", s_conf, "--json"]), EXIT_CONFLICT)
  assert_eq(cmd_explain(["--session", s_conf]), EXIT_OK)

  // 6. Budget (exit 6)
  let s_bud = "\{dir}/bud.session"
  let bud = @session.Session::start(seq, limits=@engine.Limits::new(10, 1)).unwrap()
  let _ = bud.observe(0, @engine.Passed).unwrap()
  let _ = bud.observe(3, @engine.Failed).unwrap()
  let _ = create(s_bud, bud).unwrap()
  assert_true(is_valid_single_line_json(outcome_json(bud.outcome())))
  assert_eq(cmd_next(["--session", s_bud]), EXIT_BUDGET)
  assert_eq(cmd_next(["--session", s_bud, "--json"]), EXIT_BUDGET)

  drop_export_scratch(dir)
}

///|
test "missing, unknown and mutually exclusive CLI options are rejected with usage exit code" {
  // Unknown command
  assert_eq(dispatch("nonexistent", []), EXIT_USAGE)

  // Missing required options
  assert_eq(cmd_start([]), EXIT_USAGE)
  assert_eq(cmd_start(["--session", "x.session"]), EXIT_USAGE)
  assert_eq(cmd_start(["--repo", ".", "--session", "x.session"]), EXIT_USAGE)
  assert_eq(
    cmd_start(["--repo", ".", "--from", "a", "--session", "x.session"]),
    EXIT_USAGE,
  )
  assert_eq(cmd_record(["--session", "x.session"]), EXIT_USAGE)
  assert_eq(cmd_retract(["--session", "x.session"]), EXIT_USAGE)
  assert_eq(cmd_next([]), EXIT_USAGE)
  assert_eq(cmd_explain([]), EXIT_USAGE)
  assert_eq(cmd_replay([]), EXIT_USAGE)
  assert_eq(cmd_export([]), EXIT_USAGE)

  // Unknown options (including --force, which must not exist)
  assert_eq(
    cmd_export(["--session", "x.session", "--out", "r.md", "--force"]),
    EXIT_USAGE,
  )
  assert_eq(cmd_next(["--session", "x.session", "--bogus"]), EXIT_USAGE)
  assert_eq(
    cmd_start(["--sequence", "a.txt", "--session", "s", "--bogus"]),
    EXIT_USAGE,
  )

  // Mutually exclusive --sequence and --repo/--from/--to
  assert_eq(
    cmd_start([
      "--sequence", "ids.txt", "--repo", ".", "--from", "a", "--to", "b", "--session",
      "s.session",
    ]),
    EXIT_USAGE,
  )
  assert_eq(
    cmd_start(["--sequence", "ids.txt", "--repo", ".", "--session", "s.session"]),
    EXIT_USAGE,
  )
}

///|
test "Git session paths are quoted as one POSIX shell argument" {
  assert_eq(quote_session_path("demo run.session"), "'demo run.session'")
  assert_eq(quote_session_path("a'b $c.session"), "'a'\\''b $c.session'")
}

///|
test "start --repo --from --to imports an inclusive first-parent range matching documentation" {
  let dir = make_export_scratch("git_cli")
  let repo = "\{dir}/repo"
  @fs.create_dir(repo) catch {
    _ => ()
  }
  let opts = git_exec_options(repo)
  assert_true(run_git_in_dir(test_exec_file_sync, opts, ["init"]).ok())
  assert_true(
    run_git_in_dir(test_exec_file_sync, opts, [
      "config", "user.name", "FaultTrail Fixture",
    ]).ok(),
  )
  assert_true(
    run_git_in_dir(test_exec_file_sync, opts, [
      "config", "user.email", "fixture@faulttrail.invalid",
    ]).ok(),
  )
  @fs.write_string_to_file("\{repo}/f.txt", "0\n") catch {
    _ => assert_true(false)
  }
  assert_true(run_git_in_dir(test_exec_file_sync, opts, ["add", "f.txt"]).ok())
  assert_true(
    run_git_in_dir(test_exec_file_sync, opts, ["commit", "-m", "c0"]).ok(),
  )
  let c0 = run_git_in_dir(test_exec_file_sync, opts, ["rev-parse", "HEAD"]).message()

  @fs.write_string_to_file("\{repo}/f.txt", "1\n") catch {
    _ => assert_true(false)
  }
  assert_true(
    run_git_in_dir(test_exec_file_sync, opts, ["commit", "-am", "c1"]).ok(),
  )

  @fs.write_string_to_file("\{repo}/f.txt", "2\n") catch {
    _ => assert_true(false)
  }
  assert_true(
    run_git_in_dir(test_exec_file_sync, opts, ["commit", "-am", "c2"]).ok(),
  )
  let c2 = run_git_in_dir(test_exec_file_sync, opts, ["rev-parse", "HEAD"]).message()

  let session_path = "\{dir}/demo run.session"
  let args = [
    "--repo", repo, "--from", c0, "--to", c2, "--session", session_path,
  ]
  let lines : Array[String] = []
  let code = start_with_output(args, line => lines.push(line))
  assert_eq(code, EXIT_OK)
  assert_true(
    lines.contains(
      "hint: faulttrail record --session '\{session_path}' --commit \{c0} --probe passed",
    ),
  )
  assert_true(
    lines.contains(
      "hint: faulttrail record --session '\{session_path}' --commit \{c2} --probe failed",
    ),
  )
  let retry : Array[String] = []
  let before = file_sha256(session_path)
  assert_eq(start_with_output(args, line => retry.push(line)), EXIT_INPUT)
  assert_true(retry.is_empty())
  assert_eq(file_sha256(session_path), before)
  let loaded = load(session_path).unwrap()
  let ids = loaded.session.sequence().ids()
  assert_eq(ids.length(), 3)
  assert_eq(ids[0], c0)
  assert_eq(ids[2], c2)

  drop_export_scratch(dir)
}
