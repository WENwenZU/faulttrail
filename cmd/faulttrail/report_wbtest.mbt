///| The shareable report: structure, redaction and replay status.

///|
fn report_session() -> @session.Session {
  let session = @session.Session::start(
    @version.Sequence::from_ids(["v0", "v1", "v2", "v3"]).unwrap(),
  ).unwrap()
  let _ = session.observe(0, @engine.Passed)
  let bad = session.observe(3, @engine.Failed).unwrap()
  let _ = session.observe(1, @engine.Skipped).unwrap()
  let _ = session.retract(bad.id)
  session
}

///|
test "a report carries the sequence, the evidence and the replay status" {
  let session = report_session()
  let text = render_report({ session, revision: 4, })
  assert_true(text.contains("# FaultTrail session report"))
  assert_true(text.contains("## Sequence"))
  assert_true(text.contains("| 0 | v0 |"))
  assert_true(text.contains("## Evidence"))
  assert_true(text.contains("| #1 | bad | 3 | v3 | 1 | retracted |"))
  assert_true(text.contains("## Result"))
  assert_true(text.contains("outcome: insufficient"))
  assert_true(text.contains("## Replay"))
  assert_true(text.contains("ok: 4 events replay to the same state"))
}

///|
test "a report contains no filesystem path" {
  let text = render_report({ session: report_session(), revision: 1, })
  assert_true(!text.contains(".session"))
  assert_true(!text.contains("C:"))
  assert_true(!text.contains("/"))
}

///|
/// Count unescaped `|` delimiters in a Markdown table row.
fn count_unescaped_pipes(line : String) -> Int32 {
  let mut count : Int32 = 0
  let mut backslashes : Int32 = 0
  for ch in line {
    if ch == '\\' {
      backslashes = backslashes + 1
    } else if ch == '|' {
      if backslashes % 2 == 0 {
        count = count + 1
      }
      backslashes = 0
    } else {
      backslashes = 0
    }
  }
  count
}

///|
fn assert_table_section_pipes(
  report : String,
  header : String,
  expected_pipes : Int32,
) -> Unit raise {
  let mut in_table = false
  let mut data_rows : Int32 = 0
  for raw in report.split("\n") {
    let line = raw.to_owned()
    if !in_table {
      if line == header {
        in_table = true
      }
    } else if line.length() == 0 {
      break
    } else {
      assert_eq(count_unescaped_pipes(line), expected_pipes)
      if !line.has_prefix("| ---") {
        data_rows = data_rows + 1
      }
    }
  }
  assert_true(in_table)
  assert_true(data_rows > 0)
}

///|
extern "js" fn render_markdown_via_pwsh(
  exec_fn : (String, FixedArray[String], ExecOptions) -> String,
  file_path : String,
) -> OpResult =
  #| function(execFn, filePath) {
  #|   try {
  #|     const opts = {
  #|       encoding: "utf8",
  #|       stdio: ["ignore", "pipe", "pipe"],
  #|       env: Object.assign({}, globalThis.process.env, { FT_MD_FILE: filePath }),
  #|     };
  #|     const script = "(Get-Content -Raw -LiteralPath $env:FT_MD_FILE | ConvertFrom-Markdown).Html";
  #|     const out = execFn("pwsh", ["-NoProfile", "-Command", script], opts);
  #|     return { ok: true, message: String(out || "") };
  #|   } catch (error) {
  #|     return { ok: false, message: String((error && error.message) || error) };
  #|   }
  #| }

///|
test "md_escape preserves ordinary ids and escapes markdown/html special characters" {
  assert_eq(md_escape("v0"), "v0")
  assert_eq(md_escape("release-1.0"), "release-1.0")
  assert_eq(md_escape("_v1_"), "\\_v1\\_")
  assert_eq(md_escape("__v1__"), "\\_\\_v1\\_\\_")
  assert_eq(md_escape("a_b_c"), "a\\_b\\_c")
  assert_eq(md_escape("v|1"), "v\\|1")
  assert_eq(md_escape("a|||b"), "a\\|\\|\\|b")
  assert_eq(md_escape("a\\|b"), "a\\\\\\|b")
  assert_eq(md_escape("a`b|c`"), "a\\`b\\|c\\`")
  assert_eq(
    md_escape("[x](https://example.com)"),
    "\\[x\\](https\\://example.com)",
  )
  assert_eq(md_escape("<b>x&y</b>"), "&lt;b&gt;x&amp;y&lt;/b&gt;")
  assert_eq(md_escape("&lt;b&gt;"), "&amp;lt;b&amp;gt;")
}

///|
test "special ids keep valid table columns in sequence, evidence and blocked tables" {
  let ids = [
    "v0", "_v1_", "__v1__", "v|1", "a|||b", "a\\|b", "a`b|c`", "[x](https://example.com)",
    "<b>x&y</b>", "v9",
  ]
  let seq = @version.Sequence::from_ids(ids).unwrap()
  let session = @session.Session::start(seq).unwrap()
  let _ = session.observe(0, @engine.Passed).unwrap()
  let _ = session.observe(1, @engine.Skipped).unwrap()
  let _ = session.observe(2, @engine.Skipped).unwrap()
  let _ = session.observe(3, @engine.Skipped).unwrap()
  let _ = session.observe(4, @engine.Skipped).unwrap()
  let _ = session.observe(5, @engine.Skipped).unwrap()
  let _ = session.observe(6, @engine.Skipped).unwrap()
  let _ = session.observe(7, @engine.Skipped).unwrap()
  let _ = session.observe(8, @engine.Skipped).unwrap()
  let _ = session.observe(9, @engine.Failed).unwrap()
  let report = render_report({ session, revision: 11, })

  assert_table_section_pipes(report, "| position | commit |", 3)
  assert_table_section_pipes(
    report, "| observation | verdict | position | commit | attempt | state |", 7,
  )
  assert_table_section_pipes(
    report, "| blocked candidate | position | reason |", 4,
  )

  assert_true(report.contains("| 1 | \\_v1\\_ |"))
  assert_true(report.contains("| 2 | \\_\\_v1\\_\\_ |"))
  assert_true(report.contains("| 3 | v\\|1 |"))
  assert_true(report.contains("| 4 | a\\|\\|\\|b |"))
  assert_true(report.contains("| 5 | a\\\\\\|b |"))
  assert_true(report.contains("| 6 | a\\`b\\|c\\` |"))
  assert_true(report.contains("| 7 | \\[x\\](https\\://example.com) |"))
  assert_true(report.contains("| 8 | &lt;b&gt;x&amp;y&lt;/b&gt; |"))
  assert_true(report.contains("| #1 | skip | 1 | \\_v1\\_ | 1 | active |"))
  assert_true(report.contains("| #3 | skip | 3 | v\\|1 | 1 | active |"))
  assert_true(
    report.contains(
      "| \\_v1\\_ | 1 | probed 1 time(s); the per-commit attempt limit is 1 |",
    ),
  )

  // Raw session data and JSON output must stay unescaped by Markdown rules.
  assert_eq(session.sequence().at(1), Some("_v1_"))
  assert_eq(session.sequence().at(2), Some("__v1__"))
  assert_eq(session.sequence().at(3), Some("v|1"))
  assert_eq(session.sequence().at(5), Some("a\\|b"))
  assert_eq(session.sequence().at(8), Some("<b>x&y</b>"))
  let json = outcome_json(session.outcome())
  assert_true(json.contains("\"commit\":\"_v1_\""))
  assert_true(json.contains("\"commit\":\"__v1__\""))
  assert_true(json.contains("\"commit\":\"v|1\""))
  assert_true(json.contains("\"commit\":\"a\\\\|b\""))
  assert_true(json.contains("\"commit\":\"<b>x&y</b>\""))
  assert_true(!json.contains("\\_v1\\_"))
  assert_true(!json.contains("v\\|1"))
  assert_true(!json.contains("&lt;b&gt;"))

  let encoded = @sessionfile.encode(session, 11)
  let decoded = @sessionfile.decode(encoded).unwrap()
  assert_eq(decoded.session.sequence().ids(), ids)
}

///|
test "located, next and conflict paragraphs escape special commit ids uniformly" {
  let ids = ["v0", "_v1_", "v|2", "<b>x</b>", "v4"]
  let seq = @version.Sequence::from_ids(ids).unwrap()

  // Located on _v1_
  let s_loc_u = @session.Session::start(seq).unwrap()
  let _ = s_loc_u.observe(0, @engine.Passed).unwrap()
  let _ = s_loc_u.observe(1, @engine.Failed).unwrap()
  let r_loc_u = render_report({ session: s_loc_u, revision: 3, })
  assert_true(r_loc_u.contains("located: \\_v1\\_ (position 1)"))
  assert_true(outcome_json(s_loc_u.outcome()).contains("\"commit\":\"_v1_\""))

  // Located on <b>x</b>
  let s_loc_h = @session.Session::start(seq).unwrap()
  let _ = s_loc_h.observe(2, @engine.Passed).unwrap()
  let _ = s_loc_h.observe(3, @engine.Failed).unwrap()
  let r_loc_h = render_report({ session: s_loc_h, revision: 3, })
  assert_true(r_loc_h.contains("located: &lt;b&gt;x&lt;/b&gt; (position 3)"))
  assert_true(!r_loc_h.contains("located: <b>x</b>"))
  assert_true(
    outcome_json(s_loc_h.outcome()).contains("\"commit\":\"<b>x</b>\""),
  )

  // NeedObservation suggesting v|2
  let s_next = @session.Session::start(seq).unwrap()
  let _ = s_next.observe(0, @engine.Passed).unwrap()
  let _ = s_next.observe(4, @engine.Failed).unwrap()
  let r_next = render_report({ session: s_next, revision: 3, })
  assert_true(r_next.contains("next: v\\|2 (position 2)"))
  assert_true(outcome_json(s_next.outcome()).contains("\"commit\":\"v|2\""))

  // Conflict referencing <b>x</b> and _v1_
  let s_conf = @session.Session::start(seq).unwrap()
  let _ = s_conf.observe(3, @engine.Passed).unwrap()
  let _ = s_conf.observe(1, @engine.Failed).unwrap()
  let r_conf = render_report({ session: s_conf, revision: 3, })
  assert_table_section_pipes(r_conf, "| position | commit |", 3)
  assert_table_section_pipes(
    r_conf, "| observation | verdict | position | commit | attempt | state |", 7,
  )
  assert_true(
    r_conf.contains(
      "conflict: record #0 (&lt;b&gt;x&lt;/b&gt;, position 3) against record #1 (\\_v1\\_, position 1)",
    ),
  )
  let conf_json = outcome_json(s_conf.outcome())
  assert_true(conf_json.contains("\"outcome\":\"conflict\""))
  assert_true(conf_json.contains("\"commit\":\"<b>x</b>\""))
  assert_true(conf_json.contains("\"commit\":\"_v1_\""))
}

///|
test "real Markdown renderer (ConvertFrom-Markdown) preserves literal special ids" {
  let dir = make_export_scratch("md_render")

  // Probe whether pwsh is available on this host
  let probe_path = "\{dir}/probe.md"
  @fs.write_string_to_file(probe_path, "ok\n") catch {
    _ => assert_true(false)
  }
  let probe = render_markdown_via_pwsh(
    test_exec_file_sync,
    path_resolve(probe_path),
  )
  if !probe.ok() {
    println(
      "unverified: pwsh ConvertFrom-Markdown unavailable: \{probe.message()}",
    )
    drop_export_scratch(dir)
    return
  }

  // Case 1: Located on _v1_ with full set of special IDs in sequence
  let ids = [
    "v0", "_v1_", "__v1__", "v|1", "a\\|b", "[x](https://example.com)", "<b>x</b>",
    "v7",
  ]
  let seq = @version.Sequence::from_ids(ids).unwrap()
  let s1 = @session.Session::start(seq).unwrap()
  let _ = s1.observe(0, @engine.Passed).unwrap()
  let _ = s1.observe(1, @engine.Failed).unwrap()
  let md1_path = "\{dir}/r1.md"
  @fs.write_string_to_file(
    md1_path,
    render_report({ session: s1, revision: 3, }),
  ) catch {
    _ => assert_true(false)
  }
  let html1 = render_markdown_via_pwsh(
    test_exec_file_sync,
    path_resolve(md1_path),
  )
  assert_true(html1.ok())
  let h1 = html1.message()
  assert_true(h1.contains("<td>_v1_</td>"))
  assert_true(h1.contains("<td>__v1__</td>"))
  assert_true(h1.contains("<td>v|1</td>"))
  assert_true(h1.contains("<td>a\\|b</td>"))
  assert_true(h1.contains("<td>[x](https://example.com)</td>"))
  assert_true(h1.contains("<td>&lt;b&gt;x&lt;/b&gt;</td>"))
  assert_true(h1.contains("<p>located: _v1_ (position 1)</p>"))
  assert_true(!h1.contains("<em>v1</em>"))
  assert_true(!h1.contains("<strong>v1</strong>"))
  assert_true(!h1.contains("<b>x</b>"))
  assert_true(!h1.contains("<a href="))

  // Case 2: Located on <b>x</b>
  let s2 = @session.Session::start(seq).unwrap()
  let _ = s2.observe(5, @engine.Passed).unwrap()
  let _ = s2.observe(6, @engine.Failed).unwrap()
  let md2_path = "\{dir}/r2.md"
  @fs.write_string_to_file(
    md2_path,
    render_report({ session: s2, revision: 3, }),
  ) catch {
    _ => assert_true(false)
  }
  let html2 = render_markdown_via_pwsh(
    test_exec_file_sync,
    path_resolve(md2_path),
  )
  assert_true(html2.ok())
  let h2 = html2.message()
  assert_true(h2.contains("<p>located: &lt;b&gt;x&lt;/b&gt; (position 6)</p>"))
  assert_true(!h2.contains("<b>x</b>"))

  // Case 3: Conflict referencing <b>x</b> and _v1_
  let s3 = @session.Session::start(seq).unwrap()
  let _ = s3.observe(6, @engine.Passed).unwrap()
  let _ = s3.observe(1, @engine.Failed).unwrap()
  let md3_path = "\{dir}/r3.md"
  @fs.write_string_to_file(
    md3_path,
    render_report({ session: s3, revision: 3, }),
  ) catch {
    _ => assert_true(false)
  }
  let html3 = render_markdown_via_pwsh(
    test_exec_file_sync,
    path_resolve(md3_path),
  )
  assert_true(html3.ok())
  let h3 = html3.message()
  assert_true(
    h3.contains(
      "<p>conflict: record #0 (&lt;b&gt;x&lt;/b&gt;, position 6) against record #1 (_v1_, position 1)</p>",
    ),
  )
  assert_true(!h3.contains("<b>x</b>"))
  assert_true(!h3.contains("<em>v1</em>"))

  drop_export_scratch(dir)
}
