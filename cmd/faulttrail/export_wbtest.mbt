///| White-box regression tests for `export` overwrite protection.
///
/// Covers exact match, relative/absolute/normalised path aliases, Windows case
/// aliases, hard links, symlinks and directory aliases (when supported by the
/// host), directories, pre-existing files, second sessions, repeated export,
/// and stdout export. Every refusal asserts exit code 1, byte-for-byte
/// preservation via SHA-256, successful replay, preserved observations /
/// candidate span / outcome, and no leftover temporary files.

///|
#module("node:fs")
extern "js" fn test_read_bytes_sync(path : String) -> Bytes = "readFileSync"

///|
#module("node:fs")
extern "js" fn test_link_sync(existing : String, new_path : String) -> Unit = "linkSync"

///|
#module("node:fs")
extern "js" fn test_symlink_sync(
  target : String,
  path : String,
  kind : String,
) -> Unit = "symlinkSync"

///|
#module("node:fs")
extern "js" fn test_rm_sync(path : String, options : RmOptions) -> Unit = "rmSync"

///|
#external
priv type RmOptions

///|
extern "js" fn rm_recursive_options() -> RmOptions =
  #| () => ({ recursive: true, force: true })

///|
#module("node:path")
extern "js" fn path_resolve(p : String) -> String = "resolve"

///|
#module("node:crypto")
extern "js" fn create_hash(algorithm : String) -> CryptoHash = "createHash"

///|
#external
priv type CryptoHash

///|
extern "js" fn sha256_of_file(
  read_bytes : (String) -> Bytes,
  make_hash : (String) -> CryptoHash,
  path : String,
) -> String =
  #| function(readBytes, makeHash, path) {
  #|   const data = readBytes(path);
  #|   return makeHash("sha256").update(data).digest("hex");
  #| }

///|
extern "js" fn try_hard_link(
  link_fn : (String, String) -> Unit,
  existing : String,
  new_path : String,
) -> OpResult =
  #| function(linkFn, existing, newPath) {
  #|   try {
  #|     linkFn(existing, newPath);
  #|     return { ok: true, message: "" };
  #|   } catch (error) {
  #|     return { ok: false, message: String((error && error.message) || error) };
  #|   }
  #| }

///|
extern "js" fn try_symlink(
  symlink_fn : (String, String, String) -> Unit,
  target : String,
  link_path : String,
  kind : String,
) -> OpResult =
  #| function(symlinkFn, target, linkPath, kind) {
  #|   try {
  #|     symlinkFn(target, linkPath, kind);
  #|     return { ok: true, message: "" };
  #|   } catch (error) {
  #|     return { ok: false, message: String((error && error.message) || error) };
  #|   }
  #| }

///|
fn file_sha256(path : String) -> String {
  sha256_of_file(test_read_bytes_sync, create_hash, path)
}

///|
fn make_export_scratch(tag : String) -> String {
  let dir = "_tmp_export_test_\{tag}_\{process_id()}"
  test_rm_sync(dir, rm_recursive_options())
  @fs.create_dir(dir) catch {
    _ => ()
  }
  dir
}

///|
fn drop_export_scratch(dir : String) -> Unit {
  test_rm_sync(dir, rm_recursive_options())
}

///|
fn build_synthetic_session(path : String) -> @sessionfile.SessionFile raise {
  let sequence = @version.Sequence::from_ids(["v0", "v1", "v2", "v3"]).unwrap()
  let session = @session.Session::start(sequence).unwrap()
  let _ = session.observe(0, @engine.Passed).unwrap()
  let _ = session.observe(3, @engine.Failed).unwrap()
  let rev = create(path, session).unwrap()
  assert_eq(rev, 1)
  load(path).unwrap()
}

///|
fn assert_session_intact(
  session_path : String,
  expected_sha : String,
  expected_obs : Int32,
  expected_span : @engine.Span?,
  expected_outcome : @engine.Outcome,
) -> Unit raise {
  assert_eq(file_sha256(session_path), expected_sha)
  assert_eq(cmd_replay(["--session", session_path]), EXIT_OK)
  let reloaded = load(session_path).unwrap()
  assert_eq(reloaded.session.observations().length(), expected_obs)
  assert_eq(reloaded.session.candidate_span(), expected_span)
  assert_eq(reloaded.session.outcome(), expected_outcome)
}

///|
fn assert_no_temp_leftovers(dir : String) -> Unit raise {
  let entries = @fs.read_dir(dir) catch { _ => [] }
  for entry in entries {
    assert_true(!entry.contains(".tmp."))
  }
}

///|
test "export A: refuses when --session and --out are identical" {
  let dir = make_export_scratch("same")
  let session_path = "\{dir}/s.session"
  let before = build_synthetic_session(session_path)
  let sha = file_sha256(session_path)
  let code = cmd_export(["--session", session_path, "--out", session_path])
  assert_eq(code, EXIT_INPUT)
  assert_session_intact(
    session_path,
    sha,
    before.session.observations().length(),
    before.session.candidate_span(),
    before.session.outcome(),
  )
  assert_no_temp_leftovers(dir)
  drop_export_scratch(dir)
}

///|
test "export B: refuses when two relative paths refer to the same session" {
  let dir = make_export_scratch("rel")
  let session_path = "\{dir}/s.session"
  let alt_rel = "./\{dir}/s.session"
  let before = build_synthetic_session(session_path)
  let sha = file_sha256(session_path)
  let code = cmd_export(["--session", session_path, "--out", alt_rel])
  assert_eq(code, EXIT_INPUT)
  assert_session_intact(
    session_path,
    sha,
    before.session.observations().length(),
    before.session.candidate_span(),
    before.session.outcome(),
  )
  assert_no_temp_leftovers(dir)
  drop_export_scratch(dir)
}

///|
test "export C: refuses when absolute and relative paths refer to the same session" {
  let dir = make_export_scratch("abs")
  let session_path = "\{dir}/s.session"
  let abs_path = path_resolve(session_path)
  let before = build_synthetic_session(session_path)
  let sha = file_sha256(session_path)
  assert_eq(
    cmd_export(["--session", session_path, "--out", abs_path]),
    EXIT_INPUT,
  )
  assert_eq(
    cmd_export(["--session", abs_path, "--out", session_path]),
    EXIT_INPUT,
  )
  assert_session_intact(
    session_path,
    sha,
    before.session.observations().length(),
    before.session.candidate_span(),
    before.session.outcome(),
  )
  assert_no_temp_leftovers(dir)
  drop_export_scratch(dir)
}

///|
test "export D: refuses when ./ or ../ normalises to the same session" {
  let dir = make_export_scratch("norm")
  let sub = "\{dir}/sub"
  @fs.create_dir(sub) catch {
    _ => ()
  }
  let session_path = "\{dir}/s.session"
  let dotdot_path = "\{dir}/sub/../s.session"
  let before = build_synthetic_session(session_path)
  let sha = file_sha256(session_path)
  let code = cmd_export(["--session", session_path, "--out", dotdot_path])
  assert_eq(code, EXIT_INPUT)
  assert_session_intact(
    session_path,
    sha,
    before.session.observations().length(),
    before.session.candidate_span(),
    before.session.outcome(),
  )
  assert_no_temp_leftovers(dir)
  drop_export_scratch(dir)
}

///|
test "export E: refuses to overwrite an existing regular file" {
  let dir = make_export_scratch("regular")
  let session_path = "\{dir}/s.session"
  let other_path = "\{dir}/existing.txt"
  let before = build_synthetic_session(session_path)
  let session_sha = file_sha256(session_path)
  @fs.write_string_to_file(other_path, "do not overwrite me\n") catch {
    _ => assert_true(false)
  }
  let other_sha = file_sha256(other_path)
  let code = cmd_export(["--session", session_path, "--out", other_path])
  assert_eq(code, EXIT_INPUT)
  assert_eq(file_sha256(other_path), other_sha)
  assert_session_intact(
    session_path,
    session_sha,
    before.session.observations().length(),
    before.session.candidate_span(),
    before.session.outcome(),
  )
  assert_no_temp_leftovers(dir)
  drop_export_scratch(dir)
}

///|
test "export F: refuses to overwrite another valid session file" {
  let dir = make_export_scratch("other_session")
  let session_a = "\{dir}/a.session"
  let session_b = "\{dir}/b.session"
  let before_a = build_synthetic_session(session_a)
  let before_b = build_synthetic_session(session_b)
  let sha_a = file_sha256(session_a)
  let sha_b = file_sha256(session_b)
  let code = cmd_export(["--session", session_a, "--out", session_b])
  assert_eq(code, EXIT_INPUT)
  assert_session_intact(
    session_a,
    sha_a,
    before_a.session.observations().length(),
    before_a.session.candidate_span(),
    before_a.session.outcome(),
  )
  assert_session_intact(
    session_b,
    sha_b,
    before_b.session.observations().length(),
    before_b.session.candidate_span(),
    before_b.session.outcome(),
  )
  assert_no_temp_leftovers(dir)
  drop_export_scratch(dir)
}

///|
test "export G: refuses Windows case-insensitive path alias" {
  if platform_name() != "win32" {
    println("skip: case-insensitive path alias is Windows-specific")
    return
  }
  let dir = make_export_scratch("case")
  let session_path = "\{dir}/CaseCheck.session"
  let alias_path = "\{dir}/casecheck.SESSION"
  let before = build_synthetic_session(session_path)
  let sha = file_sha256(session_path)
  let code = cmd_export(["--session", session_path, "--out", alias_path])
  assert_eq(code, EXIT_INPUT)
  assert_session_intact(
    session_path,
    sha,
    before.session.observations().length(),
    before.session.candidate_span(),
    before.session.outcome(),
  )
  assert_no_temp_leftovers(dir)
  drop_export_scratch(dir)
}

///|
test "export H: refuses hard link, symlink and directory alias when supported" {
  let dir = make_export_scratch("links")
  let inner = "\{dir}/real_dir"
  @fs.create_dir(inner) catch {
    _ => ()
  }
  let session_path = "\{inner}/s.session"
  let before = build_synthetic_session(session_path)
  let sha = file_sha256(session_path)

  // Hard link
  let hard_path = "\{dir}/hard.session"
  let hard_res = try_hard_link(test_link_sync, session_path, hard_path)
  if hard_res.ok() {
    assert_eq(
      cmd_export(["--session", session_path, "--out", hard_path]),
      EXIT_INPUT,
    )
    assert_eq(file_sha256(hard_path), sha)
  } else {
    println("unverified: hard link creation unsupported: \{hard_res.message()}")
  }

  // Directory alias (junction on Windows, dir symlink on POSIX)
  let dir_alias = "\{dir}/dir_alias"
  let dir_kind = if platform_name() == "win32" { "junction" } else { "dir" }
  let dir_res = try_symlink(
    test_symlink_sync,
    path_resolve(inner),
    dir_alias,
    dir_kind,
  )
  if dir_res.ok() {
    let aliased_session = "\{dir_alias}/s.session"
    assert_eq(
      cmd_export(["--session", session_path, "--out", aliased_session]),
      EXIT_INPUT,
    )
    assert_eq(file_sha256(aliased_session), sha)
  } else {
    println(
      "unverified: directory alias creation unsupported: \{dir_res.message()}",
    )
  }

  // File symlink (may require privileges on Windows)
  let sym_path = "\{dir}/sym.session"
  let sym_res = try_symlink(
    test_symlink_sync,
    path_resolve(session_path),
    sym_path,
    "file",
  )
  if sym_res.ok() {
    assert_eq(
      cmd_export(["--session", session_path, "--out", sym_path]),
      EXIT_INPUT,
    )
  } else {
    println(
      "unverified: file symlink creation unsupported: \{sym_res.message()}",
    )
  }

  assert_session_intact(
    session_path,
    sha,
    before.session.observations().length(),
    before.session.candidate_span(),
    before.session.outcome(),
  )
  assert_no_temp_leftovers(dir)
  assert_no_temp_leftovers(inner)
  drop_export_scratch(dir)
}

///|
test "export I: refuses when --out is an existing directory" {
  let dir = make_export_scratch("outdir")
  let out_dir = "\{dir}/existing_dir"
  @fs.create_dir(out_dir) catch {
    _ => ()
  }
  let session_path = "\{dir}/s.session"
  let before = build_synthetic_session(session_path)
  let sha = file_sha256(session_path)
  let code = cmd_export(["--session", session_path, "--out", out_dir])
  assert_eq(code, EXIT_INPUT)
  assert_true(exists(out_dir))
  assert_session_intact(
    session_path,
    sha,
    before.session.observations().length(),
    before.session.candidate_span(),
    before.session.outcome(),
  )
  assert_no_temp_leftovers(dir)
  drop_export_scratch(dir)
}

///|
test "export J and K: writes a fresh file once and refuses a second export to the same file" {
  let dir = make_export_scratch("fresh_twice")
  let session_path = "\{dir}/s.session"
  let report_path = "\{dir}/report.md"
  let before = build_synthetic_session(session_path)
  let session_sha = file_sha256(session_path)

  // J: fresh target succeeds
  assert_eq(
    cmd_export(["--session", session_path, "--out", report_path]),
    EXIT_OK,
  )
  assert_true(exists(report_path))
  let report_text = read_text(report_path).unwrap()
  assert_true(report_text.contains("# FaultTrail session report"))
  assert_true(report_text.contains("## Sequence"))
  assert_true(report_text.contains("## Replay"))
  let report_sha = file_sha256(report_path)

  // K: second export to the same file is refused and leaves the report untouched
  assert_eq(
    cmd_export(["--session", session_path, "--out", report_path]),
    EXIT_INPUT,
  )
  assert_eq(file_sha256(report_path), report_sha)
  assert_session_intact(
    session_path,
    session_sha,
    before.session.observations().length(),
    before.session.candidate_span(),
    before.session.outcome(),
  )
  assert_no_temp_leftovers(dir)
  drop_export_scratch(dir)
}

///|
test "export L: succeeds to stdout when --out is omitted" {
  let dir = make_export_scratch("stdout")
  let session_path = "\{dir}/s.session"
  let before = build_synthetic_session(session_path)
  let session_sha = file_sha256(session_path)
  assert_eq(cmd_export(["--session", session_path]), EXIT_OK)
  assert_session_intact(
    session_path,
    session_sha,
    before.session.observations().length(),
    before.session.candidate_span(),
    before.session.outcome(),
  )
  assert_no_temp_leftovers(dir)
  drop_export_scratch(dir)
}
