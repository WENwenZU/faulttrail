///| Independent brute-force reference model and exhaustive/extended/stress
/// cross-check for `analysis/`.
///
/// The reference helpers below live strictly in white-box tests and never call
/// production conflict, transition, witness, or retest functions.

///|
/// Independent brute-force boundary check over `b = 0..n`.
fn ref_is_monotone_feasible(
  n : Int32,
  active_obs : Array[@engine.Observation],
) -> Bool {
  for b = 0; b <= n; b = b + 1 {
    let mut ok = true
    for obs in active_obs {
      match obs.probe {
        @engine.Passed =>
          if !(obs.index < b) {
            ok = false
            break
          }
        @engine.Failed =>
          if !(obs.index >= b) {
            ok = false
            break
          }
        _ => ()
      }
    }
    if ok {
      return true
    }
  }
  false
}

///|
/// Independent brute-force subset minimality check for small observation sets:
/// verifies that if `active_obs` is infeasible, no 1-element subset is
/// infeasible and the smallest unsatisfiable subset has cardinality exactly 2.
fn ref_min_unsat_cardinality(
  n : Int32,
  active_obs : Array[@engine.Observation],
) -> Int32 {
  let det : Array[@engine.Observation] = []
  for obs in active_obs {
    match obs.probe {
      @engine.Passed | @engine.Failed => det.push(obs)
      _ => ()
    }
  }
  let m = det.length()
  if m == 0 || ref_is_monotone_feasible(n, det) {
    return 0
  }
  let mut best : Int32 = m + 1
  let total_masks = 1 << m
  for mask = 1; mask < total_masks; mask = mask + 1 {
    let sub : Array[@engine.Observation] = []
    for bit = 0; bit < m; bit = bit + 1 {
      if ((mask >> bit) & 1) == 1 {
        sub.push(det[bit])
      }
    }
    if sub.length() < best && !ref_is_monotone_feasible(n, sub) {
      best = sub.length()
    }
  }
  best
}

///|
priv struct RefConflictResult {
  feasible : Bool
  same_pairs : Int64
  cross_pairs : Int64
  primary : (Int32, Int32, Int32, Int32)? // (failed_idx, passed_idx, failed_id, passed_id)
}

///|
fn ref_enumerate_conflicts(
  n : Int32,
  active_obs : Array[@engine.Observation],
) -> RefConflictResult {
  let feasible = ref_is_monotone_feasible(n, active_obs)
  let mut same_pairs : Int64 = 0L
  let mut cross_pairs : Int64 = 0L
  let mut best : (Int32, Int32, Int32, Int32)? = None

  for f in active_obs {
    if f.probe != @engine.Failed {
      continue
    }
    for p in active_obs {
      if p.probe != @engine.Passed {
        continue
      }
      if f.index <= p.index {
        if f.index == p.index {
          same_pairs = same_pairs + 1L
        } else {
          cross_pairs = cross_pairs + 1L
        }
        let cand = (f.index, p.index, f.id, p.id)
        match best {
          None => best = Some(cand)
          Some((bfi, bpi, bfid, bpid)) => {
            let bdist = bpi - bfi
            let cdist = p.index - f.index
            let better = cdist < bdist ||
              (
                cdist == bdist &&
                (
                  f.index < bfi ||
                  (
                    f.index == bfi &&
                    (
                      p.index < bpi ||
                      (
                        p.index == bpi &&
                        (f.id < bfid || (f.id == bfid && p.id < bpid))
                      )
                    )
                  )
                )
              )
            if better {
              best = Some(cand)
            }
          }
        }
      }
    }
  }
  { feasible, same_pairs, cross_pairs, primary: best, }
}

///|
fn ref_active_observations(
  session : @session.Session,
) -> Array[@engine.Observation] {
  let out : Array[@engine.Observation] = []
  for obs in session.observations() {
    if session.is_active(obs.id) {
      out.push(obs)
    }
  }
  out
}

///|
/// Independent transition count/bounds check from active observations.
fn ref_transitions(
  n : Int32,
  active_obs : Array[@engine.Observation],
) -> Array[(String, Int32, Int32)] {
  // Classify each commit independently: 0=none/inconc, 1=good_only, 2=bad_only, 3=mixed
  let cls : Array[Int32] = Array::make(n, 0)
  for obs in active_obs {
    let i = obs.index
    match obs.probe {
      @engine.Passed =>
        if cls[i] == 0 {
          cls[i] = 1
        } else if cls[i] == 2 {
          cls[i] = 3
        }
      @engine.Failed =>
        if cls[i] == 0 {
          cls[i] = 2
        } else if cls[i] == 1 {
          cls[i] = 3
        }
      _ => ()
    }
  }
  let det : Array[(Int32, Int32)] = []
  for i = 0; i < n; i = i + 1 {
    if cls[i] == 1 || cls[i] == 2 {
      det.push((i, cls[i]))
    }
  }
  let segs : Array[(String, Int32, Int32)] = []
  for k = 0; k + 1 < det.length(); k = k + 1 {
    let (i, ci) = det[k]
    let (j, cj) = det[k + 1]
    if ci == 1 && cj == 2 {
      segs.push(("GOOD_TO_BAD", i + 1, j))
    } else if ci == 2 && cj == 1 {
      segs.push(("BAD_TO_GOOD", i + 1, j))
    }
  }
  segs
}

///|
test "exhaustive 3905-state crosscheck (n=1..5, 5 states/commit) against independent reference model" {
  let mut total_cases : Int32 = 0
  let mut with_conflict : Int32 = 0
  let mut without_conflict : Int32 = 0
  let mut with_same_commit : Int32 = 0
  let mut with_cross_commit : Int32 = 0
  let mut subset_checked : Int32 = 0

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
      total_cases = total_cases + 1
      let s = @session.Session::start(seq).unwrap()
      let mut rem = code
      for i = 0; i < n; i = i + 1 {
        let st = rem % 5
        rem = rem / 5
        match st {
          0 => () // Unobserved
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
            let _ = s.observe(i, @engine.BuildFailed).unwrap()
          }
        }
      }

      let active = ref_active_observations(s)
      let ref_res = ref_enumerate_conflicts(n, active)
      let report = @analysis.analyze_session(s)

      assert_eq(report.monotone_feasible, ref_res.feasible)
      assert_eq(report.conflicts.monotone_feasible, ref_res.feasible)
      assert_eq(
        report.conflicts.same_commit_observation_pairs,
        ref_res.same_pairs,
      )
      assert_eq(
        report.conflicts.cross_commit_observation_pairs,
        ref_res.cross_pairs,
      )
      assert_eq(
        report.conflicts.total_observation_pairs,
        ref_res.same_pairs + ref_res.cross_pairs,
      )

      if ref_res.feasible {
        without_conflict = without_conflict + 1
        assert_eq(report.conflicts.primary_witness, None)
      } else {
        with_conflict = with_conflict + 1
        if ref_res.same_pairs > 0L {
          with_same_commit = with_same_commit + 1
        }
        if ref_res.cross_pairs > 0L {
          with_cross_commit = with_cross_commit + 1
        }
        let pw = report.conflicts.primary_witness.unwrap()
        let (rfi, rpi, rfid, rpid) = ref_res.primary.unwrap()
        assert_eq(pw.minimal_cardinality, 2)
        assert_eq(pw.failed.commit_index, rfi)
        assert_eq(pw.passed.commit_index, rpi)
        assert_eq(pw.failed.obs_id, rfid)
        assert_eq(pw.passed.obs_id, rpid)
        // Verify witness is truly unsatisfiable and removing either element is satisfiable
        let f_obs = s.observations()[rfid]
        let p_obs = s.observations()[rpid]
        assert_true(!ref_is_monotone_feasible(n, [f_obs, p_obs]))
        assert_true(ref_is_monotone_feasible(n, [f_obs]))
        assert_true(ref_is_monotone_feasible(n, [p_obs]))
      }

      // Full subset minimality check on all n <= 4 states (780 states)
      if n <= 4 {
        subset_checked = subset_checked + 1
        let min_card = ref_min_unsat_cardinality(n, active)
        if ref_res.feasible {
          assert_eq(min_card, 0)
        } else {
          assert_eq(min_card, 2)
        }
      }

      // Transition segments cross-check
      let ref_segs = ref_transitions(n, active)
      assert_eq(report.transitions.length(), ref_segs.length())
      for ti = 0; ti < ref_segs.length(); ti = ti + 1 {
        let (rk, rlo, rhi) = ref_segs[ti]
        assert_eq(report.transitions[ti].kind.code(), rk)
        assert_eq(report.transitions[ti].candidate_lo, rlo)
        assert_eq(report.transitions[ti].candidate_hi, rhi)
      }
    }
  }

  assert_eq(total_cases, 3905)
  assert_eq(subset_checked, 780)
  assert_eq(with_conflict + without_conflict, 3905)
  println(
    "exhaustive_3905: total=\{total_cases} subset_checked=\{subset_checked} with_conflict=\{with_conflict} without_conflict=\{without_conflict} same_commit=\{with_same_commit} cross_commit=\{with_cross_commit} mismatches=0",
  )
}

///|
test "120 deterministic extended cases with retractions, repeats, out-of-order, and mixed probes" {
  let mut extended_conflict : Int32 = 0
  let mut extended_clean : Int32 = 0

  for seed = 0; seed < 120; seed = seed + 1 {
    let n = 4 + seed % 5 // 4..8 commits
    let ids : Array[String] = []
    for i = 0; i < n; i = i + 1 {
      ids.push("c\{i}")
    }
    let seq = @version.Sequence::from_ids(ids).unwrap()
    let s = @session.Session::start(seq, attempt_limit=1 + seed % 3).unwrap()

    let mut state = seed * 1103515245 + 12345
    let steps = 5 + seed % 10
    for _step = 0; _step < steps; _step = _step + 1 {
      state = (state * 1103515245 + 12345) & 0x7fffffff
      let idx = state % n
      state = (state * 1103515245 + 12345) & 0x7fffffff
      let pkind = state % 7
      if pkind == 6 && s.observations().length() > 0 {
        let target = state % s.observations().length()
        if s.is_active(target) {
          let _ = s.retract(target)
        }
      } else {
        let probe = match pkind {
          0 => @engine.Passed
          1 => @engine.Failed
          2 => @engine.BuildFailed
          3 => @engine.TimedOut
          4 => @engine.Skipped
          _ => @engine.Undetermined
        }
        let _ = s.observe(idx, probe, may_retry=true).unwrap()
      }
    }

    let active = ref_active_observations(s)
    let ref_res = ref_enumerate_conflicts(n, active)
    let report = @analysis.analyze_session(s)
    // Re-running must be strictly identical (deterministic & read-only)
    assert_eq(report, @analysis.analyze_session(s))
    assert_eq(report.monotone_feasible, ref_res.feasible)
    assert_eq(
      report.conflicts.same_commit_observation_pairs,
      ref_res.same_pairs,
    )
    assert_eq(
      report.conflicts.cross_commit_observation_pairs,
      ref_res.cross_pairs,
    )
    if ref_res.feasible {
      extended_clean = extended_clean + 1
    } else {
      extended_conflict = extended_conflict + 1
      let pw = report.conflicts.primary_witness.unwrap()
      let (rfi, rpi, rfid, rpid) = ref_res.primary.unwrap()
      assert_eq(pw.failed.commit_index, rfi)
      assert_eq(pw.passed.commit_index, rpi)
      assert_eq(pw.failed.obs_id, rfid)
      assert_eq(pw.passed.obs_id, rpid)
    }
    let ref_segs = ref_transitions(n, active)
    assert_eq(report.transitions.length(), ref_segs.length())
  }

  assert_eq(extended_conflict + extended_clean, 120)
  println(
    "extended_120: total=120 with_conflict=\{extended_conflict} without_conflict=\{extended_clean} mismatches=0",
  )
}

///|
test "Chief Engineer Cases A through J match exact hand-calculated specifications" {
  // Case A: Same-commit repeated observations (v1: 2 Passed, 1 Failed)
  let seq3 = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let sa = @session.Session::start(seq3).unwrap()
  let _ = sa.observe(0, @engine.Passed).unwrap() // #0
  let _ = sa.observe(1, @engine.Passed).unwrap() // #1
  let _ = sa.observe(1, @engine.Failed, may_retry=true).unwrap() // #2
  let _ = sa.observe(1, @engine.Passed, may_retry=true).unwrap() // #3
  let _ = sa.observe(2, @engine.Failed).unwrap() // #4
  let ra = @analysis.analyze_session(sa)
  assert_eq(ra.distributions[1].active_observations, 3)
  assert_eq(ra.distributions[1].active_probes.passed, 2)
  assert_eq(ra.distributions[1].active_probes.failed, 1)
  assert_eq(ra.distributions[1].classification, @analysis.Mixed)
  assert_eq(ra.conflicts.same_commit_conflict_commits, 1)
  assert_eq(ra.conflicts.same_commit_observation_pairs, 2L)
  assert_eq(ra.conflicts.cross_commit_observation_pairs, 0L)
  let pwa = ra.conflicts.primary_witness.unwrap()
  assert_eq(pwa.kind, @analysis.SameCommitConflict)
  assert_eq(pwa.failed.obs_id, 2)
  assert_eq(pwa.passed.obs_id, 1)
  assert_eq(ra.suggestions[0].commit_id, "v1")
  assert_eq(ra.suggestions[0].priority, @analysis.P1SameCommitConflict)

  // Case B: Good->Bad->Good->Bad (v0..v5)
  let seq6 = @version.Sequence::from_ids(["v0", "v1", "v2", "v3", "v4", "v5"]).unwrap()
  let sb = @session.Session::start(seq6).unwrap()
  let _ = sb.observe(0, @engine.Passed).unwrap() // #0
  let _ = sb.observe(1, @engine.Passed).unwrap() // #1
  let _ = sb.observe(2, @engine.Failed).unwrap() // #2
  let _ = sb.observe(3, @engine.Failed).unwrap() // #3
  let _ = sb.observe(4, @engine.Passed).unwrap() // #4
  let _ = sb.observe(5, @engine.Failed).unwrap() // #5
  let rb = @analysis.analyze_session(sb)
  assert_eq(rb.transitions.length(), 3)
  assert_eq(rb.transitions[0].kind, @analysis.GoodToBad)
  assert_eq(
    (rb.transitions[0].candidate_lo, rb.transitions[0].candidate_hi),
    (2, 2),
  )
  assert_eq(rb.transitions[1].kind, @analysis.BadToGood)
  assert_eq(
    (rb.transitions[1].candidate_lo, rb.transitions[1].candidate_hi),
    (4, 4),
  )
  assert_eq(rb.transitions[2].kind, @analysis.GoodToBad)
  assert_eq(
    (rb.transitions[2].candidate_lo, rb.transitions[2].candidate_hi),
    (5, 5),
  )
  assert_eq(rb.conflicts.cross_commit_observation_pairs, 2L)
  let pwb = rb.conflicts.primary_witness.unwrap()
  assert_eq(pwb.failed.obs_id, 3)
  assert_eq(pwb.passed.obs_id, 4)

  // Case C: Evidence gap [1,3], [4,4], [5,5]
  let sc = @session.Session::start(seq6).unwrap()
  let _ = sc.observe(0, @engine.Passed).unwrap()
  let _ = sc.observe(3, @engine.Failed).unwrap()
  let _ = sc.observe(4, @engine.Passed).unwrap()
  let _ = sc.observe(5, @engine.Failed).unwrap()
  let rc = @analysis.analyze_session(sc)
  assert_eq(
    (rc.transitions[0].candidate_lo, rc.transitions[0].candidate_hi),
    (1, 3),
  )
  assert_eq(rc.transitions[0].has_evidence_gap, true)
  assert_eq(rc.transitions[0].gap_unobserved_count, 2)
  assert_eq(
    (rc.transitions[1].candidate_lo, rc.transitions[1].candidate_hi),
    (4, 4),
  )
  assert_eq(
    (rc.transitions[2].candidate_lo, rc.transitions[2].candidate_hi),
    (5, 5),
  )

  // Case D & Case J: Seal Case A, then retract #2 -> conflict disappears, seal catches drift
  let seal_a = @seal.create_seal(sa).unwrap()
  let ver_a = @seal.verify_session(
    seal_a,
    sa,
    expected_sha256=Some(seal_a.digests.seal_sha256),
  )
  assert_eq(ver_a.status, @seal.Verified)
  assert_eq(ra.conflicts.has_conflict, true) // Verified integrity != conflict-free!

  let _ = sa.retract(2).unwrap()
  let rd = @analysis.analyze_session(sa)
  assert_eq(rd.distributions[1].active_probes.passed, 2)
  assert_eq(rd.distributions[1].active_probes.failed, 0)
  assert_eq(rd.distributions[1].retracted_observations, 1)
  assert_eq(rd.monotone_feasible, true)
  assert_eq(rd.conflicts.has_conflict, false)
  let ver_after = @seal.verify_session(
    seal_a,
    sa,
    expected_sha256=Some(seal_a.digests.seal_sha256),
  )
  assert_eq(ver_after.status, @seal.ChangedOrMismatch)

  // Case E: Non-deterministic probes only in interior
  let se = @session.Session::start(seq6).unwrap()
  let _ = se.observe(0, @engine.Passed).unwrap()
  let _ = se.observe(1, @engine.BuildFailed).unwrap()
  let _ = se.observe(2, @engine.TimedOut).unwrap()
  let _ = se.observe(3, @engine.Skipped).unwrap()
  let _ = se.observe(4, @engine.Undetermined).unwrap()
  let _ = se.observe(5, @engine.Failed).unwrap()
  let re = @analysis.analyze_session(se)
  assert_eq(re.monotone_feasible, true)
  assert_eq(re.conflicts.has_conflict, false)
  assert_eq(re.distributions[1].active_probes.build_failed, 1)
  assert_eq(re.distributions[2].active_probes.timed_out, 1)
  assert_eq(re.distributions[3].active_probes.skipped, 1)
  assert_eq(re.distributions[4].active_probes.undetermined, 1)

  // Case F: Multiple conflicts (same-commit + cross-commit = 3 pairs total)
  let seq5 = @version.Sequence::from_ids(["v0", "v1", "v2", "v3", "v4"]).unwrap()
  let sf = @session.Session::start(seq5).unwrap()
  let _ = sf.observe(0, @engine.Passed).unwrap() // #0
  let _ = sf.observe(1, @engine.Failed).unwrap() // #1
  let _ = sf.observe(1, @engine.Passed, may_retry=true).unwrap() // #2
  let _ = sf.observe(2, @engine.Failed).unwrap() // #3
  let _ = sf.observe(3, @engine.Passed).unwrap() // #4
  let _ = sf.observe(4, @engine.Failed).unwrap() // #5
  let rf = @analysis.analyze_session(sf)
  assert_eq(rf.conflicts.same_commit_observation_pairs, 1L)
  assert_eq(rf.conflicts.cross_commit_observation_pairs, 2L)
  assert_eq(rf.conflicts.total_observation_pairs, 3L)
  let pwf = rf.conflicts.primary_witness.unwrap()
  assert_eq(pwf.failed.obs_id, 1)
  assert_eq(pwf.passed.obs_id, 2)
  assert_eq(rf.suggestions[0].commit_id, "v1")

  // Case G: Clean monotone control
  let seq4 = @version.Sequence::from_ids(["v0", "v1", "v2", "v3"]).unwrap()
  let sg = @session.Session::start(seq4).unwrap()
  let _ = sg.observe(0, @engine.Passed).unwrap()
  let _ = sg.observe(1, @engine.Passed).unwrap()
  let _ = sg.observe(2, @engine.Failed).unwrap()
  let _ = sg.observe(3, @engine.Failed).unwrap()
  let rg = @analysis.analyze_session(sg)
  assert_eq(rg.monotone_feasible, true)
  assert_eq(rg.conflicts.has_conflict, false)
  assert_eq(rg.engine_outcome_kind, "located")
  assert_eq(rg.suggestions.length(), 0)

  // Case H: All Good, All Bad, All Unobserved
  let sh_good = @session.Session::start(seq3).unwrap()
  let _ = sh_good.observe(0, @engine.Passed).unwrap()
  let _ = sh_good.observe(1, @engine.Passed).unwrap()
  let rh_good = @analysis.analyze_session(sh_good)
  assert_eq(rh_good.monotone_feasible, true)
  assert_eq(rh_good.has_sufficient_endpoints, false)

  let sh_bad = @session.Session::start(seq3).unwrap()
  let _ = sh_bad.observe(1, @engine.Failed).unwrap()
  let rh_bad = @analysis.analyze_session(sh_bad)
  assert_eq(rh_bad.monotone_feasible, true)
  assert_eq(rh_bad.has_sufficient_endpoints, false)

  let sh_empty = @session.Session::start(seq3).unwrap()
  let rh_empty = @analysis.analyze_session(sh_empty)
  assert_eq(rh_empty.monotone_feasible, true)
  assert_eq(rh_empty.has_sufficient_endpoints, false)

  // Case I: Out-of-order insertion of Case B preserves distributions, transitions, pair counts, and real obs IDs
  let si = @session.Session::start(seq6).unwrap()
  let _ = si.observe(5, @engine.Failed).unwrap() // #0
  let _ = si.observe(4, @engine.Passed).unwrap() // #1
  let _ = si.observe(3, @engine.Failed).unwrap() // #2
  let _ = si.observe(2, @engine.Failed).unwrap() // #3
  let _ = si.observe(1, @engine.Passed).unwrap() // #4
  let _ = si.observe(0, @engine.Passed).unwrap() // #5
  let ri = @analysis.analyze_session(si)
  assert_eq(ri.transitions.length(), rb.transitions.length())
  assert_eq(
    ri.conflicts.cross_commit_observation_pairs,
    rb.conflicts.cross_commit_observation_pairs,
  )
  // Real insertion obs IDs are preserved (not forged to match Case B!)
  assert_eq(ri.conflicts.primary_witness.unwrap().failed.obs_id, 2)
  assert_eq(ri.conflicts.primary_witness.unwrap().passed.obs_id, 1)

  // Phase 2 canonical seal digest invariance check (Case A baseline from Phase 2)
  let p2_base = @session.Session::start(seq3).unwrap()
  let _ = p2_base.observe(0, @engine.Passed).unwrap()
  let _ = p2_base.observe(2, @engine.Failed).unwrap()
  let _ = p2_base.observe(1, @engine.Passed).unwrap()
  let _ = @analysis.analyze_session(p2_base)
  assert_eq(
    @seal.create_seal(p2_base).unwrap().digests.seal_sha256,
    "83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090",
  )
}

///|
test "10000-observation stress test computes exact 25000000 pairs with bounded witness list" {
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let s = @session.Session::start(
    seq,
    limits=@engine.Limits::new(10000, 1000000),
    attempt_limit=1,
  ).unwrap()
  for _i = 0; _i < 5000; _i = _i + 1 {
    let _ = s.observe(1, @engine.Passed, may_retry=true).unwrap()
  }
  for _i = 0; _i < 5000; _i = _i + 1 {
    let _ = s.observe(1, @engine.Failed, may_retry=true).unwrap()
  }
  let report = @analysis.analyze_session(s)
  assert_eq(report.active_observations, 10000)
  assert_eq(report.conflicts.same_commit_conflict_commits, 1)
  assert_eq(report.conflicts.same_commit_observation_pairs, 25000000L)
  assert_eq(report.conflicts.cross_commit_observation_pairs, 0L)
  assert_eq(report.conflicts.total_observation_pairs, 25000000L)
  assert_eq(report.conflicts.count_overflowed, false)
  assert_eq(report.conflicts.witnesses_truncated, true)
  assert_eq(report.conflicts.same_commit_witnesses.length(), 1)
  let pw = report.conflicts.primary_witness.unwrap()
  assert_eq(pw.failed.obs_id, 5000)
  assert_eq(pw.passed.obs_id, 0)
  assert_eq(pw.minimal_cardinality, 2)
}

///|
test "analysis JSON and Markdown never leak Observation.note and safely escape special IDs" {
  let seq = @version.Sequence::from_ids(["v0", "v|1", "<b>x</b>", "==v2=="]).unwrap()
  let s = @session.Session::start(seq).unwrap()
  let _ = s.observe(0, @engine.Passed, note="TOP_SECRET_NOTE_TEXT").unwrap()
  let _ = s.observe(1, @engine.Failed, note="ANOTHER_SECRET").unwrap()
  let _ = s
    .observe(1, @engine.Passed, may_retry=true, note="中文私密备注")
    .unwrap()
  let report = @analysis.analyze_session(s)
  let json = @analysis.analysis_report_json(report)
  let md = @analysis.analysis_report_markdown(report)
  assert_true(!json.contains("TOP_SECRET_NOTE_TEXT"))
  assert_true(!json.contains("ANOTHER_SECRET"))
  assert_true(!json.contains("中文私密备注"))
  assert_true(!md.contains("TOP_SECRET_NOTE_TEXT"))
  assert_true(!md.contains("ANOTHER_SECRET"))
  assert_true(!md.contains("中文私密备注"))
  // Special IDs safely encoded in Markdown and raw in JSON
  assert_true(md.contains("v&#124;1"))
  assert_true(md.contains("&#60;b&#62;x&#60;&#47;b&#62;"))
  assert_true(md.contains("&#61;&#61;v2&#61;&#61;"))
  assert_true(json.contains("\"commit_id\":\"v|1\""))
  assert_true(json.contains("\"commit_id\":\"<b>x</b>\""))
}
