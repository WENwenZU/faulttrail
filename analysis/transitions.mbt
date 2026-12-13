///| Non-monotone transition segment extraction strictly in `Sequence` order.
///
/// Only `GoodOnly` and `BadOnly` commits serve as deterministic endpoints.
/// `Mixed` commits are never coerced via majority voting; they are reported
/// separately in `mixed_indices` and counted inside any spanning evidence gap.
/// For consecutive deterministic endpoints `i < j` of opposite polarity, the
/// candidate transition interval is `[i + 1, j]`.

///|
fn extract_transitions(
  distributions : Array[CommitDistribution],
) -> (Array[TransitionSegment], Array[Int32]) {
  let transitions : Array[TransitionSegment] = []
  let mixed_indices : Array[Int32] = []
  let det_indices : Array[Int32] = []

  for i = 0; i < distributions.length(); i = i + 1 {
    match distributions[i].classification {
      GoodOnly | BadOnly => det_indices.push(i)
      Mixed => mixed_indices.push(i)
      Unobserved | InconclusiveOnly => ()
    }
  }

  for k = 0; k + 1 < det_indices.length(); k = k + 1 {
    let i = det_indices[k]
    let j = det_indices[k + 1]
    let d_from = distributions[i]
    let d_to = distributions[j]
    let kind_opt : TransitionKind? = match
      (d_from.classification, d_to.classification) {
      (GoodOnly, BadOnly) => Some(GoodToBad)
      (BadOnly, GoodOnly) => Some(BadToGood)
      _ => None
    }
    match kind_opt {
      None => ()
      Some(kind) => {
        let mut gap_unobs : Int32 = 0
        let mut gap_inconc : Int32 = 0
        let mut gap_mixed : Int32 = 0
        for mid = i + 1; mid < j; mid = mid + 1 {
          match distributions[mid].classification {
            Unobserved => gap_unobs = gap_unobs + 1
            InconclusiveOnly => gap_inconc = gap_inconc + 1
            Mixed => gap_mixed = gap_mixed + 1
            GoodOnly | BadOnly => ()
          }
        }
        let from_obs = match d_from.classification {
          GoodOnly => d_from.active_passed_ids
          _ => d_from.active_failed_ids
        }
        let to_obs = match d_to.classification {
          GoodOnly => d_to.active_passed_ids
          _ => d_to.active_failed_ids
        }
        transitions.push({
          kind,
          from_index: i,
          from_commit_id: d_from.commit_id,
          from_obs_ids: from_obs,
          to_index: j,
          to_commit_id: d_to.commit_id,
          to_obs_ids: to_obs,
          candidate_lo: i + 1,
          candidate_hi: j,
          has_evidence_gap: j > i + 1,
          gap_unobserved_count: gap_unobs,
          gap_inconclusive_count: gap_inconc,
          gap_mixed_count: gap_mixed,
        })
      }
    }
  }

  (transitions, mixed_indices)
}
