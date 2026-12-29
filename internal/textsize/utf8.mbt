///|
/// Return the UTF-8 size only if the input exceeds the byte limit.
/// A UTF-16 code unit contributes at most three bytes, so most inputs
/// need no scan. Avoid allocating another copy of a large input.
pub fn oversized_utf8(text : String, limit : Int32) -> Int32? {
  if text.length() <= limit / 3 {
    return None
  }
  let mut size = 0L
  for ch in text {
    size += match ch.to_int() {
      0..<=0x7f => 1L
      0x80..<=0x7ff => 2L
      0x800..<=0xffff => 3L
      _ => 4L
    }
  }
  if size > limit.to_int64() {
    // The existing file error types carry Int32 byte counts.
    Some(size.min(2147483647L).to_int())
  } else {
    None
  }
}
