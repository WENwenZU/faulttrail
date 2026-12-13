///| Per-commit observation distribution and mutually exclusive classification.
///
/// Strictly follows `Sequence` commit order (`0..n-1`) and preserves original
/// Probe categories (`Passed`, `Failed`, `BuildFailed`, `TimedOut`, `Skipped`,
/// `Undetermined`). Retracted observations remain counted in `total_observations`
/// and `retracted_observations` without entering active evidence counts.

///|
priv struct ObsSlot {
  obs_id : Int32
  event_pos : Int32
  commit_index : Int32
  probe : @engine.Probe
}

///|
priv struct DistState {
  distributions : Array[CommitDistribution]
  active_failed_slots : Array[Array[ObsSlot]]
  active_passed_slots : Array[Array[ObsSlot]]
  total_events : Int32
  active_observations : Int32
  retracted_observations : Int32
  has_any_good : Bool
  has_any_bad : Bool
}

///|
fn build_distributions(session : @session.Session) -> DistState {
  let seq = session.sequence()
  let ids = seq.ids()
  let n = ids.length()
  let events = session.events()

  let total_obs : Array[Int32] = Array::make(n, 0)
  let active_obs : Array[Int32] = Array::make(n, 0)
  let retracted_obs : Array[Int32] = Array::make(n, 0)
  let c_passed : Array[Int32] = Array::make(n, 0)
  let c_failed : Array[Int32] = Array::make(n, 0)
  let c_build_failed : Array[Int32] = Array::make(n, 0)
  let c_timed_out : Array[Int32] = Array::make(n, 0)
  let c_skipped : Array[Int32] = Array::make(n, 0)
  let c_undetermined : Array[Int32] = Array::make(n, 0)
  let retry_forbidden : Array[Bool] = Array::make(n, false)

  let passed_ids : Array[Array[Int32]] = []
  let failed_ids : Array[Array[Int32]] = []
  let failed_slots : Array[Array[ObsSlot]] = []
  let passed_slots : Array[Array[ObsSlot]] = []
  for _i = 0; _i < n; _i = _i + 1 {
    passed_ids.push([])
    failed_ids.push([])
    failed_slots.push([])
    passed_slots.push([])
  }

  let mut sum_active : Int32 = 0
  let mut sum_retracted : Int32 = 0
  let mut has_any_good = false
  let mut has_any_bad = false

  for ev_pos = 0; ev_pos < events.length(); ev_pos = ev_pos + 1 {
    match events[ev_pos] {
      @session.Recorded(obs) => {
        let idx = obs.index
        if idx >= 0 && idx < n {
          total_obs[idx] = total_obs[idx] + 1
          if session.is_active(obs.id) {
            active_obs[idx] = active_obs[idx] + 1
            sum_active = sum_active + 1
            match obs.probe {
              @engine.Passed => {
                c_passed[idx] = c_passed[idx] + 1
                passed_ids[idx].push(obs.id)
                passed_slots[idx].push({
                  obs_id: obs.id,
                  event_pos: ev_pos,
                  commit_index: idx,
                  probe: obs.probe,
                })
                has_any_good = true
              }
              @engine.Failed => {
                c_failed[idx] = c_failed[idx] + 1
                failed_ids[idx].push(obs.id)
                failed_slots[idx].push({
                  obs_id: obs.id,
                  event_pos: ev_pos,
                  commit_index: idx,
                  probe: obs.probe,
                })
                has_any_bad = true
              }
              @engine.BuildFailed => {
                c_build_failed[idx] = c_build_failed[idx] + 1
                if !obs.may_retry {
                  retry_forbidden[idx] = true
                }
              }
              @engine.TimedOut => {
                c_timed_out[idx] = c_timed_out[idx] + 1
                if !obs.may_retry {
                  retry_forbidden[idx] = true
                }
              }
              @engine.Skipped => {
                c_skipped[idx] = c_skipped[idx] + 1
                if !obs.may_retry {
                  retry_forbidden[idx] = true
                }
              }
              @engine.Undetermined => {
                c_undetermined[idx] = c_undetermined[idx] + 1
                if !obs.may_retry {
                  retry_forbidden[idx] = true
                }
              }
            }
          } else {
            retracted_obs[idx] = retracted_obs[idx] + 1
            sum_retracted = sum_retracted + 1
          }
        }
      }
      @session.Retracted(_) => ()
    }
  }

  let distributions : Array[CommitDistribution] = []
  for i = 0; i < n; i = i + 1 {
    let p = c_passed[i]
    let f = c_failed[i]
    let act = active_obs[i]
    let classification : CommitEvidenceClass = if act == 0 {
      Unobserved
    } else if p > 0 && f > 0 {
      Mixed
    } else if p > 0 {
      GoodOnly
    } else if f > 0 {
      BadOnly
    } else {
      InconclusiveOnly
    }
    let has_direct_conflict = p > 0 && f > 0
    let flakiness_status = if has_direct_conflict {
      "opposite_outcomes_observed_suspected_flaky"
    } else {
      "no_direct_same_commit_conflict"
    }
    distributions.push({
      commit_id: ids[i],
      commit_index: i,
      total_observations: total_obs[i],
      active_observations: act,
      retracted_observations: retracted_obs[i],
      active_probes: {
        passed: p,
        failed: f,
        build_failed: c_build_failed[i],
        timed_out: c_timed_out[i],
        skipped: c_skipped[i],
        undetermined: c_undetermined[i],
      },
      active_passed_ids: passed_ids[i],
      active_failed_ids: failed_ids[i],
      classification,
      has_direct_conflict,
      retry_forbidden: retry_forbidden[i],
      flakiness_status,
    })
  }

  {
    distributions,
    active_failed_slots: failed_slots,
    active_passed_slots: passed_slots,
    total_events: events.length(),
    active_observations: sum_active,
    retracted_observations: sum_retracted,
    has_any_good,
    has_any_bad,
  }
}

///|
/// Public query: compute per-commit observation distributions for `session`.
pub fn commit_distributions(
  session : @session.Session,
) -> Array[CommitDistribution] {
  build_distributions(session).distributions
}
