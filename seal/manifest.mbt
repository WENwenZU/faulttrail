///| Canonical section encoders, digest computation, and strict manifest codec.
///
/// Every canonical section payload is compact UTF-8 JSON (no BOM, no trailing
/// newline) with a fixed field order and explicit `"kind"` domain tag.
/// `seal_sha256` is the SHA-256 of `canonical_seal_payload(...)`, which binds
/// format/canonical/semantic versions and the four partition digests without
/// self-referencing `seal_sha256` or file-level metadata (`session_revision`,
/// `raw_session_sha256`).

///|
fn write_span_json(out : StringBuilder, span : @engine.Span) -> Unit {
  out.write_string("{\"lo\":\{span.lo},\"hi\":\{span.hi}}")
}

///|
fn write_span_opt_json(out : StringBuilder, span : @engine.Span?) -> Unit {
  match span {
    Some(s) => write_span_json(out, s)
    None => out.write_string("null")
  }
}

///|
fn write_evidence_ref_json(
  out : StringBuilder,
  ref_ : @engine.EvidenceRef,
) -> Unit {
  out.write_string(
    "{\"observation\":\{ref_.obs_id},\"index\":\{ref_.index},\"commit\":\{json_quoted(ref_.commit_id)}}",
  )
}

///|
fn write_event_json(out : StringBuilder, event : SealedEvent) -> Unit {
  match event {
    SealedRecorded(seq~, id~, index~, commit_id~, probe~, attempt~, may_retry~) => {
      out.write_string("{\"seq\":\{seq},\"type\":\"recorded\"")
      out.write_string(",\"id\":\{id},\"index\":\{index}")
      out.write_string(",\"commit\":\{json_quoted(commit_id)}")
      out.write_string(",\"probe\":\{json_quoted(probe_token(probe))}")
      out.write_string(
        ",\"attempt\":\{attempt},\"may_retry\":\{json_bool(may_retry)}}",
      )
    }
    SealedRetracted(seq~, target_id~) =>
      out.write_string(
        "{\"seq\":\{seq},\"type\":\"retracted\",\"target_id\":\{target_id}}",
      )
  }
}

///|
fn write_outcome_fields_json(
  out : StringBuilder,
  outcome : SealedOutcome,
) -> Unit {
  out.write_string("\"outcome\":\{json_quoted(outcome.kind)},\"candidates\":")
  write_span_opt_json(out, outcome.candidates)
  out.write_string(",\"located\":")
  match outcome.located {
    Some(loc) =>
      out.write_string(
        "{\"index\":\{loc.index},\"commit\":\{json_quoted(loc.commit_id)}}",
      )
    None => out.write_string("null")
  }
  out.write_string(",\"next\":")
  match outcome.next {
    Some(n) => {
      out.write_string(
        "{\"index\":\{n.index},\"commit\":\{json_quoted(n.commit_id)},\"span\":",
      )
      write_span_json(out, n.span)
      out.write_string(",\"if_good_span\":")
      write_span_json(out, n.if_good_span)
      out.write_string(",\"if_bad_span\":")
      write_span_json(out, n.if_bad_span)
      out.write_string("}")
    }
    None => out.write_string("null")
  }
  out.write_string(",\"blocked\":[")
  for i = 0; i < outcome.blocked.length(); i = i + 1 {
    if i > 0 {
      out.write_char(',')
    }
    let b = outcome.blocked[i]
    out.write_string(
      "{\"index\":\{b.index},\"commit\":\{json_quoted(b.commit_id)},\"reason\":\{json_quoted(b.reason)}}",
    )
  }
  out.write_string("],\"conflict\":")
  match outcome.conflict {
    Some(c) => {
      out.write_string("{\"good\":")
      write_evidence_ref_json(out, c.good)
      out.write_string(",\"bad\":")
      write_evidence_ref_json(out, c.bad)
      out.write_string("}")
    }
    None => out.write_string("null")
  }
  out.write_string(",\"insufficient\":")
  match outcome.insufficient {
    Some(ins) =>
      out.write_string(
        "{\"missing_good\":\{json_bool(ins.missing_good)},\"missing_bad\":\{json_bool(ins.missing_bad)}}",
      )
    None => out.write_string("null")
  }
  out.write_string(",\"budget\":")
  match outcome.budget {
    Some(b) =>
      out.write_string(
        "{\"kind\":\{json_quoted(b.kind)},\"limit\":\{b.limit},\"detail\":\{json_quoted(b.detail)}}",
      )
    None => out.write_string("null")
  }
}

///|
pub fn canonical_sequence_payload(
  canonical_version : Int32,
  fnv1a64 : String,
  commits : Array[String],
) -> String {
  let out = StringBuilder::StringBuilder()
  out.write_string(
    "{\"kind\":\"sequence\",\"canonical_version\":\{canonical_version},\"commit_count\":\{commits.length()},\"fnv1a64_digest\":\{json_quoted(fnv1a64)},\"commits\":[",
  )
  for i = 0; i < commits.length(); i = i + 1 {
    if i > 0 {
      out.write_char(',')
    }
    out.write_string(json_quoted(commits[i]))
  }
  out.write_string("]}")
  out.to_string()
}

///|
pub fn canonical_rules_payload(
  canonical_version : Int32,
  rules : SealRules,
) -> String {
  "{\"kind\":\"rules\",\"canonical_version\":\{canonical_version},\"semantic_version\":\{rules.semantic_version},\"attempt_limit\":\{rules.attempt_limit},\"max_observations\":\{rules.max_observations},\"max_steps\":\{rules.max_steps}}"
}

///|
pub fn canonical_events_payload(
  canonical_version : Int32,
  events : Array[SealedEvent],
) -> String {
  let out = StringBuilder::StringBuilder()
  out.write_string(
    "{\"kind\":\"events\",\"canonical_version\":\{canonical_version},\"event_count\":\{events.length()},\"events\":[",
  )
  for i = 0; i < events.length(); i = i + 1 {
    if i > 0 {
      out.write_char(',')
    }
    write_event_json(out, events[i])
  }
  out.write_string("]}")
  out.to_string()
}

///|
pub fn canonical_outcome_payload(
  canonical_version : Int32,
  outcome : SealedOutcome,
) -> String {
  let out = StringBuilder::StringBuilder()
  out.write_string(
    "{\"kind\":\"outcome\",\"canonical_version\":\{canonical_version},",
  )
  write_outcome_fields_json(out, outcome)
  out.write_string("}")
  out.to_string()
}

///|
/// Exact canonical UTF-8 payload whose SHA-256 is `seal_sha256`.
/// Exported publicly so external SHA-256 tools can independently verify it.
pub fn canonical_seal_payload(manifest : SealManifest) -> String {
  "{\"kind\":\"seal\",\"format\":\{json_quoted(manifest.format)},\"format_version\":\{manifest.format_version},\"canonical_version\":\{manifest.canonical_version},\"digest_algorithm\":\{json_quoted(manifest.digest_algorithm)},\"session_format_version\":\{manifest.session_format_version},\"semantic_version\":\{manifest.rules.semantic_version},\"sequence_sha256\":\{json_quoted(manifest.digests.sequence_sha256)},\"rules_sha256\":\{json_quoted(manifest.digests.rules_sha256)},\"events_sha256\":\{json_quoted(manifest.digests.events_sha256)},\"outcome_sha256\":\{json_quoted(manifest.digests.outcome_sha256)}}"
}

///|
pub fn compute_digests(manifest : SealManifest) -> SealDigests {
  let seq_hash = sha256_utf8(
    canonical_sequence_payload(
      manifest.canonical_version,
      manifest.sequence_fnv1a64,
      manifest.commits,
    ),
  )
  let rules_hash = sha256_utf8(
    canonical_rules_payload(manifest.canonical_version, manifest.rules),
  )
  let events_hash = sha256_utf8(
    canonical_events_payload(manifest.canonical_version, manifest.events),
  )
  let outcome_hash = sha256_utf8(
    canonical_outcome_payload(manifest.canonical_version, manifest.outcome),
  )
  let provisional : SealDigests = {
    sequence_sha256: seq_hash,
    rules_sha256: rules_hash,
    events_sha256: events_hash,
    outcome_sha256: outcome_hash,
    seal_sha256: "",
  }
  let with_part = { ..manifest, digests: provisional, }
  let total_hash = sha256_utf8(canonical_seal_payload(with_part))
  { ..provisional, seal_sha256: total_hash, }
}

///|
/// Build a canonical `SealManifest` from a validated in-memory `Session`.
/// Rejects observations with non-empty `note` fields so no evidence is silently dropped.
pub fn create_seal(
  session : @session.Session,
  session_revision~ : Int32? = None,
  raw_session_sha256~ : String? = None,
) -> Result[SealManifest, ManifestError] {
  let seq = session.sequence()
  let commits = seq.ids()
  let limits = session.limits()
  let rules : SealRules = {
    semantic_version: @session.SEMANTIC_VERSION,
    attempt_limit: session.attempt_limit(),
    max_observations: limits.max_observations,
    max_steps: limits.max_steps,
  }
  let raw_events = session.events()
  let sealed_events : Array[SealedEvent] = []
  for i = 0; i < raw_events.length(); i = i + 1 {
    match raw_events[i] {
      @session.Recorded(obs) => {
        if obs.note.length() > 0 {
          return Err(UnsupportedNote(obs.id))
        }
        let commit_id = match seq.at(obs.index) {
          Some(id) => id
          None =>
            return Err(
              InvalidEventReference(
                i,
                "commit index \{obs.index} out of bounds",
              ),
            )
        }
        sealed_events.push(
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
        sealed_events.push(SealedRetracted(seq=i, target_id~))
    }
  }
  let outcome = sealed_outcome_from_session(session)
  let empty_digests : SealDigests = {
    sequence_sha256: "",
    rules_sha256: "",
    events_sha256: "",
    outcome_sha256: "",
    seal_sha256: "",
  }
  let draft : SealManifest = {
    format: SEAL_FORMAT,
    format_version: SEAL_FORMAT_VERSION,
    canonical_version: CANONICAL_VERSION,
    digest_algorithm: DIGEST_ALGORITHM,
    session_format_version: @sessionfile.FORMAT_VERSION,
    sequence_fnv1a64: seq.digest(),
    commits,
    rules,
    events: sealed_events,
    outcome,
    digests: empty_digests,
    metadata: { session_revision, raw_session_sha256, },
  }
  let digests = compute_digests(draft)
  Ok({ ..draft, digests, })
}

///|
/// Build a canonical `SealManifest` from a decoded `SessionFile`, optionally
/// recording the raw session file SHA-256 as non-canonical metadata.
pub fn create_seal_from_session_file(
  file : @sessionfile.SessionFile,
  raw_session_sha256~ : String? = None,
) -> Result[SealManifest, ManifestError] {
  create_seal(
    file.session,
    session_revision=Some(file.revision),
    raw_session_sha256~,
  )
}

///|
/// Encode a `SealManifest` as deterministic UTF-8 JSON with fixed key order,
/// LF line endings, no BOM, and a single trailing LF.
pub fn encode_manifest(manifest : SealManifest) -> String {
  let out = StringBuilder::StringBuilder()
  out.write_string("{\n")
  out.write_string("  \"format\": \{json_quoted(manifest.format)},\n")
  out.write_string("  \"format_version\": \{manifest.format_version},\n")
  out.write_string("  \"canonical_version\": \{manifest.canonical_version},\n")
  out.write_string(
    "  \"digest_algorithm\": \{json_quoted(manifest.digest_algorithm)},\n",
  )
  out.write_string(
    "  \"session_format_version\": \{manifest.session_format_version},\n",
  )
  out.write_string("  \"sequence\": {\n")
  out.write_string("    \"commit_count\": \{manifest.commits.length()},\n")
  out.write_string(
    "    \"fnv1a64_digest\": \{json_quoted(manifest.sequence_fnv1a64)},\n",
  )
  out.write_string("    \"commits\": [")
  for i = 0; i < manifest.commits.length(); i = i + 1 {
    if i > 0 {
      out.write_string(", ")
    }
    out.write_string(json_quoted(manifest.commits[i]))
  }
  out.write_string("]\n")
  out.write_string("  },\n")
  out.write_string("  \"rules\": {\n")
  out.write_string(
    "    \"semantic_version\": \{manifest.rules.semantic_version},\n",
  )
  out.write_string("    \"attempt_limit\": \{manifest.rules.attempt_limit},\n")
  out.write_string(
    "    \"max_observations\": \{manifest.rules.max_observations},\n",
  )
  out.write_string("    \"max_steps\": \{manifest.rules.max_steps}\n")
  out.write_string("  },\n")
  out.write_string("  \"events\": {\n")
  out.write_string("    \"event_count\": \{manifest.events.length()},\n")
  out.write_string("    \"items\": [\n")
  for i = 0; i < manifest.events.length(); i = i + 1 {
    out.write_string("      ")
    write_event_json(out, manifest.events[i])
    if i + 1 < manifest.events.length() {
      out.write_char(',')
    }
    out.write_char('\n')
  }
  out.write_string("    ]\n")
  out.write_string("  },\n")
  out.write_string("  \"outcome\": {")
  write_outcome_fields_json(out, manifest.outcome)
  out.write_string("},\n")
  out.write_string("  \"digests\": {\n")
  out.write_string(
    "    \"sequence_sha256\": \{json_quoted(manifest.digests.sequence_sha256)},\n",
  )
  out.write_string(
    "    \"rules_sha256\": \{json_quoted(manifest.digests.rules_sha256)},\n",
  )
  out.write_string(
    "    \"events_sha256\": \{json_quoted(manifest.digests.events_sha256)},\n",
  )
  out.write_string(
    "    \"outcome_sha256\": \{json_quoted(manifest.digests.outcome_sha256)},\n",
  )
  out.write_string(
    "    \"seal_sha256\": \{json_quoted(manifest.digests.seal_sha256)}\n",
  )
  out.write_string("  },\n")
  out.write_string("  \"metadata\": {\n")
  out.write_string("    \"session_revision\": ")
  match manifest.metadata.session_revision {
    Some(r) => out.write_string("\{r}")
    None => out.write_string("null")
  }
  out.write_string(",\n    \"raw_session_sha256\": ")
  match manifest.metadata.raw_session_sha256 {
    Some(h) => out.write_string(json_quoted(h))
    None => out.write_string("null")
  }
  out.write_string("\n  }\n}\n")
  out.to_string()
}

///|
/// Encode a `SealManifest` directly to UTF-8 bytes (no BOM).
pub fn encode_manifest_bytes(manifest : SealManifest) -> Bytes {
  utf8_bytes(encode_manifest(manifest))
}

///|
/// Check that the v1 reader accepts this exact export, including the final LF.
/// In-memory sessions may exceed the file format's limits. This check tests
/// readability only. Evidence consistency is checked separately by verify.
pub fn encode_manifest_checked(
  manifest : SealManifest,
) -> Result[String, ManifestError] {
  let text = encode_manifest(manifest)
  decode_manifest(text).map(_ => text)
}

// ---------------------------------------------------------------------------
// Strict manifest decoding
// ---------------------------------------------------------------------------

///|
fn obj_entries(
  val : JVal,
  field : String,
) -> Result[Array[(String, JVal)], ManifestError] {
  match val {
    JObj(entries) => Ok(entries)
    _ => Err(WrongType(field, "object"))
  }
}

///|
fn check_allowed_keys(
  entries : Array[(String, JVal)],
  allowed : Array[String],
) -> Result[Unit, ManifestError] {
  for entry in entries {
    let (k, _) = entry
    let mut found = false
    for ok_key in allowed {
      if k == ok_key {
        found = true
        break
      }
    }
    if !found {
      return Err(UnknownField(k))
    }
  }
  Ok(())
}

///|
fn get_field(entries : Array[(String, JVal)], key : String) -> JVal? {
  for entry in entries {
    let (k, v) = entry
    if k == key {
      return Some(v)
    }
  }
  None
}

///|
fn req_field(
  entries : Array[(String, JVal)],
  key : String,
) -> Result[JVal, ManifestError] {
  match get_field(entries, key) {
    Some(v) => Ok(v)
    None => Err(MissingField(key))
  }
}

///|
fn as_string(val : JVal, field : String) -> Result[String, ManifestError] {
  match val {
    JStr(s) => Ok(s)
    _ => Err(WrongType(field, "string"))
  }
}

///|
fn as_int(val : JVal, field : String) -> Result[Int32, ManifestError] {
  match val {
    JInt(n) => Ok(n)
    _ => Err(WrongType(field, "integer"))
  }
}

///|
fn as_bool(val : JVal, field : String) -> Result[Bool, ManifestError] {
  match val {
    JBool(b) => Ok(b)
    _ => Err(WrongType(field, "boolean"))
  }
}

///|
fn as_array(val : JVal, field : String) -> Result[Array[JVal], ManifestError] {
  match val {
    JArr(items) => Ok(items)
    _ => Err(WrongType(field, "array"))
  }
}

///|
fn decode_span(
  val : JVal,
  field : String,
) -> Result[@engine.Span, ManifestError] {
  let entries = match obj_entries(val, field) {
    Ok(e) => e
    Err(e) => return Err(e)
  }
  match check_allowed_keys(entries, ["lo", "hi"]) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let lo = match req_field(entries, "lo") {
    Ok(v) =>
      match as_int(v, "\{field}.lo") {
        Ok(n) => n
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  let hi = match req_field(entries, "hi") {
    Ok(v) =>
      match as_int(v, "\{field}.hi") {
        Ok(n) => n
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  Ok({ lo, hi, })
}

///|
fn decode_span_opt(
  val : JVal,
  field : String,
) -> Result[@engine.Span?, ManifestError] {
  match val {
    JNull => Ok(None)
    _ =>
      match decode_span(val, field) {
        Ok(s) => Ok(Some(s))
        Err(e) => Err(e)
      }
  }
}

///|
fn decode_evidence_ref(
  val : JVal,
  field : String,
) -> Result[@engine.EvidenceRef, ManifestError] {
  let entries = match obj_entries(val, field) {
    Ok(e) => e
    Err(e) => return Err(e)
  }
  match check_allowed_keys(entries, ["observation", "index", "commit"]) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let obs_id = match req_field(entries, "observation") {
    Ok(v) =>
      match as_int(v, "\{field}.observation") {
        Ok(n) => n
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  let index = match req_field(entries, "index") {
    Ok(v) =>
      match as_int(v, "\{field}.index") {
        Ok(n) => n
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  let commit_id = match req_field(entries, "commit") {
    Ok(v) =>
      match as_string(v, "\{field}.commit") {
        Ok(s) => s
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  Ok({ obs_id, index, commit_id, })
}

///|
fn decode_outcome(val : JVal) -> Result[SealedOutcome, ManifestError] {
  let entries = match obj_entries(val, "outcome") {
    Ok(e) => e
    Err(e) => return Err(e)
  }
  match
    check_allowed_keys(entries, [
      "outcome", "candidates", "located", "next", "blocked", "conflict", "insufficient",
      "budget",
    ]) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let kind = match req_field(entries, "outcome") {
    Ok(v) =>
      match as_string(v, "outcome.outcome") {
        Ok(s) => s
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  match kind {
    "located"
    | "need-observation"
    | "ambiguous"
    | "conflict"
    | "insufficient"
    | "budget" => ()
    _ => return Err(WrongType("outcome.outcome", "valid outcome kind"))
  }
  let candidates = match req_field(entries, "candidates") {
    Ok(v) =>
      match decode_span_opt(v, "outcome.candidates") {
        Ok(s) => s
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  let located : SealedLocated? = match req_field(entries, "located") {
    Ok(JNull) => None
    Ok(v) => {
      let le = match obj_entries(v, "outcome.located") {
        Ok(e) => e
        Err(e) => return Err(e)
      }
      match check_allowed_keys(le, ["index", "commit"]) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let index = match req_field(le, "index") {
        Ok(iv) =>
          match as_int(iv, "outcome.located.index") {
            Ok(n) => n
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      let commit_id = match req_field(le, "commit") {
        Ok(cv) =>
          match as_string(cv, "outcome.located.commit") {
            Ok(s) => s
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      Some({ index, commit_id, })
    }
    Err(e) => return Err(e)
  }
  let next : SealedNext? = match req_field(entries, "next") {
    Ok(JNull) => None
    Ok(v) => {
      let ne = match obj_entries(v, "outcome.next") {
        Ok(e) => e
        Err(e) => return Err(e)
      }
      match
        check_allowed_keys(ne, [
          "index", "commit", "span", "if_good_span", "if_bad_span",
        ]) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let index = match req_field(ne, "index") {
        Ok(iv) =>
          match as_int(iv, "outcome.next.index") {
            Ok(n) => n
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      let commit_id = match req_field(ne, "commit") {
        Ok(cv) =>
          match as_string(cv, "outcome.next.commit") {
            Ok(s) => s
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      let span = match req_field(ne, "span") {
        Ok(sv) =>
          match decode_span(sv, "outcome.next.span") {
            Ok(s) => s
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      let if_good_span = match req_field(ne, "if_good_span") {
        Ok(sv) =>
          match decode_span(sv, "outcome.next.if_good_span") {
            Ok(s) => s
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      let if_bad_span = match req_field(ne, "if_bad_span") {
        Ok(sv) =>
          match decode_span(sv, "outcome.next.if_bad_span") {
            Ok(s) => s
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      Some({ index, commit_id, span, if_good_span, if_bad_span, })
    }
    Err(e) => return Err(e)
  }
  let blocked : Array[SealedBlocked] = []
  let blocked_arr = match req_field(entries, "blocked") {
    Ok(v) =>
      match as_array(v, "outcome.blocked") {
        Ok(a) => a
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  for item in blocked_arr {
    let be = match obj_entries(item, "outcome.blocked[]") {
      Ok(e) => e
      Err(e) => return Err(e)
    }
    match check_allowed_keys(be, ["index", "commit", "reason"]) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    let index = match req_field(be, "index") {
      Ok(iv) =>
        match as_int(iv, "outcome.blocked[].index") {
          Ok(n) => n
          Err(e) => return Err(e)
        }
      Err(e) => return Err(e)
    }
    let commit_id = match req_field(be, "commit") {
      Ok(cv) =>
        match as_string(cv, "outcome.blocked[].commit") {
          Ok(s) => s
          Err(e) => return Err(e)
        }
      Err(e) => return Err(e)
    }
    let reason = match req_field(be, "reason") {
      Ok(rv) =>
        match as_string(rv, "outcome.blocked[].reason") {
          Ok(s) => s
          Err(e) => return Err(e)
        }
      Err(e) => return Err(e)
    }
    blocked.push({ index, commit_id, reason, })
  }
  let conflict : SealedConflict? = match req_field(entries, "conflict") {
    Ok(JNull) => None
    Ok(v) => {
      let ce = match obj_entries(v, "outcome.conflict") {
        Ok(e) => e
        Err(e) => return Err(e)
      }
      match check_allowed_keys(ce, ["good", "bad"]) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let good = match req_field(ce, "good") {
        Ok(gv) =>
          match decode_evidence_ref(gv, "outcome.conflict.good") {
            Ok(r) => r
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      let bad = match req_field(ce, "bad") {
        Ok(bv) =>
          match decode_evidence_ref(bv, "outcome.conflict.bad") {
            Ok(r) => r
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      Some({ good, bad, })
    }
    Err(e) => return Err(e)
  }
  let insufficient : SealedInsufficient? = match
    req_field(entries, "insufficient") {
    Ok(JNull) => None
    Ok(v) => {
      let ie = match obj_entries(v, "outcome.insufficient") {
        Ok(e) => e
        Err(e) => return Err(e)
      }
      match check_allowed_keys(ie, ["missing_good", "missing_bad"]) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let missing_good = match req_field(ie, "missing_good") {
        Ok(bv) =>
          match as_bool(bv, "outcome.insufficient.missing_good") {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      let missing_bad = match req_field(ie, "missing_bad") {
        Ok(bv) =>
          match as_bool(bv, "outcome.insufficient.missing_bad") {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      Some({ missing_good, missing_bad, })
    }
    Err(e) => return Err(e)
  }
  let budget : SealedBudget? = match req_field(entries, "budget") {
    Ok(JNull) => None
    Ok(v) => {
      let be = match obj_entries(v, "outcome.budget") {
        Ok(e) => e
        Err(e) => return Err(e)
      }
      match check_allowed_keys(be, ["kind", "limit", "detail"]) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let bkind = match req_field(be, "kind") {
        Ok(kv) =>
          match as_string(kv, "outcome.budget.kind") {
            Ok(s) => s
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      let limit = match req_field(be, "limit") {
        Ok(lv) =>
          match as_int(lv, "outcome.budget.limit") {
            Ok(n) => n
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      let detail = match req_field(be, "detail") {
        Ok(dv) =>
          match as_string(dv, "outcome.budget.detail") {
            Ok(s) => s
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      Some({ kind: bkind, limit, detail, })
    }
    Err(e) => return Err(e)
  }
  Ok({
    kind,
    candidates,
    located,
    next,
    blocked,
    conflict,
    insufficient,
    budget,
  })
}

///|
fn req_digest_field(
  entries : Array[(String, JVal)],
  key : String,
) -> Result[String, ManifestError] {
  let raw = match req_field(entries, key) {
    Ok(v) =>
      match as_string(v, "digests.\{key}") {
        Ok(s) => s
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  if !is_valid_sha256_hex(raw) {
    return Err(InvalidDigestFormat("digests.\{key}", raw))
  }
  Ok(raw)
}

///|
/// Strictly decode a manifest from UTF-8 bytes.
pub fn decode_manifest_bytes(
  data : Bytes,
) -> Result[SealManifest, ManifestError] {
  if data.length() > MAX_MANIFEST_BYTES {
    return Err(TooLarge(data.length(), MAX_MANIFEST_BYTES))
  }
  let text = match decode_utf8_strict(data) {
    Ok(s) => s
    Err(detail) => return Err(InvalidUtf8(detail))
  }
  decode_manifest(text)
}

///|
/// Strictly decode a manifest from a JSON string.
pub fn decode_manifest(text : String) -> Result[SealManifest, ManifestError] {
  let root = match parse_json_strict(text) {
    Ok(v) => v
    Err(TooLarge(got, limit)) => return Err(TooLarge(got, limit))
    Err(DuplicateKey(k)) => return Err(DuplicateKey(k))
    Err(BadNumber(detail)) => return Err(InvalidNumber(detail))
    Err(TooDeep) => return Err(InvalidJson("nesting depth exceeds limit"))
    Err(Syntax(pos, detail)) =>
      return Err(InvalidJson("\{detail} at char \{pos}"))
  }
  let entries = match obj_entries(root, "root") {
    Ok(e) => e
    Err(e) => return Err(e)
  }
  match
    check_allowed_keys(entries, [
      "format", "format_version", "canonical_version", "digest_algorithm", "session_format_version",
      "sequence", "rules", "events", "outcome", "digests", "metadata",
    ]) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let format = match req_field(entries, "format") {
    Ok(v) =>
      match as_string(v, "format") {
        Ok(s) => s
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  if format != SEAL_FORMAT {
    return Err(UnsupportedFormat(format))
  }
  let format_version = match req_field(entries, "format_version") {
    Ok(v) =>
      match as_int(v, "format_version") {
        Ok(n) => n
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  if format_version != SEAL_FORMAT_VERSION {
    return Err(UnsupportedFormatVersion(format_version))
  }
  let canonical_version = match req_field(entries, "canonical_version") {
    Ok(v) =>
      match as_int(v, "canonical_version") {
        Ok(n) => n
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  if canonical_version != CANONICAL_VERSION {
    return Err(UnsupportedCanonicalVersion(canonical_version))
  }
  let digest_algorithm = match req_field(entries, "digest_algorithm") {
    Ok(v) =>
      match as_string(v, "digest_algorithm") {
        Ok(s) => s
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  if digest_algorithm != DIGEST_ALGORITHM {
    return Err(UnsupportedAlgorithm(digest_algorithm))
  }
  let session_format_version = match
    req_field(entries, "session_format_version") {
    Ok(v) =>
      match as_int(v, "session_format_version") {
        Ok(n) => n
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  if session_format_version != @sessionfile.FORMAT_VERSION {
    return Err(UnsupportedFormatVersion(session_format_version))
  }

  // Sequence section
  let seq_entries = match req_field(entries, "sequence") {
    Ok(v) =>
      match obj_entries(v, "sequence") {
        Ok(e) => e
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  match
    check_allowed_keys(seq_entries, [
      "commit_count", "fnv1a64_digest", "commits",
    ]) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let declared_commits = match req_field(seq_entries, "commit_count") {
    Ok(v) =>
      match as_int(v, "sequence.commit_count") {
        Ok(n) => n
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  let sequence_fnv1a64 = match req_field(seq_entries, "fnv1a64_digest") {
    Ok(v) =>
      match as_string(v, "sequence.fnv1a64_digest") {
        Ok(s) => s
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  let commits_val = match req_field(seq_entries, "commits") {
    Ok(v) =>
      match as_array(v, "sequence.commits") {
        Ok(a) => a
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  if declared_commits != commits_val.length() {
    return Err(
      CountMismatch("sequence.commits", declared_commits, commits_val.length()),
    )
  }
  let commits : Array[String] = []
  for item in commits_val {
    match as_string(item, "sequence.commits[]") {
      Ok(s) => commits.push(s)
      Err(e) => return Err(e)
    }
  }
  let validated_seq = match
    @version.Sequence::from_ids(commits, max_commits=@sessionfile.MAX_SEQUENCE) {
    Ok(s) => s
    Err(e) => return Err(InvalidSequence(e.message()))
  }

  if sequence_fnv1a64 != validated_seq.digest() {
    return Err(
      InvalidSequence("sequence.fnv1a64_digest does not match commits"),
    )
  }
  // Rules section
  let rules_entries = match req_field(entries, "rules") {
    Ok(v) =>
      match obj_entries(v, "rules") {
        Ok(e) => e
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  match
    check_allowed_keys(rules_entries, [
      "semantic_version", "attempt_limit", "max_observations", "max_steps",
    ]) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let semantic_version = match req_field(rules_entries, "semantic_version") {
    Ok(v) =>
      match as_int(v, "rules.semantic_version") {
        Ok(n) => n
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  if semantic_version != @session.SEMANTIC_VERSION {
    return Err(UnsupportedSemanticVersion(semantic_version))
  }
  let attempt_limit = match req_field(rules_entries, "attempt_limit") {
    Ok(v) =>
      match as_int(v, "rules.attempt_limit") {
        Ok(n) => n
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  let max_observations = match req_field(rules_entries, "max_observations") {
    Ok(v) =>
      match as_int(v, "rules.max_observations") {
        Ok(n) => n
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  let max_steps = match req_field(rules_entries, "max_steps") {
    Ok(v) =>
      match as_int(v, "rules.max_steps") {
        Ok(n) => n
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  if attempt_limit < 1 || attempt_limit > @sessionfile.MAX_ATTEMPT_LIMIT {
    return Err(
      InvalidNumber(
        "rules.attempt_limit \{attempt_limit} outside 1..\{@sessionfile.MAX_ATTEMPT_LIMIT}",
      ),
    )
  }
  if max_observations < 1 ||
    max_observations > @sessionfile.MAX_OBSERVATIONS_LIMIT {
    return Err(
      InvalidNumber(
        "rules.max_observations \{max_observations} outside 1..\{@sessionfile.MAX_OBSERVATIONS_LIMIT}",
      ),
    )
  }
  if max_steps < 1 || max_steps > @sessionfile.MAX_STEPS_LIMIT {
    return Err(
      InvalidNumber(
        "rules.max_steps \{max_steps} outside 1..\{@sessionfile.MAX_STEPS_LIMIT}",
      ),
    )
  }
  let rules : SealRules = {
    semantic_version,
    attempt_limit,
    max_observations,
    max_steps,
  }

  // Events section
  let ev_entries = match req_field(entries, "events") {
    Ok(v) =>
      match obj_entries(v, "events") {
        Ok(e) => e
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  match check_allowed_keys(ev_entries, ["event_count", "items"]) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let declared_events = match req_field(ev_entries, "event_count") {
    Ok(v) =>
      match as_int(v, "events.event_count") {
        Ok(n) => n
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  let items_val = match req_field(ev_entries, "items") {
    Ok(v) =>
      match as_array(v, "events.items") {
        Ok(a) => a
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  if declared_events != items_val.length() {
    return Err(
      CountMismatch("events.items", declared_events, items_val.length()),
    )
  }
  if items_val.length() > @sessionfile.MAX_EVENTS {
    return Err(
      InvalidNumber(
        "events.items length \{items_val.length()} exceeds \{@sessionfile.MAX_EVENTS}",
      ),
    )
  }
  let events : Array[SealedEvent] = []
  for i = 0; i < items_val.length(); i = i + 1 {
    let ie = match obj_entries(items_val[i], "events.items[\{i}]") {
      Ok(e) => e
      Err(e) => return Err(e)
    }
    let seq_no = match req_field(ie, "seq") {
      Ok(v) =>
        match as_int(v, "events.items[\{i}].seq") {
          Ok(n) => n
          Err(e) => return Err(e)
        }
      Err(e) => return Err(e)
    }
    if seq_no != i {
      return Err(
        InvalidEventReference(i, "seq \{seq_no} does not match position \{i}"),
      )
    }
    let ev_type = match req_field(ie, "type") {
      Ok(v) =>
        match as_string(v, "events.items[\{i}].type") {
          Ok(s) => s
          Err(e) => return Err(e)
        }
      Err(e) => return Err(e)
    }
    if ev_type == "recorded" {
      match
        check_allowed_keys(ie, [
          "seq", "type", "id", "index", "commit", "probe", "attempt", "may_retry",
        ]) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let id = match req_field(ie, "id") {
        Ok(v) =>
          match as_int(v, "events.items[\{i}].id") {
            Ok(n) => n
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      let index = match req_field(ie, "index") {
        Ok(v) =>
          match as_int(v, "events.items[\{i}].index") {
            Ok(n) => n
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      let commit_id = match req_field(ie, "commit") {
        Ok(v) =>
          match as_string(v, "events.items[\{i}].commit") {
            Ok(s) => s
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      match validated_seq.at(index) {
        Some(expected_id) =>
          if expected_id != commit_id {
            return Err(
              InvalidEventReference(
                i,
                "commit '\{commit_id}' does not match sequence[\{index}] ('\{expected_id}')",
              ),
            )
          }
        None =>
          return Err(
            InvalidEventReference(i, "commit index \{index} out of bounds"),
          )
      }
      let probe_str = match req_field(ie, "probe") {
        Ok(v) =>
          match as_string(v, "events.items[\{i}].probe") {
            Ok(s) => s
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      let probe = match @sessionfile.probe_from_token(probe_str) {
        Some(p) => p
        None =>
          return Err(
            InvalidEventReference(i, "unknown probe token '\{probe_str}'"),
          )
      }
      let attempt = match req_field(ie, "attempt") {
        Ok(v) =>
          match as_int(v, "events.items[\{i}].attempt") {
            Ok(n) => n
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      let may_retry = match req_field(ie, "may_retry") {
        Ok(v) =>
          match as_bool(v, "events.items[\{i}].may_retry") {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      events.push(
        SealedRecorded(
          seq=seq_no,
          id~,
          index~,
          commit_id~,
          probe~,
          attempt~,
          may_retry~,
        ),
      )
    } else if ev_type == "retracted" {
      match check_allowed_keys(ie, ["seq", "type", "target_id"]) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let target_id = match req_field(ie, "target_id") {
        Ok(v) =>
          match as_int(v, "events.items[\{i}].target_id") {
            Ok(n) => n
            Err(e) => return Err(e)
          }
        Err(e) => return Err(e)
      }
      if target_id < 0 {
        return Err(
          InvalidEventReference(i, "negative retraction target_id \{target_id}"),
        )
      }
      events.push(SealedRetracted(seq=seq_no, target_id~))
    } else {
      return Err(InvalidEventReference(i, "unknown event type '\{ev_type}'"))
    }
  }

  // Outcome section
  let outcome = match req_field(entries, "outcome") {
    Ok(v) =>
      match decode_outcome(v) {
        Ok(o) => o
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }

  // Digests section
  let digest_entries = match req_field(entries, "digests") {
    Ok(v) =>
      match obj_entries(v, "digests") {
        Ok(e) => e
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  match
    check_allowed_keys(digest_entries, [
      "sequence_sha256", "rules_sha256", "events_sha256", "outcome_sha256", "seal_sha256",
    ]) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let sequence_sha256 = match
    req_digest_field(digest_entries, "sequence_sha256") {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  let rules_sha256 = match req_digest_field(digest_entries, "rules_sha256") {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  let events_sha256 = match req_digest_field(digest_entries, "events_sha256") {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  let outcome_sha256 = match
    req_digest_field(digest_entries, "outcome_sha256") {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  let seal_sha256 = match req_digest_field(digest_entries, "seal_sha256") {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  let digests : SealDigests = {
    sequence_sha256,
    rules_sha256,
    events_sha256,
    outcome_sha256,
    seal_sha256,
  }

  // Metadata section
  let meta_entries = match req_field(entries, "metadata") {
    Ok(v) =>
      match obj_entries(v, "metadata") {
        Ok(e) => e
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  match
    check_allowed_keys(meta_entries, ["session_revision", "raw_session_sha256"]) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let session_revision : Int32? = match
    req_field(meta_entries, "session_revision") {
    Ok(JNull) => None
    Ok(v) =>
      match as_int(v, "metadata.session_revision") {
        Ok(n) => Some(n)
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }
  let raw_session_sha256 : String? = match
    req_field(meta_entries, "raw_session_sha256") {
    Ok(JNull) => None
    Ok(v) =>
      match as_string(v, "metadata.raw_session_sha256") {
        Ok(s) =>
          if is_valid_sha256_hex(s) {
            Some(s)
          } else {
            return Err(InvalidDigestFormat("metadata.raw_session_sha256", s))
          }
        Err(e) => return Err(e)
      }
    Err(e) => return Err(e)
  }

  Ok({
    format,
    format_version,
    canonical_version,
    digest_algorithm,
    session_format_version,
    sequence_fnv1a64,
    commits,
    rules,
    events,
    outcome,
    digests,
    metadata: { session_revision, raw_session_sha256, },
  })
}
