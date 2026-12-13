///| Historical 0.1.0 compatibility tests (Case J) and 36-case deterministic
/// batch verification (runs on both JS and Wasm targets).

///|
/// Authentic 0.1.0 session files generated from historical commit
/// `fa128733aea94e31bced0169ec1b57c53c17ad9c` using `cmd/faulttrail`.
const V010_LOCATED : String =
  #|faulttrail-session 1
  #|semantic 1
  #|revision 4
  #|attempt-limit 1
  #|limits 10000 1000000
  #|sequence 4
  #|commit v0
  #|commit v1
  #|commit v2
  #|commit v3
  #|digest f4f6bf0928641979
  #|events 3
  #|record 0 0 passed 1 0
  #|record 1 2 failed 1 0
  #|record 2 1 passed 1 0
  #|end
  #|

///|
const V010_RETRACTED : String =
  #|faulttrail-session 1
  #|semantic 1
  #|revision 5
  #|attempt-limit 1
  #|limits 10000 1000000
  #|sequence 4
  #|commit v0
  #|commit v1
  #|commit v2
  #|commit v3
  #|digest f4f6bf0928641979
  #|events 4
  #|record 0 0 passed 1 0
  #|record 1 3 failed 1 0
  #|record 2 1 skipped 1 0
  #|retract 1
  #|end
  #|

///|
const V010_CONFLICT : String =
  #|faulttrail-session 1
  #|semantic 1
  #|revision 3
  #|attempt-limit 1
  #|limits 10000 1000000
  #|sequence 4
  #|commit v0
  #|commit v1
  #|commit v2
  #|commit v3
  #|digest f4f6bf0928641979
  #|events 2
  #|record 0 2 passed 1 0
  #|record 1 1 failed 1 0
  #|end
  #|

///|
const V010_AMBIGUOUS : String =
  #|faulttrail-session 1
  #|semantic 1
  #|revision 5
  #|attempt-limit 1
  #|limits 10000 1000000
  #|sequence 4
  #|commit v0
  #|commit v1
  #|commit v2
  #|commit v3
  #|digest f4f6bf0928641979
  #|events 4
  #|record 0 0 passed 1 0
  #|record 1 1 build-failed 1 0
  #|record 2 2 timed-out 1 0
  #|record 3 3 failed 1 0
  #|end
  #|

///|
test "Case J: historical 0.1.0 sessions decode, replay, seal and verify cleanly" {
  let cases = [
    (V010_LOCATED, "located"),
    (V010_RETRACTED, "insufficient"),
    (V010_CONFLICT, "conflict"),
    (V010_AMBIGUOUS, "ambiguous"),
  ]
  for entry in cases {
    let (raw, expected_kind) = entry
    let raw_sha = sha256_utf8(raw)
    let file = @sessionfile.decode(raw).unwrap()
    let replayed = @session.Session::replay(
      file.session.sequence(),
      file.session.events(),
      limits=file.session.limits(),
      attempt_limit=file.session.attempt_limit(),
    ).unwrap()
    assert_eq(replayed.outcome(), file.session.outcome())

    let manifest = create_seal_from_session_file(
      file,
      raw_session_sha256=Some(raw_sha),
    ).unwrap()
    assert_eq(manifest.outcome.kind, expected_kind)

    let report = verify_raw(
      encode_manifest_bytes(manifest),
      raw,
      expected_sha256=Some(manifest.digests.seal_sha256),
    )
    assert_eq(report.status, Verified)
    assert_eq(report.integrity.expected_anchor, Match)
    assert_eq(report.replay.baseline_replay_consistent, Some(true))
    assert_eq(report.replay.outcome_changed, Some(false))
    assert_eq(report.diffs.length(), 0)
  }

  // Unsupported semantic version in a legacy file must be rejected cleanly
  let unsupported = V010_LOCATED.replace(old="semantic 1\n", new="semantic 0\n")
  let m = create_seal(@sessionfile.decode(V010_LOCATED).unwrap().session).unwrap()
  let r_unsup = verify_raw(encode_manifest_bytes(m), unsupported)
  assert_eq(r_unsup.status, UnsupportedOrIncomplete)
  assert_eq(r_unsup.diffs[0].kind, UnsupportedVersion)
}

///|
/// Build 36 deterministic synthetic investigations covering all 6 Outcomes,
/// lengths 2..12, all 6 Probe types, retractions, and special commit IDs.
fn build_batch_session(case_id : Int32) -> @session.Session {
  let len = 3 + case_id % 9 // 3..11 commits
  let ids : Array[String] = []
  for i = 0; i < len; i = i + 1 {
    if case_id % 6 == 5 && i == 1 {
      ids.push("v|\{case_id}_x")
    } else {
      ids.push("c\{case_id}-\{i}")
    }
  }
  let seq = @version.Sequence::from_ids(ids).unwrap()
  let mode = case_id % 6
  let limits = if mode == 5 {
    @engine.Limits::new(100, 1) // Budget exhausted
  } else {
    @engine.Limits::new(1000, 100000)
  }
  let attempt_limit = 1 + case_id % 2
  let s = @session.Session::start(seq, limits~, attempt_limit~).unwrap()
  match mode {
    0 => {
      // Located
      let _ = s.observe(0, @engine.Passed).unwrap()
      let _ = s.observe(1, @engine.Failed).unwrap()
    }
    1 => {
      // NeedObservation with skip + optional retract
      let _ = s.observe(0, @engine.Passed).unwrap()
      let _ = s.observe(len - 1, @engine.Failed).unwrap()
      let sk = s.observe(1, @engine.Skipped).unwrap()
      if case_id % 4 == 1 {
        let _ = s.retract(sk.id).unwrap()
      }
    }
    2 => {
      // Ambiguous (all interior commits blocked via BuildFailed/TimedOut/Undetermined)
      let _ = s.observe(0, @engine.Passed).unwrap()
      for i = 1; i < len - 1; i = i + 1 {
        let probe = match i % 3 {
          0 => @engine.BuildFailed
          1 => @engine.TimedOut
          _ => @engine.Undetermined
        }
        for _a = 0; _a < attempt_limit; _a = _a + 1 {
          let _ = s.observe(i, probe, may_retry=true).unwrap()
        }
      }
      let _ = s.observe(len - 1, @engine.Failed).unwrap()
    }
    3 => {
      // Conflict
      let _ = s.observe(len - 1, @engine.Passed).unwrap()
      let _ = s.observe(0, @engine.Failed).unwrap()
    }
    4 => {
      // Insufficient (only good or only bad, optionally with retraction)
      let obs = s.observe(0, @engine.Passed).unwrap()
      if case_id % 2 == 0 {
        let _ = s.retract(obs.id).unwrap()
      }
    }
    _ => {
      // Budget exhausted
      let _ = s.observe(0, @engine.Passed).unwrap()
      let _ = s.observe(len - 1, @engine.Failed).unwrap()
    }
  }
  s
}

///|
test "36-case deterministic batch covers all 6 Outcomes, idempotence, and tamper detection" {
  let mut seen_located = 0
  let mut seen_need = 0
  let mut seen_ambiguous = 0
  let mut seen_conflict = 0
  let mut seen_insufficient = 0
  let mut seen_budget = 0

  for cid = 0; cid < 36; cid = cid + 1 {
    let s1 = build_batch_session(cid)
    let s2 = build_batch_session(cid)
    let m1 = create_seal(s1).unwrap()
    let m2 = create_seal(s2).unwrap()

    // Deterministic canonical bytes and digests
    assert_eq(encode_manifest(m1), encode_manifest(m2))
    assert_eq(m1.digests, m2.digests)

    // Unmodified investigation passes with anchor MATCH
    let ok_rep = verify_session(
      m1,
      s1,
      expected_sha256=Some(m1.digests.seal_sha256),
    )
    assert_eq(ok_rep.status, Verified)
    assert_eq(ok_rep.diffs.length(), 0)
    assert_eq(ok_rep.replay.outcome_changed, Some(false))

    match m1.outcome.kind {
      "located" => seen_located = seen_located + 1
      "need-observation" => seen_need = seen_need + 1
      "ambiguous" => seen_ambiguous = seen_ambiguous + 1
      "conflict" => seen_conflict = seen_conflict + 1
      "insufficient" => seen_insufficient = seen_insufficient + 1
      "budget" => seen_budget = seen_budget + 1
      _ => assert_true(false)
    }

    // Mutate current session by appending one observation -> must detect drift
    let _ = s2.observe(0, @engine.Passed).unwrap()
    let mut_rep = verify_session(
      m1,
      s2,
      expected_sha256=Some(m1.digests.seal_sha256),
    )
    assert_eq(mut_rep.status, ChangedOrMismatch)
    assert_eq(mut_rep.integrity.session_matches_seal, Some(false))
    assert_true(mut_rep.diffs.length() >= 1)
  }

  assert_eq(seen_located, 6)
  assert_eq(seen_need, 6)
  assert_eq(seen_ambiguous, 6)
  assert_eq(seen_conflict, 6)
  assert_eq(seen_insufficient, 6)
  assert_eq(seen_budget, 6)
}
