///|
test "next keeps logical candidate and exit while accounting for retracted records" {
  for limit in [3, 4] {
    let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
    let s = @session.Session::start(
      seq,
      limits=@engine.Limits::new(limit, 100000),
    ).unwrap()
    let _ = s.observe(0, @engine.Passed).unwrap()
    let _ = s.observe(2, @engine.Failed).unwrap()
    let _ = s.observe(1, @engine.Passed).unwrap()
    s.retract(2).unwrap()
    let bytes = @utf8.encode(@sessionfile.encode(s, 1))
    let raw = export_next_raw(bytes)
    assert_eq(raw.exit_code, 0)
    for
      text in [next_json(bytes), @seal.decode_utf8_strict(raw.payload).unwrap()] {
      assert_true(text.contains("need-observation"))
      assert_eq(text.contains("\"can_record\":false"), limit == 3)
      assert_eq(text.contains("Cannot record"), limit == 3)
    }
  }
}

///|
fn padded_session(pad : Int32) -> Bytes {
  let seq = @version.Sequence::from_ids([
    String::make(64000, 'x'),
    "\"" + String::make(pad, 'y'),
  ]).unwrap()
  let s = @session.Session::start(seq).unwrap()
  for _ in 0..<128 {
    let _ = s.observe(0, @engine.Passed).unwrap()
  }
  @utf8.encode(@sessionfile.encode(s, 1))
}

///|
test "export uses actual UTF-8 bytes including LF at 8 MiB minus one, exact, plus one" {
  let initial = export_seal_manifest_raw(padded_session(0))
  assert_true(initial.ok)
  let pad = MAX_MANIFEST_BYTES - initial.payload.length()
  for delta in [-1, 0, 1] {
    let bytes = padded_session(pad + delta)
    let raw = export_seal_manifest_raw(bytes)
    assert_eq(raw.ok, delta <= 0)
    if raw.ok {
      assert_eq(raw.payload.length(), MAX_MANIFEST_BYTES + delta)
      assert_true(@seal.decode_manifest_bytes(raw.payload) is Ok(_))
    } else {
      assert_eq(raw.payload.length(), 0)
      assert_true(raw.error_envelope.contains("MANIFEST_TOO_LARGE"))
      assert_true(seal_json(bytes).contains("MANIFEST_TOO_LARGE"))
    }
  }
}
