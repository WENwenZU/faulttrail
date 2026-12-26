///|
test "oversize seal neither creates nor overwrites output" {
  let dir = make_export_scratch("oversize")
  let path = "\{dir}/s.session"
  let out = "\{dir}/out.json"
  let seq = @version.Sequence::from_ids([String::make(66000, 'x'), "y"]).unwrap()
  let s = @session.Session::start(seq).unwrap()
  for _ in 0..<128 {
    let _ = s.observe(0, @engine.Passed).unwrap()
  }
  let _ = create(path, s).unwrap()
  assert_eq(cmd_seal(["--session", path, "--out", out]), EXIT_INPUT)
  assert_false(exists(out))
  @fs.write_string_to_file(out, "keep")
  let before = file_sha256(out)
  assert_eq(cmd_seal(["--session", path, "--out", out]), EXIT_INPUT)
  assert_eq(file_sha256(out), before)
  drop_export_scratch(dir)
}
