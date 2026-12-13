///| White-box CLI regression tests for `seal` and `verify`:
/// overwrite protection, external SHA-256 cross-check via Node.js crypto,
/// read-only verify, exit codes (0/1/2/7/8), and `--json` output.

///|
extern "js" fn node_sha256_utf8(
  make_hash : (String) -> CryptoHash,
  text : String,
) -> String =
  #| function(makeHash, text) {
  #|   return makeHash("sha256").update(text, "utf8").digest("hex");
  #| }

///|
fn build_case_a_on_disk(path : String) -> @sessionfile.SessionFile raise {
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let s = @session.Session::start(seq).unwrap()
  let _ = s.observe(0, @engine.Passed).unwrap()
  let _ = s.observe(2, @engine.Failed).unwrap()
  let _ = s.observe(1, @engine.Passed).unwrap()
  let rev = create(path, s).unwrap()
  assert_eq(rev, 1)
  load(path).unwrap()
}

///|
test "seal overwrite protection refuses session, aliases, existing files and directories" {
  let dir = make_export_scratch("seal_protect")
  let sub = "\{dir}/sub"
  let inner = "\{dir}/real_dir"
  let out_dir = "\{dir}/existing_dir"
  @fs.create_dir(sub) catch {
    _ => ()
  }
  @fs.create_dir(inner) catch {
    _ => ()
  }
  @fs.create_dir(out_dir) catch {
    _ => ()
  }

  let session_path = "\{inner}/s.session"
  let before = build_case_a_on_disk(session_path)
  let session_sha = file_sha256(session_path)

  let other_file = "\{dir}/plain.txt"
  @fs.write_string_to_file(other_file, "keep me\n") catch {
    _ => assert_true(false)
  }
  let other_sha = file_sha256(other_file)

  let other_session = "\{dir}/other.session"
  let _ = build_case_a_on_disk(other_session)
  let other_session_sha = file_sha256(other_session)

  // Same file, relative, absolute, ../ normalised
  assert_eq(
    cmd_seal(["--session", session_path, "--out", session_path]),
    EXIT_INPUT,
  )
  assert_eq(
    cmd_seal(["--session", session_path, "--out", "./\{session_path}"]),
    EXIT_INPUT,
  )
  assert_eq(
    cmd_seal(["--session", session_path, "--out", path_resolve(session_path)]),
    EXIT_INPUT,
  )
  assert_eq(
    cmd_seal([
      "--session",
      session_path,
      "--out",
      "\{sub}/../real_dir/s.session",
    ]),
    EXIT_INPUT,
  )

  // Existing regular file, existing other session, existing directory
  assert_eq(
    cmd_seal(["--session", session_path, "--out", other_file]),
    EXIT_INPUT,
  )
  assert_eq(file_sha256(other_file), other_sha)
  assert_eq(
    cmd_seal(["--session", session_path, "--out", other_session]),
    EXIT_INPUT,
  )
  assert_eq(file_sha256(other_session), other_session_sha)
  assert_eq(cmd_seal(["--session", session_path, "--out", out_dir]), EXIT_INPUT)

  // Windows case alias
  if platform_name() == "win32" {
    assert_eq(
      cmd_seal(["--session", session_path, "--out", "\{inner}/S.SESSION"]),
      EXIT_INPUT,
    )
  }

  // Hard link and directory junction/symlink when supported
  let hard = "\{dir}/hard.session"
  if try_hard_link(test_link_sync, session_path, hard).ok() {
    assert_eq(cmd_seal(["--session", session_path, "--out", hard]), EXIT_INPUT)
    assert_eq(file_sha256(hard), session_sha)
  }
  let dir_alias = "\{dir}/dir_alias"
  let dir_kind = if platform_name() == "win32" { "junction" } else { "dir" }
  if try_symlink(test_symlink_sync, path_resolve(inner), dir_alias, dir_kind).ok() {
    assert_eq(
      cmd_seal(["--session", session_path, "--out", "\{dir_alias}/s.session"]),
      EXIT_INPUT,
    )
  }

  // Fresh seal succeeds once, second seal to same path is refused
  let seal_path = "\{dir}/case_a.seal.json"
  assert_eq(cmd_seal(["--session", session_path, "--out", seal_path]), EXIT_OK)
  let seal_sha = file_sha256(seal_path)
  assert_eq(
    cmd_seal(["--session", session_path, "--out", seal_path]),
    EXIT_INPUT,
  )
  assert_eq(file_sha256(seal_path), seal_sha)

  // Original session intact and replayable, no temp leftovers
  assert_session_intact(
    session_path,
    session_sha,
    before.session.observations().length(),
    before.session.candidate_span(),
    before.session.outcome(),
  )
  assert_no_temp_leftovers(dir)
  assert_no_temp_leftovers(inner)
  drop_export_scratch(dir)
}

///|
test "seal_sha256 matches independent Node.js crypto SHA-256 over canonical_seal_payload" {
  let dir = make_export_scratch("seal_crypto_xcheck")
  let session_path = "\{dir}/s.session"
  let seal_path = "\{dir}/s.seal.json"
  let _ = build_case_a_on_disk(session_path)
  assert_eq(cmd_seal(["--session", session_path, "--out", seal_path]), EXIT_OK)

  let manifest = @seal.decode_manifest(read_text(seal_path).unwrap()).unwrap()
  let payload = @seal.canonical_seal_payload(manifest)
  let node_digest = node_sha256_utf8(create_hash, payload)
  assert_eq(manifest.digests.seal_sha256, node_digest)

  drop_export_scratch(dir)
}

///|
test "verify CLI exit codes (0/1/2/7/8), read-only guarantee, and JSON validity" {
  let dir = make_export_scratch("verify_cli")
  let session_path = "\{dir}/s.session"
  let seal_path = "\{dir}/s.seal.json"
  let _ = build_case_a_on_disk(session_path)
  assert_eq(cmd_seal(["--session", session_path, "--out", seal_path]), EXIT_OK)

  let session_sha = file_sha256(session_path)
  let seal_sha = file_sha256(seal_path)
  let manifest = @seal.decode_manifest(read_text(seal_path).unwrap()).unwrap()
  let anchor = manifest.digests.seal_sha256

  // Exit 0: verified with matching anchor (text & json)
  assert_eq(
    cmd_verify([
      "--session", session_path, "--seal", seal_path, "--expected-sha256", anchor,
    ]),
    EXIT_OK,
  )
  assert_eq(
    cmd_verify([
      "--session", session_path, "--seal", seal_path, "--expected-sha256", anchor,
      "--json",
    ]),
    EXIT_OK,
  )

  // Exit 7: mismatched external anchor
  let wrong_anchor = "0000000000000000000000000000000000000000000000000000000000000000"
  assert_eq(
    cmd_verify([
      "--session", session_path, "--seal", seal_path, "--expected-sha256", wrong_anchor,
    ]),
    EXIT_MISMATCH,
  )

  // Exit 2: invalid --expected-sha256 format, missing required args, unknown --force
  assert_eq(
    cmd_verify([
      "--session", session_path, "--seal", seal_path, "--expected-sha256", "short",
    ]),
    EXIT_USAGE,
  )
  assert_eq(cmd_seal(["--session", session_path]), EXIT_USAGE)
  assert_eq(
    cmd_seal(["--session", session_path, "--out", "\{dir}/x.json", "--force"]),
    EXIT_USAGE,
  )
  assert_eq(cmd_verify(["--session", session_path]), EXIT_USAGE)

  // Exit 7: Case B tampered session (Located v2 -> Located v1)
  let tampered_path = "\{dir}/tampered.session"
  let orig_text = read_text(session_path).unwrap()
  let tampered_text = orig_text.replace(
    old="record 2 1 passed 1 0",
    new="record 2 1 failed 1 0",
  )
  @fs.write_string_to_file(tampered_path, tampered_text) catch {
    _ => assert_true(false)
  }
  assert_eq(
    cmd_verify([
      "--session", tampered_path, "--seal", seal_path, "--expected-sha256", anchor,
    ]),
    EXIT_MISMATCH,
  )
  assert_eq(
    cmd_verify(["--session", tampered_path, "--seal", seal_path, "--json"]),
    EXIT_MISMATCH,
  )

  // Exit 1: corrupted manifest
  let bad_seal = "\{dir}/bad.seal.json"
  @fs.write_string_to_file(bad_seal, "{truncated") catch {
    _ => assert_true(false)
  }
  assert_eq(
    cmd_verify(["--session", session_path, "--seal", bad_seal]),
    EXIT_INPUT,
  )

  // Exit 8: unsupported manifest format_version
  let unsup_seal = "\{dir}/unsup.seal.json"
  let unsup_text = read_text(seal_path)
    .unwrap()
    .replace(old="\"format_version\": 1", new="\"format_version\": 99")
  @fs.write_string_to_file(unsup_seal, unsup_text) catch {
    _ => assert_true(false)
  }
  assert_eq(
    cmd_verify(["--session", session_path, "--seal", unsup_seal]),
    EXIT_UNSUPPORTED,
  )

  // Verify never modified either session or seal
  assert_eq(file_sha256(session_path), session_sha)
  assert_eq(file_sha256(seal_path), seal_sha)

  drop_export_scratch(dir)
}
