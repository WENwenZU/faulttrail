///| White-box CLI regression tests for `analyze` and `retest`:
/// exit codes (0/1/2/5/8), mutually exclusive & duplicate option rejection,
/// JSON/Markdown output, and overwrite protection on `--out`.

///|
test "analyze and retest CLI handle conflict, clean monotone, options, JSON, Markdown and overwrite protection" {
  let dir = make_export_scratch("analyze_cli")
  let conflict_session = "\{dir}/conflict.session"
  let clean_session = "\{dir}/clean.session"

  // Build Case A conflict session on disk
  let seq3 = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let sc = @session.Session::start(seq3).unwrap()
  let _ = sc.observe(0, @engine.Passed).unwrap()
  let _ = sc.observe(1, @engine.Passed).unwrap()
  let _ = sc.observe(1, @engine.Failed, may_retry=true).unwrap()
  let _ = sc.observe(1, @engine.Passed, may_retry=true).unwrap()
  let _ = sc.observe(2, @engine.Failed).unwrap()
  let _ = create(conflict_session, sc).unwrap()
  let conflict_sha = file_sha256(conflict_session)

  // Build Case G clean monotone session on disk
  let sg = @session.Session::start(seq3).unwrap()
  let _ = sg.observe(0, @engine.Passed).unwrap()
  let _ = sg.observe(2, @engine.Failed).unwrap()
  let _ = sg.observe(1, @engine.Passed).unwrap()
  let _ = create(clean_session, sg).unwrap()

  // Conflict session exits 5 for analyze, 0 for retest
  assert_eq(cmd_analyze(["--session", conflict_session]), EXIT_CONFLICT)
  assert_eq(
    cmd_analyze(["--session", conflict_session, "--json"]),
    EXIT_CONFLICT,
  )
  assert_eq(
    cmd_analyze(["--session", conflict_session, "--markdown"]),
    EXIT_CONFLICT,
  )
  assert_eq(cmd_retest(["--session", conflict_session]), EXIT_OK)
  assert_eq(cmd_retest(["--session", conflict_session, "--json"]), EXIT_OK)

  // Clean monotone session exits 0
  assert_eq(cmd_analyze(["--session", clean_session]), EXIT_OK)
  assert_eq(cmd_retest(["--session", clean_session]), EXIT_OK)

  // Mutually exclusive, duplicate, and unknown options rejected with exit 2
  assert_eq(
    cmd_analyze(["--session", conflict_session, "--json", "--markdown"]),
    EXIT_USAGE,
  )
  assert_eq(
    cmd_analyze(["--session", conflict_session, "--session", clean_session]),
    EXIT_USAGE,
  )
  assert_eq(cmd_analyze(["--session", conflict_session, "--force"]), EXIT_USAGE)
  assert_eq(
    cmd_retest(["--session", conflict_session, "--json", "--json"]),
    EXIT_USAGE,
  )

  // Overwrite protection on analyze --out
  assert_eq(
    cmd_analyze([
      "--session", conflict_session, "--markdown", "--out", conflict_session,
    ]),
    EXIT_INPUT,
  )
  let md_out = "\{dir}/analysis.md"
  let json_out = "\{dir}/analysis.json"
  assert_eq(
    cmd_analyze(["--session", conflict_session, "--markdown", "--out", md_out]),
    EXIT_CONFLICT,
  )
  let md_sha = file_sha256(md_out)
  // Second write to same file must be refused
  assert_eq(
    cmd_analyze(["--session", conflict_session, "--markdown", "--out", md_out]),
    EXIT_INPUT,
  )
  assert_eq(file_sha256(md_out), md_sha)

  assert_eq(
    cmd_analyze(["--session", conflict_session, "--json", "--out", json_out]),
    EXIT_CONFLICT,
  )
  let json_text = read_text(json_out).unwrap()
  assert_true(is_valid_single_line_json(json_text.trim().to_owned()))
  assert_true(
    json_text.contains("\"analysis_rules\":\"faulttrail-analysis-v1\""),
  )

  // Original session is untouched and replayable
  assert_eq(file_sha256(conflict_session), conflict_sha)
  assert_eq(cmd_replay(["--session", conflict_session]), EXIT_OK)
  assert_no_temp_leftovers(dir)
  drop_export_scratch(dir)
}
