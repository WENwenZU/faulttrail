///| White-box verification tests covering Chief Engineer Cases A through H,
/// three-layer trust boundaries, and deterministic JSON rendering.

///|
fn case_a_session() -> @session.Session {
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let s = @session.Session::start(seq).unwrap()
  let _ = s.observe(0, @engine.Passed).unwrap()
  let _ = s.observe(2, @engine.Failed).unwrap()
  let _ = s.observe(1, @engine.Passed).unwrap()
  s
}

///|
test "Case A: normal seal and verify with external SHA-256 anchor" {
  let s = case_a_session()
  let m = create_seal(s).unwrap()
  assert_eq(m.outcome.kind, "located")
  assert_eq(m.outcome.located, Some({ index: 2, commit_id: "v2", }))
  assert_eq(m.outcome.candidates, Some({ lo: 2, hi: 2, }))

  let anchor = m.digests.seal_sha256
  let r_match = verify_session(m, s, expected_sha256=Some(anchor))
  assert_eq(r_match.status, Verified)
  assert_eq(r_match.integrity.expected_anchor, Match)
  assert_eq(r_match.integrity.session_matches_seal, Some(true))
  assert_eq(r_match.replay.baseline_replay_consistent, Some(true))
  assert_eq(r_match.replay.baseline_trusted, true)
  assert_eq(r_match.replay.outcome_changed, Some(false))
  assert_eq(r_match.diffs.length(), 0)

  // Without external anchor: still Verified, but explicitly marks NOT_PROVIDED
  let r_no_anchor = verify_session(m, s)
  assert_eq(r_no_anchor.status, Verified)
  assert_eq(r_no_anchor.integrity.expected_anchor, NotProvided)

  // Verify JSON output is strictly parseable single-line JSON
  let j = verify_report_json(r_match)
  assert_true(!j.contains("\n"))
  assert_true(parse_json_strict(j) is Ok(_))
  assert_true(j.contains("\"schema_version\":1"))
  assert_true(j.contains("\"expected_anchor\":\"MATCH\""))
}

///|
test "Case B: single evidence probe tamper flips Located(v2) to Located(v1)" {
  let base = case_a_session()
  let manifest = create_seal(base).unwrap()

  // Construct tampered session: #2 v1 passed -> failed
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let tampered = @session.Session::start(seq).unwrap()
  let _ = tampered.observe(0, @engine.Passed).unwrap()
  let _ = tampered.observe(2, @engine.Failed).unwrap()
  let _ = tampered.observe(1, @engine.Failed).unwrap()

  let report = verify_session(
    manifest,
    tampered,
    expected_sha256=Some(manifest.digests.seal_sha256),
  )
  assert_eq(report.status, ChangedOrMismatch)
  // Manifest itself is still intact and trusted
  assert_eq(report.integrity.seal_digest_ok, Some(true))
  assert_eq(report.integrity.expected_anchor, Match)
  assert_eq(report.integrity.session_matches_seal, Some(false))
  assert_eq(report.replay.baseline_trusted, true)
  assert_eq(report.replay.outcome_changed, Some(true))
  assert_eq(
    report.replay.sealed_outcome.unwrap().located,
    Some({ index: 2, commit_id: "v2", }),
  )
  assert_eq(
    report.replay.current_outcome.unwrap().located,
    Some({ index: 1, commit_id: "v1", }),
  )
  assert_eq(
    report.replay.current_outcome.unwrap().candidates,
    Some({ lo: 1, hi: 1, }),
  )

  let mut found_probe_diff = false
  let mut found_outcome_diff = false
  for d in report.diffs {
    if d.kind == EventModified &&
      d.baseline_obs_id == Some(2) &&
      d.baseline_commit == Some("v1") &&
      d.field == Some("probe") &&
      d.old_value == Some("passed") &&
      d.new_value == Some("failed") {
      found_probe_diff = true
    }
    if d.kind == OutcomeChanged {
      found_outcome_diff = true
    }
  }
  assert_true(found_probe_diff)
  assert_true(found_outcome_diff)
}

///|
test "Case C: evidence added without changing Located(v2) still fails consistency" {
  let base = case_a_session()
  let manifest = create_seal(base).unwrap()

  let added = case_a_session()
  let _ = added.observe(0, @engine.Passed).unwrap()

  let report = verify_session(manifest, added)
  assert_eq(report.status, ChangedOrMismatch)
  assert_eq(report.integrity.session_matches_seal, Some(false))
  assert_eq(report.replay.outcome_changed, Some(false))
  assert_eq(
    report.replay.current_outcome.unwrap().located,
    Some({ index: 2, commit_id: "v2", }),
  )
  assert_eq(report.diffs.length(), 1)
  assert_eq(report.diffs[0].kind, EventAdded)
  assert_eq(report.diffs[0].current_obs_id, Some(3))
  assert_eq(report.diffs[0].current_commit, Some("v0"))
}

///|
test "Case D: tail event removed vs illegal middle deletion" {
  let base = case_a_session()
  let manifest = create_seal(base).unwrap()

  // Valid tail removal: remove #2
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let trimmed = @session.Session::start(seq).unwrap()
  let _ = trimmed.observe(0, @engine.Passed).unwrap()
  let _ = trimmed.observe(2, @engine.Failed).unwrap()

  let r_trim = verify_session(manifest, trimmed)
  assert_eq(r_trim.status, ChangedOrMismatch)
  assert_eq(r_trim.replay.outcome_changed, Some(true))
  assert_eq(r_trim.replay.current_outcome.unwrap().kind, "need-observation")
  assert_eq(
    r_trim.replay.current_outcome.unwrap().candidates,
    Some({ lo: 1, hi: 2, }),
  )
  assert_eq(r_trim.diffs[0].kind, EventRemoved)
  assert_eq(r_trim.diffs[0].baseline_obs_id, Some(2))

  // Illegal middle deletion keeping non-dense obs id (#0, #2 without #1)
  let base_file = @sessionfile.encode(base, 1)
  let broken_file = base_file
    .replace(old="events 3\n", new="events 2\n")
    .replace(old="record 1 2 failed 1 0\n", new="")
  let r_broken = verify_raw(encode_manifest_bytes(manifest), broken_file)
  assert_eq(r_broken.status, InvalidInput)
  assert_eq(r_broken.integrity.session_valid, false)
  assert_eq(r_broken.diffs[0].kind, SessionInvalid)
}

///|
test "Case E: illegal reorder rejected vs legal renumbered reorder detected" {
  let base = case_a_session()
  let manifest = create_seal(base).unwrap()

  // 1. Illegal reorder preserving old IDs (#1 before #0)
  let base_file = @sessionfile.encode(base, 1)
  let illegal_reorder = base_file.replace(
    old="record 0 0 passed 1 0\nrecord 1 2 failed 1 0\n",
    new="record 1 2 failed 1 0\nrecord 0 0 passed 1 0\n",
  )
  let r_illegal = verify_raw(encode_manifest_bytes(manifest), illegal_reorder)
  assert_eq(r_illegal.status, InvalidInput)
  assert_eq(r_illegal.integrity.session_valid, false)
  assert_eq(r_illegal.diffs[0].kind, SessionInvalid)

  // 2. Legal renumbered reorder (#0 v2 failed, #1 v0 passed, #2 v1 passed)
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let reordered = @session.Session::start(seq).unwrap()
  let _ = reordered.observe(2, @engine.Failed).unwrap()
  let _ = reordered.observe(0, @engine.Passed).unwrap()
  let _ = reordered.observe(1, @engine.Passed).unwrap()

  let r_legal = verify_session(manifest, reordered)
  assert_eq(r_legal.status, ChangedOrMismatch)
  assert_eq(r_legal.integrity.session_matches_seal, Some(false))
  assert_eq(r_legal.replay.outcome_changed, Some(false))
  assert_true(r_legal.diffs.length() >= 1)
  assert_eq(r_legal.diffs[0].kind, EventReordered)
}

///|
test "Case F: retraction added, target changed, and invalid retractions" {
  let base = case_a_session()
  let manifest = create_seal(base).unwrap()

  // Legal retraction of #2
  let retracted = case_a_session()
  let _ = retracted.retract(2).unwrap()
  let r_ret = verify_session(manifest, retracted)
  assert_eq(r_ret.status, ChangedOrMismatch)
  assert_eq(r_ret.replay.outcome_changed, Some(true))
  assert_eq(r_ret.replay.current_outcome.unwrap().kind, "need-observation")
  assert_eq(r_ret.diffs[0].kind, EventAdded)
  assert_eq(r_ret.diffs[0].field, Some("retract_target"))
  assert_eq(r_ret.diffs[0].new_value, Some("2"))

  // Retraction target changed (seal had retract #2, current has retract #1)
  let m_ret = create_seal(retracted).unwrap()
  let ret_other = case_a_session()
  let _ = ret_other.retract(1).unwrap()
  let r_target = verify_session(m_ret, ret_other)
  assert_eq(r_target.status, ChangedOrMismatch)
  assert_eq(r_target.diffs[0].kind, RetractionChanged)
  assert_eq(r_target.diffs[0].old_value, Some("2"))
  assert_eq(r_target.diffs[0].new_value, Some("1"))

  // Invalid session: duplicate retraction of #2
  let ret_file = @sessionfile.encode(retracted, 1)
  let dup_ret = ret_file
    .replace(old="events 4\n", new="events 5\n")
    .replace(old="retract 2\nend\n", new="retract 2\nretract 2\nend\n")
  let r_dup = verify_raw(encode_manifest_bytes(m_ret), dup_ret)
  assert_eq(r_dup.status, InvalidInput)
  assert_eq(r_dup.integrity.session_valid, false)

  // Invalid session: retraction of nonexistent #99
  let ghost_ret = ret_file.replace(old="retract 2\n", new="retract 99\n")
  let r_ghost = verify_raw(encode_manifest_bytes(m_ret), ghost_ret)
  assert_eq(r_ghost.status, InvalidInput)
  assert_eq(r_ghost.integrity.session_valid, false)
}

///|
test "Case G: rules changes are detected even when outcome is unchanged" {
  let base = case_a_session()
  let manifest = create_seal(base).unwrap()

  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let diff_rules = @session.Session::start(
    seq,
    limits=@engine.Limits::new(500, 50000),
    attempt_limit=3,
  ).unwrap()
  let _ = diff_rules.observe(0, @engine.Passed).unwrap()
  let _ = diff_rules.observe(2, @engine.Failed).unwrap()
  let _ = diff_rules.observe(1, @engine.Passed).unwrap()

  let report = verify_session(manifest, diff_rules)
  assert_eq(report.status, ChangedOrMismatch)
  assert_eq(report.replay.outcome_changed, Some(false))
  let mut saw_attempt = false
  let mut saw_obs = false
  let mut saw_steps = false
  for d in report.diffs {
    if d.kind == RulesChanged && d.field == Some("attempt_limit") {
      saw_attempt = true
    }
    if d.kind == RulesChanged && d.field == Some("max_observations") {
      saw_obs = true
    }
    if d.kind == RulesChanged && d.field == Some("max_steps") {
      saw_steps = true
    }
  }
  assert_true(saw_attempt)
  assert_true(saw_obs)
  assert_true(saw_steps)

  // Unsupported semantic version in session file
  let bad_sem = @sessionfile.encode(base, 1).replace(
    old="semantic 1\n",
    new="semantic 9\n",
  )
  let r_sem = verify_raw(encode_manifest_bytes(manifest), bad_sem)
  assert_eq(r_sem.status, UnsupportedOrIncomplete)
  assert_eq(r_sem.diffs[0].kind, UnsupportedVersion)
}

///|
test "Case H: tampered sealed outcome distinguishes internal digest, external anchor, and baseline replay" {
  let base = case_a_session()
  let original = create_seal(base).unwrap()
  let trusted_anchor = original.digests.seal_sha256

  let forged_outcome : SealedOutcome = {
    ..original.outcome,
    candidates: Some({ lo: 1, hi: 1, }),
    located: Some({ index: 1, commit_id: "v1", }),
  }

  // H1: Forged outcome WITHOUT recomputing internal digests
  let h1_manifest : SealManifest = { ..original, outcome: forged_outcome, }
  let r1 = verify_session(h1_manifest, base)
  assert_eq(r1.status, ChangedOrMismatch)
  assert_eq(r1.integrity.outcome_digest_ok, Some(false))
  assert_eq(r1.replay.baseline_replay_consistent, Some(false))
  assert_eq(r1.replay.baseline_trusted, false)
  assert_eq(r1.replay.outcome_changed, None)

  // H2: Forged outcome WITH recomputed internal digests, checked against trusted external anchor
  let h2_digests = compute_digests(h1_manifest)
  let h2_manifest : SealManifest = { ..h1_manifest, digests: h2_digests, }
  let r2 = verify_session(
    h2_manifest,
    base,
    expected_sha256=Some(trusted_anchor),
  )
  assert_eq(r2.status, ChangedOrMismatch)
  assert_eq(r2.integrity.outcome_digest_ok, Some(true))
  assert_eq(r2.integrity.seal_digest_ok, Some(true))
  assert_eq(r2.integrity.expected_anchor, Mismatch)
  assert_eq(r2.replay.baseline_replay_consistent, Some(false))
  assert_eq(r2.replay.baseline_trusted, false)

  // H3: Forged outcome WITH recomputed internal digests and NO external anchor -> caught by real baseline replay!
  let r3 = verify_session(h2_manifest, base)
  assert_eq(r3.status, ChangedOrMismatch)
  assert_eq(r3.integrity.seal_digest_ok, Some(true))
  assert_eq(r3.integrity.expected_anchor, NotProvided)
  assert_eq(r3.replay.baseline_replay_consistent, Some(false))
  assert_eq(r3.replay.baseline_trusted, false)
  assert_eq(r3.replay.outcome_changed, None)
}
