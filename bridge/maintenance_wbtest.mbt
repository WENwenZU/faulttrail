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
test "event and revision caps are distinct from the observation budget and canonical outcome" {
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let s = @session.Session::start(
    seq,
    limits=@engine.Limits::new(20000, 1000000),
  ).unwrap()
  let _ = s.observe(0, @engine.Passed).unwrap()
  let _ = s.observe(2, @engine.Failed).unwrap()
  for _ in 0..<((@sessionfile.MAX_EVENTS - 4) / 2) {
    let record = s.observe(1, @engine.Passed).unwrap()
    s.retract(record.id).unwrap()
  }
  let _ = s.observe(0, @engine.Passed).unwrap()
  let canonical = outcome_json(s.outcome())
  assert_true(canonical.contains("need-observation"))
  for full in [false, true] {
    if full {
      let _ = s.observe(0, @engine.Passed).unwrap()
    }
    for revision in [@sessionfile.MAX_REVISION - 1, @sessionfile.MAX_REVISION] {
      let bytes = @utf8.encode(@sessionfile.encode(s, revision))
      let raw = export_next_raw(bytes)
      assert_eq(raw.exit_code, 0)
      let text = @seal.decode_utf8_strict(raw.payload).unwrap()
      let last = revision == @sessionfile.MAX_REVISION
      assert_true(text.contains("need-observation"))
      assert_eq(text.contains("\"event_limit_reached\":true"), full)
      assert_eq(text.contains("\"revision_limit_reached\":true"), last)
      assert_false(text.contains("observation_budget_exhausted"))
      assert_eq(text.contains("\"can_record\":false"), full || last)
      assert_eq(outcome_json(s.outcome()), canonical)
      if !full && !last {
        assert_eq(text, canonical + "\n")
      }
    }
  }
}

///|
test "inspection reports persistent caps even when next cannot offer a candidate" {
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let s = @session.Session::start(seq, limits=@engine.Limits::new(20000, 1)).unwrap()
  let _ = s.observe(0, @engine.Passed).unwrap()
  let _ = s.observe(2, @engine.Failed).unwrap()
  let raw = outcome_json(s.outcome())
  assert_true(raw.contains("\"outcome\":\"budget\""))
  for full in [false, true] {
    if full {
      for _ in 0..<((@sessionfile.MAX_EVENTS - 2) / 2) {
        let obs = s.observe(1, @engine.Passed).unwrap()
        s.retract(obs.id).unwrap()
      }
    }
    for rev in [@sessionfile.MAX_REVISION - 1, @sessionfile.MAX_REVISION] {
      let bytes = @utf8.encode(@sessionfile.encode(s, rev))
      let info = inspect_session_json(bytes)
      assert_true(info.contains("\"outcome\":\"budget\""))
      assert_eq(
        info.contains("\"revision_limit_reached\":true"),
        rev == @sessionfile.MAX_REVISION,
      )
      assert_eq(info.contains("\"event_limit_reached\":true"), full)
      // Presentation must not change the CLI's budget response or seal inputs.
      let result = export_next_raw(bytes)
      assert_eq(result.exit_code, 6)
      assert_eq(
        @seal.decode_utf8_strict(result.payload).unwrap(),
        outcome_json(s.outcome()) + "\n",
      )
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
