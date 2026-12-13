///| Deterministic retest and manual-review suggestions.
///
/// Separate from `Engine::outcome`'s `NeedObservation` (`next`):
///   P1: commits with direct same-commit Passed + Failed conflicts (manual review).
///   P2: endpoints of cross-commit Bad -> Good inversions, closest distance first (manual review).
///   P3: widest observed transition interval with an unobserved/inconclusive midpoint.
///
/// Each commit appears at most once; secondary reasons merge onto its entry.
/// Suggestions never auto-execute tests, never bypass `attempt_limit`, and
/// never modify the session.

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
fn build_retest_suggestions(
  distributions : Array[CommitDistribution],
  transitions : Array[TransitionSegment],
  conflicts : ConflictSummary,
  attempt_limit : Int32,
  suggestion_limit : Int32,
) -> (Array[RetestSuggestion], Bool) {
  let limit = if suggestion_limit < 1 { 1 } else { suggestion_limit }
  let raw : Array[RetestSuggestion] = []
  let mut truncated = false

  // Helper to add or merge a suggestion for `commit_index`
  let add_or_merge = fn(
    priority : RetestPriority,
    commit_index : Int32,
    reason_code : String,
    explanation : String,
    obs_ids : Array[Int32],
    related_span : @engine.Span?,
    engine_auto_testable : Bool,
    retest_guidance : String,
  ) -> Unit {
    match find_suggestion_index(raw, commit_index) {
      Some(pos) => {
        let cur = raw[pos]
        push_unique_str(cur.reason_codes, reason_code)
        for oid in obs_ids {
          push_unique_int(cur.related_obs_ids, oid)
        }
      }
      None =>
        if raw.length() < limit {
          let dist = distributions[commit_index]
          let reasons : Array[String] = [reason_code]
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
      add_or_merge(
        P1SameCommitConflict,
        d.commit_index,
        "SAME_COMMIT_DIRECT_CONFLICT",
        "commit \{d.commit_id} (index \{d.commit_index}) has \{d.active_probes.passed} active Passed and \{d.active_probes.failed} active Failed observations; manual re-run/review recommended",
        oids,
        None,
        false,
        "manual_review_required",
      )
    }
  }

  // P2: Cross-commit Bad -> Good inversion endpoints (closest witness pairs first)
  for w in conflicts.cross_commit_witnesses {
    let span : @engine.Span = {
      lo: w.failed.commit_index,
      hi: w.passed.commit_index,
    }
    add_or_merge(
      P2InversionBoundary,
      w.failed.commit_index,
      "INVERSION_FAILED_ENDPOINT",
      "commit \{w.failed.commit_id} (index \{w.failed.commit_index}) recorded Failed #\{w.failed.obs_id} before Passed #\{w.passed.obs_id} at \{w.passed.commit_id} (distance \{w.commit_distance}); manual review recommended",
      [w.failed.obs_id, w.passed.obs_id],
      Some(span),
      false,
      "manual_review_required",
    )
    add_or_merge(
      P2InversionBoundary,
      w.passed.commit_index,
      "INVERSION_PASSED_ENDPOINT",
      "commit \{w.passed.commit_id} (index \{w.passed.commit_index}) recorded Passed #\{w.passed.obs_id} after Failed #\{w.failed.obs_id} at \{w.failed.commit_id} (distance \{w.commit_distance}); manual review recommended",
      [w.failed.obs_id, w.passed.obs_id],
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
  // Insertion sort by width descending, then candidate_lo ascending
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

  for seg in sorted_transitions {
    let mid2 = seg.candidate_lo + seg.candidate_hi
    let mut best_auto : Int32 = -1
    let mut best_auto_dist : Int32 = 2147483647
    let mut best_blocked : Int32 = -1
    let mut best_blocked_dist : Int32 = 2147483647

    for k = seg.candidate_lo; k <= seg.candidate_hi; k = k + 1 {
      let d = distributions[k]
      match d.classification {
        Unobserved | InconclusiveOnly => {
          let dist_center = abs_i32(2 * k - mid2)
          if d.active_observations < attempt_limit {
            if dist_center < best_auto_dist ||
              (
                dist_center == best_auto_dist &&
                (best_auto < 0 || k < best_auto)
              ) {
              best_auto = k
              best_auto_dist = dist_center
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
    if best_auto >= 0 {
      let d = distributions[best_auto]
      add_or_merge(
        P3TransitionGap,
        best_auto,
        "TRANSITION_GAP_MIDPOINT",
        "commit \{d.commit_id} (index \{best_auto}) is the closest testable midpoint in \{seg.kind.code()} candidate span \{seg.candidate_lo}..\{seg.candidate_hi}",
        [],
        Some(span),
        true,
        "eligible_under_attempt_limit",
      )
    } else if best_blocked >= 0 {
      let d = distributions[best_blocked]
      add_or_merge(
        P3TransitionGap,
        best_blocked,
        "TRANSITION_GAP_BLOCKED_BY_ATTEMPT_LIMIT",
        "commit \{d.commit_id} (index \{best_blocked}) in \{seg.kind.code()} span \{seg.candidate_lo}..\{seg.candidate_hi} has only inconclusive observations and reached attempt_limit=\{attempt_limit}; manual retry required",
        [],
        Some(span),
        false,
        "blocked_by_attempt_limit",
      )
    }
  }

  (raw, truncated)
}
