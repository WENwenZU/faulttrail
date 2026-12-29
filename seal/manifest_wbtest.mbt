///| Tests for canonical sealing, all 6 Outcome types, CRLF/LF invariance,
/// non-empty note rejection, special IDs, and corrupted manifest rejection (Case I & K).

///|
test "text and bytes enforce the same UTF-8 ceiling on budget details" {
  let s = @session.Session::start(
    @version.Sequence::from_ids(["a", "b"]).unwrap(),
    limits=@engine.Limits::new(10, 1),
  ).unwrap()
  let m = create_seal(s).unwrap()
  let budget = m.outcome.budget.unwrap()
  let encoded = encode_manifest(m)
  let space = MAX_MANIFEST_BYTES - encoded.length() + budget.detail.length()
  let detail = "测😀".repeat(space / 7) + "a".repeat(space % 7)
  let text = encoded.replace(old=budget.detail, new=detail)
  assert_true(decode_manifest(text) is Ok(_))
  let over = text + " "
  assert_true(decode_manifest_bytes(utf8_bytes(over)) is Err(TooLarge(_, _)))
  guard decode_manifest(over) is Err(TooLarge(size, bound)) else {
    fail("the same manifest as text must exceed the byte ceiling")
  }
  assert_eq((size, bound), (MAX_MANIFEST_BYTES + 1, MAX_MANIFEST_BYTES))
}

///|
test "checked exports stay within v1 file limits even for in-memory sessions" {
  let seq = @version.Sequence::from_ids(["a", "b"]).unwrap()
  let at = @session.Session::start(
    seq,
    limits=@engine.Limits::new(100000, 100000000),
    attempt_limit=1000,
  ).unwrap()
  for _ in 0..<5000 {
    let obs = at.observe(0, @engine.Passed).unwrap()
    at.retract(obs.id).unwrap()
  }
  let valid = create_seal(at).unwrap()
  assert_eq(
    decode_manifest(encode_manifest_checked(valid).unwrap()).unwrap(),
    valid,
  )
  ignore(at.observe(1, @engine.Failed).unwrap())
  let over = create_seal(at).unwrap()
  assert_eq(verify_session(over, at).status, Verified)
  assert_true(decode_manifest(encode_manifest(over)) is Err(InvalidNumber(_)))
  assert_true(encode_manifest_checked(over) is Err(InvalidNumber(_)))
  for (a, o, p) in [(1001, 1, 1), (1, 100001, 1), (1, 1, 100000001)] {
    let s = @session.Session::start(
      seq,
      limits=@engine.Limits::new(o, p),
      attempt_limit=a,
    ).unwrap()
    let m = create_seal(s).unwrap()
    assert_true(encode_manifest_checked(m) is Err(InvalidNumber(_)))
  }
  let many = @version.Sequence::from_ids(
    Array::makei(10001, i => "v\{i}"),
    max_commits=10001,
  ).unwrap()
  let long = create_seal(@session.Session::start(many).unwrap()).unwrap()
  assert_true(encode_manifest_checked(long) is Err(InvalidSequence(_)))
  let bad = create_seal(
    @session.Session::start(seq).unwrap(),
    raw_session_sha256=Some("invalid"),
  ).unwrap()
  assert_true(encode_manifest_checked(bad) is Err(InvalidDigestFormat(_, _)))
}

///|
test "canonical seal round-trips cleanly across all six Outcome types" {
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2", "v3"]).unwrap()

  // 1. Insufficient
  let s_ins = @session.Session::start(seq).unwrap()
  let _ = s_ins.observe(0, @engine.Passed).unwrap()
  let m_ins = create_seal(s_ins).unwrap()
  assert_eq(m_ins.outcome.kind, "insufficient")
  assert_eq(decode_manifest(encode_manifest(m_ins)), Ok(m_ins))

  // 2. NeedObservation
  let s_need = @session.Session::start(seq).unwrap()
  let _ = s_need.observe(0, @engine.Passed).unwrap()
  let _ = s_need.observe(3, @engine.Failed).unwrap()
  let m_need = create_seal(s_need).unwrap()
  assert_eq(m_need.outcome.kind, "need-observation")
  assert_eq(decode_manifest(encode_manifest(m_need)), Ok(m_need))

  // 3. Located
  let s_loc = @session.Session::start(seq).unwrap()
  let _ = s_loc.observe(0, @engine.Passed).unwrap()
  let _ = s_loc.observe(2, @engine.Failed).unwrap()
  let _ = s_loc.observe(1, @engine.Passed).unwrap()
  let m_loc = create_seal(s_loc).unwrap()
  assert_eq(m_loc.outcome.kind, "located")
  assert_eq(decode_manifest(encode_manifest(m_loc)), Ok(m_loc))

  // 4. Ambiguous
  let s_amb = @session.Session::start(seq).unwrap()
  let _ = s_amb.observe(0, @engine.Passed).unwrap()
  let _ = s_amb.observe(1, @engine.BuildFailed).unwrap()
  let _ = s_amb.observe(2, @engine.TimedOut).unwrap()
  let _ = s_amb.observe(3, @engine.Failed).unwrap()
  let m_amb = create_seal(s_amb).unwrap()
  assert_eq(m_amb.outcome.kind, "ambiguous")
  assert_eq(decode_manifest(encode_manifest(m_amb)), Ok(m_amb))

  // 5. Conflict
  let s_conf = @session.Session::start(seq).unwrap()
  let _ = s_conf.observe(2, @engine.Passed).unwrap()
  let _ = s_conf.observe(1, @engine.Failed).unwrap()
  let m_conf = create_seal(s_conf).unwrap()
  assert_eq(m_conf.outcome.kind, "conflict")
  assert_eq(decode_manifest(encode_manifest(m_conf)), Ok(m_conf))

  // 6. Budget
  let s_bud = @session.Session::start(seq, limits=@engine.Limits::new(10, 1)).unwrap()
  let _ = s_bud.observe(0, @engine.Passed).unwrap()
  let _ = s_bud.observe(3, @engine.Failed).unwrap()
  let m_bud = create_seal(s_bud).unwrap()
  assert_eq(m_bud.outcome.kind, "budget")
  assert_eq(decode_manifest(encode_manifest(m_bud)), Ok(m_bud))
}

///|
test "LF vs CRLF session files and different revisions yield identical canonical seal_sha256" {
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let session = @session.Session::start(seq).unwrap()
  let _ = session.observe(0, @engine.Passed).unwrap()
  let _ = session.observe(2, @engine.Failed).unwrap()
  let _ = session.observe(1, @engine.Passed).unwrap()

  let lf_text = @sessionfile.encode(session, 1)
  let crlf_text = lf_text.replace_all(old="\n", new="\r\n")
  assert_true(lf_text != crlf_text)

  let f_lf = @sessionfile.decode(lf_text).unwrap()
  let f_crlf = @sessionfile.decode(crlf_text).unwrap()
  let f_rev9 = @sessionfile.decode(@sessionfile.encode(session, 9)).unwrap()

  let m_lf = create_seal_from_session_file(
    f_lf,
    raw_session_sha256=Some(sha256_utf8(lf_text)),
  ).unwrap()
  let m_crlf = create_seal_from_session_file(
    f_crlf,
    raw_session_sha256=Some(sha256_utf8(crlf_text)),
  ).unwrap()
  let m_rev9 = create_seal_from_session_file(f_rev9).unwrap()

  // Canonical investigation digests are identical across LF, CRLF and revision
  assert_eq(m_lf.digests, m_crlf.digests)
  assert_eq(m_lf.digests, m_rev9.digests)
  assert_eq(canonical_seal_payload(m_lf), canonical_seal_payload(m_crlf))
  // Raw file SHA-256 metadata explicitly distinguishes LF from CRLF bytes
  assert_true(
    m_lf.metadata.raw_session_sha256 != m_crlf.metadata.raw_session_sha256,
  )
}

///|
test "different probe types mapping to Skip produce distinct events_sha256" {
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let s_bf = @session.Session::start(seq).unwrap()
  let _ = s_bf.observe(1, @engine.BuildFailed).unwrap()
  let s_to = @session.Session::start(seq).unwrap()
  let _ = s_to.observe(1, @engine.TimedOut).unwrap()
  let s_sk = @session.Session::start(seq).unwrap()
  let _ = s_sk.observe(1, @engine.Skipped).unwrap()

  let m_bf = create_seal(s_bf).unwrap()
  let m_to = create_seal(s_to).unwrap()
  let m_sk = create_seal(s_sk).unwrap()

  assert_true(m_bf.digests.events_sha256 != m_to.digests.events_sha256)
  assert_true(m_to.digests.events_sha256 != m_sk.digests.events_sha256)
  assert_true(m_bf.digests.seal_sha256 != m_sk.digests.seal_sha256)
}

///|
test "non-empty observation note is rejected instead of silently dropped" {
  let seq = @version.Sequence::from_ids(["v0", "v1"]).unwrap()
  let session = @session.Session::start(seq).unwrap()
  let _ = session.observe(0, @engine.Passed, note="extra detail").unwrap()
  match create_seal(session) {
    Err(UnsupportedNote(id)) => assert_eq(id, 0)
    _ => assert_true(false)
  }
}

///|
test "Case K: special identifiers survive canonical seal without Markdown encoding" {
  let ids = [
    "v|1", "a\\|b", "_v1_", "==v2==", "++v4++", "<b>x</b>", "www.example.com", "a\"b\\c,d:e",
  ]
  let seq = @version.Sequence::from_ids(ids).unwrap()
  let session = @session.Session::start(seq).unwrap()
  let _ = session.observe(0, @engine.Passed).unwrap()
  let _ = session.observe(1, @engine.Failed).unwrap()
  let manifest = create_seal(session).unwrap()
  let encoded = encode_manifest(manifest)
  assert_true(!encoded.contains("&#61;"))
  assert_true(!encoded.contains("&#124;"))
  let decoded = decode_manifest(encoded).unwrap()
  assert_eq(decoded.commits, ids)
  assert_eq(decoded.outcome.located, Some({ index: 1, commit_id: "a\\|b", }))
  assert_eq(compute_digests(decoded), decoded.digests)
}

///|
test "Case I: corrupted and unsupported manifests are rejected cleanly" {
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let session = @session.Session::start(seq).unwrap()
  let _ = session.observe(0, @engine.Passed).unwrap()
  let _ = session.observe(2, @engine.Failed).unwrap()
  let _ = session.observe(1, @engine.Passed).unwrap()
  let good = encode_manifest(create_seal(session).unwrap())

  // Truncated
  assert_true(decode_manifest(good[:40].to_owned()) is Err(InvalidJson(_)))

  // Invalid UTF-8 bytes
  assert_true(
    decode_manifest_bytes(Bytes::from_array([b'{', b'\xff', b'}']))
    is Err(InvalidUtf8(_)),
  )

  // Unsupported algorithm
  let bad_alg = good.replace(
    old="\"digest_algorithm\": \"sha256\"",
    new="\"digest_algorithm\": \"md5\"",
  )
  match decode_manifest(bad_alg) {
    Err(UnsupportedAlgorithm(a)) => assert_eq(a, "md5")
    _ => assert_true(false)
  }

  // Unsupported format version
  let bad_fv = good.replace(
    old="\"format_version\": 1",
    new="\"format_version\": 99",
  )
  match decode_manifest(bad_fv) {
    Err(UnsupportedFormatVersion(v)) => assert_eq(v, 99)
    _ => assert_true(false)
  }

  // Unsupported semantic version
  let bad_sv = good.replace(
    old="\"semantic_version\": 1",
    new="\"semantic_version\": 2",
  )
  match decode_manifest(bad_sv) {
    Err(UnsupportedSemanticVersion(v)) => assert_eq(v, 2)
    _ => assert_true(false)
  }

  // Count mismatch
  let bad_cnt = good.replace(
    old="\"commit_count\": 3",
    new="\"commit_count\": 4",
  )
  assert_true(decode_manifest(bad_cnt) is Err(CountMismatch(_, _, _)))

  // Invalid digest length/chars
  let bad_dig = good.replace(
    old="\"seal_sha256\": \"",
    new="\"seal_sha256\": \"ZZZ",
  )
  assert_true(decode_manifest(bad_dig) is Err(InvalidDigestFormat(_, _)))

  // Duplicate key
  let dup_key = good.replace(
    old="\"format_version\": 1,",
    new="\"format_version\": 1, \"format_version\": 1,",
  )
  assert_true(decode_manifest(dup_key) is Err(DuplicateKey(_)))

  // Missing required field
  let missing = good.replace(old="  \"format\": \"faulttrail-seal\",\n", new="")
  assert_true(decode_manifest(missing) is Err(MissingField(_)))

  // Wrong field type
  let wrong_type = good.replace(
    old="\"attempt_limit\": 1",
    new="\"attempt_limit\": \"1\"",
  )
  assert_true(decode_manifest(wrong_type) is Err(WrongType(_, _)))

  // Invalid event reference (commit mismatch)
  let bad_ref = good.replace(
    old="\"index\":0,\"commit\":\"v0\"",
    new="\"index\":0,\"commit\":\"v2\"",
  )
  assert_true(decode_manifest(bad_ref) is Err(InvalidEventReference(_, _)))

  // Non-integer number
  let bad_num = good.replace(
    old="\"attempt_limit\": 1",
    new="\"attempt_limit\": 1.5",
  )
  assert_true(decode_manifest(bad_num) is Err(InvalidNumber(_)))
}
