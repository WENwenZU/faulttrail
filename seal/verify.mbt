///| Three-layer verification engine:
///   Layer 1 (Integrity): manifest syntax, partition digests, seal digest,
///     external trusted anchor (`--expected-sha256`), and session match.
///   Layer 2 (Replay): re-executing the baseline investigation through the real
///     `Session::replay` engine and comparing sealed, replayed, and current
///     outcomes.
///   Layer 3 (Provenance): explicit boundary stating that SHA-256 verifies
///     record/verdict integrity against the seal, not test execution or author
///     identity.

///|
pub const PROVENANCE_BOUNDARY : String = "Integrity checks verify consistency between recorded evidence, sealed digests, and replayed engine outcomes. SHA-256 cannot prove that probes actually executed or identify who created the records; keep the expected seal SHA-256 in an independent trusted location to detect joint replacement of both session and seal."

///|
#derive(Eq, Debug)
pub(all) enum AnchorStatus {
  Match
  Mismatch
  NotProvided
}

///|
pub fn AnchorStatus::code(self : AnchorStatus) -> String {
  match self {
    Match => "MATCH"
    Mismatch => "MISMATCH"
    NotProvided => "NOT_PROVIDED"
  }
}

///|
#derive(Eq, Debug)
pub(all) enum VerifyStatus {
  Verified
  ChangedOrMismatch
  InvalidInput
  UnsupportedOrIncomplete
}

///|
pub fn VerifyStatus::code(self : VerifyStatus) -> String {
  match self {
    Verified => "VERIFIED"
    ChangedOrMismatch => "CHANGED_OR_MISMATCH"
    InvalidInput => "INVALID_INPUT"
    UnsupportedOrIncomplete => "UNSUPPORTED_OR_INCOMPLETE"
  }
}

///|
#derive(Eq, Debug)
pub(all) struct IntegrityLayer {
  manifest_valid : Bool
  sequence_digest_ok : Bool?
  rules_digest_ok : Bool?
  events_digest_ok : Bool?
  outcome_digest_ok : Bool?
  seal_digest_ok : Bool?
  expected_anchor : AnchorStatus
  session_valid : Bool
  session_matches_seal : Bool?
  manifest_seal_sha256 : String?
  recomputed_seal_sha256 : String?
}

///|
#derive(Eq, Debug)
pub(all) struct ReplayLayer {
  sealed_outcome : SealedOutcome?
  baseline_replayed_outcome : SealedOutcome?
  baseline_replay_consistent : Bool?
  baseline_trusted : Bool
  current_outcome : SealedOutcome?
  outcome_changed : Bool?
}

///|
#derive(Eq, Debug)
pub(all) struct VerifyReport {
  status : VerifyStatus
  integrity : IntegrityLayer
  replay : ReplayLayer
  provenance : String
  diffs : Array[DiffEntry]
  diff_truncated : Bool
}

///|
/// A public manifest may have been built or edited in memory. Check the
/// version tags and redundant event bindings before projecting them away.
fn check_replay_fields(m : SealManifest) -> Result[SealManifest, ManifestError] {
  if m.format != SEAL_FORMAT {
    return Err(UnsupportedFormat(m.format))
  }
  if m.format_version != SEAL_FORMAT_VERSION {
    return Err(UnsupportedFormatVersion(m.format_version))
  }
  if m.canonical_version != CANONICAL_VERSION {
    return Err(UnsupportedCanonicalVersion(m.canonical_version))
  }
  if m.digest_algorithm != DIGEST_ALGORITHM {
    return Err(UnsupportedAlgorithm(m.digest_algorithm))
  }
  if m.session_format_version != @sessionfile.FORMAT_VERSION {
    return Err(UnsupportedFormatVersion(m.session_format_version))
  }
  if m.rules.semantic_version != @session.SEMANTIC_VERSION {
    return Err(UnsupportedSemanticVersion(m.rules.semantic_version))
  }
  for i, event in m.events {
    match event {
      SealedRecorded(seq~, ..) | SealedRetracted(seq~, ..) if seq != i =>
        return Err(
          InvalidEventReference(i, "seq \{seq} does not match position \{i}"),
        )
      SealedRecorded(index~, commit_id~, ..) if m.commits.get(index) !=
        Some(commit_id) =>
        return Err(
          InvalidEventReference(i, "commit does not match sequence[\{index}]"),
        )
      _ => ()
    }
  }
  Ok(m)
}

///|
/// Re-execute the baseline investigation stored inside `manifest` using the
/// real `version`, `engine` and `session` packages.
pub fn replay_manifest_baseline(
  manifest : SealManifest,
) -> Result[@session.Session, String] {
  match check_replay_fields(manifest) {
    Ok(m) => replay_checked_baseline(m)
    Err(e) => Err(e.message())
  }
}

///|
fn replay_checked_baseline(
  manifest : SealManifest,
) -> Result[@session.Session, String] {
  let seq = match
    @version.Sequence::from_ids(
      manifest.commits,
      max_commits=@sessionfile.MAX_SEQUENCE,
    ) {
    Ok(s) => s
    Err(e) => return Err("baseline sequence invalid: \{e.message()}")
  }
  if manifest.sequence_fnv1a64 != seq.digest() {
    return Err("sequence.fnv1a64_digest does not match commits")
  }
  let events : Array[@session.Event] = []
  for ev in manifest.events {
    match ev {
      SealedRecorded(
        seq=_,
        id~,
        index~,
        commit_id=_,
        probe~,
        attempt~,
        may_retry~,
      ) =>
        events.push(
          @session.Recorded({ id, index, probe, attempt, may_retry, note: "", }),
        )
      SealedRetracted(seq=_, target_id~) =>
        events.push(@session.Retracted(target_id))
    }
  }
  match
    @session.Session::replay(
      seq,
      events,
      limits=@engine.Limits::new(
        manifest.rules.max_observations,
        manifest.rules.max_steps,
      ),
      attempt_limit=manifest.rules.attempt_limit,
    ) {
    Ok(s) => Ok(s)
    Err(e) => Err("baseline replay rejected: \{e.message()}")
  }
}

///|
fn session_to_sealed_events(session : @session.Session) -> Array[SealedEvent] {
  let seq = session.sequence()
  let raw = session.events()
  let out : Array[SealedEvent] = []
  for i = 0; i < raw.length(); i = i + 1 {
    match raw[i] {
      @session.Recorded(obs) => {
        let commit_id = match seq.at(obs.index) {
          Some(id) => id
          None => "?"
        }
        out.push(
          SealedRecorded(
            seq=i,
            id=obs.id,
            index=obs.index,
            commit_id~,
            probe=obs.probe,
            attempt=obs.attempt,
            may_retry=obs.may_retry,
          ),
        )
      }
      @session.Retracted(target_id) =>
        out.push(SealedRetracted(seq=i, target_id~))
    }
  }
  out
}

///|
/// Verify a decoded `SealManifest` against a validated `Session` with an
/// optional normalized 64-char lowercase expected SHA-256 anchor.
pub fn verify_session(
  manifest : SealManifest,
  current : @session.Session,
  expected_sha256~ : String? = None,
) -> VerifyReport {
  verify_inputs(check_replay_fields(manifest), Ok(current), expected_sha256)
}

///|
fn verify_checked_session(
  manifest : SealManifest,
  current : @session.Session,
  expected_sha256 : String?,
) -> VerifyReport {
  let diffs : Array[DiffEntry] = []
  let truncated = Ref(false)

  // Layer 1: Internal manifest digest verification
  let recomputed = compute_digests(manifest)
  let seq_ok = recomputed.sequence_sha256 == manifest.digests.sequence_sha256
  let rules_ok = recomputed.rules_sha256 == manifest.digests.rules_sha256
  let events_ok = recomputed.events_sha256 == manifest.digests.events_sha256
  let outcome_ok = recomputed.outcome_sha256 == manifest.digests.outcome_sha256
  let seal_ok = recomputed.seal_sha256 == manifest.digests.seal_sha256
  let internal_ok = seq_ok && rules_ok && events_ok && outcome_ok && seal_ok

  if !seq_ok {
    push_diff(
      diffs,
      make_diff(
        ManifestDigestMismatch,
        "manifest",
        "sequence_sha256 mismatch inside manifest",
        field=Some("sequence_sha256"),
        old_value=Some(manifest.digests.sequence_sha256),
        new_value=Some(recomputed.sequence_sha256),
      ),
      truncated,
    )
  }
  if !rules_ok {
    push_diff(
      diffs,
      make_diff(
        ManifestDigestMismatch,
        "manifest",
        "rules_sha256 mismatch inside manifest",
        field=Some("rules_sha256"),
        old_value=Some(manifest.digests.rules_sha256),
        new_value=Some(recomputed.rules_sha256),
      ),
      truncated,
    )
  }
  if !events_ok {
    push_diff(
      diffs,
      make_diff(
        ManifestDigestMismatch,
        "manifest",
        "events_sha256 mismatch inside manifest",
        field=Some("events_sha256"),
        old_value=Some(manifest.digests.events_sha256),
        new_value=Some(recomputed.events_sha256),
      ),
      truncated,
    )
  }
  if !outcome_ok {
    push_diff(
      diffs,
      make_diff(
        ManifestDigestMismatch,
        "manifest",
        "outcome_sha256 mismatch inside manifest",
        field=Some("outcome_sha256"),
        old_value=Some(manifest.digests.outcome_sha256),
        new_value=Some(recomputed.outcome_sha256),
      ),
      truncated,
    )
  }
  if !seal_ok {
    push_diff(
      diffs,
      make_diff(
        ManifestDigestMismatch,
        "manifest",
        "seal_sha256 mismatch inside manifest",
        field=Some("seal_sha256"),
        old_value=Some(manifest.digests.seal_sha256),
        new_value=Some(recomputed.seal_sha256),
      ),
      truncated,
    )
  }

  // External anchor verification (checked against recomputed canonical digest)
  let anchor_status = match expected_sha256 {
    None => NotProvided
    Some(expected) =>
      if recomputed.seal_sha256 == expected &&
        manifest.digests.seal_sha256 == expected {
        Match
      } else {
        push_diff(
          diffs,
          make_diff(
            ManifestDigestMismatch,
            "manifest",
            "expected external SHA-256 anchor does not match canonical seal digest",
            field=Some("expected_sha256"),
            old_value=Some(expected),
            new_value=Some(recomputed.seal_sha256),
          ),
          truncated,
        )
        Mismatch
      }
  }

  // Layer 2: Baseline replay via real engine
  let baseline_replayed_outcome : SealedOutcome? = match
    replay_checked_baseline(manifest) {
    Ok(replayed_session) => Some(sealed_outcome_from_session(replayed_session))
    Err(detail) => {
      push_diff(
        diffs,
        make_diff(ManifestInvalid, "manifest", detail, field=Some("events")),
        truncated,
      )
      None
    }
  }
  let baseline_replay_consistent : Bool? = match baseline_replayed_outcome {
    None => None
    Some(replayed_out) => {
      let same = replayed_out == manifest.outcome
      if !same {
        push_diff(
          diffs,
          make_diff(
            OutcomeChanged,
            "outcome",
            "sealed outcome (\{sealed_outcome_summary(manifest.outcome)}) contradicts real replay of baseline evidence (\{sealed_outcome_summary(replayed_out)})",
            field=Some("baseline_replay"),
            old_value=Some(sealed_outcome_summary(manifest.outcome)),
            new_value=Some(sealed_outcome_summary(replayed_out)),
          ),
          truncated,
        )
      }
      Some(same)
    }
  }

  let baseline_trusted = internal_ok &&
    anchor_status != Mismatch &&
    baseline_replay_consistent == Some(true)

  // Compare current session against baseline sequence, rules, events, outcome
  let cur_commits = current.sequence().ids()
  let cur_limits = current.limits()
  let cur_rules : SealRules = {
    semantic_version: @session.SEMANTIC_VERSION,
    attempt_limit: current.attempt_limit(),
    max_observations: cur_limits.max_observations,
    max_steps: cur_limits.max_steps,
  }
  let cur_events = session_to_sealed_events(current)
  let cur_outcome = sealed_outcome_from_session(current)

  // Enforce the same non-empty Observation.note boundary as `create_seal`:
  // seal canonical_version 1 cannot losslessly bind notes, so `verify_session`
  // must refuse a full VERIFIED verdict without leaking the note text.
  let raw_current_events = current.events()
  let mut has_unsupported_note = false
  for i = 0; i < raw_current_events.length(); i = i + 1 {
    match raw_current_events[i] {
      @session.Recorded(obs) =>
        if obs.note.length() > 0 {
          has_unsupported_note = true
          let commit_opt = current.sequence().at(obs.index)
          push_diff(
            diffs,
            make_diff(
              UnsupportedNote,
              "events",
              "observation #\{obs.id} at event position \{i} carries a non-empty note unsupported by seal canonical_version 1",
              current_event_pos=Some(i),
              current_obs_id=Some(obs.id),
              current_commit=commit_opt,
              current_commit_index=Some(obs.index),
              field=Some("note"),
            ),
            truncated,
          )
        }
      @session.Retracted(_) => ()
    }
  }

  let pre_session_diff_count = diffs.length()
  compare_sequences(manifest.commits, cur_commits, diffs, truncated)
  compare_rules(manifest.rules, cur_rules, diffs, truncated)
  compare_events(manifest.events, cur_events, diffs, truncated)
  let session_matches_seal : Bool? = if has_unsupported_note {
    None
  } else {
    Some(diffs.length() == pre_session_diff_count && !truncated.val)
  }

  // Outcome comparison only against a trusted baseline when full verification
  // is supported (never treat untrusted manifests or unsupported notes as
  // confirmed match).
  let outcome_changed : Bool? = if baseline_trusted && !has_unsupported_note {
    let changed = cur_outcome != manifest.outcome
    if changed {
      push_diff(
        diffs,
        make_diff(
          OutcomeChanged,
          "outcome",
          "localization outcome changed from \{sealed_outcome_summary(manifest.outcome)} to \{sealed_outcome_summary(cur_outcome)}",
          field=Some("outcome"),
          old_value=Some(sealed_outcome_summary(manifest.outcome)),
          new_value=Some(sealed_outcome_summary(cur_outcome)),
        ),
        truncated,
      )
    }
    Some(changed)
  } else {
    None
  }

  let status = if truncated.val || has_unsupported_note {
    UnsupportedOrIncomplete
  } else if baseline_trusted &&
    session_matches_seal == Some(true) &&
    outcome_changed == Some(false) &&
    diffs.length() == 0 {
    Verified
  } else {
    ChangedOrMismatch
  }

  {
    status,
    integrity: {
      manifest_valid: true,
      sequence_digest_ok: Some(seq_ok),
      rules_digest_ok: Some(rules_ok),
      events_digest_ok: Some(events_ok),
      outcome_digest_ok: Some(outcome_ok),
      seal_digest_ok: Some(seal_ok),
      expected_anchor: anchor_status,
      session_valid: true,
      session_matches_seal,
      manifest_seal_sha256: Some(manifest.digests.seal_sha256),
      recomputed_seal_sha256: Some(recomputed.seal_sha256),
    },
    replay: {
      sealed_outcome: Some(manifest.outcome),
      baseline_replayed_outcome,
      baseline_replay_consistent,
      baseline_trusted,
      current_outcome: Some(cur_outcome),
      outcome_changed,
    },
    provenance: PROVENANCE_BOUNDARY,
    diffs,
    diff_truncated: truncated.val,
  }
}

///|
/// Verify raw manifest bytes and raw session text (handles malformed manifests,
/// unsupported versions/algorithms, and invalid sessions without panicking).
pub fn verify_raw(
  manifest_bytes : Bytes,
  session_text : String,
  expected_sha256~ : String? = None,
) -> VerifyReport {
  verify_inputs(
    decode_manifest_bytes(manifest_bytes),
    @sessionfile.decode(session_text).map(file => file.session),
    expected_sha256,
  )
}

///|
fn verify_inputs(
  manifest_res : Result[SealManifest, ManifestError],
  session_res : Result[@session.Session, @sessionfile.FileError],
  expected_sha256 : String?,
) -> VerifyReport {
  match (manifest_res, session_res) {
    (Ok(manifest), Ok(session)) =>
      verify_checked_session(manifest, session, expected_sha256)
    (Err(merr), _) => {
      let kind = match merr {
        UnsupportedFormatVersion(_)
        | UnsupportedCanonicalVersion(_)
        | UnsupportedSemanticVersion(_) => UnsupportedVersion
        UnsupportedAlgorithm(_) => UnsupportedAlgorithm
        _ => ManifestInvalid
      }
      let status = if merr.is_unsupported() {
        UnsupportedOrIncomplete
      } else {
        InvalidInput
      }
      let diffs : Array[DiffEntry] = [
        make_diff(kind, "manifest", merr.message()),
      ]
      let (session_valid, cur_outcome) = match session_res {
        Ok(s) => (true, Some(sealed_outcome_from_session(s)))
        Err(serr) => {
          diffs.push(make_diff(SessionInvalid, "session", serr.message()))
          (false, None)
        }
      }
      {
        status,
        integrity: {
          manifest_valid: false,
          sequence_digest_ok: None,
          rules_digest_ok: None,
          events_digest_ok: None,
          outcome_digest_ok: None,
          seal_digest_ok: None,
          expected_anchor: match expected_sha256 {
            Some(_) => Mismatch
            None => NotProvided
          },
          session_valid,
          session_matches_seal: None,
          manifest_seal_sha256: None,
          recomputed_seal_sha256: None,
        },
        replay: {
          sealed_outcome: None,
          baseline_replayed_outcome: None,
          baseline_replay_consistent: None,
          baseline_trusted: false,
          current_outcome: cur_outcome,
          outcome_changed: None,
        },
        provenance: PROVENANCE_BOUNDARY,
        diffs,
        diff_truncated: false,
      }
    }
    (Ok(manifest), Err(serr)) => {
      // Manifest parsed, but current session is invalid: still check manifest
      // integrity and baseline replay so callers get full diagnostic separation.
      let recomputed = compute_digests(manifest)
      let seq_ok = recomputed.sequence_sha256 ==
        manifest.digests.sequence_sha256
      let rules_ok = recomputed.rules_sha256 == manifest.digests.rules_sha256
      let events_ok = recomputed.events_sha256 == manifest.digests.events_sha256
      let outcome_ok = recomputed.outcome_sha256 ==
        manifest.digests.outcome_sha256
      let seal_ok = recomputed.seal_sha256 == manifest.digests.seal_sha256
      let internal_ok = seq_ok && rules_ok && events_ok && outcome_ok && seal_ok
      let anchor_status = match expected_sha256 {
        None => NotProvided
        Some(expected) =>
          if recomputed.seal_sha256 == expected &&
            manifest.digests.seal_sha256 == expected {
            Match
          } else {
            Mismatch
          }
      }
      let baseline_replayed = match replay_checked_baseline(manifest) {
        Ok(s) => Some(sealed_outcome_from_session(s))
        Err(_) => None
      }
      let baseline_consistent = match baseline_replayed {
        Some(o) => Some(o == manifest.outcome)
        None => None
      }
      let baseline_trusted = internal_ok &&
        anchor_status != Mismatch &&
        baseline_consistent == Some(true)
      let diffs : Array[DiffEntry] = []
      let session_kind = match serr {
        @sessionfile.UnsupportedFormat(_)
        | @sessionfile.UnsupportedSemantic(_) => UnsupportedVersion
        _ => SessionInvalid
      }
      diffs.push(make_diff(session_kind, "session", serr.message()))
      let status = match serr {
        @sessionfile.UnsupportedFormat(_)
        | @sessionfile.UnsupportedSemantic(_) => UnsupportedOrIncomplete
        _ => InvalidInput
      }
      {
        status,
        integrity: {
          manifest_valid: true,
          sequence_digest_ok: Some(seq_ok),
          rules_digest_ok: Some(rules_ok),
          events_digest_ok: Some(events_ok),
          outcome_digest_ok: Some(outcome_ok),
          seal_digest_ok: Some(seal_ok),
          expected_anchor: anchor_status,
          session_valid: false,
          session_matches_seal: None,
          manifest_seal_sha256: Some(manifest.digests.seal_sha256),
          recomputed_seal_sha256: Some(recomputed.seal_sha256),
        },
        replay: {
          sealed_outcome: Some(manifest.outcome),
          baseline_replayed_outcome: baseline_replayed,
          baseline_replay_consistent: baseline_consistent,
          baseline_trusted,
          current_outcome: None,
          outcome_changed: None,
        },
        provenance: PROVENANCE_BOUNDARY,
        diffs,
        diff_truncated: false,
      }
    }
  }
}

// ---------------------------------------------------------------------------
// Deterministic single-line JSON rendering for `verify --json` & library users
// ---------------------------------------------------------------------------

///|
fn write_bool_opt(out : StringBuilder, v : Bool?) -> Unit {
  match v {
    Some(b) => out.write_string(json_bool(b))
    None => out.write_string("null")
  }
}

///|
fn write_int_opt(out : StringBuilder, v : Int32?) -> Unit {
  match v {
    Some(n) => out.write_string("\{n}")
    None => out.write_string("null")
  }
}

///|
fn write_str_opt(out : StringBuilder, v : String?) -> Unit {
  match v {
    Some(s) => out.write_string(json_quoted(s))
    None => out.write_string("null")
  }
}

///|
fn write_outcome_opt(out : StringBuilder, v : SealedOutcome?) -> Unit {
  match v {
    Some(o) => {
      out.write_char('{')
      write_outcome_fields_json(out, o)
      out.write_char('}')
    }
    None => out.write_string("null")
  }
}

///|
/// Render a `VerifyReport` as a deterministic single-line JSON object
/// (`schema_version: 1`). Contains no local paths or credentials.
pub fn verify_report_json(report : VerifyReport) -> String {
  let out = StringBuilder::StringBuilder()
  out.write_string("{\"schema_version\":1")
  out.write_string(",\"status\":\{json_quoted(report.status.code())}")
  out.write_string(",\"integrity\":{")
  out.write_string(
    "\"manifest_valid\":\{json_bool(report.integrity.manifest_valid)}",
  )
  out.write_string(",\"sequence_digest_ok\":")
  write_bool_opt(out, report.integrity.sequence_digest_ok)
  out.write_string(",\"rules_digest_ok\":")
  write_bool_opt(out, report.integrity.rules_digest_ok)
  out.write_string(",\"events_digest_ok\":")
  write_bool_opt(out, report.integrity.events_digest_ok)
  out.write_string(",\"outcome_digest_ok\":")
  write_bool_opt(out, report.integrity.outcome_digest_ok)
  out.write_string(",\"seal_digest_ok\":")
  write_bool_opt(out, report.integrity.seal_digest_ok)
  out.write_string(
    ",\"expected_anchor\":\{json_quoted(report.integrity.expected_anchor.code())}",
  )
  out.write_string(
    ",\"session_valid\":\{json_bool(report.integrity.session_valid)}",
  )
  out.write_string(",\"session_matches_seal\":")
  write_bool_opt(out, report.integrity.session_matches_seal)
  out.write_string(",\"manifest_seal_sha256\":")
  write_str_opt(out, report.integrity.manifest_seal_sha256)
  out.write_string(",\"recomputed_seal_sha256\":")
  write_str_opt(out, report.integrity.recomputed_seal_sha256)
  out.write_string("},\"replay\":{")
  out.write_string(
    "\"baseline_trusted\":\{json_bool(report.replay.baseline_trusted)}",
  )
  out.write_string(",\"baseline_replay_consistent\":")
  write_bool_opt(out, report.replay.baseline_replay_consistent)
  out.write_string(",\"outcome_changed\":")
  write_bool_opt(out, report.replay.outcome_changed)
  out.write_string(",\"sealed_outcome\":")
  write_outcome_opt(out, report.replay.sealed_outcome)
  out.write_string(",\"baseline_replayed_outcome\":")
  write_outcome_opt(out, report.replay.baseline_replayed_outcome)
  out.write_string(",\"current_outcome\":")
  write_outcome_opt(out, report.replay.current_outcome)
  out.write_string("},\"provenance\":\{json_quoted(report.provenance)}")
  out.write_string(
    ",\"diff_truncated\":\{json_bool(report.diff_truncated)},\"diff_count\":\{report.diffs.length()},\"diffs\":[",
  )
  for i = 0; i < report.diffs.length(); i = i + 1 {
    if i > 0 {
      out.write_char(',')
    }
    let d = report.diffs[i]
    out.write_string("{\"kind\":\{json_quoted(d.kind.code())}")
    out.write_string(",\"section\":\{json_quoted(d.section)}")
    out.write_string(",\"baseline_event_pos\":")
    write_int_opt(out, d.baseline_event_pos)
    out.write_string(",\"current_event_pos\":")
    write_int_opt(out, d.current_event_pos)
    out.write_string(",\"baseline_obs_id\":")
    write_int_opt(out, d.baseline_obs_id)
    out.write_string(",\"current_obs_id\":")
    write_int_opt(out, d.current_obs_id)
    out.write_string(",\"baseline_commit\":")
    write_str_opt(out, d.baseline_commit)
    out.write_string(",\"baseline_commit_index\":")
    write_int_opt(out, d.baseline_commit_index)
    out.write_string(",\"current_commit\":")
    write_str_opt(out, d.current_commit)
    out.write_string(",\"current_commit_index\":")
    write_int_opt(out, d.current_commit_index)
    out.write_string(",\"field\":")
    write_str_opt(out, d.field)
    out.write_string(",\"old_value\":")
    write_str_opt(out, d.old_value)
    out.write_string(",\"new_value\":")
    write_str_opt(out, d.new_value)
    out.write_string(",\"detail\":\{json_quoted(d.detail)}}")
  }
  out.write_string("]}")
  out.to_string()
}
