///| Domain model for canonical investigation sealing and manifest verification.

///|
pub const SEAL_FORMAT : String = "faulttrail-seal"

///|
pub const SEAL_FORMAT_VERSION : Int32 = 1

///|
pub const CANONICAL_VERSION : Int32 = 1

///|
pub const DIGEST_ALGORITHM : String = "sha256"

///|
#derive(Eq, Debug)
pub(all) struct SealRules {
  semantic_version : Int32
  attempt_limit : Int32
  max_observations : Int32
  max_steps : Int32
}

///|
#derive(Eq, Debug)
pub(all) enum SealedEvent {
  SealedRecorded(
    seq~ : Int32,
    id~ : Int32,
    index~ : Int32,
    commit_id~ : String,
    probe~ : @engine.Probe,
    attempt~ : Int32,
    may_retry~ : Bool,
  )
  SealedRetracted(seq~ : Int32, target_id~ : Int32)
}

///|
#derive(Eq, Debug)
pub(all) struct SealedLocated {
  index : Int32
  commit_id : String
}

///|
#derive(Eq, Debug)
pub(all) struct SealedNext {
  index : Int32
  commit_id : String
  span : @engine.Span
  if_good_span : @engine.Span
  if_bad_span : @engine.Span
}

///|
#derive(Eq, Debug)
pub(all) struct SealedBlocked {
  index : Int32
  commit_id : String
  reason : String
}

///|
#derive(Eq, Debug)
pub(all) struct SealedConflict {
  good : @engine.EvidenceRef
  bad : @engine.EvidenceRef
}

///|
#derive(Eq, Debug)
pub(all) struct SealedInsufficient {
  missing_good : Bool
  missing_bad : Bool
}

///|
#derive(Eq, Debug)
pub(all) struct SealedBudget {
  kind : String
  limit : Int32
  detail : String
}

///|
#derive(Eq, Debug)
pub(all) struct SealedOutcome {
  kind : String
  candidates : @engine.Span?
  located : SealedLocated?
  next : SealedNext?
  blocked : Array[SealedBlocked]
  conflict : SealedConflict?
  insufficient : SealedInsufficient?
  budget : SealedBudget?
}

///|
#derive(Eq, Debug)
pub(all) struct SealDigests {
  sequence_sha256 : String
  rules_sha256 : String
  events_sha256 : String
  outcome_sha256 : String
  seal_sha256 : String
}

///|
/// Non-canonical file metadata. These fields describe the source file rather
/// than the logical investigation and are excluded from `seal_sha256`.
#derive(Eq, Debug)
pub(all) struct SealMetadata {
  session_revision : Int32?
  raw_session_sha256 : String?
}

///|
#derive(Eq, Debug)
pub(all) struct SealManifest {
  format : String
  format_version : Int32
  canonical_version : Int32
  digest_algorithm : String
  session_format_version : Int32
  sequence_fnv1a64 : String
  commits : Array[String]
  rules : SealRules
  events : Array[SealedEvent]
  outcome : SealedOutcome
  digests : SealDigests
  metadata : SealMetadata
}

///|
#derive(Eq, Debug)
pub(all) enum ManifestError {
  TooLarge(Int32, Int32)
  InvalidUtf8(String)
  InvalidJson(String)
  DuplicateKey(String)
  MissingField(String)
  UnknownField(String)
  WrongType(String, String)
  InvalidNumber(String)
  UnsupportedFormat(String)
  UnsupportedFormatVersion(Int32)
  UnsupportedCanonicalVersion(Int32)
  UnsupportedAlgorithm(String)
  UnsupportedSemanticVersion(Int32)
  InvalidDigestFormat(String, String)
  CountMismatch(String, Int32, Int32)
  InvalidEventReference(Int32, String)
  InvalidSequence(String)
  UnsupportedNote(Int32)
}

///|
pub fn ManifestError::is_unsupported(self : ManifestError) -> Bool {
  match self {
    UnsupportedFormatVersion(_)
    | UnsupportedCanonicalVersion(_)
    | UnsupportedAlgorithm(_)
    | UnsupportedSemanticVersion(_) => true
    _ => false
  }
}

///|
pub fn ManifestError::message(self : ManifestError) -> String {
  match self {
    TooLarge(got, limit) =>
      "manifest is \{got} bytes, above the limit of \{limit}"
    InvalidUtf8(detail) => "manifest is not valid UTF-8: \{detail}"
    InvalidJson(detail) => "invalid manifest JSON: \{detail}"
    DuplicateKey(key) => "duplicate JSON key in manifest: \{key}"
    MissingField(field) => "missing required manifest field: \{field}"
    UnknownField(field) => "unknown manifest field: \{field}"
    WrongType(field, expected) =>
      "manifest field '\{field}' must be \{expected}"
    InvalidNumber(detail) => "invalid integer in manifest: \{detail}"
    UnsupportedFormat(got) => "unsupported manifest format: \{got}"
    UnsupportedFormatVersion(v) => "unsupported manifest format_version: \{v}"
    UnsupportedCanonicalVersion(v) =>
      "unsupported manifest canonical_version: \{v}"
    UnsupportedAlgorithm(alg) => "unsupported digest_algorithm: \{alg}"
    UnsupportedSemanticVersion(v) => "unsupported semantic_version: \{v}"
    InvalidDigestFormat(field, got) =>
      "manifest field '\{field}' is not a 64-character lowercase SHA-256 hex string: \{got}"
    CountMismatch(field, declared, actual) =>
      "manifest count mismatch for \{field}: declared \{declared}, actual \{actual}"
    InvalidEventReference(seq, detail) =>
      "invalid event at seq \{seq}: \{detail}"
    InvalidSequence(detail) => "invalid sequence in manifest: \{detail}"
    UnsupportedNote(obs_id) =>
      "observation #\{obs_id} carries a non-empty note that cannot be losslessly sealed with session format v1"
  }
}

///|
pub fn probe_token(probe : @engine.Probe) -> String {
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
pub fn sealed_outcome_from_session(session : @session.Session) -> SealedOutcome {
  let outcome = session.outcome()
  let candidates = session.candidate_span()
  match outcome {
    @engine.Located(found) =>
      {
        kind: "located",
        candidates,
        located: Some({ index: found.index, commit_id: found.commit_id, }),
        next: None,
        blocked: [],
        conflict: None,
        insufficient: None,
        budget: None,
      }
    @engine.NeedObservation(advice) =>
      {
        kind: "need-observation",
        candidates,
        located: None,
        next: Some({
          index: advice.index,
          commit_id: advice.commit_id,
          span: advice.span,
          if_good_span: { lo: advice.index + 1, hi: advice.span.hi, },
          if_bad_span: { lo: advice.span.lo, hi: advice.index, },
        }),
        blocked: [],
        conflict: None,
        insufficient: None,
        budget: None,
      }
    @engine.Ambiguous(report) => {
      let blocked : Array[SealedBlocked] = []
      for note in report.blocked {
        blocked.push({
          index: note.index,
          commit_id: note.commit_id,
          reason: note.reason,
        })
      }
      {
        kind: "ambiguous",
        candidates,
        located: None,
        next: None,
        blocked,
        conflict: None,
        insufficient: None,
        budget: None,
      }
    }
    @engine.Conflict(report) =>
      {
        kind: "conflict",
        candidates,
        located: None,
        next: None,
        blocked: [],
        conflict: Some({ good: report.good, bad: report.bad, }),
        insufficient: None,
        budget: None,
      }
    @engine.Insufficient(report) =>
      {
        kind: "insufficient",
        candidates,
        located: None,
        next: None,
        blocked: [],
        conflict: None,
        insufficient: Some({
          missing_good: report.missing_good,
          missing_bad: report.missing_bad,
        }),
        budget: None,
      }
    @engine.Budget(report) =>
      {
        kind: "budget",
        candidates,
        located: None,
        next: None,
        blocked: [],
        conflict: None,
        insufficient: None,
        budget: Some({
          kind: report.kind,
          limit: report.limit,
          detail: report.detail,
        }),
      }
  }
}

///|
pub fn sealed_outcome_summary(outcome : SealedOutcome) -> String {
  match outcome.kind {
    "located" =>
      match outcome.located {
        Some(loc) => "Located(\{loc.commit_id} @ \{loc.index})"
        None => "Located(?)"
      }
    "need-observation" =>
      match outcome.next {
        Some(n) =>
          "NeedObservation(next \{n.commit_id} @ \{n.index}, span \{n.span.lo}..\{n.span.hi})"
        None => "NeedObservation(?)"
      }
    "ambiguous" =>
      match outcome.candidates {
        Some(sp) =>
          "Ambiguous(\{sp.lo}..\{sp.hi}, \{outcome.blocked.length()} blocked)"
        None => "Ambiguous(\{outcome.blocked.length()} blocked)"
      }
    "conflict" =>
      match outcome.conflict {
        Some(c) =>
          "Conflict(good #\{c.good.obs_id}@\{c.good.commit_id} vs bad #\{c.bad.obs_id}@\{c.bad.commit_id})"
        None => "Conflict(?)"
      }
    "insufficient" =>
      match outcome.insufficient {
        Some(ins) =>
          "Insufficient(missing_good=\{ins.missing_good}, missing_bad=\{ins.missing_bad})"
        None => "Insufficient(?)"
      }
    "budget" =>
      match outcome.budget {
        Some(b) => "Budget(\{b.kind}, limit \{b.limit})"
        None => "Budget(?)"
      }
    other => other
  }
}
