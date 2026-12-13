///| Machine-readable rendering of an outcome.
///
/// Delegates directly to `@bridge.outcome_json` and `@bridge.json_escape` so
/// the Node.js CLI and the browser Wasm bridge share the exact same pure
/// MoonBit serializer.

///|
pub fn json_escape(text : String) -> String {
  @bridge.json_escape(text)
}

///|
/// Render an outcome as a single-line JSON object.
pub fn outcome_json(outcome : @engine.Outcome) -> String {
  @bridge.outcome_json(outcome)
}
