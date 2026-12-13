///| Unit tests for UTF-8 encoding, SHA-256 standard vectors, and strict JSON parsing.

///|
test "SHA-256 matches standard NIST/FIPS test vectors" {
  assert_eq(
    sha256_utf8(""),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
  assert_eq(
    sha256_utf8("abc"),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
  assert_eq(
    sha256_bytes(Bytes::from_array([])),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
}

///|
test "strict UTF-8 round-trip and invalid sequence rejection" {
  let sample = "v0_abc_中文_🚀"
  let encoded = utf8_bytes(sample)
  assert_eq(decode_utf8_strict(encoded), Ok(sample))

  // Invalid leading byte 0xFF
  assert_true(decode_utf8_strict(Bytes::from_array([b'\xff'])) is Err(_))
  // Truncated 2-byte sequence
  assert_true(decode_utf8_strict(Bytes::from_array([b'\xc2'])) is Err(_))
  // Overlong encoding of '/'
  assert_true(
    decode_utf8_strict(Bytes::from_array([b'\xc0', b'\xaf'])) is Err(_),
  )
}

///|
test "strict JSON parser rejects BOM, duplicate keys, floats and trailing tokens" {
  // Valid document
  assert_true(
    parse_json_strict("{\"a\":1,\"b\":\"x\",\"c\":null,\"d\":true}") is Ok(_),
  )

  // Duplicate key rejected
  match parse_json_strict("{\"a\":1,\"a\":2}") {
    Err(DuplicateKey(k)) => assert_eq(k, "a")
    _ => assert_true(false)
  }

  // Float rejected
  match parse_json_strict("{\"a\":1.5}") {
    Err(BadNumber(_)) => assert_true(true)
    _ => assert_true(false)
  }

  // Trailing token rejected
  match parse_json_strict("{} {}") {
    Err(Syntax(_, _)) => assert_true(true)
    _ => assert_true(false)
  }

  // BOM rejected
  match parse_json_strict("\u{feff}{}") {
    Err(Syntax(_, _)) => assert_true(true)
    _ => assert_true(false)
  }
}

///|
test "SHA-256 hex validation and normalization" {
  let valid = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
  assert_true(is_valid_sha256_hex(valid))
  assert_true(
    !is_valid_sha256_hex(
      "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855",
    ),
  )
  assert_true(!is_valid_sha256_hex("abc"))
  assert_eq(
    normalize_expected_sha256(
      "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855",
    ),
    Ok(valid),
  )
  assert_true(normalize_expected_sha256("not-a-digest") is Err(_))
}
