///|
test "long inversion runs retain both endpoints in distance then index order" {
  let half = 5000
  let n = 2 * half
  let ids = Array::makei(n, i => "c\{i}")
  let seq = @version.Sequence::from_ids(ids).unwrap()
  let session = @session.Session::start(seq).unwrap()
  for i in 0..<n {
    let probe = if i < half { @engine.Failed } else { @engine.Passed }
    ignore(session.observe(i, probe).unwrap())
  }
  let limited = @analysis.analyze_session(
    session,
    witness_limit=1,
    suggestion_limit=3,
  )
  assert_true(limited.suggestions_truncated)
  assert_eq(limited.suggestions.map(s => s.commit_index), [4999, 5000, 4998])
  let all = @analysis.analyze_session(
    session,
    witness_limit=1,
    suggestion_limit=n,
  )
  assert_false(all.suggestions_truncated)
  assert_eq(all.suggestions.length(), n)
  for offset in 0..<half {
    let left = all.suggestions[2 * offset]
    let right = all.suggestions[2 * offset + 1]
    assert_eq(left.commit_index, half - 1 - offset)
    assert_eq(right.commit_index, half + offset)
    assert_eq(left.related_obs_ids, [left.commit_index, half])
    assert_eq(right.related_obs_ids, [half - 1, right.commit_index])
  }
}

///|
test "a full suggestion list still merges later inversion evidence into P1" {
  let seq = @version.Sequence::from_ids(["a", "b", "c", "d"]).unwrap()
  let s = @session.Session::start(seq).unwrap()
  ignore(s.observe(0, @engine.Passed).unwrap())
  ignore(s.observe(0, @engine.Failed).unwrap())
  ignore(s.observe(2, @engine.Failed).unwrap())
  ignore(s.observe(3, @engine.Passed).unwrap())
  let report = @analysis.analyze_session(s, suggestion_limit=1)
  assert_true(report.suggestions_truncated)
  assert_eq(report.suggestions.length(), 1)
  let only = report.suggestions[0]
  assert_eq(only.priority.code(), "P1")
  assert_eq(only.commit_index, 0)
  assert_eq(only.reason_codes, [
    "SAME_COMMIT_DIRECT_CONFLICT", "INVERSION_FAILED_ENDPOINT",
  ])
  assert_eq(only.related_obs_ids, [1, 0, 3])
}

///|
test "transition gaps prefer wider spans and break equal widths by sequence" {
  let seq = @version.Sequence::from_ids(Array::makei(13, i => "c\{i}")).unwrap()
  let s = @session.Session::start(seq).unwrap()
  ignore(s.observe(0, @engine.Passed).unwrap())
  ignore(s.observe(2, @engine.Failed).unwrap())
  ignore(s.observe(6, @engine.Passed).unwrap())
  ignore(s.observe(10, @engine.Failed).unwrap())
  ignore(s.observe(12, @engine.Passed).unwrap())
  let report = @analysis.analyze_session(s)
  let gaps = report.suggestions.filter(s => s.priority.code() == "P3")
  assert_eq(gaps.map(s => s.commit_index), [4, 8, 1, 11])
}
