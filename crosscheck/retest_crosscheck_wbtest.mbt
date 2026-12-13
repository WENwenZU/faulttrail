///| Independent brute-force reference model for deterministic retest suggestions
/// (P1/P2/P3), verifying `may_retry`, global budgets, observation ID vs event
/// index separation under retractions, and `witness_limit` independence across
/// all 3905 exhaustive states, 140 stratified retry/budget/conflict cases,
/// and all Chief Engineer Phase 3.1/3.2 counterexamples.

///|
priv struct RefRetestItem {
  priority : String // "P1" | "P2" | "P3"
  commit_index : Int32
  auto_testable : Bool
  guidance : String
  reason_codes : Array[String]
  obs_ids : Array[Int32]
}

///|
fn ref_push_unique_str(arr : Array[String], v : String) -> Unit {
  for x in arr {
    if x == v {
      return
    }
  }
  arr.push(v)
}

///|
fn ref_push_unique_i32(arr : Array[Int32], v : Int32) -> Unit {
  for x in arr {
    if x == v {
      return
    }
  }
  arr.push(v)
}

///|
/// Completely independent retest reference model computed directly from raw
/// `Session` observations, `is_active`, `attempt_limit`, `limits`, and `outcome`.
fn ref_compute_retest(
  session : @session.Session,
  suggestion_limit : Int32,
) -> (Array[RefRetestItem], Bool) {
  let limit = if suggestion_limit < 1 { 1 } else { suggestion_limit }
  let n = session.sequence().length()
  let all_obs = session.observations()
  let active : Array[@engine.Observation] = []
  for obs in all_obs {
    if session.is_active(obs.id) {
      active.push(obs)
    }
  }
  let attempt_limit = session.attempt_limit()
  let obs_budget_exhausted = all_obs.length() >=
    session.limits().max_observations
  let step_budget_exhausted = session.outcome() is @engine.Budget(_)
  let global_blocked = obs_budget_exhausted || step_budget_exhausted

  // Per-commit raw counts and earliest active Passed/Failed observation IDs
  let has_p : Array[Bool] = Array::make(n, false)
  let has_f : Array[Bool] = Array::make(n, false)
  let first_p_id : Array[Int32] = Array::make(n, -1)
  let first_f_id : Array[Int32] = Array::make(n, -1)
  let act_cnt : Array[Int32] = Array::make(n, 0)
  let forbid : Array[Bool] = Array::make(n, false)
  for obs in active {
    let i = obs.index
    act_cnt[i] = act_cnt[i] + 1
    match obs.probe {
      @engine.Passed => {
        has_p[i] = true
        if first_p_id[i] < 0 {
          first_p_id[i] = obs.id
        }
      }
      @engine.Failed => {
        has_f[i] = true
        if first_f_id[i] < 0 {
          first_f_id[i] = obs.id
        }
      }
      _ => if !obs.may_retry { forbid[i] = true }
    }
  }

  let out : Array[RefRetestItem] = []
  let mut truncated = false
  let push_ref = fn(
    priority : String,
    idx : Int32,
    auto_testable : Bool,
    guidance : String,
    reasons : Array[String],
    obs_ids : Array[Int32],
  ) -> Unit {
    for pos = 0; pos < out.length(); pos = pos + 1 {
      if out[pos].commit_index == idx {
        for r in reasons {
          ref_push_unique_str(out[pos].reason_codes, r)
        }
        for oid in obs_ids {
          ref_push_unique_i32(out[pos].obs_ids, oid)
        }
        return
      }
    }
    if out.length() < limit {
      let rc : Array[String] = []
      for r in reasons {
        ref_push_unique_str(rc, r)
      }
      let oids : Array[Int32] = []
      for oid in obs_ids {
        ref_push_unique_i32(oids, oid)
      }
      out.push({
        priority,
        commit_index: idx,
        auto_testable,
        guidance,
        reason_codes: rc,
        obs_ids: oids,
      })
    } else {
      truncated = true
    }
  }

  // P1: same-commit direct conflicts in ascending commit index order
  for i = 0; i < n; i = i + 1 {
    if has_p[i] && has_f[i] {
      let reasons : Array[String] = ["SAME_COMMIT_DIRECT_CONFLICT"]
      if obs_budget_exhausted {
        reasons.push("OBSERVATION_BUDGET_EXHAUSTED")
      }
      if step_budget_exhausted {
        reasons.push("ENGINE_STEP_BUDGET_EXHAUSTED")
      }
      push_ref("P1", i, false, "manual_review_required", reasons, [
        first_f_id[i],
        first_p_id[i],
      ])
    }
  }

  // P2: brute-force over all active (Failed, Passed) pairs with f.index < p.index
  // Compute each participating commit's minimum distance & tie-breaker
  let p2_dist : Array[Int32] = Array::make(n, 2147483647)
  let p2_fid : Array[Int32] = Array::make(n, 2147483647)
  let p2_pid : Array[Int32] = Array::make(n, 2147483647)
  let p2_is_failed : Array[Bool] = Array::make(n, false)
  for f in active {
    if f.probe != @engine.Failed {
      continue
    }
    for p in active {
      if p.probe != @engine.Passed || !(f.index < p.index) {
        continue
      }
      let dist = p.index - f.index
      // Update failed endpoint f.index (failed-side wins on equal distance over passed-side)
      let fi = f.index
      if dist < p2_dist[fi] ||
        (
          dist == p2_dist[fi] &&
          (
            !p2_is_failed[fi] ||
            f.id < p2_fid[fi] ||
            (f.id == p2_fid[fi] && p.id < p2_pid[fi])
          )
        ) {
        p2_dist[fi] = dist
        p2_fid[fi] = f.id
        p2_pid[fi] = p.id
        p2_is_failed[fi] = true
      }
      // Update passed endpoint p.index (if tied in distance on a MIXED commit,
      // failed-side wins, matching product rule cf.min_dist <= cp.min_dist)
      let pi = p.index
      if dist < p2_dist[pi] ||
        (
          dist == p2_dist[pi] &&
          !p2_is_failed[pi] &&
          (f.id < p2_fid[pi] || (f.id == p2_fid[pi] && p.id < p2_pid[pi]))
        ) {
        p2_dist[pi] = dist
        p2_fid[pi] = f.id
        p2_pid[pi] = p.id
        p2_is_failed[pi] = false
      }
    }
  }
  let p2_list : Array[Int32] = []
  for i = 0; i < n; i = i + 1 {
    if p2_dist[i] < 2147483647 {
      p2_list.push(i)
    }
  }
  // Sort p2_list by (p2_dist asc, commit_index asc)
  for a = 1; a < p2_list.length(); a = a + 1 {
    let key = p2_list[a]
    let mut b = a - 1
    while b >= 0 {
      let cur = p2_list[b]
      if p2_dist[cur] > p2_dist[key] ||
        (p2_dist[cur] == p2_dist[key] && cur > key) {
        p2_list[b + 1] = cur
        b = b - 1
      } else {
        break
      }
    }
    p2_list[b + 1] = key
  }
  for idx in p2_list {
    let reasons : Array[String] = if p2_is_failed[idx] {
      ["INVERSION_FAILED_ENDPOINT"]
    } else {
      ["INVERSION_PASSED_ENDPOINT"]
    }
    if obs_budget_exhausted {
      reasons.push("OBSERVATION_BUDGET_EXHAUSTED")
    }
    if step_budget_exhausted {
      reasons.push("ENGINE_STEP_BUDGET_EXHAUSTED")
    }
    push_ref("P2", idx, false, "manual_review_required", reasons, [
      p2_fid[idx],
      p2_pid[idx],
    ])
  }

  // P3: independent transitions sorted by width desc, lo asc
  let segs = ref_transitions(n, active)
  let wide : Array[(Int32, Int32)] = []
  for seg in segs {
    let (_, lo, hi) = seg
    if lo < hi {
      wide.push((lo, hi))
    }
  }
  for a = 1; a < wide.length(); a = a + 1 {
    let key = wide[a]
    let (klo, khi) = key
    let kw = khi - klo
    let mut b = a - 1
    while b >= 0 {
      let (blo, bhi) = wide[b]
      let bw = bhi - blo
      if bw < kw || (bw == kw && blo > klo) {
        wide[b + 1] = wide[b]
        b = b - 1
      } else {
        break
      }
    }
    wide[b + 1] = key
  }

  for span in wide {
    let (lo, hi) = span
    let mid2 = lo + hi
    let mut best_el : Int32 = -1
    let mut best_el_d : Int32 = 2147483647
    let mut best_bl : Int32 = -1
    let mut best_bl_d : Int32 = 2147483647
    for k = lo; k <= hi; k = k + 1 {
      if !has_p[k] && !has_f[k] {
        let diff = 2 * k - mid2
        let dist = if diff < 0 { -diff } else { diff }
        let commit_ok = act_cnt[k] < attempt_limit && !forbid[k]
        if commit_ok {
          if dist < best_el_d ||
            (dist == best_el_d && (best_el < 0 || k < best_el)) {
            best_el = k
            best_el_d = dist
          }
        } else if dist < best_bl_d ||
          (dist == best_bl_d && (best_bl < 0 || k < best_bl)) {
          best_bl = k
          best_bl_d = dist
        }
      }
    }
    if best_el >= 0 {
      let reasons : Array[String] = ["TRANSITION_GAP_MIDPOINT"]
      if obs_budget_exhausted {
        reasons.push("OBSERVATION_BUDGET_EXHAUSTED")
      }
      if step_budget_exhausted {
        reasons.push("ENGINE_STEP_BUDGET_EXHAUSTED")
      }
      let auto_ok = !global_blocked
      let guidance = if auto_ok {
        "eligible_under_attempt_limit"
      } else if step_budget_exhausted {
        "manual_review_or_increase_step_budget"
      } else {
        "manual_review_or_increase_observation_budget"
      }
      push_ref("P3", best_el, auto_ok, guidance, reasons, [])
    } else if best_bl >= 0 {
      let reasons : Array[String] = []
      if forbid[best_bl] {
        reasons.push("RETRY_FORBIDDEN_BY_OBSERVATION")
      }
      if act_cnt[best_bl] >= attempt_limit {
        reasons.push("ATTEMPT_LIMIT_REACHED")
      }
      if obs_budget_exhausted {
        reasons.push("OBSERVATION_BUDGET_EXHAUSTED")
      }
      if step_budget_exhausted {
        reasons.push("ENGINE_STEP_BUDGET_EXHAUSTED")
      }
      let guidance = if forbid[best_bl] {
        "blocked_by_retry_forbidden"
      } else if act_cnt[best_bl] >= attempt_limit {
        "blocked_by_attempt_limit"
      } else {
        "manual_review_required"
      }
      push_ref("P3", best_bl, false, guidance, reasons, [])
    }
  }

  (out, truncated)
}

///|
fn assert_retest_matches_ref(
  session : @session.Session,
  witness_limit~ : Int32 = 64,
  suggestion_limit~ : Int32 = 32,
) -> Int32 raise {
  let report = @analysis.analyze_session(
    session,
    witness_limit~,
    suggestion_limit~,
  )
  let (ref_items, ref_trunc) = ref_compute_retest(session, suggestion_limit)
  assert_eq(report.suggestions_truncated, ref_trunc)
  assert_eq(report.suggestions.length(), ref_items.length())
  let obs_total = session.observations().length()
  let seen_commits : Array[Int32] = []
  for i = 0; i < ref_items.length(); i = i + 1 {
    let got = report.suggestions[i]
    let want = ref_items[i]
    // Deduplication check: each commit appears at most once
    for prev in seen_commits {
      assert_true(prev != got.commit_index)
    }
    seen_commits.push(got.commit_index)

    assert_eq(got.rank, i + 1)
    assert_eq(got.priority.code(), want.priority)
    assert_eq(got.commit_index, want.commit_index)
    assert_eq(got.commit_id, session.sequence().at(want.commit_index).unwrap())
    assert_eq(got.engine_auto_testable, want.auto_testable)
    assert_eq(got.retest_guidance, want.guidance)
    assert_eq(got.reason_codes, want.reason_codes)
    assert_eq(got.related_obs_ids, want.obs_ids)
    // Every referenced observation ID must be valid and currently active (not retracted)
    for oid in got.related_obs_ids {
      assert_true(oid >= 0 && oid < obs_total)
      assert_eq(session.is_active(oid), true)
    }
  }
  report.suggestions.length()
}

///|
test "Phase 3.1 counterexamples: may_retry=false, skipping forbidden midpoint, step/obs budgets, and 51-commit 73-pair P2" {
  // Counterexample 1: v0 Passed, v1 TimedOut(may_retry=false), v2 Failed, attempt_limit=3
  let seq3 = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let s1 = @session.Session::start(seq3, attempt_limit=3).unwrap()
  let _ = s1.observe(0, @engine.Passed).unwrap()
  let to1 = s1.observe(1, @engine.TimedOut, may_retry=false).unwrap()
  let _ = s1.observe(2, @engine.Failed).unwrap()
  assert_eq(s1.outcome() is @engine.Ambiguous(_), true)
  let r1 = @analysis.analyze_session(s1)
  assert_eq(r1.distributions[1].retry_forbidden, true)
  assert_eq(r1.suggestions.length(), 1)
  assert_eq(r1.suggestions[0].commit_id, "v1")
  assert_eq(r1.suggestions[0].engine_auto_testable, false)
  assert_eq(r1.suggestions[0].retest_guidance, "blocked_by_retry_forbidden")
  assert_true(
    r1.suggestions[0].reason_codes.contains("RETRY_FORBIDDEN_BY_OBSERVATION"),
  )
  let _ = assert_retest_matches_ref(s1)

  // Retracting the may_retry=false observation restores v1's eligibility!
  let _ = s1.retract(to1.id).unwrap()
  let r1_after = @analysis.analyze_session(s1)
  assert_eq(r1_after.distributions[1].retry_forbidden, false)
  assert_eq(r1_after.suggestions[0].commit_id, "v1")
  assert_eq(r1_after.suggestions[0].engine_auto_testable, true)
  let _ = assert_retest_matches_ref(s1)

  // Counterexample 2: v0 Passed, v1 Unobserved, v2 TimedOut(may_retry=false), v3 Unobserved, v4 Failed
  let seq5 = @version.Sequence::from_ids(["v0", "v1", "v2", "v3", "v4"]).unwrap()
  let s2 = @session.Session::start(seq5, attempt_limit=3).unwrap()
  let _ = s2.observe(0, @engine.Passed).unwrap()
  let _ = s2.observe(2, @engine.TimedOut, may_retry=false).unwrap()
  let _ = s2.observe(4, @engine.Failed).unwrap()
  let r2 = @analysis.analyze_session(s2)
  assert_eq(r2.suggestions.length(), 1)
  // Must skip forbidden v2 and select v3 (closest to center of [1,4])
  assert_true(r2.suggestions[0].commit_id != "v2")
  assert_eq(r2.suggestions[0].commit_id, "v3")
  assert_eq(r2.suggestions[0].engine_auto_testable, true)
  let _ = assert_retest_matches_ref(s2)

  // Counterexample 3A: max_steps=1, attempt_limit=3 -> step budget exhausted, auto=false
  let s3a = @session.Session::start(
    seq3,
    limits=@engine.Limits::new(100, 1),
    attempt_limit=3,
  ).unwrap()
  let _ = s3a.observe(0, @engine.Passed).unwrap()
  let _ = s3a.observe(2, @engine.Failed).unwrap()
  let r3a = @analysis.analyze_session(s3a)
  assert_eq(r3a.engine_outcome_kind, "budget")
  assert_eq(r3a.step_budget_exhausted, true)
  assert_eq(r3a.incomplete, true)
  assert_eq(r3a.suggestions[0].commit_id, "v1")
  assert_eq(r3a.suggestions[0].engine_auto_testable, false)
  assert_true(
    r3a.suggestions[0].reason_codes.contains("ENGINE_STEP_BUDGET_EXHAUSTED"),
  )
  let _ = assert_retest_matches_ref(s3a)

  // Counterexample 3B: max_observations=2, attempt_limit=3 -> obs budget exhausted, auto=false
  let s3b = @session.Session::start(
    seq3,
    limits=@engine.Limits::new(2, 100000),
    attempt_limit=3,
  ).unwrap()
  let _ = s3b.observe(0, @engine.Passed).unwrap()
  let _ = s3b.observe(2, @engine.Failed).unwrap()
  let r3b = @analysis.analyze_session(s3b)
  assert_eq(r3b.observation_budget_exhausted, true)
  assert_eq(r3b.suggestions[0].commit_id, "v1")
  assert_eq(r3b.suggestions[0].engine_auto_testable, false)
  assert_true(
    r3b.suggestions[0].reason_codes.contains("OBSERVATION_BUDGET_EXHAUSTED"),
  )
  let _ = assert_retest_matches_ref(s3b)

  // Retracting does NOT restore consumed observation capacity!
  let s3c = @session.Session::start(
    seq3,
    limits=@engine.Limits::new(3, 100000),
    attempt_limit=3,
  ).unwrap()
  let _ = s3c.observe(0, @engine.Passed).unwrap()
  let sk = s3c.observe(1, @engine.Skipped, may_retry=true).unwrap()
  let _ = s3c.observe(2, @engine.Failed).unwrap()
  let _ = s3c.retract(sk.id).unwrap()
  let r3c = @analysis.analyze_session(s3c)
  assert_eq(r3c.observation_budget_exhausted, true)
  assert_eq(r3c.suggestions[0].engine_auto_testable, false)
  let _ = assert_retest_matches_ref(s3c)

  // Counterexample 4: 51 commits, 73 cross-commit conflict pairs -> P2 must include v30 and v50
  // and remain identical across witness_limit = 1, 2, 8, 64, 128!
  let ids51 : Array[String] = []
  for i = 0; i <= 50; i = i + 1 {
    ids51.push("v\{i}")
  }
  let seq51 = @version.Sequence::from_ids(ids51).unwrap()
  let s51 = @session.Session::start(seq51).unwrap()
  for i = 0; i <= 7; i = i + 1 {
    let _ = s51.observe(i, @engine.Failed).unwrap()
  }
  for i = 8; i <= 15; i = i + 1 {
    let _ = s51.observe(i, @engine.Passed).unwrap()
  }
  let _ = s51.observe(30, @engine.Failed).unwrap()
  let _ = s51.observe(50, @engine.Passed).unwrap()

  let base51 = @analysis.analyze_session(
    s51,
    witness_limit=64,
    suggestion_limit=32,
  )
  assert_eq(base51.conflicts.cross_commit_observation_pairs, 73L)
  assert_eq(base51.conflicts.witnesses_truncated, true)
  assert_eq(base51.suggestions_truncated, false)

  let mut saw_v30 = false
  let mut saw_v50 = false
  for sug in base51.suggestions {
    if sug.commit_id == "v30" && sug.priority == @analysis.P2InversionBoundary {
      saw_v30 = true
    }
    if sug.commit_id == "v50" && sug.priority == @analysis.P2InversionBoundary {
      saw_v50 = true
    }
  }
  assert_true(saw_v30)
  assert_true(saw_v50)

  // Varying witness_limit must NOT change the suggestion list at all!
  for wl in [1, 2, 8, 64, 128] {
    let r_wl = @analysis.analyze_session(
      s51,
      witness_limit=wl,
      suggestion_limit=32,
    )
    assert_eq(r_wl.suggestions, base51.suggestions)
    assert_eq(r_wl.conflicts.primary_witness, base51.conflicts.primary_witness)
    let _ = assert_retest_matches_ref(
      s51,
      witness_limit=wl,
      suggestion_limit=32,
    )
  }

  // Smaller suggestion_limit sets suggestions_truncated=true and keeps stable prefix
  let r_small = @analysis.analyze_session(
    s51,
    witness_limit=64,
    suggestion_limit=4,
  )
  assert_eq(r_small.suggestions_truncated, true)
  assert_eq(r_small.suggestions.length(), 4)
  assert_eq(r_small.suggestions[0].commit_id, "v7")
  assert_eq(r_small.suggestions[1].commit_id, "v8")
  assert_eq(r_small.suggestions[2].commit_id, "v6")
  assert_eq(r_small.suggestions[3].commit_id, "v9")
  let _ = assert_retest_matches_ref(s51, witness_limit=64, suggestion_limit=4)
}

///|
test "retest and witnesses distinguish observation IDs from event indices after retractions" {
  // Retracted events occupy event-log positions without consuming observation IDs,
  // so subsequent observations have event_index > obs.id.
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2", "v3", "v4"]).unwrap()
  let s = @session.Session::start(seq, attempt_limit=3).unwrap()
  // event 0 -> obs 0 (v1 Passed, retracted at event 1)
  let o0 = s.observe(1, @engine.Passed).unwrap()
  let _ = s.retract(o0.id).unwrap() // event 1
  // event 2 -> obs 1 (v2 Failed, retracted at event 3)
  let o1 = s.observe(2, @engine.Failed).unwrap()
  let _ = s.retract(o1.id).unwrap() // event 3
  // event 4 -> obs 2 (v1 Failed, active)
  let o2 = s.observe(1, @engine.Failed).unwrap()
  // event 5 -> obs 3 (v1 Passed, active -> P1 on v1 with obs IDs [2, 3], events [4, 5])
  let o3 = s.observe(1, @engine.Passed).unwrap()
  // event 6 -> obs 4 (v3 Passed, active -> P2 inversion with v1 Failed obs 2, events [4, 6])
  let o4 = s.observe(3, @engine.Passed).unwrap()

  assert_eq(o2.id, 2)
  assert_eq(o3.id, 3)
  assert_eq(o4.id, 4)
  assert_eq(s.events().length(), 7)

  let rep = @analysis.analyze_session(s)
  // Primary witness must be same-commit (v1): obs IDs 2 & 3, event indices 4 & 5
  match rep.conflicts.primary_witness {
    Some(w) => {
      assert_eq(w.failed.obs_id, 2)
      assert_eq(w.passed.obs_id, 3)
      assert_eq(w.failed.event_pos, 4)
      assert_eq(w.passed.event_pos, 5)
      assert_true(w.failed.obs_id != w.failed.event_pos)
      assert_true(w.passed.obs_id != w.passed.event_pos)
    }
    None => fail("expected primary witness")
  }
  // Cross-commit witness must reference obs IDs 2 & 4, event indices 4 & 6
  assert_eq(rep.conflicts.cross_commit_witnesses.length(), 1)
  let cw = rep.conflicts.cross_commit_witnesses[0]
  assert_eq(cw.failed.obs_id, 2)
  assert_eq(cw.passed.obs_id, 4)
  assert_eq(cw.failed.event_pos, 4)
  assert_eq(cw.passed.event_pos, 6)

  // Suggestions must reference active obs IDs (never retracted 0 or 1, never event indices 5 or 6)
  assert_eq(rep.suggestions.length(), 2)
  // v1 (P1 merged with P2): obs IDs [2, 3, 4]
  assert_eq(rep.suggestions[0].commit_id, "v1")
  assert_eq(rep.suggestions[0].related_obs_ids, [2, 3, 4])
  // v3 (P2): obs IDs [2, 4]
  assert_eq(rep.suggestions[1].commit_id, "v3")
  assert_eq(rep.suggestions[1].related_obs_ids, [2, 4])

  let _ = assert_retest_matches_ref(s)
}

///|
test "independent retest reference model matches all 3905 exhaustive states" {
  let mut checked : Int32 = 0
  let mut compared_suggestions : Int32 = 0
  for n = 1; n <= 5; n = n + 1 {
    let ids : Array[String] = []
    for i = 0; i < n; i = i + 1 {
      ids.push("v\{i}")
    }
    let seq = @version.Sequence::from_ids(ids).unwrap()
    let mut total_states : Int32 = 1
    for _k = 0; _k < n; _k = _k + 1 {
      total_states = total_states * 5
    }
    for code = 0; code < total_states; code = code + 1 {
      let s = @session.Session::start(seq, attempt_limit=2).unwrap()
      let mut rem = code
      for i = 0; i < n; i = i + 1 {
        let st = rem % 5
        rem = rem / 5
        match st {
          0 => ()
          1 => {
            let _ = s.observe(i, @engine.Passed).unwrap()
          }
          2 => {
            let _ = s.observe(i, @engine.Failed).unwrap()
          }
          3 => {
            let _ = s.observe(i, @engine.Passed).unwrap()
            let _ = s.observe(i, @engine.Failed, may_retry=true).unwrap()
          }
          _ => {
            let _ = s.observe(i, @engine.BuildFailed, may_retry=false).unwrap()
          }
        }
      }
      compared_suggestions = compared_suggestions + assert_retest_matches_ref(s)
      checked = checked + 1
    }
  }
  assert_eq(checked, 3905)
  assert_true(compared_suggestions > 0)
  println(
    "retest_exhaustive_3905: checked=\{checked} compared_suggestions=\{compared_suggestions} mismatches=0",
  )
}

///|
/// High-bit deterministic PRNG draw (avoids low-bit LCG parity lock-in).
fn next_u15(state : Ref[Int32]) -> Int32 {
  state.val = (state.val * 1103515245 + 12345) & 0x7fffffff
  (state.val >> 16) & 0x7fff
}

///|
fn pick_inconclusive_probe(draw : Int32) -> @engine.Probe {
  match draw % 4 {
    0 => @engine.BuildFailed
    1 => @engine.TimedOut
    2 => @engine.Skipped
    _ => @engine.Undetermined
  }
}

///|
test "140 deterministic stratified retry, may_retry, retraction, witness_limit, suggestion_limit, and budget combinations" {
  let mut total_cases : Int32 = 0
  let mut nonempty_cases : Int32 = 0
  let mut empty_cases : Int32 = 0
  let mut compared_suggestions : Int32 = 0
  let mut p1_cases : Int32 = 0
  let mut p2_cases : Int32 = 0
  let mut p3_cases : Int32 = 0
  let mut retry_forbidden_cases : Int32 = 0
  let mut attempt_limit_cases : Int32 = 0
  let mut budget_exhausted_cases : Int32 = 0
  let mut retraction_cases : Int32 = 0
  let mut multi_priority_cases : Int32 = 0
  let mut truncated_cases : Int32 = 0

  for case_id = 0; case_id < 140; case_id = case_id + 1 {
    let rng : Ref[Int32] = {
      val: ((case_id + 1) * 1103515245 + 12345) & 0x7fffffff,
    }
    let stratum = if case_id < 20 {
      0 // P1 same-commit direct conflicts
    } else if case_id < 40 {
      1 // P2 cross-commit inversions
    } else if case_id < 60 {
      2 // P3 testable transition gap midpoints
    } else if case_id < 75 {
      3 // may_retry=false blocked & skip-forbidden midpoint
    } else if case_id < 90 {
      4 // attempt_limit reached
    } else if case_id < 105 {
      5 // observation budget & step budget exhausted
    } else if case_id < 120 {
      6 // multi-priority coexistence + retractions + truncation
    } else {
      7 // empty-suggestion / no-conflict controls
    }

    let n = match stratum {
      3 | 4 => 3 + case_id % 4 // 3..6
      5 => 4 + case_id % 4 // 4..7
      6 => 7 + case_id % 5 // 7..11
      7 => 4 + case_id % 5 // 4..8
      _ => 6 + case_id % 6 // 6..11
    }
    let ids : Array[String] = []
    for i = 0; i < n; i = i + 1 {
      ids.push("c\{i}")
    }
    let seq = @version.Sequence::from_ids(ids).unwrap()

    let attempt_limit = match stratum {
      4 => 1 + case_id % 2 // 1 or 2
      3 => 3
      _ => 1 + next_u15(rng) % 3
    }
    let max_obs = if stratum == 5 && case_id % 2 == 0 {
      // Exact tight observation budget
      if case_id % 4 == 0 {
        3
      } else {
        4
      }
    } else {
      100
    }
    let max_steps = if stratum == 5 && case_id % 2 == 1 { 1 } else { 100000 }
    let s = @session.Session::start(
      seq,
      limits=@engine.Limits::new(max_obs, max_steps),
      attempt_limit~,
    ).unwrap()

    match stratum {
      0 => {
        // Stratum 0: P1 same-commit direct conflicts (with optional retraction & extra noise)
        let target = 1 + next_u15(rng) % (n - 2)
        if case_id % 3 == 0 {
          let tmp = s.observe(0, @engine.Skipped, may_retry=true).unwrap()
          let _ = s.retract(tmp.id).unwrap()
        }
        let _ = s.observe(0, @engine.Passed).unwrap()
        let _ = s.observe(target, @engine.Passed).unwrap()
        let _ = s.observe(target, @engine.Failed).unwrap()
        if case_id % 2 == 0 && target + 1 < n - 1 {
          let _ = s.observe(target + 1, @engine.Failed).unwrap()
          let _ = s.observe(target + 1, @engine.Passed).unwrap()
        }
        let _ = s.observe(n - 1, @engine.Failed).unwrap()
      }
      1 => {
        // Stratum 1: P2 cross-commit inversions (multiple pairs, distinct distances)
        if case_id % 4 == 0 {
          let tmp = s.observe(1, @engine.TimedOut, may_retry=false).unwrap()
          let _ = s.retract(tmp.id).unwrap()
        }
        let f1 = next_u15(rng) % 2 // 0 or 1
        let p1 = f1 + 1 + next_u15(rng) % 2
        let _ = s.observe(f1, @engine.Failed).unwrap()
        let _ = s.observe(p1, @engine.Passed).unwrap()
        if n >= 6 {
          let _ = s.observe(n - 2, @engine.Failed).unwrap()
          let _ = s.observe(n - 1, @engine.Passed).unwrap()
        }
      }
      2 => {
        // Stratum 2: P3 testable transition gap midpoints
        let _ = s.observe(0, @engine.Passed).unwrap()
        let mid_probe = pick_inconclusive_probe(next_u15(rng))
        if attempt_limit >= 2 {
          let _ = s.observe(n / 2, mid_probe, may_retry=true).unwrap()
        }
        let _ = s.observe(n - 1, @engine.Failed).unwrap()
        if case_id % 3 == 0 {
          let tmp = s.observe(1, @engine.BuildFailed, may_retry=false).unwrap()
          let _ = s.retract(tmp.id).unwrap()
        }
      }
      3 => {
        // Stratum 3: may_retry=false blocked (all candidates blocked or center blocked)
        let _ = s.observe(0, @engine.Passed).unwrap()
        let _ = s.observe(n - 1, @engine.Failed).unwrap()
        if case_id % 2 == 0 {
          // Block every interior candidate with may_retry=false
          for k = 1; k < n - 1; k = k + 1 {
            let p = pick_inconclusive_probe(next_u15(rng) + k)
            let _ = s.observe(k, p, may_retry=false).unwrap()
          }
        } else {
          // Block only center so P3 skips it and picks an eligible neighbor (if n >= 4)
          let center = n / 2
          let _ = s.observe(center, @engine.TimedOut, may_retry=false).unwrap()
        }
      }
      4 => {
        // Stratum 4: attempt_limit exhausted on all interior gap candidates
        let _ = s.observe(0, @engine.Passed).unwrap()
        let _ = s.observe(n - 1, @engine.Failed).unwrap()
        for k = 1; k < n - 1; k = k + 1 {
          for a = 0; a < attempt_limit; a = a + 1 {
            let p = pick_inconclusive_probe(next_u15(rng) + a)
            let _ = s.observe(k, p, may_retry=true).unwrap()
          }
        }
      }
      5 => {
        // Stratum 5: global observation budget or step budget exhausted
        let _ = s.observe(0, @engine.Passed).unwrap()
        let _ = s.observe(n - 1, @engine.Failed).unwrap()
        if case_id % 2 == 0 {
          // Exhaust observation budget; half include a retraction to prove capacity is not restored
          let extra = s.observe(1, @engine.Skipped, may_retry=true).unwrap()
          if case_id % 4 == 0 {
            let _ = s.retract(extra.id).unwrap()
          } else {
            let _ = s
              .observe(n - 2, @engine.BuildFailed, may_retry=true)
              .unwrap()
          }
        }
      }
      6 => {
        // Stratum 6: Multi-priority coexistence (P1 + P2 + P3) + retractions + truncation
        // Early retraction shifts event indices away from observation IDs
        let r0 = s.observe(0, @engine.Passed).unwrap()
        let _ = s.retract(r0.id).unwrap()
        // P1 at index 1
        let _ = s.observe(1, @engine.Failed).unwrap()
        let _ = s.observe(1, @engine.Passed).unwrap()
        // P2 inversion: Failed at 2, Passed at 3
        let _ = s.observe(2, @engine.Failed).unwrap()
        let _ = s.observe(3, @engine.Passed).unwrap()
        // P3 gap between 3 (Passed) and n-1 (Failed) with width >= 3
        let _ = s.observe(n - 1, @engine.Failed).unwrap()
        // Optional second retraction on an inconclusive probe
        let r1 = s.observe(n - 2, @engine.TimedOut, may_retry=false).unwrap()
        if case_id % 2 == 0 {
          let _ = s.retract(r1.id).unwrap()
        }
      }
      _ =>
        // Stratum 7: Empty-suggestion / no-conflict controls
        match case_id % 5 {
          0 => () // completely unobserved
          1 => {
            // All Passed
            let _ = s.observe(0, @engine.Passed).unwrap()
            let _ = s.observe(n - 1, @engine.Passed).unwrap()
          }
          2 => {
            // All Failed
            let _ = s.observe(0, @engine.Failed).unwrap()
            let _ = s.observe(n - 1, @engine.Failed).unwrap()
          }
          3 => {
            // Clean monotonic located boundary (adjacent Passed -> Failed, width 0)
            let b = 1 + case_id % (n - 1)
            let _ = s.observe(b - 1, @engine.Passed).unwrap()
            let _ = s.observe(b, @engine.Failed).unwrap()
          }
          _ => {
            // Conflict retracted -> becomes clean monotonic located session
            let _ = s.observe(1, @engine.Passed).unwrap()
            let bad = s.observe(1, @engine.Failed).unwrap()
            let _ = s.retract(bad.id).unwrap()
            let _ = s.observe(2, @engine.Failed).unwrap()
          }
        }
    }

    let wl = match case_id % 4 {
      0 => 1
      1 => 2
      2 => 8
      _ => 64
    }
    let sl = if stratum == 6 {
      // Force truncation on most Stratum 6 cases, plus a few full-list checks
      if case_id % 5 == 0 {
        32
      } else {
        2 + case_id % 2
      }
    } else if stratum == 1 && case_id % 3 == 0 {
      2
    } else {
      32
    }

    let count_cmp = assert_retest_matches_ref(
      s,
      witness_limit=wl,
      suggestion_limit=sl,
    )
    compared_suggestions = compared_suggestions + count_cmp

    // Verify witness_limit independence (wl=1 vs wl=64 must produce identical suggestions)
    let rep_wl1 = @analysis.analyze_session(
      s,
      witness_limit=1,
      suggestion_limit=sl,
    )
    let rep_wl64 = @analysis.analyze_session(
      s,
      witness_limit=64,
      suggestion_limit=sl,
    )
    assert_eq(rep_wl1.suggestions, rep_wl64.suggestions)
    assert_eq(rep_wl1.suggestions_truncated, rep_wl64.suggestions_truncated)

    // Dynamically tally actual observed coverage from the real report
    total_cases = total_cases + 1
    if rep_wl64.suggestions.length() > 0 {
      nonempty_cases = nonempty_cases + 1
    } else {
      empty_cases = empty_cases + 1
    }
    let mut has_p1 = false
    let mut has_p2 = false
    let mut has_p3 = false
    let mut has_forbid = false
    let mut has_att = false
    let mut has_budget = rep_wl64.observation_budget_exhausted ||
      rep_wl64.step_budget_exhausted
    for sug in rep_wl64.suggestions {
      match sug.priority {
        @analysis.P1SameCommitConflict => has_p1 = true
        @analysis.P2InversionBoundary => has_p2 = true
        @analysis.P3TransitionGap => has_p3 = true
      }
      for rc in sug.reason_codes {
        if rc == "RETRY_FORBIDDEN_BY_OBSERVATION" {
          has_forbid = true
        }
        if rc == "ATTEMPT_LIMIT_REACHED" {
          has_att = true
        }
        if rc == "OBSERVATION_BUDGET_EXHAUSTED" ||
          rc == "ENGINE_STEP_BUDGET_EXHAUSTED" {
          has_budget = true
        }
      }
    }
    if !has_forbid {
      for d in rep_wl64.distributions {
        if d.retry_forbidden {
          has_forbid = true
        }
      }
    }
    if has_p1 {
      p1_cases = p1_cases + 1
    }
    if has_p2 {
      p2_cases = p2_cases + 1
    }
    if has_p3 {
      p3_cases = p3_cases + 1
    }
    let prio_kinds = (if has_p1 { 1 } else { 0 }) +
      (if has_p2 { 1 } else { 0 }) +
      (if has_p3 { 1 } else { 0 })
    if prio_kinds >= 2 {
      multi_priority_cases = multi_priority_cases + 1
    }
    if has_forbid {
      retry_forbidden_cases = retry_forbidden_cases + 1
    }
    if has_att {
      attempt_limit_cases = attempt_limit_cases + 1
    }
    if has_budget {
      budget_exhausted_cases = budget_exhausted_cases + 1
    }
    if rep_wl64.retracted_observations > 0 {
      retraction_cases = retraction_cases + 1
    }
    if rep_wl64.suggestions_truncated {
      truncated_cases = truncated_cases + 1
    }
  }

  // Anti-degeneration coverage guards (all measured dynamically from real reports)
  assert_eq(total_cases, 140)
  assert_true(nonempty_cases >= 100)
  assert_true(empty_cases >= 10)
  assert_true(p1_cases >= 20)
  assert_true(p2_cases >= 20)
  assert_true(p3_cases >= 20)
  assert_true(retry_forbidden_cases >= 10)
  assert_true(attempt_limit_cases >= 10)
  assert_true(budget_exhausted_cases >= 10)
  assert_true(retraction_cases >= 10)
  assert_true(multi_priority_cases >= 10)
  assert_true(truncated_cases >= 10)
  println(
    "retest_stratified_140: total=\{total_cases} nonempty=\{nonempty_cases} empty=\{empty_cases} compared_suggestions=\{compared_suggestions} p1=\{p1_cases} p2=\{p2_cases} p3=\{p3_cases} retry_forbidden=\{retry_forbidden_cases} attempt_limit=\{attempt_limit_cases} budget=\{budget_exhausted_cases} retractions=\{retraction_cases} multi_prio=\{multi_priority_cases} truncated=\{truncated_cases} mismatches=0",
  )
}
