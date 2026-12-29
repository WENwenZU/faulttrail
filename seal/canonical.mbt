///| Canonical JSON encoding helpers and a strict, bounded JSON parser.
///
/// All canonical JSON emitted by FaultTrail:
/// - uses UTF-8 without BOM;
/// - uses LF line endings when multi-line;
/// - emits object keys in a fixed, documented order without Map iteration;
/// - formats integers directly in base 10 without Double intermediaries;
/// - strictly distinguishes strings, integers, booleans and null.
///
/// The parser rejects duplicate object keys, non-integer numbers, trailing
/// tokens, excessive nesting and inputs exceeding `MAX_MANIFEST_BYTES`.

///|
pub const MAX_MANIFEST_BYTES : Int32 = 8388608

///|
const MAX_JSON_DEPTH : Int32 = 32

///|
/// Escape a string according to RFC 8259 without altering valid UTF-8 characters.
pub fn json_escape(text : String) -> String {
  let out = StringBuilder::StringBuilder()
  for ch in text {
    let code = ch.to_int()
    match ch {
      '"' => out.write_string("\\\"")
      '\\' => out.write_string("\\\\")
      '\b' => out.write_string("\\b")
      '\u{0c}' => out.write_string("\\f")
      '\n' => out.write_string("\\n")
      '\r' => out.write_string("\\r")
      '\t' => out.write_string("\\t")
      _ =>
        if code < 0x20 {
          out.write_string("\\u00")
          out.write_char(hex_nibble((code >> 4) & 0x0F))
          out.write_char(hex_nibble(code & 0x0F))
        } else {
          out.write_char(ch)
        }
    }
  }
  out.to_string()
}

///|
fn json_quoted(text : String) -> String {
  "\"" + json_escape(text) + "\""
}

///|
fn json_bool(value : Bool) -> String {
  if value {
    "true"
  } else {
    "false"
  }
}

///|
/// Strict JSON AST used internally for manifest decoding.
/// Numbers are stored as exact `Int32` (never routed through `Double`).
priv enum JVal {
  JNull
  JBool(Bool)
  JInt(Int32)
  JStr(String)
  JArr(Array[JVal])
  JObj(Array[(String, JVal)])
}

///|
priv enum JsonParseErr {
  TooLarge(Int32, Int32)
  Syntax(Int32, String)
  DuplicateKey(String)
  BadNumber(String)
  TooDeep
}

///|
priv struct JParser {
  chars : Array[Char]
  mut pos : Int32
}

///|
fn JParser::new(text : String) -> JParser {
  let chars : Array[Char] = []
  for ch in text {
    chars.push(ch)
  }
  { chars, pos: 0, }
}

///|
fn JParser::eof(self : JParser) -> Bool {
  self.pos >= self.chars.length()
}

///|
fn JParser::peek(self : JParser) -> Char? {
  if self.pos < self.chars.length() {
    Some(self.chars[self.pos])
  } else {
    None
  }
}

///|
fn JParser::skip_ws(self : JParser) -> Unit {
  while self.pos < self.chars.length() {
    match self.chars[self.pos] {
      ' ' | '\t' | '\n' | '\r' => self.pos = self.pos + 1
      _ => break
    }
  }
}

///|
fn JParser::expect_literal(
  self : JParser,
  literal : String,
) -> Result[Unit, JsonParseErr] {
  let start = self.pos
  for expected in literal {
    match self.peek() {
      Some(ch) if ch == expected => self.pos = self.pos + 1
      _ => return Err(Syntax(start, "expected \{literal}"))
    }
  }
  Ok(())
}

///|
fn hex_val(ch : Char) -> Int32? {
  let c = ch.to_int()
  if c >= 48 && c <= 57 {
    Some(c - 48)
  } else if c >= 97 && c <= 102 {
    Some(c - 87)
  } else if c >= 65 && c <= 70 {
    Some(c - 55)
  } else {
    None
  }
}

///|
fn JParser::parse_hex4(self : JParser) -> Result[Int32, JsonParseErr] {
  let start = self.pos
  if self.pos + 4 > self.chars.length() {
    return Err(Syntax(start, "truncated \\u escape"))
  }
  let mut acc : Int32 = 0
  for i = 0; i < 4; i = i + 1 {
    match hex_val(self.chars[self.pos + i]) {
      Some(v) => acc = (acc << 4) | v
      None =>
        return Err(Syntax(self.pos + i, "invalid hex digit in \\u escape"))
    }
  }
  self.pos = self.pos + 4
  Ok(acc)
}

///|
fn JParser::parse_string(self : JParser) -> Result[String, JsonParseErr] {
  let start = self.pos
  match self.peek() {
    Some('"') => self.pos = self.pos + 1
    _ => return Err(Syntax(start, "expected '\"'"))
  }
  let out = StringBuilder::StringBuilder()
  while self.pos < self.chars.length() {
    let ch = self.chars[self.pos]
    self.pos = self.pos + 1
    if ch == '"' {
      return Ok(out.to_string())
    }
    if ch.to_int() < 0x20 {
      return Err(Syntax(self.pos - 1, "unescaped control character in string"))
    }
    if ch == '\\' {
      if self.eof() {
        return Err(Syntax(self.pos, "unterminated escape sequence"))
      }
      let esc = self.chars[self.pos]
      self.pos = self.pos + 1
      match esc {
        '"' => out.write_char('"')
        '\\' => out.write_char('\\')
        '/' => out.write_char('/')
        'b' => out.write_char('\b')
        'f' => out.write_char('\u{0c}')
        'n' => out.write_char('\n')
        'r' => out.write_char('\r')
        't' => out.write_char('\t')
        'u' => {
          let code = match self.parse_hex4() {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          if code >= 0xD800 && code <= 0xDBFF {
            // High surrogate: must be followed by \u low surrogate
            if self.pos + 2 > self.chars.length() ||
              self.chars[self.pos] != '\\' ||
              self.chars[self.pos + 1] != 'u' {
              return Err(Syntax(self.pos, "unpaired high surrogate"))
            }
            self.pos = self.pos + 2
            let low = match self.parse_hex4() {
              Ok(v) => v
              Err(e) => return Err(e)
            }
            if low < 0xDC00 || low > 0xDFFF {
              return Err(Syntax(self.pos, "invalid low surrogate"))
            }
            let cp = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
            out.write_char(cp.unsafe_to_char())
          } else if code >= 0xDC00 && code <= 0xDFFF {
            return Err(Syntax(self.pos, "unexpected low surrogate"))
          } else {
            out.write_char(code.unsafe_to_char())
          }
        }
        _ => return Err(Syntax(self.pos - 1, "invalid escape character"))
      }
    } else {
      out.write_char(ch)
    }
  }
  Err(Syntax(start, "unterminated string"))
}

///|
fn JParser::parse_int(self : JParser) -> Result[Int32, JsonParseErr] {
  let start = self.pos
  let mut neg = false
  match self.peek() {
    Some('-') => {
      neg = true
      self.pos = self.pos + 1
    }
    _ => ()
  }
  let digit_start = self.pos
  let raw = StringBuilder::StringBuilder()
  if neg {
    raw.write_char('-')
  }
  let mut acc : Int64 = 0L
  let mut digits : Int32 = 0
  while self.pos < self.chars.length() {
    let ch = self.chars[self.pos]
    let c = ch.to_int()
    if c >= 48 && c <= 57 {
      if digits == 1 && acc == 0L {
        return Err(BadNumber("leading zero in integer"))
      }
      digits = digits + 1
      if digits > 10 {
        return Err(BadNumber("integer out of Int32 range"))
      }
      acc = acc * 10L + (c - 48).to_int64()
      raw.write_char(ch)
      self.pos = self.pos + 1
    } else {
      break
    }
  }
  if digits == 0 {
    return Err(Syntax(digit_start, "expected digit"))
  }
  // Reject fractional or exponent parts: manifest numbers are exact integers.
  match self.peek() {
    Some('.') | Some('e') | Some('E') =>
      return Err(BadNumber("non-integer JSON number is not allowed"))
    _ => ()
  }
  let signed = if neg { -acc } else { acc }
  if signed < -2147483648L || signed > 2147483647L {
    return Err(BadNumber("integer \{raw.to_string()} out of Int32 range"))
  }
  let _ = start
  Ok(signed.to_int())
}

///|
fn JParser::parse_value(
  self : JParser,
  depth : Int32,
) -> Result[JVal, JsonParseErr] {
  if depth > MAX_JSON_DEPTH {
    return Err(TooDeep)
  }
  self.skip_ws()
  match self.peek() {
    None => Err(Syntax(self.pos, "unexpected end of input"))
    Some('n') =>
      match self.expect_literal("null") {
        Ok(_) => Ok(JNull)
        Err(e) => Err(e)
      }
    Some('t') =>
      match self.expect_literal("true") {
        Ok(_) => Ok(JBool(true))
        Err(e) => Err(e)
      }
    Some('f') =>
      match self.expect_literal("false") {
        Ok(_) => Ok(JBool(false))
        Err(e) => Err(e)
      }
    Some('"') =>
      match self.parse_string() {
        Ok(s) => Ok(JStr(s))
        Err(e) => Err(e)
      }
    Some('[') => self.parse_array(depth + 1)
    Some('{') => self.parse_object(depth + 1)
    Some(ch) => {
      let c = ch.to_int()
      if ch == '-' || (c >= 48 && c <= 57) {
        match self.parse_int() {
          Ok(n) => Ok(JInt(n))
          Err(e) => Err(e)
        }
      } else {
        Err(Syntax(self.pos, "unexpected token"))
      }
    }
  }
}

///|
fn JParser::parse_array(
  self : JParser,
  depth : Int32,
) -> Result[JVal, JsonParseErr] {
  self.pos = self.pos + 1 // '['
  self.skip_ws()
  let items : Array[JVal] = []
  match self.peek() {
    Some(']') => {
      self.pos = self.pos + 1
      return Ok(JArr(items))
    }
    _ => ()
  }
  while true {
    match self.parse_value(depth) {
      Ok(v) => items.push(v)
      Err(e) => return Err(e)
    }
    self.skip_ws()
    match self.peek() {
      Some(',') => {
        self.pos = self.pos + 1
        continue
      }
      Some(']') => {
        self.pos = self.pos + 1
        return Ok(JArr(items))
      }
      _ => return Err(Syntax(self.pos, "expected ',' or ']' in array"))
    }
  }
  Err(Syntax(self.pos, "unterminated array"))
}

///|
fn JParser::parse_object(
  self : JParser,
  depth : Int32,
) -> Result[JVal, JsonParseErr] {
  self.pos = self.pos + 1 // '{'
  self.skip_ws()
  let entries : Array[(String, JVal)] = []
  let seen : Map[String, Bool] = Map([])
  match self.peek() {
    Some('}') => {
      self.pos = self.pos + 1
      return Ok(JObj(entries))
    }
    _ => ()
  }
  while true {
    self.skip_ws()
    let key = match self.parse_string() {
      Ok(k) => k
      Err(e) => return Err(e)
    }
    match seen.get(key) {
      Some(_) => return Err(DuplicateKey(key))
      None => seen.set(key, true)
    }
    self.skip_ws()
    match self.peek() {
      Some(':') => self.pos = self.pos + 1
      _ => return Err(Syntax(self.pos, "expected ':' after object key"))
    }
    let val = match self.parse_value(depth) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    entries.push((key, val))
    self.skip_ws()
    match self.peek() {
      Some(',') => {
        self.pos = self.pos + 1
        continue
      }
      Some('}') => {
        self.pos = self.pos + 1
        return Ok(JObj(entries))
      }
      _ => return Err(Syntax(self.pos, "expected ',' or '}' in object"))
    }
  }
  Err(Syntax(self.pos, "unterminated object"))
}

///|
fn parse_json_strict(text : String) -> Result[JVal, JsonParseErr] {
  if @textsize.oversized_utf8(text, MAX_MANIFEST_BYTES) is Some(size) {
    return Err(TooLarge(size, MAX_MANIFEST_BYTES))
  }
  // Reject UTF-8 BOM (U+FEFF)
  match text.get_char(0) {
    Some('\u{feff}') => return Err(Syntax(0, "UTF-8 BOM is not allowed"))
    _ => ()
  }
  let parser = JParser::new(text)
  let value = match parser.parse_value(0) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  parser.skip_ws()
  if !parser.eof() {
    return Err(Syntax(parser.pos, "trailing tokens after JSON document"))
  }
  Ok(value)
}
