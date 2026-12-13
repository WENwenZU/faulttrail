///| Dual-target (JS + Wasm) pure MoonBit example demonstrating contradictory
/// evidence analysis, non-monotone transition segments, minimal conflict
/// witnesses, deterministic retest suggestions, Phase 2 seal coexistence, and
/// the 10000-observation stress case.

///|
fn main {
  // 1. Case A: Same-commit repeated observations (v1: 2 Passed, 1 Failed)
  let seq3 = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let sa = @session.Session::start(seq3).unwrap()
  let _ = sa.observe(0, @engine.Passed).unwrap()
  let _ = sa.observe(1, @engine.Passed).unwrap()
  let _ = sa.observe(1, @engine.Failed, may_retry=true).unwrap()
  let _ = sa.observe(1, @engine.Passed, may_retry=true).unwrap()
  let _ = sa.observe(2, @engine.Failed).unwrap()

  let seal_a = @seal.create_seal(sa).unwrap()
  let ver_a = @seal.verify_session(
    seal_a,
    sa,
    expected_sha256=Some(seal_a.digests.seal_sha256),
  )
  let ra = @analysis.analyze_session(sa)
  let ra_json = @analysis.analysis_report_json(ra)
  let ra_retest = @analysis.retest_suggestions_json(ra)
  println(
    "case_a: seal_verify=\{ver_a.status.code()} monotone=\{ra.monotone_feasible} same_pairs=\{ra.conflicts.same_commit_observation_pairs} cross_pairs=\{ra.conflicts.cross_commit_observation_pairs} top_retest=\{ra.suggestions[0].commit_id}(\{ra.suggestions[0].priority.code()})",
  )
  println("case_a_json_sha256: \{@seal.sha256_utf8(ra_json)}")
  println("case_a_retest_sha256: \{@seal.sha256_utf8(ra_retest)}")

  // 2. Case B: Good -> Bad -> Good -> Bad (v0..v5)
  let seq6 = @version.Sequence::from_ids(["v0", "v1", "v2", "v3", "v4", "v5"]).unwrap()
  let sb = @session.Session::start(seq6).unwrap()
  let _ = sb.observe(0, @engine.Passed).unwrap()
  let _ = sb.observe(1, @engine.Passed).unwrap()
  let _ = sb.observe(2, @engine.Failed).unwrap()
  let _ = sb.observe(3, @engine.Failed).unwrap()
  let _ = sb.observe(4, @engine.Passed).unwrap()
  let _ = sb.observe(5, @engine.Failed).unwrap()
  let rb = @analysis.analyze_session(sb)
  let pwb = rb.conflicts.primary_witness.unwrap()
  println(
    "case_b: transitions=\{rb.transitions.length()} cross_pairs=\{rb.conflicts.cross_commit_observation_pairs} primary=Failed#\{pwb.failed.obs_id}@\{pwb.failed.commit_id}/Passed#\{pwb.passed.obs_id}@\{pwb.passed.commit_id}",
  )
  println(
    "case_b_json_sha256: \{@seal.sha256_utf8(@analysis.analysis_report_json(rb))}",
  )

  // 3. Case F: Multiple conflicts (same-commit + cross-commit = 3 pairs)
  let seq5 = @version.Sequence::from_ids(["v0", "v1", "v2", "v3", "v4"]).unwrap()
  let sf = @session.Session::start(seq5).unwrap()
  let _ = sf.observe(0, @engine.Passed).unwrap()
  let _ = sf.observe(1, @engine.Failed).unwrap()
  let _ = sf.observe(1, @engine.Passed, may_retry=true).unwrap()
  let _ = sf.observe(2, @engine.Failed).unwrap()
  let _ = sf.observe(3, @engine.Passed).unwrap()
  let _ = sf.observe(4, @engine.Failed).unwrap()
  let rf = @analysis.analyze_session(sf)
  println(
    "case_f: same_pairs=\{rf.conflicts.same_commit_observation_pairs} cross_pairs=\{rf.conflicts.cross_commit_observation_pairs} total_pairs=\{rf.conflicts.total_observation_pairs} top_retest=\{rf.suggestions[0].commit_id}",
  )
  println(
    "case_f_json_sha256: \{@seal.sha256_utf8(@analysis.analysis_report_json(rf))}",
  )

  // 4. 10000-observation stress case (5000 Passed + 5000 Failed = 25000000 pairs)
  let ss = @session.Session::start(
    seq3,
    limits=@engine.Limits::new(10000, 1000000),
    attempt_limit=1,
  ).unwrap()
  for _i = 0; _i < 5000; _i = _i + 1 {
    let _ = ss.observe(1, @engine.Passed, may_retry=true).unwrap()
  }
  for _i = 0; _i < 5000; _i = _i + 1 {
    let _ = ss.observe(1, @engine.Failed, may_retry=true).unwrap()
  }
  let rs = @analysis.analyze_session(ss)
  let pws = rs.conflicts.primary_witness.unwrap()
  println(
    "stress_10000: active=\{rs.active_observations} same_obs_pairs=\{rs.conflicts.same_commit_observation_pairs} truncated=\{rs.conflicts.witnesses_truncated} primary=Failed#\{pws.failed.obs_id}/Passed#\{pws.passed.obs_id}",
  )
}
