///| Domain model for read-only contradictory evidence and non-monotone analysis.
///
/// All analysis outputs are deterministically derived from a validated
/// `Session` without modifying the session, consuming engine budgets, or
/// leaking `Observation.note` contents.

///|
pub const ANALYSIS_SCHEMA_VERSION : Int32 = 1

///|
pub const ANALYSIS_RULES_ID : String = "faulttrail-analysis-v1"

///|
pub const DEFAULT_WITNESS_LIMIT : Int32 = 64

///|
pub const DEFAULT_SUGGESTION_LIMIT : Int32 = 32

///|
pub const PROVENANCE_NOTE : String = "Analysis is derived read-only from recorded observations. Opposite outcomes indicate observed contradiction and potential test flakiness, not proof of non-determinism or root cause. Without an externally verified seal SHA-256, evidence provenance is unauthenticated."

///|
#derive(Eq, Debug)
pub(all) enum CommitEvidenceClass {
  Unobserved
  GoodOnly
  BadOnly
  Mixed
  InconclusiveOnly
}

///|
pub fn CommitEvidenceClass::code(self : CommitEvidenceClass) -> String {
  match self {
    Unobserved => "UNOBSERVED"
    GoodOnly => "GOOD_ONLY"
    BadOnly => "BAD_ONLY"
    Mixed => "MIXED"
    InconclusiveOnly => "INCONCLUSIVE_ONLY"
  }
}

///|
#derive(Eq, Debug)
pub(all) struct ProbeCounts {
  passed : Int32
  failed : Int32
  build_failed : Int32
  timed_out : Int32
  skipped : Int32
  undetermined : Int32
}

///|
#derive(Eq, Debug)
pub(all) struct CommitDistribution {
  commit_id : String
  commit_index : Int32
  total_observations : Int32
  active_observations : Int32
  retracted_observations : Int32
  active_probes : ProbeCounts
  active_passed_ids : Array[Int32]
  active_failed_ids : Array[Int32]
  classification : CommitEvidenceClass
  has_direct_conflict : Bool
  retry_forbidden : Bool
  flakiness_status : String
}

///|
#derive(Eq, Debug)
pub(all) enum TransitionKind {
  GoodToBad
  BadToGood
}

///|
pub fn TransitionKind::code(self : TransitionKind) -> String {
  match self {
    GoodToBad => "GOOD_TO_BAD"
    BadToGood => "BAD_TO_GOOD"
  }
}

///|
#derive(Eq, Debug)
pub(all) struct TransitionSegment {
  kind : TransitionKind
  from_index : Int32
  from_commit_id : String
  from_obs_ids : Array[Int32]
  to_index : Int32
  to_commit_id : String
  to_obs_ids : Array[Int32]
  candidate_lo : Int32
  candidate_hi : Int32
  has_evidence_gap : Bool
  gap_unobserved_count : Int32
  gap_inconclusive_count : Int32
  gap_mixed_count : Int32
}

///|
#derive(Eq, Debug)
pub(all) enum ConflictKind {
  SameCommitConflict
  CrossCommitInversion
}

///|
pub fn ConflictKind::code(self : ConflictKind) -> String {
  match self {
    SameCommitConflict => "SAME_COMMIT_CONFLICT"
    CrossCommitInversion => "CROSS_COMMIT_INVERSION"
  }
}

///|
#derive(Eq, Debug)
pub(all) struct WitnessRecord {
  obs_id : Int32
  event_pos : Int32
  commit_index : Int32
  commit_id : String
  probe : @engine.Probe
}

///|
#derive(Eq, Debug)
pub(all) struct ConflictWitness {
  kind : ConflictKind
  minimal_cardinality : Int32
  failed : WitnessRecord
  passed : WitnessRecord
  commit_distance : Int32
  explanation : String
}

///|
#derive(Eq, Debug)
pub(all) struct ConflictSummary {
  monotone_feasible : Bool
  has_conflict : Bool
  same_commit_conflict_commits : Int32
  cross_commit_conflict_pairs : Int64
  same_commit_observation_pairs : Int64
  cross_commit_observation_pairs : Int64
  total_observation_pairs : Int64
  count_overflowed : Bool
  primary_witness : ConflictWitness?
  same_commit_witnesses : Array[ConflictWitness]
  cross_commit_witnesses : Array[ConflictWitness]
  witnesses_truncated : Bool
  witness_scan_incomplete : Bool
}

///|
#derive(Eq, Debug)
pub(all) enum RetestPriority {
  P1SameCommitConflict
  P2InversionBoundary
  P3TransitionGap
}

///|
pub fn RetestPriority::code(self : RetestPriority) -> String {
  match self {
    P1SameCommitConflict => "P1"
    P2InversionBoundary => "P2"
    P3TransitionGap => "P3"
  }
}

///|
#derive(Eq, Debug)
pub(all) struct RetestSuggestion {
  rank : Int32
  priority : RetestPriority
  commit_index : Int32
  commit_id : String
  reason_codes : Array[String]
  explanation : String
  related_obs_ids : Array[Int32]
  related_span : @engine.Span?
  active_observation_count : Int32
  engine_auto_testable : Bool
  retest_guidance : String
}

///|
#derive(Eq, Debug)
pub(all) struct AnalysisReport {
  schema_version : Int32
  analysis_rules : String
  commit_count : Int32
  total_events : Int32
  active_observations : Int32
  retracted_observations : Int32
  engine_outcome_kind : String
  engine_outcome : @engine.Outcome
  has_sufficient_endpoints : Bool
  monotone_feasible : Bool
  observation_budget_exhausted : Bool
  step_budget_exhausted : Bool
  distributions : Array[CommitDistribution]
  transitions : Array[TransitionSegment]
  mixed_indices : Array[Int32]
  conflicts : ConflictSummary
  suggestions : Array[RetestSuggestion]
  suggestions_truncated : Bool
  incomplete : Bool
  provenance : String
}

///|
pub fn probe_name(probe : @engine.Probe) -> String {
  match probe {
    @engine.Passed => "passed"
    @engine.Failed => "failed"
    @engine.BuildFailed => "build-failed"
    @engine.TimedOut => "timed-out"
    @engine.Skipped => "skipped"
    @engine.Undetermined => "undetermined"
  }
}

///|
pub fn outcome_kind_name(outcome : @engine.Outcome) -> String {
  match outcome {
    @engine.NeedObservation(_) => "need-observation"
    @engine.Located(_) => "located"
    @engine.Ambiguous(_) => "ambiguous"
    @engine.Conflict(_) => "conflict"
    @engine.Insufficient(_) => "insufficient"
    @engine.Budget(_) => "budget"
  }
}
