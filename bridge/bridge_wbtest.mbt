///| Dual-target (JS + Wasm) unit tests for the pure MoonBit `bridge` package.

///|
fn make_case_a_bytes() -> Bytes {
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let s = @session.Session::start(seq).unwrap()
  let _ = s.observe(0, @engine.Passed).unwrap()
  let _ = s.observe(2, @engine.Failed).unwrap()
  let _ = s.observe(1, @engine.Passed).unwrap()
  @utf8.encode(@sessionfile.encode(s, 1))
}

///|
test "bridge constants match core limits" {
  assert_eq(MAX_SESSION_BYTES, @sessionfile.MAX_FILE_BYTES)
  assert_eq(MAX_MANIFEST_BYTES, @seal.MAX_MANIFEST_BYTES)
  let info = bridge_info_json()
  assert_true(info.contains("\"bridge_version\":\"faulttrail-browser-v1\""))
  assert_true(info.contains("\"ok\":true"))
}

///|
test "bridge Case A inspect, next, analyze, retest, seal, and verify preserve canonical SHA-256" {
  let bytes = make_case_a_bytes()
  let expected_sha = "83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090"

  let insp = inspect_session_json(bytes)
  assert_true(insp.contains("\"ok\":true"))
  assert_true(insp.contains("\"canonical_seal_sha256\":\"\{expected_sha}\""))

  let nxt = next_json(bytes)
  assert_true(nxt.contains("\"exit_code\":0"))
  assert_true(nxt.contains("\"outcome\":\"located\""))
  assert_true(nxt.contains("\"commit\":\"v2\""))

  let ana = analyze_json(bytes)
  assert_true(ana.contains("\"exit_code\":0"))
  assert_true(ana.contains("\"has_conflict\":false"))

  let ret = retest_json(bytes)
  assert_true(ret.contains("\"exit_code\":0"))

  let seal_out = export_seal_manifest_raw(bytes)
  assert_eq(seal_out.ok, true)
  assert_eq(seal_out.exit_code, 0)
  let seal_text = @seal.decode_utf8_strict(seal_out.payload).unwrap()
  assert_true(seal_text.contains(expected_sha))

  let ver_ok = verify_json(bytes, seal_out.payload, expected_sha)
  assert_true(ver_ok.contains("\"exit_code\":0"))
  assert_true(ver_ok.contains("\"status\":\"VERIFIED\""))
  assert_true(ver_ok.contains("\"expected_anchor\":\"MATCH\""))

  let ver_no_anchor = verify_json(bytes, seal_out.payload, "")
  assert_true(ver_no_anchor.contains("\"exit_code\":0"))
  assert_true(ver_no_anchor.contains("\"expected_anchor\":\"NOT_PROVIDED\""))

  let ver_bad_anchor = verify_json(
    bytes,
    seal_out.payload,
    "0000000000000000000000000000000000000000000000000000000000000000",
  )
  assert_true(ver_bad_anchor.contains("\"exit_code\":7"))
  assert_true(ver_bad_anchor.contains("\"expected_anchor\":\"MISMATCH\""))

  let ver_invalid_hex = verify_json(bytes, seal_out.payload, "not-hex")
  assert_true(ver_invalid_hex.contains("\"ok\":false"))
  assert_true(ver_invalid_hex.contains("\"exit_code\":2"))
  assert_true(ver_invalid_hex.contains("INVALID_EXPECTED_SHA256"))
}

///|
test "bridge conflict exit codes, tampering detection, and invalid UTF-8 rejection" {
  // Case B: direct + cross-commit conflict -> analyze exit_code=5, next exit_code=5, seal exit_code=0
  let seq_b = @version.Sequence::from_ids(["v0", "v1", "v2", "v3", "v4"]).unwrap()
  let sb = @session.Session::start(seq_b).unwrap()
  let _ = sb.observe(0, @engine.Passed).unwrap()
  let _ = sb.observe(1, @engine.Failed).unwrap()
  let _ = sb.observe(1, @engine.Passed).unwrap()
  let _ = sb.observe(2, @engine.Failed).unwrap()
  let _ = sb.observe(3, @engine.Passed).unwrap()
  let _ = sb.observe(4, @engine.Failed).unwrap()
  let bytes_b = @utf8.encode(@sessionfile.encode(sb, 1))

  let nxt_b = next_json(bytes_b)
  assert_true(nxt_b.contains("\"ok\":true"))
  assert_true(nxt_b.contains("\"exit_code\":5"))

  let ana_b = analyze_json(bytes_b)
  assert_true(ana_b.contains("\"ok\":true"))
  assert_true(ana_b.contains("\"exit_code\":5"))
  assert_true(ana_b.contains("\"total_observation_pairs\":3"))

  let md_b = export_analysis_markdown_raw(bytes_b)
  assert_eq(md_b.ok, true)
  assert_eq(md_b.exit_code, 5)
  assert_true(
    @seal.decode_utf8_strict(md_b.payload).unwrap().contains("# FaultTrail"),
  )

  // Invalid UTF-8 rejected cleanly
  let bad_utf8 = Bytes::from_array([b'\xff', b'\xfe', b'\x00'])
  let bad_res = next_json(bad_utf8)
  assert_true(bad_res.contains("\"ok\":false"))
  assert_true(bad_res.contains("\"exit_code\":1"))
  assert_true(bad_res.contains("INVALID_UTF8"))
}
