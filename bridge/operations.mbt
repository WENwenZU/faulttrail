///| Pure MoonBit browser bridge operations.
///
/// Every operation validates byte-length bounds independently inside Wasm,
/// decodes UTF-8 strictly via `@seal.decode_utf8_strict`, and delegates all
/// investigation, analysis, sealing, and verification logic to the frozen
/// core packages.

///|
fn ok_envelope(
  operation : String,
  exit_code : Int32,
  result_json : String,
) -> String {
  let out = StringBuilder::StringBuilder()
  out.write_string("{\"schema_version\":\{BRIDGE_SCHEMA_VERSION}")
  out.write_string(",\"bridge_version\":\{json_quoted(BRIDGE_VERSION)}")
  out.write_string(",\"operation\":\{json_quoted(operation)}")
  out.write_string(",\"ok\":true")
  out.write_string(",\"exit_code\":\{exit_code}")
  out.write_string(",\"result\":")
  out.write_string(result_json)
  out.write_string(",\"error\":null}")
  out.to_string()
}

///|
fn err_envelope(
  operation : String,
  exit_code : Int32,
  code : String,
  source : String,
  message : String,
) -> String {
  let out = StringBuilder::StringBuilder()
  out.write_string("{\"schema_version\":\{BRIDGE_SCHEMA_VERSION}")
  out.write_string(",\"bridge_version\":\{json_quoted(BRIDGE_VERSION)}")
  out.write_string(",\"operation\":\{json_quoted(operation)}")
  out.write_string(",\"ok\":false")
  out.write_string(",\"exit_code\":\{exit_code}")
  out.write_string(",\"result\":null")
  out.write_string(",\"error\":{\"code\":\{json_quoted(code)}")
  out.write_string(",\"source\":\{json_quoted(source)}")
  out.write_string(",\"message\":\{json_quoted(message)}}}")
  out.to_string()
}

///|
fn parse_session_bytes(
  operation : String,
  session_bytes : Bytes,
) -> Result[(@sessionfile.SessionFile, String), String] {
  if session_bytes.length() > MAX_SESSION_BYTES {
    return Err(
      err_envelope(
        operation,
        EXIT_INPUT,
        "SESSION_TOO_LARGE",
        "validation",
        "session file is \{session_bytes.length()} bytes, above the application limit of \{MAX_SESSION_BYTES}",
      ),
    )
  }
  let raw_sha = @seal.sha256_bytes(session_bytes)
  let text = match @seal.decode_utf8_strict(session_bytes) {
    Ok(t) => t
    Err(detail) =>
      return Err(
        err_envelope(
          operation,
          EXIT_INPUT,
          "INVALID_UTF8",
          "validation",
          "session file is not valid UTF-8: \{detail}",
        ),
      )
  }
  match @sessionfile.decode(text) {
    Ok(file) => Ok((file, raw_sha))
    Err(error) =>
      Err(
        err_envelope(
          operation,
          EXIT_INPUT,
          "SESSION_DECODE_ERROR",
          "sessionfile",
          "session rejected: \{error.message()}",
        ),
      )
  }
}

///|
/// Return static bridge and protocol metadata.
pub fn bridge_info_json() -> String {
  let res = StringBuilder::StringBuilder()
  res.write_string("{\"bridge_version\":\{json_quoted(BRIDGE_VERSION)}")
  res.write_string(",\"schema_version\":\{BRIDGE_SCHEMA_VERSION}")
  res.write_string(",\"max_session_bytes\":\{MAX_SESSION_BYTES}")
  res.write_string(",\"max_manifest_bytes\":\{MAX_MANIFEST_BYTES}")
  res.write_string(",\"seal_format\":\"faulttrail-seal\"")
  res.write_string(",\"seal_format_version\":1")
  res.write_string(",\"canonical_version\":1")
  res.write_string(",\"session_format_version\":1")
  res.write_string(",\"analysis_rules\":\"faulttrail-analysis-v1\"}")
  ok_envelope("info", EXIT_OK, res.to_string())
}

///|
/// Inspect a raw session file, returning metadata, raw and canonical SHA-256
/// digests, sequence info, rules, and current engine outcome.
pub fn inspect_session_json(session_bytes : Bytes) -> String {
  let (file, raw_sha) = match parse_session_bytes("inspect", session_bytes) {
    Ok(v) => v
    Err(e) => return e
  }
  let session = file.session
  let seq = session.sequence()
  let limits = session.limits()
  let outcome = session.outcome()
  let mut active_obs : Int32 = 0
  let mut retracted_obs : Int32 = 0
  for obs in session.observations() {
    if session.is_active(obs.id) {
      active_obs = active_obs + 1
    } else {
      retracted_obs = retracted_obs + 1
    }
  }
  let canonical_seal_sha_json = match
    @seal.create_seal_from_session_file(file, raw_session_sha256=Some(raw_sha)) {
    Ok(m) => json_quoted(m.digests.seal_sha256)
    Err(_) => "null"
  }
  let span_json = match session.candidate_span() {
    Some(sp) => "{\"lo\":\{sp.lo},\"hi\":\{sp.hi}}"
    None => "null"
  }
  let out = StringBuilder::StringBuilder()
  out.write_string("{\"revision\":\{file.revision}")
  out.write_string(",\"raw_session_bytes\":\{session_bytes.length()}")
  out.write_string(",\"raw_session_sha256\":\{json_quoted(raw_sha)}")
  out.write_string(",\"canonical_seal_sha256\":\{canonical_seal_sha_json}")
  out.write_string(",\"sequence_digest\":\{json_quoted(seq.digest())}")
  out.write_string(",\"commit_count\":\{seq.length()}")
  let event_count = session.events().length()
  out.write_string(",\"event_count\":\{event_count}")
  write_record_limits(
    out,
    event_count,
    file.revision,
    active_obs + retracted_obs >= limits.max_observations,
  )
  out.write_string(",\"active_observations\":\{active_obs}")
  out.write_string(",\"retracted_observations\":\{retracted_obs}")
  out.write_string(",\"attempt_limit\":\{session.attempt_limit()}")
  out.write_string(",\"max_observations\":\{limits.max_observations}")
  out.write_string(",\"max_steps\":\{limits.max_steps}")
  out.write_string(",\"candidate_span\":\{span_json}")
  out.write_string(",\"outcome\":\{next_result_json(file, outcome)}}")
  ok_envelope("inspect", EXIT_OK, out.to_string())
}

///|
/// Execute `next --json` semantics on raw session bytes.
pub fn next_json(session_bytes : Bytes) -> String {
  let (file, _) = match parse_session_bytes("next", session_bytes) {
    Ok(v) => v
    Err(e) => return e
  }
  let outcome = file.session.outcome()
  ok_envelope(
    "next",
    outcome_exit_code(outcome),
    next_result_json(file, outcome),
  )
}

///|
/// Execute `analyze --json` semantics on raw session bytes.
pub fn analyze_json(session_bytes : Bytes) -> String {
  let (file, _) = match parse_session_bytes("analyze", session_bytes) {
    Ok(v) => v
    Err(e) => return e
  }
  let report = @analysis.analyze_session(file.session)
  let exit_code = if report.incomplete {
    EXIT_UNSUPPORTED
  } else if report.conflicts.has_conflict {
    EXIT_CONFLICT
  } else {
    EXIT_OK
  }
  ok_envelope("analyze", exit_code, @analysis.analysis_report_json(report))
}

///|
/// Execute `retest --json` semantics on raw session bytes.
pub fn retest_json(session_bytes : Bytes) -> String {
  let (file, _) = match parse_session_bytes("retest", session_bytes) {
    Ok(v) => v
    Err(e) => return e
  }
  let report = @analysis.analyze_session(file.session)
  let exit_code = if report.incomplete { EXIT_UNSUPPORTED } else { EXIT_OK }
  ok_envelope("retest", exit_code, @analysis.retest_suggestions_json(report))
}

///|
/// Execute `seal` semantics on raw session bytes, embedding the canonical
/// manifest JSON directly as `result`.
pub fn seal_json(session_bytes : Bytes) -> String {
  let (file, raw_sha) = match parse_session_bytes("seal", session_bytes) {
    Ok(v) => v
    Err(e) => return e
  }
  match
    @seal.create_seal_from_session_file(file, raw_session_sha256=Some(raw_sha)) {
    Ok(manifest) =>
      match @seal.encode_manifest_checked(manifest) {
        Ok(text) => ok_envelope("seal", EXIT_OK, text)
        Err(e) =>
          err_envelope(
            "seal",
            EXIT_INPUT,
            if e is TooLarge(_, _) {
              "MANIFEST_TOO_LARGE"
            } else {
              "SEAL_ERROR"
            },
            "seal",
            e.message(),
          )
      }
    Err(error) =>
      err_envelope("seal", EXIT_INPUT, "SEAL_ERROR", "seal", error.message())
  }
}

///|
/// Execute `verify --json` semantics on raw session bytes, raw manifest bytes,
/// and an optional external expected SHA-256 hex string (empty string = omitted).
pub fn verify_json(
  session_bytes : Bytes,
  manifest_bytes : Bytes,
  expected_sha256 : String,
) -> String {
  let normalized_expected : String? = if expected_sha256.length() == 0 {
    None
  } else {
    match @seal.normalize_expected_sha256(expected_sha256) {
      Ok(norm) => Some(norm)
      Err(err_msg) =>
        return err_envelope(
          "verify",
          EXIT_USAGE,
          "INVALID_EXPECTED_SHA256",
          "validation",
          err_msg,
        )
    }
  }
  if manifest_bytes.length() > MAX_MANIFEST_BYTES {
    return err_envelope(
      "verify",
      EXIT_INPUT,
      "MANIFEST_TOO_LARGE",
      "validation",
      "seal manifest is \{manifest_bytes.length()} bytes, above the application limit of \{MAX_MANIFEST_BYTES}",
    )
  }
  if session_bytes.length() > MAX_SESSION_BYTES {
    return err_envelope(
      "verify",
      EXIT_INPUT,
      "SESSION_TOO_LARGE",
      "validation",
      "session file is \{session_bytes.length()} bytes, above the application limit of \{MAX_SESSION_BYTES}",
    )
  }
  let session_text = match @seal.decode_utf8_strict(session_bytes) {
    Ok(t) => t
    Err(detail) =>
      return err_envelope(
        "verify",
        EXIT_INPUT,
        "INVALID_UTF8",
        "validation",
        "session file is not valid UTF-8: \{detail}",
      )
  }
  let report = @seal.verify_raw(
    manifest_bytes,
    session_text,
    expected_sha256=normalized_expected,
  )
  ok_envelope(
    "verify",
    verify_status_exit_code(report.status),
    @seal.verify_report_json(report),
  )
}

///|
/// Export exact UTF-8 bytes of `next --json` output (including trailing LF).
pub fn export_next_raw(session_bytes : Bytes) -> RawExportResult {
  let (file, _) = match parse_session_bytes("export_next_json", session_bytes) {
    Ok(v) => v
    Err(e) =>
      return {
        ok: false,
        exit_code: EXIT_INPUT,
        payload: b"",
        error_envelope: e,
      }
  }
  let outcome = file.session.outcome()
  let text = next_result_json(file, outcome) + "\n"
  {
    ok: true,
    exit_code: outcome_exit_code(outcome),
    payload: @utf8.encode(text),
    error_envelope: "",
  }
}

///|
/// Export exact UTF-8 bytes of `analyze --json` output (including trailing LF).
pub fn export_analysis_json_raw(session_bytes : Bytes) -> RawExportResult {
  let (file, _) = match
    parse_session_bytes("export_analysis_json", session_bytes) {
    Ok(v) => v
    Err(e) =>
      return {
        ok: false,
        exit_code: EXIT_INPUT,
        payload: b"",
        error_envelope: e,
      }
  }
  let report = @analysis.analyze_session(file.session)
  let exit_code = if report.incomplete {
    EXIT_UNSUPPORTED
  } else if report.conflicts.has_conflict {
    EXIT_CONFLICT
  } else {
    EXIT_OK
  }
  let text = @analysis.analysis_report_json(report) + "\n"
  { ok: true, exit_code, payload: @utf8.encode(text), error_envelope: "", }
}

///|
/// Export exact UTF-8 bytes of `retest --json` output (including trailing LF).
pub fn export_retest_json_raw(session_bytes : Bytes) -> RawExportResult {
  let (file, _) = match
    parse_session_bytes("export_retest_json", session_bytes) {
    Ok(v) => v
    Err(e) =>
      return {
        ok: false,
        exit_code: EXIT_INPUT,
        payload: b"",
        error_envelope: e,
      }
  }
  let report = @analysis.analyze_session(file.session)
  let exit_code = if report.incomplete { EXIT_UNSUPPORTED } else { EXIT_OK }
  let text = @analysis.retest_suggestions_json(report) + "\n"
  { ok: true, exit_code, payload: @utf8.encode(text), error_envelope: "", }
}

///|
/// Export exact UTF-8 bytes of `analyze --markdown` output.
pub fn export_analysis_markdown_raw(session_bytes : Bytes) -> RawExportResult {
  let (file, _) = match
    parse_session_bytes("export_analysis_markdown", session_bytes) {
    Ok(v) => v
    Err(e) =>
      return {
        ok: false,
        exit_code: EXIT_INPUT,
        payload: b"",
        error_envelope: e,
      }
  }
  let report = @analysis.analyze_session(file.session)
  let exit_code = if report.incomplete {
    EXIT_UNSUPPORTED
  } else if report.conflicts.has_conflict {
    EXIT_CONFLICT
  } else {
    EXIT_OK
  }
  let text = @analysis.analysis_report_markdown(report)
  { ok: true, exit_code, payload: @utf8.encode(text), error_envelope: "", }
}

///|
/// Export exact canonical UTF-8 bytes of the seal manifest (identical to CLI `seal --out`).
pub fn export_seal_manifest_raw(session_bytes : Bytes) -> RawExportResult {
  let (file, raw_sha) = match
    parse_session_bytes("export_seal_manifest", session_bytes) {
    Ok(v) => v
    Err(e) =>
      return {
        ok: false,
        exit_code: EXIT_INPUT,
        payload: b"",
        error_envelope: e,
      }
  }
  match
    @seal.create_seal_from_session_file(file, raw_session_sha256=Some(raw_sha)) {
    Ok(manifest) =>
      match @seal.encode_manifest_checked(manifest) {
        Ok(text) =>
          {
            ok: true,
            exit_code: EXIT_OK,
            payload: @utf8.encode(text),
            error_envelope: "",
          }
        Err(e) =>
          {
            ok: false,
            exit_code: EXIT_INPUT,
            payload: b"",
            error_envelope: err_envelope(
              "export_seal_manifest",
              EXIT_INPUT,
              if e is TooLarge(_, _) {
                "MANIFEST_TOO_LARGE"
              } else {
                "SEAL_ERROR"
              },
              "seal",
              e.message(),
            ),
          }
      }
    Err(error) =>
      {
        ok: false,
        exit_code: EXIT_INPUT,
        payload: b"",
        error_envelope: err_envelope(
          "export_seal_manifest",
          EXIT_INPUT,
          "SEAL_ERROR",
          "seal",
          error.message(),
        ),
      }
  }
}

///|
/// Export exact UTF-8 bytes of `verify --json` output (including trailing LF).
pub fn export_verify_json_raw(
  session_bytes : Bytes,
  manifest_bytes : Bytes,
  expected_sha256 : String,
) -> RawExportResult {
  let normalized_expected : String? = if expected_sha256.length() == 0 {
    None
  } else {
    match @seal.normalize_expected_sha256(expected_sha256) {
      Ok(norm) => Some(norm)
      Err(err_msg) =>
        return {
          ok: false,
          exit_code: EXIT_USAGE,
          payload: b"",
          error_envelope: err_envelope(
            "export_verify_json",
            EXIT_USAGE,
            "INVALID_EXPECTED_SHA256",
            "validation",
            err_msg,
          ),
        }
    }
  }
  if manifest_bytes.length() > MAX_MANIFEST_BYTES {
    return {
      ok: false,
      exit_code: EXIT_INPUT,
      payload: b"",
      error_envelope: err_envelope(
        "export_verify_json",
        EXIT_INPUT,
        "MANIFEST_TOO_LARGE",
        "validation",
        "seal manifest is \{manifest_bytes.length()} bytes, above the application limit of \{MAX_MANIFEST_BYTES}",
      ),
    }
  }
  if session_bytes.length() > MAX_SESSION_BYTES {
    return {
      ok: false,
      exit_code: EXIT_INPUT,
      payload: b"",
      error_envelope: err_envelope(
        "export_verify_json",
        EXIT_INPUT,
        "SESSION_TOO_LARGE",
        "validation",
        "session file is \{session_bytes.length()} bytes, above the application limit of \{MAX_SESSION_BYTES}",
      ),
    }
  }
  let session_text = match @seal.decode_utf8_strict(session_bytes) {
    Ok(t) => t
    Err(detail) =>
      return {
        ok: false,
        exit_code: EXIT_INPUT,
        payload: b"",
        error_envelope: err_envelope(
          "export_verify_json",
          EXIT_INPUT,
          "INVALID_UTF8",
          "validation",
          "session file is not valid UTF-8: \{detail}",
        ),
      }
  }
  let report = @seal.verify_raw(
    manifest_bytes,
    session_text,
    expected_sha256=normalized_expected,
  )
  let text = @seal.verify_report_json(report) + "\n"
  {
    ok: true,
    exit_code: verify_status_exit_code(report.status),
    payload: @utf8.encode(text),
    error_envelope: "",
  }
}
