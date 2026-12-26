///|
test "Markdown matches JSON for 32 vs 33 suggestions and independent budgets" {
  for n in [32, 33] {
    for
      limits in [
        @engine.Limits::new(2 * n, 1000000),
        @engine.Limits::new(1000, 1),
        @engine.Limits::new(1000, 1000000),
      ] {
      let s = @session.Session::start(seq(n), limits~).unwrap()
      for i in 0..<n {
        let _ = s.observe(i, @engine.Passed).unwrap()
        let _ = s.observe(i, @engine.Failed).unwrap()
      }
      let r = @analysis.analyze_session(s)
      assert_eq(r.suggestions.length(), 32)
      let md = @analysis.analysis_report_markdown(r)
      let json = @analysis.analysis_report_json(r)
      for
        (key, value) in [
          ("suggestions_truncated", n == 33),
          ("step_budget_exhausted", limits.max_steps == 1),
          ("observation_budget_exhausted", limits.max_observations == 2 * n),
        ] {
        assert_true(md.contains("\{key}: \{value}"))
        assert_true(json.contains("\"\{key}\":\{value}"))
      }
    }
  }
}
