///|
test "inserting a unique observation can redirect an unchanged retraction" {
  let base = history([0, 1, -1])
  let current = history([2, 0, 1, -1])
  let m = create_seal(base).unwrap()
  let r = verify_raw(
    encode_manifest_bytes(m),
    @sessionfile.encode(current, 1),
    expected_sha256=Some(m.digests.seal_sha256),
  )
  assert_eq(r.status, ChangedOrMismatch)
  assert_eq(r.replay.outcome_changed, Some(false))
  assert_eq(r.diffs.map(d => d.kind), [EventAdded, RetractionChanged])
  assert_eq(r.diffs[1].baseline_commit, Some("a"))
  assert_eq(r.diffs[1].current_commit, Some("c"))
  assert_eq(r.diffs[1].baseline_event_pos, Some(2))
  assert_eq(r.diffs[1].current_event_pos, Some(3))
  assert_eq(r.diffs[1].field, Some("target_commit"))
  assert_eq(r.diffs[1].baseline_obs_id, Some(0))
  assert_eq(r.diffs[1].current_obs_id, Some(0))
  assert_eq(
    r,
    verify_session(m, current, expected_sha256=Some(m.digests.seal_sha256)),
  )
  let reverse = verify_session(create_seal(current).unwrap(), base)
  assert_eq(reverse.diffs.map(d => d.kind), [EventRemoved, RetractionChanged])
  assert_eq(reverse.diffs[1].old_value, Some("c"))
  assert_eq(reverse.diffs[1].new_value, Some("a"))
  let swapped = verify_session(m, history([1, 0, -1]))
  assert_eq(swapped.diffs.map(d => d.kind), [
    EventReordered,
    EventReordered,
    RetractionChanged,
  ])
  assert_eq(swapped.diffs[2].current_commit, Some("b"))
}

///|
test "ordinary edits and ambiguous moves do not assert a redirected retraction" {
  let m = create_seal(history([0, 1, -1])).unwrap()
  let edited = @session.Session::start(
    @version.Sequence::from_ids(m.commits).unwrap(),
  ).unwrap()
  let _ = edited.observe(0, @engine.Failed).unwrap()
  let _ = edited.observe(1, @engine.Passed).unwrap()
  edited.retract(0).unwrap()
  for
    s in [
      edited,
      history([2, 1, -1]),
      history([0, 2, 1, -1]),
      history([1, 0, 1, -1]),
      history([1, 0, -1, 2]),
    ] {
    let r = verify_session(m, s)
    assert_eq(r.status, ChangedOrMismatch)
    assert_false(r.diffs.any(d => d.kind == RetractionChanged))
  }
}

///|
test "in-memory manifests with wrong event positions must not verify" {
  let s = history([0, 1, -1])
  let m = create_seal(s).unwrap()
  m.events[2] = SealedRetracted(seq=1, target_id=0)
  let inconsistent = { ..m, digests: compute_digests(m), }
  let serialized = verify_raw(
    encode_manifest_bytes(inconsistent),
    @sessionfile.encode(s, 1),
  )
  assert_eq(serialized.status, InvalidInput)
  assert_eq(verify_session(inconsistent, s).status, serialized.status)
  assert_true(replay_manifest_baseline(inconsistent) is Err(_))
  let mismatched = create_seal(s).unwrap()
  mismatched.events[0] = SealedRecorded(
    seq=0,
    id=0,
    index=0,
    commit_id="b",
    probe=@engine.Passed,
    attempt=1,
    may_retry=false,
  )
  assert_true(replay_manifest_baseline(mismatched) is Err(_))
  assert_eq(verify_session(mismatched, s).status, InvalidInput)
}

///|
test "in-memory manifests with unsupported versions must not verify" {
  let s = history([0, 1, -1])
  let m = create_seal(s).unwrap()
  for
    next in [
      { ..m, format_version: m.format_version + 1, },
      { ..m, canonical_version: m.canonical_version + 1, },
      { ..m, session_format_version: m.session_format_version + 1, },
      {
        ..m,
        rules: { ..m.rules, semantic_version: m.rules.semantic_version + 1, },
      },
      { ..m, digest_algorithm: "unknown", },
    ] {
    let inconsistent = { ..next, digests: compute_digests(next), }
    let serialized = verify_raw(
      encode_manifest_bytes(inconsistent),
      @sessionfile.encode(s, 1),
    )
    assert_eq(serialized.status, UnsupportedOrIncomplete)
    assert_eq(verify_session(inconsistent, s), serialized)
    assert_true(replay_manifest_baseline(inconsistent) is Err(_))
  }
}
