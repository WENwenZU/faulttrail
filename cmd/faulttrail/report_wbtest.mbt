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
test "md_table_cell preserves ordinary ids and escapes special markdown/html characters" {
  assert_eq(md_table_cell("v0"), "v0")
  assert_eq(md_table_cell("release-1.0_rc2"), "release-1.0_rc2")
  assert_eq(md_table_cell("v|1"), "v\\|1")
  assert_eq(md_table_cell("a|||b"), "a\\|\\|\\|b")
  assert_eq(md_table_cell("a\\|b"), "a\\\\\\|b")
  assert_eq(md_table_cell("a`b|c`"), "a\\`b\\|c\\`")
  assert_eq(
    md_table_cell("[x](https://example.com)"),
    "\\[x\\](https://example.com)",
  )
  assert_eq(md_table_cell("<b>x&y</b>"), "&lt;b&gt;x&amp;y&lt;/b&gt;")
}

///|
test "special ids keep valid table columns in sequence, evidence and blocked tables" {
  let ids = [
    "v0", "v|1", "a|||b", "a\\|b", "a`b|c`", "[x](https://example.com)", "<b>x&y</b>",
    "v7",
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
  let _ = session.observe(7, @engine.Failed).unwrap()
  let report = render_report({ session, revision: 9, })

  assert_table_section_pipes(report, "| position | commit |", 3)
  assert_table_section_pipes(
    report, "| observation | verdict | position | commit | attempt | state |", 7,
  )
  assert_table_section_pipes(
    report, "| blocked candidate | position | reason |", 4,
  )

  assert_true(report.contains("| 1 | v\\|1 |"))
  assert_true(report.contains("| 2 | a\\|\\|\\|b |"))
  assert_true(report.contains("| 3 | a\\\\\\|b |"))
  assert_true(report.contains("| 4 | a\\`b\\|c\\` |"))
  assert_true(report.contains("| 5 | \\[x\\](https://example.com) |"))
  assert_true(report.contains("| 6 | &lt;b&gt;x&amp;y&lt;/b&gt; |"))
  assert_true(report.contains("| #1 | skip | 1 | v\\|1 | 1 | active |"))
  assert_true(
    report.contains(
      "| v\\|1 | 1 | probed 1 time(s); the per-commit attempt limit is 1 |",
    ),
  )

  // Raw session data and JSON output must stay unescaped by Markdown rules.
  assert_eq(session.sequence().at(1), Some("v|1"))
  assert_eq(session.sequence().at(3), Some("a\\|b"))
  assert_eq(session.sequence().at(6), Some("<b>x&y</b>"))
  let json = outcome_json(session.outcome())
  assert_true(json.contains("\"commit\":\"v|1\""))
  assert_true(json.contains("\"commit\":\"a\\\\|b\""))
  assert_true(json.contains("\"commit\":\"<b>x&y</b>\""))
  assert_true(!json.contains("v\\|1"))
  assert_true(!json.contains("&lt;b&gt;"))

  let encoded = @sessionfile.encode(session, 9)
  let decoded = @sessionfile.decode(encoded).unwrap()
  assert_eq(decoded.session.sequence().ids(), ids)
}

///|
test "conflict report preserves table structure with special commit ids" {
  let ids = ["v0", "v|1", "a`b", "<b>c</b>"]
  let seq = @version.Sequence::from_ids(ids).unwrap()
  let session = @session.Session::start(seq).unwrap()
  let _ = session.observe(2, @engine.Passed).unwrap()
  let _ = session.observe(1, @engine.Failed).unwrap()
  let report = render_report({ session, revision: 3, })

  assert_table_section_pipes(report, "| position | commit |", 3)
  assert_table_section_pipes(
    report, "| observation | verdict | position | commit | attempt | state |", 7,
  )
  assert_true(report.contains("outcome: conflict"))
  assert_true(report.contains("| #0 | good | 2 | a\\`b | 1 | active |"))
  assert_true(report.contains("| #1 | bad | 1 | v\\|1 | 1 | active |"))
  assert_true(report.contains("conflict: record #0 (a`b, position 2)"))

  let json = outcome_json(session.outcome())
  assert_true(json.contains("\"outcome\":\"conflict\""))
  assert_true(json.contains("\"commit\":\"v|1\""))
  assert_true(json.contains("\"commit\":\"a`b\""))
}
