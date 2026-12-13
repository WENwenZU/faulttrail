///| Browser Wasm export entrypoint for FaultTrail (`--target wasm`).
///
/// Uses an explicit bounded byte-staging ABI so JS never depends on MoonBit's
/// internal heap layout and cannot hold stale TypedArray views across Wasm
/// linear-memory growth.

///|
const ABI_VERSION : Int32 = 1

///|
/// Allows staging slightly over MAX_MANIFEST_BYTES (8 MiB) so boundary tests
/// (e.g., 4 MiB + 1 or 8 MiB + 1) reach `@bridge`'s own size-limit checks
/// while preventing unbounded allocations.
const STAGE_HARD_CAP : Int32 = 8388608 + 1024

///|
let session_buf : Ref[FixedArray[Byte]] = { val: FixedArray::make(0, b'\x00'), }

///|
let session_len : Ref[Int32] = { val: 0, }

///|
let session_pos : Ref[Int32] = { val: 0, }

///|
let manifest_buf : Ref[FixedArray[Byte]] = {
  val: FixedArray::make(0, b'\x00'),
}

///|
let manifest_len : Ref[Int32] = { val: 0, }

///|
let manifest_pos : Ref[Int32] = { val: 0, }

///|
let expected_buf : Ref[FixedArray[Byte]] = {
  val: FixedArray::make(0, b'\x00'),
}

///|
let expected_len : Ref[Int32] = { val: 0, }

///|
let expected_pos : Ref[Int32] = { val: 0, }

///|
let out_buf : Ref[Bytes] = { val: b"", }

///|
let out_ok : Ref[Int32] = { val: 0, }

///|
let out_exit_code : Ref[Int32] = { val: 0, }

///|
#export_name("ft_abi_version")
pub fn ft_abi_version() -> Int32 {
  ABI_VERSION
}

///|
#export_name("ft_reset_buffers")
pub fn ft_reset_buffers() -> Unit {
  session_buf.val = FixedArray::make(0, b'\x00')
  session_len.val = 0
  session_pos.val = 0
  manifest_buf.val = FixedArray::make(0, b'\x00')
  manifest_len.val = 0
  manifest_pos.val = 0
  expected_buf.val = FixedArray::make(0, b'\x00')
  expected_len.val = 0
  expected_pos.val = 0
  out_buf.val = b""
  out_ok.val = 0
  out_exit_code.val = 0
}

///|
#export_name("ft_begin_session")
pub fn ft_begin_session(len : Int32) -> Int32 {
  if len < 0 || len > STAGE_HARD_CAP {
    return 0
  }
  session_buf.val = FixedArray::make(len, b'\x00')
  session_len.val = len
  session_pos.val = 0
  1
}

///|
#export_name("ft_push_session_u32")
pub fn ft_push_session_u32(word : Int32) -> Unit {
  let p = session_pos.val
  let cap = session_len.val
  if p + 4 <= cap {
    let arr = session_buf.val
    arr[p] = (word & 0xff).to_byte()
    arr[p + 1] = ((word >> 8) & 0xff).to_byte()
    arr[p + 2] = ((word >> 16) & 0xff).to_byte()
    arr[p + 3] = ((word >> 24) & 0xff).to_byte()
    session_pos.val = p + 4
  }
}

///|
#export_name("ft_push_session_byte")
pub fn ft_push_session_byte(b : Int32) -> Unit {
  let p = session_pos.val
  if p < session_len.val {
    session_buf.val[p] = (b & 0xff).to_byte()
    session_pos.val = p + 1
  }
}

///|
#export_name("ft_begin_manifest")
pub fn ft_begin_manifest(len : Int32) -> Int32 {
  if len < 0 || len > STAGE_HARD_CAP {
    return 0
  }
  manifest_buf.val = FixedArray::make(len, b'\x00')
  manifest_len.val = len
  manifest_pos.val = 0
  1
}

///|
#export_name("ft_push_manifest_u32")
pub fn ft_push_manifest_u32(word : Int32) -> Unit {
  let p = manifest_pos.val
  let cap = manifest_len.val
  if p + 4 <= cap {
    let arr = manifest_buf.val
    arr[p] = (word & 0xff).to_byte()
    arr[p + 1] = ((word >> 8) & 0xff).to_byte()
    arr[p + 2] = ((word >> 16) & 0xff).to_byte()
    arr[p + 3] = ((word >> 24) & 0xff).to_byte()
    manifest_pos.val = p + 4
  }
}

///|
#export_name("ft_push_manifest_byte")
pub fn ft_push_manifest_byte(b : Int32) -> Unit {
  let p = manifest_pos.val
  if p < manifest_len.val {
    manifest_buf.val[p] = (b & 0xff).to_byte()
    manifest_pos.val = p + 1
  }
}

///|
#export_name("ft_begin_expected")
pub fn ft_begin_expected(len : Int32) -> Int32 {
  if len < 0 || len > 1024 {
    return 0
  }
  expected_buf.val = FixedArray::make(len, b'\x00')
  expected_len.val = len
  expected_pos.val = 0
  1
}

///|
#export_name("ft_push_expected_byte")
pub fn ft_push_expected_byte(b : Int32) -> Unit {
  let p = expected_pos.val
  if p < expected_len.val {
    expected_buf.val[p] = (b & 0xff).to_byte()
    expected_pos.val = p + 1
  }
}

///|
fn staged_session() -> Bytes {
  Bytes::from_array(session_buf.val)
}

///|
fn staged_manifest() -> Bytes {
  Bytes::from_array(manifest_buf.val)
}

///|
fn staged_expected() -> String {
  if expected_len.val == 0 {
    return ""
  }
  let raw = Bytes::from_array(expected_buf.val)
  match @seal.decode_utf8_strict(raw) {
    Ok(s) => s
    Err(_) => "<invalid-utf8>"
  }
}

///|
fn set_json_out(json : String) -> Int32 {
  let bytes = @utf8.encode(json)
  out_buf.val = bytes
  out_ok.val = 1
  out_exit_code.val = 0
  bytes.length()
}

///|
fn set_raw_out(res : @bridge.RawExportResult) -> Int32 {
  out_ok.val = if res.ok { 1 } else { 0 }
  out_exit_code.val = res.exit_code
  if res.ok {
    out_buf.val = res.payload
  } else {
    out_buf.val = @utf8.encode(res.error_envelope)
  }
  out_buf.val.length()
}

///|
#export_name("ft_op_info")
pub fn ft_op_info() -> Int32 {
  set_json_out(@bridge.bridge_info_json())
}

///|
#export_name("ft_op_inspect")
pub fn ft_op_inspect() -> Int32 {
  set_json_out(@bridge.inspect_session_json(staged_session()))
}

///|
#export_name("ft_op_next")
pub fn ft_op_next() -> Int32 {
  set_json_out(@bridge.next_json(staged_session()))
}

///|
#export_name("ft_op_analyze")
pub fn ft_op_analyze() -> Int32 {
  set_json_out(@bridge.analyze_json(staged_session()))
}

///|
#export_name("ft_op_retest")
pub fn ft_op_retest() -> Int32 {
  set_json_out(@bridge.retest_json(staged_session()))
}

///|
#export_name("ft_op_seal")
pub fn ft_op_seal() -> Int32 {
  set_json_out(@bridge.seal_json(staged_session()))
}

///|
#export_name("ft_op_verify")
pub fn ft_op_verify() -> Int32 {
  set_json_out(
    @bridge.verify_json(staged_session(), staged_manifest(), staged_expected()),
  )
}

///|
#export_name("ft_op_export_next_raw")
pub fn ft_op_export_next_raw() -> Int32 {
  set_raw_out(@bridge.export_next_raw(staged_session()))
}

///|
#export_name("ft_op_export_analysis_json_raw")
pub fn ft_op_export_analysis_json_raw() -> Int32 {
  set_raw_out(@bridge.export_analysis_json_raw(staged_session()))
}

///|
#export_name("ft_op_export_retest_json_raw")
pub fn ft_op_export_retest_json_raw() -> Int32 {
  set_raw_out(@bridge.export_retest_json_raw(staged_session()))
}

///|
#export_name("ft_op_export_analysis_markdown_raw")
pub fn ft_op_export_analysis_markdown_raw() -> Int32 {
  set_raw_out(@bridge.export_analysis_markdown_raw(staged_session()))
}

///|
#export_name("ft_op_export_seal_raw")
pub fn ft_op_export_seal_raw() -> Int32 {
  set_raw_out(@bridge.export_seal_manifest_raw(staged_session()))
}

///|
#export_name("ft_op_export_verify_json_raw")
pub fn ft_op_export_verify_json_raw() -> Int32 {
  set_raw_out(
    @bridge.export_verify_json_raw(
      staged_session(),
      staged_manifest(),
      staged_expected(),
    ),
  )
}

///|
#export_name("ft_out_ok")
pub fn ft_out_ok() -> Int32 {
  out_ok.val
}

///|
#export_name("ft_out_exit_code")
pub fn ft_out_exit_code() -> Int32 {
  out_exit_code.val
}

///|
#export_name("ft_out_len")
pub fn ft_out_len() -> Int32 {
  out_buf.val.length()
}

///|
#export_name("ft_out_u32")
pub fn ft_out_u32(offset : Int32) -> Int32 {
  let b = out_buf.val
  if offset < 0 || offset + 4 > b.length() {
    return 0
  }
  let b0 = b[offset].to_int()
  let b1 = b[offset + 1].to_int()
  let b2 = b[offset + 2].to_int()
  let b3 = b[offset + 3].to_int()
  b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
}

///|
#export_name("ft_out_byte")
pub fn ft_out_byte(offset : Int32) -> Int32 {
  let b = out_buf.val
  if offset < 0 || offset >= b.length() {
    return 0
  }
  b[offset].to_int()
}
