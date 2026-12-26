///|
fn history(order : Array[Int32]) -> @session.Session {
  let s = @session.Session::start(
    @version.Sequence::from_ids(["a", "b", "c"]).unwrap(),
  ).unwrap()
  for i in order {
    if i < 0 {
      s.retract(0).unwrap()
    } else {
      let _ = s.observe(i, @engine.Passed).unwrap()
    }
  }
  s
}

///|
test "mixed reorder changes which observation a fixed retraction revokes" {
  let m = create_seal(history([0, 1, -1])).unwrap()
  for
    (order, moved, added) in [
      ([0, 1, -1, 2], false, true),
      ([1, 0, -1], true, false),
      ([1, 0, -1, 2], true, true),
      ([1, 0, -1, 1], true, true),
      ([1, 0, 1, -1], false, true),
    ] {
    let r = verify_session(
      m,
      history(order),
      expected_sha256=Some(m.digests.seal_sha256),
    )
    assert_eq(r.status, ChangedOrMismatch)
    let kinds = r.diffs.map(d => d.kind)
    assert_eq(kinds.contains(EventReordered), moved)
    assert_eq(kinds.contains(EventAdded), added)
    assert_false(kinds.contains(EventModified))
  }
  let dup = create_seal(history([0, 0, 1])).unwrap()
  let r = verify_session(dup, history([1, 0, 0, 2]))
  assert_true(r.diffs[0].detail.contains("ambiguous"))
  assert_eq(r.diffs[0].kind, EventReordered)
}

///|
test "redundant v1 sequence field is checked independently of supplied digests" {
  let s = history([0, 1])
  let m = create_seal(s).unwrap()
  let bad = { ..m, sequence_fnv1a64: "0000000000000000", }
  let inconsistent = { ..bad, digests: compute_digests(bad), }
  let text = @sessionfile.encode(s, 1)
  for anchor in [None, Some(m.digests.seal_sha256)] {
    assert_eq(
      verify_raw(encode_manifest_bytes(m), text, expected_sha256=anchor).status,
      Verified,
    )
    let r = verify_raw(
      encode_manifest_bytes(inconsistent),
      text,
      expected_sha256=anchor,
    )
    assert_eq(r.status, InvalidInput)
    assert_true(verify_report_json(r).contains("fnv1a64_digest"))
    assert_false(
      verify_session(inconsistent, s, expected_sha256=anchor).replay.baseline_trusted,
    )
  }
}
