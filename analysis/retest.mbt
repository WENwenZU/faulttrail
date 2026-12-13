///| Deterministic retest and manual-review suggestions.
///
/// Separate from `Engine::outcome`'s `NeedObservation` (`next`):
///   P1: commits with direct same-commit Passed + Failed conflicts (manual review).
///   P2: commits participating in cross-commit Bad -> Good inversions, computed
///       in O(n) directly from full active evidence distributions (independent of
///       `witness_limit`), ordered by closest inversion distance then commit index.
///   P3: widest observed transition interval with an eligible unobserved or
///       inconclusive midpoint; respects per-commit `attempt_limit`, per-commit
///       `retry_forbidden` (`may_retry == false`), session `max_observations`
///       (counted over all historical records, matching `Engine`), and
///       `Engine::outcome() == Budget`.
///
/// Each commit appears at most once; secondary reasons merge onto its entry.

///|
fn push_unique_str(items : Array[String], value : String) -> Unit {
  for existing in items {
    if existing == value {
      return
    }
  }
  items.push(value)
}

///|
fn push_unique_int(items : Array[Int32], value : Int32) -> Unit {
  for existing in items {
    if existing == value {
      return
    }
  }
  items.push(value)
}

///|
fn find_suggestion_index(
  suggestions : Array[RetestSuggestion],
  commit_index : Int32,
) -> Int32? {
  for i = 0; i < suggestions.length(); i = i + 1 {
    if suggestions[i].commit_index == commit_index {
      return Some(i)
    }
  }
  None
}

///|
fn abs_i32(x : Int32) -> Int32 {
  if x < 0 {
    -x
  } else {
    x
  }
}

///|
priv struct P2Endpoint {
  min_dist : Int32
  commit_index : Int32
  partner_index : Int32
  failed_obs_id : Int32
  passed_obs_id : Int32
  is_failed_side : Bool
}

///|
/// Compute all cross-commit Bad -> Good inversion endpoints in O(n) without
/// depending on the bounded `cross_commit_witnesses` display list.
///
/// For any Failed commit `i`, its closest Passing partner `j > i` is the first
/// Passing commit strictly after `i` (`next_passed[i]`).
/// For any Passed commit `j`, its closest Failing partner `i < j` is the last
/// Failing commit strictly before `j` (`prev_failed[j]`).
fn collect_p2_endpoints(
  distributions : Array[CommitDistribution],
) -> Array[P2Endpoint] {
  let n = distributions.length()
  let prev_failed : Array[Int32] = Array::make(n, -1)
  let next_passed : Array[Int32] = Array::make(n, -1)

  let mut last_f : Int32 = -1
  for i = 0; i < n; i = i + 1 {
    prev_failed[i] = last_f
    if distributions[i].active_probes.failed > 0 {
      last_f = i
    }
  }

  let mut first_p : Int32 = -1
  for rev = 0; rev < n; rev = rev + 1 {
    let i = n - 1 - rev
    next_passed[i] = first_p
    if distributions[i].active_probes.passed > 0 {
      first_p = i
    }
  }

  let endpoints : Array[P2Endpoint] = []
  for i = 0; i < n; i = i + 1 {
    let d = distributions[i]
    let has_f = d.active_probes.failed > 0
    let has_p = d.active_probes.passed > 0

    let cand_f : P2Endpoint? = if has_f && next_passed[i] >= 0 {
      let pj = next_passed[i]
      Some({
        min_dist: pj - i,
        commit_index: i,
        partner_index: pj,
        failed_obs_id: d.active_failed_ids[0],
        passed_obs_id: distributions[pj].active_passed_ids[0],
        is_failed_side: true,
      })
    } else {
      None
    }
    let cand_p : P2Endpoint? = if has_p && prev_failed[i] >= 0 {
      let fi = prev_failed[i]
      Some({
        min_dist: i - fi,
        commit_index: i,
        partner_index: fi,
        failed_obs_id: distributions[fi].active_failed_ids[0],
        passed_obs_id: d.active_passed_ids[0],
        is_failed_side: false,
      })
    } else {
      None
    }

    match (cand_f, cand_p) {
      (Some(cf), Some(cp)) =>
        if cf.min_dist <= cp.min_dist {
          endpoints.push(cf)
        } else {
          endpoints.push(cp)
        }
      (Some(cf), None) => endpoints.push(cf)
      (None, Some(cp)) => endpoints.push(cp)
      (None, None) => ()
    }
  }

  // Deterministic insertion sort by (min_dist asc, commit_index asc, failed_obs_id asc, passed_obs_id asc)
  for a = 1; a < endpoints.length(); a = a + 1 {
    let key = endpoints[a]
    let mut b = a - 1
    while b >= 0 {
      let cur = endpoints[b]
      let greater = cur.min_dist > key.min_dist ||
        (
          cur.min_dist == key.min_dist &&
          (
            cur.commit_index > key.commit_index ||
            (
              cur.commit_index == key.commit_index &&
              (
                cur.failed_obs_id > key.failed_obs_id ||
                (
                  cur.failed_obs_id == key.failed_obs_id &&
                  cur.passed_obs_id > key.passed_obs_id
                )
              )
            )
          )
        )
      if greater {
        endpoints[b + 1] = cur
        b = b - 1
      } else {
        break
      }
    }
    endpoints[b + 1] = key
  }
  endpoints
}

///|
fn build_retest_suggestions(
  distributions : Array[CommitDistribution],
  transitions : Array[TransitionSegment],
  attempt_limit : Int32,
  observation_budget_exhausted : Bool,
  step_budget_exhausted : Bool,
  suggestion_limit : Int32,
) -> (Array[RetestSuggestion], Bool) {
  let limit = if suggestion_limit < 1 { 1 } else { suggestion_limit }
  let raw : Array[RetestSuggestion] = []
  let mut truncated = false

  let add_or_merge = fn(
    priority : RetestPriority,
    commit_index : Int32,
    reason_codes : Array[String],
    explanation : String,
    obs_ids : Array[Int32],
    related_span : @engine.Span?,
    engine_auto_testable : Bool,
    retest_guidance : String,
  ) -> Unit {
    match find_suggestion_index(raw, commit_index) {
      Some(pos) => {
        let cur = raw[pos]
        for rc in reason_codes {
          push_unique_str(cur.reason_codes, rc)
        }
        for oid in obs_ids {
          push_unique_int(cur.related_obs_ids, oid)
        }
      }
      None =>
        if raw.length() < limit {
          let dist = distributions[commit_index]
          let reasons : Array[String] = []
          for rc in reason_codes {
            push_unique_str(reasons, rc)
          }
          let oids : Array[Int32] = []
          for oid in obs_ids {
            push_unique_int(oids, oid)
          }
          raw.push({
            rank: raw.length() + 1,
            priority,
            commit_index,
            commit_id: dist.commit_id,
            reason_codes: reasons,
            explanation,
            related_obs_ids: oids,
            related_span,
            active_observation_count: dist.active_observations,
            engine_auto_testable,
            retest_guidance,
          })
        } else {
          truncated = true
        }
    }
  }

  // P1: Same-commit direct conflicts (ordered by commit_index ascending)
  for d in distributions {
    if d.has_direct_conflict {
      let oids : Array[Int32] = []
      if d.active_failed_ids.length() > 0 {
        oids.push(d.active_failed_ids[0])
      }
      if d.active_passed_ids.length() > 0 {
        oids.push(d.active_passed_ids[0])
      }
      let reasons : Array[String] = ["SAME_COMMIT_DIRECT_CONFLICT"]
      if observation_budget_exhausted {
        reasons.push("OBSERVATION_BUDGET_EXHAUSTED")
      }
      if step_budget_exhausted {
        reasons.push("ENGINE_STEP_BUDGET_EXHAUSTED")
      }
      add_or_merge(
        P1SameCommitConflict,
        d.commit_index,
        reasons,
        "commit \{d.commit_id} (index \{d.commit_index}) has \{d.active_probes.passed} active Passed and \{d.active_probes.failed} active Failed observations; manual re-run/review recommended",
        oids,
        None,
        false,
        "manual_review_required",
      )
    }
  }

  // P2: All cross-commit Bad -> Good inversion endpoints (O(n), independent of witness_limit)
  let p2_endpoints = collect_p2_endpoints(distributions)
  for ep in p2_endpoints {
    let d = distributions[ep.commit_index]
    let partner = distributions[ep.partner_index]
    let (lo, hi) = if ep.commit_index < ep.partner_index {
      (ep.commit_index, ep.partner_index)
    } else {
      (ep.partner_index, ep.commit_index)
    }
    let span : @engine.Span = { lo, hi, }
    let reasons : Array[String] = if ep.is_failed_side {
      ["INVERSION_FAILED_ENDPOINT"]
    } else {
      ["INVERSION_PASSED_ENDPOINT"]
    }
    if observation_budget_exhausted {
      reasons.push("OBSERVATION_BUDGET_EXHAUSTED")
    }
    if step_budget_exhausted {
      reasons.push("ENGINE_STEP_BUDGET_EXHAUSTED")
    }
    let explanation = if ep.is_failed_side {
      "commit \{d.commit_id} (index \{ep.commit_index}) recorded Failed #\{ep.failed_obs_id} before Passed #\{ep.passed_obs_id} at \{partner.commit_id} (distance \{ep.min_dist}); manual review recommended"
    } else {
      "commit \{d.commit_id} (index \{ep.commit_index}) recorded Passed #\{ep.passed_obs_id} after Failed #\{ep.failed_obs_id} at \{partner.commit_id} (distance \{ep.min_dist}); manual review recommended"
    }
    add_or_merge(
      P2InversionBoundary,
      ep.commit_index,
      reasons,
      explanation,
      [ep.failed_obs_id, ep.passed_obs_id],
      Some(span),
      false,
      "manual_review_required",
    )
  }

  // P3: Widest transition intervals with unobserved/inconclusive candidate midpoints
  let sorted_transitions : Array[TransitionSegment] = []
  for seg in transitions {
    if seg.candidate_lo < seg.candidate_hi {
      sorted_transitions.push(seg)
    }
  }
  for a = 1; a < sorted_transitions.length(); a = a + 1 {
    let key = sorted_transitions[a]
    let kw = key.candidate_hi - key.candidate_lo
    let mut b = a - 1
    while b >= 0 {
      let bw = sorted_transitions[b].candidate_hi -
        sorted_transitions[b].candidate_lo
      let move_right = bw < kw ||
        (bw == kw && sorted_transitions[b].candidate_lo > key.candidate_lo)
      if move_right {
        sorted_transitions[b + 1] = sorted_transitions[b]
        b = b - 1
      } else {
        break
      }
    }
    sorted_transitions[b + 1] = key
  }

  let global_blocked = observation_budget_exhausted || step_budget_exhausted

  for seg in sorted_transitions {
    let mid2 = seg.candidate_lo + seg.candidate_hi
    let mut best_eligible : Int32 = -1
    let mut best_eligible_dist : Int32 = 2147483647
    let mut best_blocked : Int32 = -1
    let mut best_blocked_dist : Int32 = 2147483647

    for k = seg.candidate_lo; k <= seg.candidate_hi; k = k + 1 {
      let d = distributions[k]
      match d.classification {
        Unobserved | InconclusiveOnly => {
          let dist_center = abs_i32(2 * k - mid2)
          let commit_eligible = d.active_observations < attempt_limit &&
            !d.retry_forbidden
          if commit_eligible {
            if dist_center < best_eligible_dist ||
              (
                dist_center == best_eligible_dist &&
                (best_eligible < 0 || k < best_eligible)
              ) {
              best_eligible = k
              best_eligible_dist = dist_center
            }
          } else if dist_center < best_blocked_dist ||
            (
              dist_center == best_blocked_dist &&
              (best_blocked < 0 || k < best_blocked)
            ) {
            best_blocked = k
            best_blocked_dist = dist_center
          }
        }
        GoodOnly | BadOnly | Mixed => ()
      }
    }

    let span : @engine.Span = { lo: seg.candidate_lo, hi: seg.candidate_hi, }
    if best_eligible >= 0 {
      let d = distributions[best_eligible]
      let reasons : Array[String] = ["TRANSITION_GAP_MIDPOINT"]
      if observation_budget_exhausted {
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
      let explanation = if auto_ok {
        "commit \{d.commit_id} (index \{best_eligible}) is the closest testable midpoint in \{seg.kind.code()} candidate span \{seg.candidate_lo}..\{seg.candidate_hi}"
      } else if step_budget_exhausted {
        "commit \{d.commit_id} (index \{best_eligible}) is the closest midpoint in \{seg.kind.code()} span \{seg.candidate_lo}..\{seg.candidate_hi}, but engine step budget is exhausted; manual review or higher max_steps required"
      } else {
        "commit \{d.commit_id} (index \{best_eligible}) is the closest midpoint in \{seg.kind.code()} span \{seg.candidate_lo}..\{seg.candidate_hi}, but session observation budget is exhausted; manual review or higher max_observations required"
      }
      add_or_merge(
        P3TransitionGap,
        best_eligible,
        reasons,
        explanation,
        [],
        Some(span),
        auto_ok,
        guidance,
      )
    } else if best_blocked >= 0 {
      let d = distributions[best_blocked]
      let reasons : Array[String] = []
      if d.retry_forbidden {
        reasons.push("RETRY_FORBIDDEN_BY_OBSERVATION")
      }
      if d.active_observations >= attempt_limit {
        reasons.push("ATTEMPT_LIMIT_REACHED")
      }
      if observation_budget_exhausted {
        reasons.push("OBSERVATION_BUDGET_EXHAUSTED")
      }
      if step_budget_exhausted {
        reasons.push("ENGINE_STEP_BUDGET_EXHAUSTED")
      }
      let guidance = if d.retry_forbidden {
        "blocked_by_retry_forbidden"
      } else if d.active_observations >= attempt_limit {
        "blocked_by_attempt_limit"
      } else {
        "manual_review_required"
      }
      let explanation = if d.retry_forbidden {
        "commit \{d.commit_id} (index \{best_blocked}) in \{seg.kind.code()} span \{seg.candidate_lo}..\{seg.candidate_hi} has an active non-conclusive observation with may_retry=false; manual review required"
      } else {
        "commit \{d.commit_id} (index \{best_blocked}) in \{seg.kind.code()} span \{seg.candidate_lo}..\{seg.candidate_hi} has only inconclusive observations and reached attempt_limit=\{attempt_limit}; manual retry required"
      }
      add_or_merge(
        P3TransitionGap,
        best_blocked,
        reasons,
        explanation,
        [],
        Some(span),
        false,
        guidance,
      )
    }
  }

  (raw, truncated)
}
