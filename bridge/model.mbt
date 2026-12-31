///| Shared pure MoonBit browser/CLI bridge models, exit codes, and canonical
/// outcome JSON serialization.
///
/// Runs identically on both JS and Wasm targets with zero DOM or filesystem
/// dependencies.

///|
pub const BRIDGE_SCHEMA_VERSION : Int32 = 1

///|
pub const BRIDGE_VERSION : String = "faulttrail-browser-v1"

///|
pub const MAX_SESSION_BYTES : Int32 = 4194304

///|
pub const MAX_MANIFEST_BYTES : Int32 = 8388608

///|
pub const EXIT_OK : Int32 = 0

///|
pub const EXIT_INPUT : Int32 = 1

///|
pub const EXIT_USAGE : Int32 = 2

///|
pub const EXIT_INSUFFICIENT : Int32 = 3

///|
pub const EXIT_AMBIGUOUS : Int32 = 4

///|
pub const EXIT_CONFLICT : Int32 = 5

///|
pub const EXIT_BUDGET : Int32 = 6

///|
pub const EXIT_MISMATCH : Int32 = 7

///|
pub const EXIT_UNSUPPORTED : Int32 = 8

///|
/// Escape a string for JSON.
pub fn json_escape(text : String) -> String {
  let out = StringBuilder::StringBuilder()
  for character in text {
    let code = character.to_int()
    if character == '"' {
      out.write_string("\\\"")
    } else if character == '\\' {
      out.write_string("\\\\")
    } else if code < 32 {
      out.write_string("\\u00")
      out.write_string(hex2(code))
    } else {
      out.write_char(character)
    }
  }
  out.to_string()
}

///|
fn hex2(code : Int32) -> String {
  let digits = "0123456789abcdef"
  let high = digits[code / 16:code / 16 + 1].to_owned()
  let low = digits[code % 16:code % 16 + 1].to_owned()
  high + low
}

///|
pub fn json_quoted(text : String) -> String {
  "\"" + json_escape(text) + "\""
}

///|
/// Render an outcome as a single-line JSON object.
/// Shared directly between `cmd/faulttrail` (`next --json`) and `cmd/web`.
pub fn outcome_json(outcome : @engine.Outcome) -> String {
  render_outcome(outcome, None)
}

///|
/// Include append constraints for a next query without changing its outcome.
pub fn next_result_json(
  file : @sessionfile.SessionFile,
  outcome : @engine.Outcome,
) -> String {
  render_outcome(outcome, Some(file))
}

///|
/// Storage caps belong to the loaded session, regardless of the engine outcome.
/// Only next queries with a candidate need the English explanation in 'why'.
fn write_record_limits(
  out : StringBuilder,
  events : Int32,
  revision : Int32,
  observations_full : Bool,
  reasons? : Array[String],
) -> Unit {
  if observations_full {
    out.write_string(",\"observation_budget_exhausted\":true")
    if reasons is Some(list) {
      list.push("Observation budget exhausted.")
    }
  }
  if events >= @sessionfile.MAX_EVENTS {
    out.write_string(",\"event_limit_reached\":true")
    if reasons is Some(list) {
      list.push("Session event limit reached.")
    }
  }
  if revision >= @sessionfile.MAX_REVISION {
    out.write_string(",\"revision_limit_reached\":true")
    if reasons is Some(list) {
      list.push("Session revision limit reached.")
    }
  }
}

///|
fn render_outcome(
  outcome : @engine.Outcome,
  file : @sessionfile.SessionFile?,
) -> String {
  match outcome {
    @engine.NeedObservation(advice) => {
      let out = StringBuilder::StringBuilder()
      out.write_string("{\"outcome\":\"need-observation\"")
      out.write_string(
        ",\"candidates\":{\"lo\":\{advice.span.lo},\"hi\":\{advice.span.hi}}",
      )
      out.write_string(
        ",\"next\":{\"index\":\{advice.index},\"commit\":\{json_quoted(advice.commit_id)}}",
      )
      // Only next queries have a file. Keep canonical outcome bytes independent
      // of storage limits and revision numbers.
      let reasons : Array[String] = []
      if file is Some(f) {
        write_record_limits(
          out,
          f.session.events().length(),
          f.revision,
          f.session.observations().length() >=
          f.session.limits().max_observations,
          reasons~,
        )
      }
      if !reasons.is_empty() {
        reasons.push(
          "Cannot record another observation. Retractions do not restore capacity.",
        )
        let why = json_quoted(reasons.join(" "))
        out.write_string(",\"can_record\":false,\"why\":\{why}}")
      } else {
        out.write_string(",\"why\":\{json_quoted(advice.why)}}")
      }
      out.to_string()
    }
    @engine.Located(found) => {
      let out = StringBuilder::StringBuilder()
      out.write_string("{\"outcome\":\"located\"")
      out.write_string(",\"index\":\{found.index}")
      out.write_string(",\"commit\":\{json_quoted(found.commit_id)}")
      out.write_string(",\"why\":\{json_quoted(found.why)}}")
      out.to_string()
    }
    @engine.Ambiguous(report) => {
      let out = StringBuilder::StringBuilder()
      out.write_string("{\"outcome\":\"ambiguous\"")
      out.write_string(
        ",\"candidates\":{\"lo\":\{report.span.lo},\"hi\":\{report.span.hi}}",
      )
      out.write_string(",\"blocked\":[")
      let mut first = true
      for note in report.blocked {
        if !first {
          out.write_string(",")
        }
        first = false
        out.write_string(
          "{\"index\":\{note.index},\"commit\":\{json_quoted(note.commit_id)},\"reason\":\{json_quoted(note.reason)}}",
        )
      }
      out.write_string("]")
      out.write_string(",\"why\":\{json_quoted(report.why)}}")
      out.to_string()
    }
    @engine.Conflict(report) => {
      let out = StringBuilder::StringBuilder()
      out.write_string("{\"outcome\":\"conflict\"")
      out.write_string(
        ",\"good\":{\"observation\":\{report.good.obs_id},\"index\":\{report.good.index},\"commit\":\{json_quoted(report.good.commit_id)}}",
      )
      out.write_string(
        ",\"bad\":{\"observation\":\{report.bad.obs_id},\"index\":\{report.bad.index},\"commit\":\{json_quoted(report.bad.commit_id)}}",
      )
      out.write_string(",\"why\":\{json_quoted(report.why)}}")
      out.to_string()
    }
    @engine.Insufficient(report) => {
      let out = StringBuilder::StringBuilder()
      out.write_string("{\"outcome\":\"insufficient\"")
      out.write_string(",\"missing_good\":\{report.missing_good}")
      out.write_string(",\"missing_bad\":\{report.missing_bad}")
      out.write_string(",\"why\":\{json_quoted(report.why)}}")
      out.to_string()
    }
    @engine.Budget(report) => {
      let out = StringBuilder::StringBuilder()
      out.write_string("{\"outcome\":\"budget\"")
      out.write_string(",\"kind\":\{json_quoted(report.kind)}")
      out.write_string(",\"limit\":\{report.limit}")
      out.write_string(",\"detail\":\{json_quoted(report.detail)}}")
      out.to_string()
    }
  }
}

///|
/// Map an engine outcome to its CLI exit code.
pub fn outcome_exit_code(outcome : @engine.Outcome) -> Int32 {
  match outcome {
    @engine.Located(_) | @engine.NeedObservation(_) => EXIT_OK
    @engine.Insufficient(_) => EXIT_INSUFFICIENT
    @engine.Ambiguous(_) => EXIT_AMBIGUOUS
    @engine.Conflict(_) => EXIT_CONFLICT
    @engine.Budget(_) => EXIT_BUDGET
  }
}

///|
/// Map a seal verification status to its CLI exit code.
pub fn verify_status_exit_code(status : @seal.VerifyStatus) -> Int32 {
  match status {
    @seal.Verified => EXIT_OK
    @seal.ChangedOrMismatch => EXIT_MISMATCH
    @seal.InvalidInput => EXIT_INPUT
    @seal.UnsupportedOrIncomplete => EXIT_UNSUPPORTED
  }
}

///|
/// Result of a raw-byte export operation. When `ok` is true, `payload` holds
/// the exact UTF-8 bytes produced by the core serializer without any JS
/// JSON round-trip. When `ok` is false, `error_envelope` holds the structured
/// bridge error JSON.
pub struct RawExportResult {
  ok : Bool
  exit_code : Int32
  payload : Bytes
  error_envelope : String
}
