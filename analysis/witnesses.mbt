///| Minimal conflict witness localization and O(n) exact pair counting.
///
/// Monotone single-boundary model:
///   There exists `b in [0, n]` such that every active `Good(j)` has `j < b`
///   and every active `Bad(i)` has `i >= b`.
///
/// Minimal unsatisfiable witness proof:
///   1. Every single active observation is satisfiable (`b = j + 1` for Good(j),
///      `b = i` for Bad(i)).
///   2. Whenever no boundary `b` satisfies all active Good/Bad observations,
///      there exist active `Failed` at `i` and active `Passed` at `j` with
///      `i <= j`.
///   3. `{Failed(i), Passed(j)}` is unsatisfiable (requires `b <= i` and
///      `b >= j + 1`, impossible since `i <= j`), while removing either element
///      leaves a satisfiable 1-element set. Hence minimal cardinality is 2.
///
/// Deterministic primary witness ordering:
///   1. `SameCommitConflict` (`i == j`) before `CrossCommitInversion` (`i < j`)
///   2. Smaller commit distance (`j - i`)
///   3. Smaller Failed commit index `i`
///   4. Smaller Passed commit index `j`
///   5. Smaller Failed observation ID
///   6. Smaller Passed observation ID

///|
const INT64_MAX_SAFE : Int64 = 9223372036854775807L

///|
fn checked_add_i64(a : Int64, b : Int64, overflow : Ref[Bool]) -> Int64 {
  if b > INT64_MAX_SAFE - a {
    overflow.val = true
    INT64_MAX_SAFE
  } else {
    a + b
  }
}

///|
fn checked_mul_i64(a : Int64, b : Int64, overflow : Ref[Bool]) -> Int64 {
  if a == 0L || b == 0L {
    0L
  } else if a > INT64_MAX_SAFE / b {
    overflow.val = true
    INT64_MAX_SAFE
  } else {
    a * b
  }
}

///|
fn make_witness(
  kind : ConflictKind,
  ids : Array[String],
  failed_slot : ObsSlot,
  passed_slot : ObsSlot,
) -> ConflictWitness {
  let fi = failed_slot.commit_index
  let pi = passed_slot.commit_index
  let dist = pi - fi
  let explanation = match kind {
    SameCommitConflict =>
      "commit \{ids[fi]} (index \{fi}) has both active Failed #\{failed_slot.obs_id} (requires boundary <= \{fi}) and active Passed #\{passed_slot.obs_id} (requires boundary >= \{pi + 1}); no single boundary satisfies both"
    CrossCommitInversion =>
      "active Failed #\{failed_slot.obs_id} at \{ids[fi]} (index \{fi}, requires boundary <= \{fi}) precedes active Passed #\{passed_slot.obs_id} at \{ids[pi]} (index \{pi}, requires boundary >= \{pi + 1}); no single boundary satisfies both"
  }
  {
    kind,
    minimal_cardinality: 2,
    failed: {
      obs_id: failed_slot.obs_id,
      event_pos: failed_slot.event_pos,
      commit_index: fi,
      commit_id: ids[fi],
      probe: failed_slot.probe,
    },
    passed: {
      obs_id: passed_slot.obs_id,
      event_pos: passed_slot.event_pos,
      commit_index: pi,
      commit_id: ids[pi],
      probe: passed_slot.probe,
    },
    commit_distance: dist,
    explanation,
  }
}

///|
fn compute_conflicts(
  ids : Array[String],
  state : DistState,
  witness_limit : Int32,
) -> ConflictSummary {
  let n = ids.length()
  let limit = if witness_limit < 1 { 1 } else { witness_limit }
  let overflow = Ref(false)

  let mut same_commits : Int32 = 0
  let mut same_obs_pairs : Int64 = 0L
  let mut cross_commit_pairs : Int64 = 0L
  let mut cross_obs_pairs : Int64 = 0L
  let mut prefix_failed_commits : Int64 = 0L
  let mut prefix_failed_obs : Int64 = 0L

  let failed_commits : Array[Int32] = []
  let passed_commits : Array[Int32] = []
  let same_witnesses : Array[ConflictWitness] = []
  let mut exact_min_cross : (Int32, Int32, Int32)? = None // (dist, fi, pi)
  let mut last_failed_idx : Int32 = -1

  // Single O(n) pass for exact checked counts, same-commit witnesses, and
  // exact global minimum cross-commit witness (via last_failed_idx).
  for i = 0; i < n; i = i + 1 {
    let f_slots = state.active_failed_slots[i]
    let p_slots = state.active_passed_slots[i]
    let fc = f_slots.length().to_int64()
    let pc = p_slots.length().to_int64()

    if pc > 0L && prefix_failed_obs > 0L {
      cross_commit_pairs = checked_add_i64(
        cross_commit_pairs, prefix_failed_commits, overflow,
      )
      let added = checked_mul_i64(prefix_failed_obs, pc, overflow)
      cross_obs_pairs = checked_add_i64(cross_obs_pairs, added, overflow)
      if last_failed_idx >= 0 {
        let dist = i - last_failed_idx
        match exact_min_cross {
          None => exact_min_cross = Some((dist, last_failed_idx, i))
          Some((bd, bfi, bpi)) =>
            if dist < bd ||
              (
                dist == bd &&
                (last_failed_idx < bfi || (last_failed_idx == bfi && i < bpi))
              ) {
              exact_min_cross = Some((dist, last_failed_idx, i))
            }
        }
      }
    }

    if fc > 0L && pc > 0L {
      same_commits = same_commits + 1
      let pairs_here = checked_mul_i64(fc, pc, overflow)
      same_obs_pairs = checked_add_i64(same_obs_pairs, pairs_here, overflow)
      if same_witnesses.length() < limit {
        same_witnesses.push(
          make_witness(SameCommitConflict, ids, f_slots[0], p_slots[0]),
        )
      }
    }

    if fc > 0L {
      failed_commits.push(i)
      last_failed_idx = i
      prefix_failed_commits = prefix_failed_commits + 1L
      prefix_failed_obs = checked_add_i64(prefix_failed_obs, fc, overflow)
    }
    if pc > 0L {
      passed_commits.push(i)
    }
  }

  let total_obs_pairs = checked_add_i64(
    same_obs_pairs, cross_obs_pairs, overflow,
  )
  let has_conflict = same_obs_pairs > 0L || cross_obs_pairs > 0L

  // Collect representative cross-commit witnesses in exact tie-breaker order:
  // increasing distance (j - i), then increasing i, then min failed obs_id,
  // then min passed obs_id. Bounded by `limit` and a step cap so large
  // sequences never run unbounded O(n^2).
  let cross_witnesses : Array[ConflictWitness] = []
  let mut cross_scan_truncated = false
  if cross_obs_pairs > 0L && cross_witnesses.length() < limit {
    // Collect candidate (dist, fi, pi) pairs via sparse commit indices.
    // For sparse/small sets or up to a bounded scan budget, find the smallest
    // distances cleanly without allocating all observation pairs.
    let mut best_collected : Array[(Int32, Int32, Int32)] = []
    let mut scan_steps : Int32 = 0
    let max_scan_steps : Int32 = 200000
    let mut done_scan = false
    for fi_idx = 0
        fi_idx < failed_commits.length() && !done_scan
        fi_idx = fi_idx + 1 {
      let fi = failed_commits[fi_idx]
      // Binary search first passed_commits entry > fi
      let mut lo : Int32 = 0
      let mut hi : Int32 = passed_commits.length()
      while lo < hi {
        let mid = lo + (hi - lo) / 2
        if passed_commits[mid] <= fi {
          lo = mid + 1
        } else {
          hi = mid
        }
      }
      for pi_idx = lo; pi_idx < passed_commits.length(); pi_idx = pi_idx + 1 {
        scan_steps = scan_steps + 1
        if scan_steps > max_scan_steps {
          cross_scan_truncated = true
          done_scan = true
          break
        }
        let pi = passed_commits[pi_idx]
        let dist = pi - fi
        // Keep only the top `limit` smallest (dist, fi, pi) tuples
        if best_collected.length() < limit {
          best_collected.push((dist, fi, pi))
        } else {
          // Find current worst in best_collected
          let mut worst_idx : Int32 = 0
          for k = 1; k < best_collected.length(); k = k + 1 {
            let (wd, wf, wp) = best_collected[worst_idx]
            let (kd, kf, kp) = best_collected[k]
            if kd > wd || (kd == wd && (kf > wf || (kf == wf && kp > wp))) {
              worst_idx = k
            }
          }
          let (wd, wf, wp) = best_collected[worst_idx]
          if dist < wd || (dist == wd && (fi < wf || (fi == wf && pi < wp))) {
            best_collected[worst_idx] = (dist, fi, pi)
          } else {
            // Since `passed_commits` is sorted ascending, further `pi` for this
            // `fi` only have larger `dist`, so we can break early!
            break
          }
        }
      }
    }
    // Insertion sort `best_collected` (length <= limit) by (dist, fi, pi)
    for a = 1; a < best_collected.length(); a = a + 1 {
      let key = best_collected[a]
      let (kd, kf, kp) = key
      let mut b = a - 1
      while b >= 0 {
        let (bd, bf, bp) = best_collected[b]
        let greater = bd > kd ||
          (bd == kd && (bf > kf || (bf == kf && bp > kp)))
        if greater {
          best_collected[b + 1] = best_collected[b]
          b = b - 1
        } else {
          break
        }
      }
      best_collected[b + 1] = key
    }
    for entry in best_collected {
      let (_, fi, pi) = entry
      cross_witnesses.push(
        make_witness(
          CrossCommitInversion,
          ids,
          state.active_failed_slots[fi][0],
          state.active_passed_slots[pi][0],
        ),
      )
    }
    best_collected = []
  }

  // Exact global primary witness comes from O(n) scan (unaffected by
  // witness_limit or cross_scan_truncated).
  let primary_witness : ConflictWitness? = if same_witnesses.length() > 0 {
    Some(same_witnesses[0])
  } else {
    match exact_min_cross {
      Some((_, fi, pi)) =>
        Some(
          make_witness(
            CrossCommitInversion,
            ids,
            state.active_failed_slots[fi][0],
            state.active_passed_slots[pi][0],
          ),
        )
      None => None
    }
  }

  let returned_total = same_witnesses.length().to_int64() +
    cross_witnesses.length().to_int64()
  let witnesses_truncated = cross_scan_truncated ||
    returned_total < total_obs_pairs

  {
    monotone_feasible: !has_conflict,
    has_conflict,
    same_commit_conflict_commits: same_commits,
    cross_commit_conflict_pairs: cross_commit_pairs,
    same_commit_observation_pairs: same_obs_pairs,
    cross_commit_observation_pairs: cross_obs_pairs,
    total_observation_pairs: total_obs_pairs,
    count_overflowed: overflow.val,
    primary_witness,
    same_commit_witnesses: same_witnesses,
    cross_commit_witnesses: cross_witnesses,
    witnesses_truncated,
    witness_scan_incomplete: cross_scan_truncated,
  }
}
