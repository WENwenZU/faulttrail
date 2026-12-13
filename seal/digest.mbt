///| Deterministic UTF-8 encoding and SHA-256 hashing over pure MoonBit bytes.
///
/// Reuses `moonbitlang/x/crypto` so both JS and Wasm targets compute identical
/// digests without any platform crypto bindings.

///|
/// Encode a MoonBit string to UTF-8 bytes without a BOM.
pub fn utf8_bytes(text : String) -> Bytes {
  let out : Array[Byte] = []
  for ch in text {
    let cp = ch.to_int()
    if cp <= 0x7F {
      out.push(cp.to_byte())
    } else if cp <= 0x7FF {
      out.push((0xC0 | (cp >> 6)).to_byte())
      out.push((0x80 | (cp & 0x3F)).to_byte())
    } else if cp <= 0xFFFF {
      out.push((0xE0 | (cp >> 12)).to_byte())
      out.push((0x80 | ((cp >> 6) & 0x3F)).to_byte())
      out.push((0x80 | (cp & 0x3F)).to_byte())
    } else {
      out.push((0xF0 | (cp >> 18)).to_byte())
      out.push((0x80 | ((cp >> 12) & 0x3F)).to_byte())
      out.push((0x80 | ((cp >> 6) & 0x3F)).to_byte())
      out.push((0x80 | (cp & 0x3F)).to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// Decode UTF-8 bytes strictly, rejecting overlong encodings, UTF-16 surrogates,
/// truncated multi-byte sequences and out-of-range code points.
pub fn decode_utf8_strict(data : Bytes) -> Result[String, String] {
  let len = data.length()
  let out = StringBuilder::StringBuilder()
  let mut i = 0
  while i < len {
    let b0 = data[i].to_int()
    if b0 <= 0x7F {
      out.write_char(b0.unsafe_to_char())
      i = i + 1
    } else if b0 >= 0xC2 && b0 <= 0xDF {
      if i + 1 >= len {
        return Err("truncated 2-byte UTF-8 sequence at byte \{i}")
      }
      let b1 = data[i + 1].to_int()
      if (b1 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte at byte \{i + 1}")
      }
      let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
      out.write_char(cp.unsafe_to_char())
      i = i + 2
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      if i + 2 >= len {
        return Err("truncated 3-byte UTF-8 sequence at byte \{i}")
      }
      let b1 = data[i + 1].to_int()
      let b2 = data[i + 2].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte at byte \{i}")
      }
      if (b0 == 0xE0 && b1 < 0xA0) || (b0 == 0xED && b1 >= 0xA0) {
        return Err("overlong or surrogate UTF-8 sequence at byte \{i}")
      }
      let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
      out.write_char(cp.unsafe_to_char())
      i = i + 3
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      if i + 3 >= len {
        return Err("truncated 4-byte UTF-8 sequence at byte \{i}")
      }
      let b1 = data[i + 1].to_int()
      let b2 = data[i + 2].to_int()
      let b3 = data[i + 3].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte at byte \{i}")
      }
      if (b0 == 0xF0 && b1 < 0x90) || (b0 == 0xF4 && b1 >= 0x90) {
        return Err("overlong or out-of-range UTF-8 sequence at byte \{i}")
      }
      let cp = ((b0 & 0x07) << 18) |
        ((b1 & 0x3F) << 12) |
        ((b2 & 0x3F) << 6) |
        (b3 & 0x3F)
      out.write_char(cp.unsafe_to_char())
      i = i + 4
    } else {
      return Err("invalid UTF-8 leading byte at byte \{i}")
    }
  }
  Ok(out.to_string())
}

///|
fn hex_nibble(n : Int32) -> Char {
  if n < 10 {
    (48 + n).unsafe_to_char()
  } else {
    (87 + n).unsafe_to_char()
  }
}

///|
fn lower_hex(bytes : FixedArray[Byte]) -> String {
  let out = StringBuilder::StringBuilder()
  for i = 0; i < bytes.length(); i = i + 1 {
    let b = bytes[i].to_int()
    out.write_char(hex_nibble((b >> 4) & 0x0F))
    out.write_char(hex_nibble(b & 0x0F))
  }
  out.to_string()
}

///|
/// Compute SHA-256 over raw bytes and return 64 lowercase hex characters.
pub fn sha256_bytes(data : Bytes) -> String {
  lower_hex(@crypto.sha256(data))
}

///|
/// Compute SHA-256 over the UTF-8 encoding of `text` (no BOM).
pub fn sha256_utf8(text : String) -> String {
  sha256_bytes(utf8_bytes(text))
}

///|
/// Return true iff `text` is exactly 64 lowercase hexadecimal characters.
pub fn is_valid_sha256_hex(text : String) -> Bool {
  if text.length() != 64 {
    return false
  }
  for ch in text {
    let c = ch.to_int()
    let ok = (c >= 48 && c <= 57) || (c >= 97 && c <= 102)
    if !ok {
      return false
    }
  }
  true
}

///|
/// Validate and normalise a user-supplied expected SHA-256 hex string to
/// 64 lowercase hex characters.
pub fn normalize_expected_sha256(text : String) -> Result[String, String] {
  if text.length() != 64 {
    return Err(
      "expected SHA-256 must be 64 hex characters, got \{text.length()}",
    )
  }
  let out = StringBuilder::StringBuilder()
  for ch in text {
    let c = ch.to_int()
    if (c >= 48 && c <= 57) || (c >= 97 && c <= 102) {
      out.write_char(ch)
    } else if c >= 65 && c <= 70 {
      out.write_char((c + 32).unsafe_to_char())
    } else {
      return Err("expected SHA-256 contains non-hex character")
    }
  }
  Ok(out.to_string())
}
