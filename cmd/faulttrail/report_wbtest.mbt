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
test "export distinguishes a candidate from a writable next step at each limit" {
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let s = @session.Session::start(seq).unwrap()
  let _ = s.observe(0, @engine.Passed).unwrap()
  let _ = s.observe(2, @engine.Failed).unwrap()
  let normal = render_report({
    session: s,
    revision: @sessionfile.MAX_REVISION - 1,
  })
  assert_true(normal.contains("next: v1 (position 1)"))
  let blocked = render_report({
    session: s,
    revision: @sessionfile.MAX_REVISION,
  })
  assert_true(blocked.contains("Session revision limit reached."))
  assert_false(blocked.contains("next: v1"))
  for _ in 0..<((@sessionfile.MAX_EVENTS - 2) / 2) {
    let obs = s.observe(0, @engine.Skipped).unwrap()
    let _ = s.retract(obs.id).unwrap()
  }
  let full = render_report({
    session: s,
    revision: @sessionfile.MAX_EVENTS + 1,
  })
  assert_true(full.contains("Session event limit reached."))
  assert_false(full.contains("Observation budget exhausted."))
  assert_false(full.contains("next: v1"))
  let limited = @session.Session::start(
    seq,
    limits=@engine.Limits::new(2, 1000000),
  ).unwrap()
  let _ = limited.observe(0, @engine.Passed).unwrap()
  let _ = limited.observe(2, @engine.Failed).unwrap()
  let both = render_report({
    session: limited,
    revision: @sessionfile.MAX_REVISION,
  })
  assert_true(both.contains("Observation budget exhausted."))
  assert_true(both.contains("Session revision limit reached."))
  assert_false(both.contains("next: v1"))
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
extern "js" fn verify_rendered_sequence_via_pwsh(
  exec_fn : (String, FixedArray[String], ExecOptions) -> String,
  md_file_path : String,
  expected_ids : FixedArray[String],
) -> OpResult =
  #| function(execFn, mdFilePath, expectedIds) {
  #|   try {
  #|     const opts = {
  #|       encoding: "utf8",
  #|       stdio: ["ignore", "pipe", "pipe"],
  #|       env: Object.assign({}, globalThis.process.env, { FT_MD_FILE: mdFilePath }),
  #|     };
  #|     const script = [
  #|       "$html = (Get-Content -Raw -LiteralPath $env:FT_MD_FILE | ConvertFrom-Markdown).Html",
  #|       "$rows = [regex]::Matches($html, '<tr>\\s*<td>(\\d+)</td>\\s*<td>(.*?)</td>\\s*</tr>', [System.Text.RegularExpressions.RegexOptions]::Singleline)",
  #|       "$out = [System.Collections.Generic.List[string]]::new()",
  #|       "foreach ($m in $rows) {",
  #|       "  $idx = $m.Groups[1].Value",
  #|       "  $cell = $m.Groups[2].Value",
  #|       "  if ($cell -match '<[^>]+>') { $out.Add('TAG:' + $idx + ':' + $cell) }",
  #|       "  else { $out.Add('OK:' + $idx + ':' + [System.Net.WebUtility]::HtmlDecode($cell)) }",
  #|       "}",
  #|       "[string]::Join(\"`n\", $out)",
  #|     ].join("\n");
  #|     const out = String(execFn("pwsh", ["-NoProfile", "-Command", script], opts) || "");
  #|     const lines = out.split(/\r?\n/).filter((l) => l.length > 0);
  #|     if (lines.length !== expectedIds.length) {
  #|       return { ok: false, message: `row count mismatch: got ${lines.length}, expected ${expectedIds.length}` };
  #|     }
  #|     for (let i = 0; i < expectedIds.length; i++) {
  #|       const want = `OK:${i}:${expectedIds[i]}`;
  #|       if (lines[i] !== want) {
  #|         return { ok: false, message: `row ${i} mismatch: got ${lines[i]}, expected ${want}` };
  #|       }
  #|     }
  #|     return { ok: true, message: `verified ${expectedIds.length} rendered rows` };
  #|   } catch (error) {
  #|     return { ok: false, message: String((error && error.message) || error) };
  #|   }
  #| }

///|
test "md_escape preserves ordinary ids and uniformly encodes ASCII punctuation" {
  assert_eq(md_escape("v0"), "v0")
  assert_eq(md_escape("release-1"), "release-1")
  assert_eq(
    md_escape("85900586789763345a847f1d63ac54ad34241b3a"),
    "85900586789763345a847f1d63ac54ad34241b3a",
  )
  assert_eq(md_escape("_v1_"), "&#95;v1&#95;")
  assert_eq(md_escape("__v1__"), "&#95;&#95;v1&#95;&#95;")
  assert_eq(md_escape("==v2=="), "&#61;&#61;v2&#61;&#61;")
  assert_eq(md_escape("^v3^"), "&#94;v3&#94;")
  assert_eq(md_escape("++v4++"), "&#43;&#43;v4&#43;&#43;")
  assert_eq(md_escape("www.example.com"), "www&#46;example&#46;com")
  assert_eq(md_escape("v|1"), "v&#124;1")
  assert_eq(md_escape("a|||b"), "a&#124;&#124;&#124;b")
  assert_eq(md_escape("a\\|b"), "a&#92;&#124;b")
  assert_eq(md_escape("a`b|c`"), "a&#96;b&#124;c&#96;")
  assert_eq(
    md_escape("[x](https://example.com)"),
    "&#91;x&#93;&#40;https&#58;&#47;&#47;example&#46;com&#41;",
  )
  assert_eq(md_escape("<b>x&y</b>"), "&#60;b&#62;x&#38;y&#60;&#47;b&#62;")
  assert_eq(md_escape("&lt;b&gt;"), "&#38;lt&#59;b&#38;gt&#59;")
}

///|
test "special ids keep valid table columns in sequence, evidence and blocked tables" {
  let ids = [
    "v0", "_v1_", "__v1__", "==v2==", "^v3^", "++v4++", "www.example.com", "v|1",
    "a\\|b", "a`b|c`", "[x](https://example.com)", "<b>x&y</b>", "v12",
  ]
  let seq = @version.Sequence::from_ids(ids).unwrap()
  let session = @session.Session::start(seq).unwrap()
  let _ = session.observe(0, @engine.Passed).unwrap()
  for i = 1; i <= 11; i = i + 1 {
    let _ = session.observe(i, @engine.Skipped).unwrap()
  }
  let _ = session.observe(12, @engine.Failed).unwrap()
  let report = render_report({ session, revision: 14, })

  assert_table_section_pipes(report, "| position | commit |", 3)
  assert_table_section_pipes(
    report, "| observation | verdict | position | commit | attempt | state |", 7,
  )
  assert_table_section_pipes(
    report, "| blocked candidate | position | reason |", 4,
  )

  assert_true(report.contains("| 1 | &#95;v1&#95; |"))
  assert_true(report.contains("| 3 | &#61;&#61;v2&#61;&#61; |"))
  assert_true(report.contains("| 4 | &#94;v3&#94; |"))
  assert_true(report.contains("| 5 | &#43;&#43;v4&#43;&#43; |"))
  assert_true(report.contains("| 6 | www&#46;example&#46;com |"))
  assert_true(report.contains("| 7 | v&#124;1 |"))
  assert_true(
    report.contains("| #3 | skip | 3 | &#61;&#61;v2&#61;&#61; | 1 | active |"),
  )
  assert_true(
    report.contains(
      "| &#95;v1&#95; | 1 | probed 1 time(s); the per-commit attempt limit is 1 |",
    ),
  )

  // Raw session data and JSON output must stay unescaped by Markdown rules.
  assert_eq(session.sequence().at(1), Some("_v1_"))
  assert_eq(session.sequence().at(3), Some("==v2=="))
  assert_eq(session.sequence().at(4), Some("^v3^"))
  assert_eq(session.sequence().at(5), Some("++v4++"))
  assert_eq(session.sequence().at(6), Some("www.example.com"))
  assert_eq(session.sequence().at(7), Some("v|1"))
  assert_eq(session.sequence().at(8), Some("a\\|b"))
  assert_eq(session.sequence().at(11), Some("<b>x&y</b>"))
  let json = outcome_json(session.outcome())
  assert_true(json.contains("\"commit\":\"_v1_\""))
  assert_true(json.contains("\"commit\":\"==v2==\""))
  assert_true(json.contains("\"commit\":\"^v3^\""))
  assert_true(json.contains("\"commit\":\"++v4++\""))
  assert_true(json.contains("\"commit\":\"www.example.com\""))
  assert_true(json.contains("\"commit\":\"v|1\""))
  assert_true(json.contains("\"commit\":\"a\\\\|b\""))
  assert_true(json.contains("\"commit\":\"<b>x&y</b>\""))
  assert_true(!json.contains("&#61;"))
  assert_true(!json.contains("&#95;"))

  let encoded = @sessionfile.encode(session, 14)
  assert_true(!encoded.contains("&#61;"))
  let decoded = @sessionfile.decode(encoded).unwrap()
  assert_eq(decoded.session.sequence().ids(), ids)
}

///|
test "located, next and conflict paragraphs encode special commit ids uniformly" {
  let ids = [
    "v0", "_v1_", "==v2==", "^v3^", "++v4++", "www.example.com", "<b>x</b>", "v7",
  ]
  let seq = @version.Sequence::from_ids(ids).unwrap()

  // Located on ==v2==
  let s_loc_eq = @session.Session::start(seq).unwrap()
  let _ = s_loc_eq.observe(1, @engine.Passed).unwrap()
  let _ = s_loc_eq.observe(2, @engine.Failed).unwrap()
  let r_loc_eq = render_report({ session: s_loc_eq, revision: 3, })
  assert_true(r_loc_eq.contains("located: &#61;&#61;v2&#61;&#61; (position 2)"))
  assert_true(
    outcome_json(s_loc_eq.outcome()).contains("\"commit\":\"==v2==\""),
  )

  // Located on <b>x</b>
  let s_loc_h = @session.Session::start(seq).unwrap()
  let _ = s_loc_h.observe(5, @engine.Passed).unwrap()
  let _ = s_loc_h.observe(6, @engine.Failed).unwrap()
  let r_loc_h = render_report({ session: s_loc_h, revision: 3, })
  assert_true(
    r_loc_h.contains("located: &#60;b&#62;x&#60;&#47;b&#62; (position 6)"),
  )
  assert_true(!r_loc_h.contains("located: <b>x</b>"))
  assert_true(
    outcome_json(s_loc_h.outcome()).contains("\"commit\":\"<b>x</b>\""),
  )

  // NeedObservation suggesting ++v4++
  let s_next = @session.Session::start(seq).unwrap()
  let _ = s_next.observe(0, @engine.Passed).unwrap()
  let _ = s_next.observe(7, @engine.Failed).unwrap()
  let r_next = render_report({ session: s_next, revision: 3, })
  assert_true(r_next.contains("next: &#43;&#43;v4&#43;&#43; (position 4)"))
  assert_true(outcome_json(s_next.outcome()).contains("\"commit\":\"++v4++\""))

  // Conflict referencing <b>x</b> and ==v2==
  let s_conf = @session.Session::start(seq).unwrap()
  let _ = s_conf.observe(6, @engine.Passed).unwrap()
  let _ = s_conf.observe(2, @engine.Failed).unwrap()
  let r_conf = render_report({ session: s_conf, revision: 3, })
  assert_table_section_pipes(r_conf, "| position | commit |", 3)
  assert_table_section_pipes(
    r_conf, "| observation | verdict | position | commit | attempt | state |", 7,
  )
  assert_true(
    r_conf.contains(
      "conflict: record #0 (&#60;b&#62;x&#60;&#47;b&#62;, position 6) against record #1 (&#61;&#61;v2&#61;&#61;, position 2)",
    ),
  )
  let conf_json = outcome_json(s_conf.outcome())
  assert_true(conf_json.contains("\"outcome\":\"conflict\""))
  assert_true(conf_json.contains("\"commit\":\"<b>x</b>\""))
  assert_true(conf_json.contains("\"commit\":\"==v2==\""))
}

///|
test "real Markdown renderer (ConvertFrom-Markdown) preserves all ASCII 0x21..0x7E punctuation and counterexamples" {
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

  // Build deterministic coverage of all 32 printable ASCII punctuation chars
  // (0x21..0x7E non-alnum) in 5 positions (start, middle, end, single-paired,
  // double-paired = 160 samples) plus 10 named counterexamples = 170 samples.
  let ids : Array[String] = [
    "v0", "==v2==", "^v3^", "++v4++", "www.example.com", "_v1_", "__v1__", "[x](https://example.com)",
    "<b>x</b>", "a\\|b",
  ]
  for code = 33; code <= 126; code = code + 1 {
    let is_alnum = (code >= 48 && code <= 57) ||
      (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122)
    if !is_alnum {
      let p = code.unsafe_to_char().to_string()
      ids.push("\{p}v")
      ids.push("v\{p}1")
      ids.push("v\{p}")
      ids.push("\{p}v\{p}")
      ids.push("\{p}\{p}v\{p}\{p}")
    }
  }
  assert_eq(ids.length(), 170)

  let seq = @version.Sequence::from_ids(ids).unwrap()
  let s1 = @session.Session::start(seq).unwrap()
  let _ = s1.observe(0, @engine.Passed).unwrap()
  let _ = s1.observe(1, @engine.Failed).unwrap() // locates ==v2==
  let md1 = render_report({ session: s1, revision: 3, })
  assert_table_section_pipes(md1, "| position | commit |", 3)
  assert_table_section_pipes(
    md1, "| observation | verdict | position | commit | attempt | state |", 7,
  )
  let md1_path = "\{dir}/all_ascii.md"
  @fs.write_string_to_file(md1_path, md1) catch {
    _ => assert_true(false)
  }

  // 1. Verify all 170 Sequence table rows have zero injected HTML tags and
  // decode to the exact original IDs in a single pwsh ConvertFrom-Markdown call.
  let expected_fixed = FixedArray::from_array(ids)
  let seq_check = verify_rendered_sequence_via_pwsh(
    test_exec_file_sync,
    path_resolve(md1_path),
    expected_fixed,
  )
  assert_eq(seq_check.message(), "verified 170 rendered rows")
  assert_true(seq_check.ok())

  // 2. Verify Located paragraph and Evidence table on ==v2== + no unwanted tags.
  let html1 = render_markdown_via_pwsh(
    test_exec_file_sync,
    path_resolve(md1_path),
  )
  assert_true(html1.ok())
  let h1 = html1.message()
  assert_true(h1.contains("<p>located: ==v2== (position 1)</p>"))
  assert_true(h1.contains("<td>==v2==</td>"))
  assert_true(h1.contains("<td>^v3^</td>"))
  assert_true(h1.contains("<td>++v4++</td>"))
  assert_true(h1.contains("<td>www.example.com</td>"))
  assert_true(!h1.contains("<mark>"))
  assert_true(!h1.contains("<sup>"))
  assert_true(!h1.contains("<ins>"))
  assert_true(!h1.contains("<em>"))
  assert_true(!h1.contains("<strong>"))
  assert_true(!h1.contains("<b>x</b>"))
  assert_true(!h1.contains("<a href="))

  // 3. Verify Conflict paragraph referencing <b>x</b> and ==v2==.
  let s2 = @session.Session::start(seq).unwrap()
  let _ = s2.observe(8, @engine.Passed).unwrap()
  let _ = s2.observe(1, @engine.Failed).unwrap()
  let md2_path = "\{dir}/conflict.md"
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
  assert_true(
    h2.contains(
      "<p>conflict: record #0 (&lt;b&gt;x&lt;/b&gt;, position 8) against record #1 (==v2==, position 1)</p>",
    ),
  )
  assert_true(!h2.contains("<mark>"))
  assert_true(!h2.contains("<b>x</b>"))

  // 4. Verify raw JSON and encoded session bytes remain untouched.
  assert_true(outcome_json(s1.outcome()).contains("\"commit\":\"==v2==\""))
  let encoded = @sessionfile.encode(s1, 3)
  assert_true(!encoded.contains("&#61;"))
  assert_eq(@sessionfile.decode(encoded).unwrap().session.sequence().ids(), ids)

  drop_export_scratch(dir)
}
