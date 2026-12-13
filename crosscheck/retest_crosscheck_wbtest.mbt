///| Independent brute-force reference model for deterministic retest suggestions
/// (P1/P2/P3), verifying `may_retry`, global budgets, and witness_limit
/// independence across all 3905 exhaustive states, 120 retry/budget combinations,
/// and all Chief Engineer Phase 3.1 counterexamples.

///|
priv struct RefRetestItem {
  priority : String // "P1" | "P2" | "P3"
  commit_index : Int32
  auto_testable : Bool
  primary_reason : String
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

  // Per-commit raw counts
  let has_p : Array[Bool] = Array::make(n, false)
  let has_f : Array[Bool] = Array::make(n, false)
  let act_cnt : Array[Int32] = Array::make(n, 0)
  let forbid : Array[Bool] = Array::make(n, false)
  for obs in active {
    let i = obs.index
    act_cnt[i] = act_cnt[i] + 1
    match obs.probe {
      @engine.Passed => has_p[i] = true
      @engine.Failed => has_f[i] = true
      _ => if !obs.may_retry { forbid[i] = true }
    }
  }

  let out : Array[RefRetestItem] = []
  let mut truncated = false
  let seen : Array[Bool] = Array::make(n, false)
  let push_ref = fn(
    priority : String,
    idx : Int32,
    auto_testable : Bool,
    primary_reason : String,
  ) -> Unit {
    if seen[idx] {
      return
    }
    if out.length() < limit {
      seen[idx] = true
      out.push({ priority, commit_index: idx, auto_testable, primary_reason, })
    } else {
      truncated = true
    }
  }

  // P1: same-commit direct conflicts in ascending commit index order
  for i = 0; i < n; i = i + 1 {
    if has_p[i] && has_f[i] {
      push_ref("P1", i, false, "SAME_COMMIT_DIRECT_CONFLICT")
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
      // Update failed endpoint f.index
      let fi = f.index
      if dist < p2_dist[fi] ||
        (
          dist == p2_dist[fi] &&
          (f.id < p2_fid[fi] || (f.id == p2_fid[fi] && p.id < p2_pid[fi]))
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
    let reason = if p2_is_failed[idx] {
      "INVERSION_FAILED_ENDPOINT"
    } else {
      "INVERSION_PASSED_ENDPOINT"
    }
    push_ref("P2", idx, false, reason)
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
      push_ref("P3", best_el, !global_blocked, "TRANSITION_GAP_MIDPOINT")
    } else if best_bl >= 0 {
      let reason = if forbid[best_bl] {
        "RETRY_FORBIDDEN_BY_OBSERVATION"
      } else {
        "ATTEMPT_LIMIT_REACHED"
      }
      push_ref("P3", best_bl, false, reason)
    }
  }

  (out, truncated)
}

///|
fn assert_retest_matches_ref(
  session : @session.Session,
  witness_limit~ : Int32 = 64,
  suggestion_limit~ : Int32 = 32,
) -> Unit raise {
  let report = @analysis.analyze_session(
    session,
    witness_limit~,
    suggestion_limit~,
  )
  let (ref_items, ref_trunc) = ref_compute_retest(session, suggestion_limit)
  assert_eq(report.suggestions_truncated, ref_trunc)
  assert_eq(report.suggestions.length(), ref_items.length())
  for i = 0; i < ref_items.length(); i = i + 1 {
    let got = report.suggestions[i]
    let want = ref_items[i]
    assert_eq(got.rank, i + 1)
    assert_eq(got.priority.code(), want.priority)
    assert_eq(got.commit_index, want.commit_index)
    assert_eq(got.engine_auto_testable, want.auto_testable)
    let mut found_reason = false
    for rc in got.reason_codes {
      if rc == want.primary_reason {
        found_reason = true
      }
    }
    assert_true(found_reason)
  }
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
  assert_retest_matches_ref(s1)

  // Retracting the may_retry=false observation restores v1's eligibility!
  let _ = s1.retract(to1.id).unwrap()
  let r1_after = @analysis.analyze_session(s1)
  assert_eq(r1_after.distributions[1].retry_forbidden, false)
  assert_eq(r1_after.suggestions[0].commit_id, "v1")
  assert_eq(r1_after.suggestions[0].engine_auto_testable, true)
  assert_retest_matches_ref(s1)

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
  assert_retest_matches_ref(s2)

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
  assert_retest_matches_ref(s3a)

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
  assert_retest_matches_ref(s3b)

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
  assert_retest_matches_ref(s3c)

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
    assert_retest_matches_ref(s51, witness_limit=wl, suggestion_limit=32)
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
  assert_retest_matches_ref(s51, witness_limit=64, suggestion_limit=4)
}

///|
test "independent retest reference model matches all 3905 exhaustive states" {
  let mut checked : Int32 = 0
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
      assert_retest_matches_ref(s)
      checked = checked + 1
    }
  }
  assert_eq(checked, 3905)
  println("retest_exhaustive_3905: checked=\{checked} mismatches=0")
}

///|
test "120 deterministic retry, may_retry, retraction, witness_limit, suggestion_limit, and budget combinations" {
  let mut checked : Int32 = 0
  for seed = 0; seed < 120; seed = seed + 1 {
    let n = 4 + seed % 6 // 4..9 commits
    let ids : Array[String] = []
    for i = 0; i < n; i = i + 1 {
      ids.push("c\{i}")
    }
    let seq = @version.Sequence::from_ids(ids).unwrap()
    let attempt_limit = 1 + seed % 3 // 1..3
    let max_obs = if seed % 10 == 0 { 4 } else { 100 }
    let max_steps = if seed % 15 == 0 { 1 } else { 100000 }
    let s = @session.Session::start(
      seq,
      limits=@engine.Limits::new(max_obs, max_steps),
      attempt_limit~,
    ).unwrap()

    let mut st = seed * 1664525 + 1013904223
    let ops = 4 + seed % 9
    for _op = 0; _op < ops; _op = _op + 1 {
      st = (st * 1664525 + 1013904223) & 0x7fffffff
      let idx = st % n
      st = (st * 1664525 + 1013904223) & 0x7fffffff
      let action = st % 8
      if action == 7 && s.observations().length() > 0 {
        let target = st % s.observations().length()
        if s.is_active(target) {
          let _ = s.retract(target)
        }
      } else if s.observations().length() < max_obs {
        let may_retry = st / 8 % 2 == 0
        let probe = match action {
          0 => @engine.Passed
          1 => @engine.Failed
          2 => @engine.BuildFailed
          3 => @engine.TimedOut
          4 => @engine.Skipped
          _ => @engine.Undetermined
        }
        let _ = s.observe(idx, probe, may_retry~)
      }
    }

    let wl = match seed % 4 {
      0 => 1
      1 => 2
      2 => 8
      _ => 64
    }
    let sl = match seed % 3 {
      0 => 2
      1 => 5
      _ => 32
    }
    assert_retest_matches_ref(s, witness_limit=wl, suggestion_limit=sl)
    checked = checked + 1
  }
  assert_eq(checked, 120)
  println("retest_extended_120: checked=\{checked} mismatches=0")
}
