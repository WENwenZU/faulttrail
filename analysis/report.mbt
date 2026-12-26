///| Public analysis entry point plus deterministic JSON and Markdown renderers.
///
/// Never modifies the input `Session`, never reads or emits `Observation.note`,
/// never includes timestamps, hostnames or local filesystem paths.

///|
/// Run read-only contradictory evidence, transition, minimal-witness, and
/// retest-suggestion analysis on a validated `Session`.
pub fn analyze_session(
  session : @session.Session,
  witness_limit~ : Int32 = DEFAULT_WITNESS_LIMIT,
  suggestion_limit~ : Int32 = DEFAULT_SUGGESTION_LIMIT,
) -> AnalysisReport {
  let seq = session.sequence()
  let ids = seq.ids()
  let dist_state = build_distributions(session)
  let (transitions, mixed_indices) = extract_transitions(
    dist_state.distributions,
  )
  let conflicts = compute_conflicts(ids, dist_state, witness_limit)
  let engine_outcome = session.outcome()
  let step_budget_exhausted = engine_outcome is @engine.Budget(_)
  // Match Engine::accept: observation budget counts all recorded observations
  // (including retracted ones), never restored by retraction.
  let total_recorded = session.observations().length()
  let observation_budget_exhausted = total_recorded >=
    session.limits().max_observations
  let (suggestions, suggestions_truncated) = build_retest_suggestions(
    dist_state.distributions,
    transitions,
    session.attempt_limit(),
    observation_budget_exhausted,
    step_budget_exhausted,
    suggestion_limit,
  )
  let incomplete = conflicts.count_overflowed ||
    conflicts.witness_scan_incomplete ||
    step_budget_exhausted

  {
    schema_version: ANALYSIS_SCHEMA_VERSION,
    analysis_rules: ANALYSIS_RULES_ID,
    commit_count: ids.length(),
    total_events: dist_state.total_events,
    active_observations: dist_state.active_observations,
    retracted_observations: dist_state.retracted_observations,
    engine_outcome_kind: outcome_kind_name(engine_outcome),
    engine_outcome,
    has_sufficient_endpoints: dist_state.has_any_good && dist_state.has_any_bad,
    monotone_feasible: conflicts.monotone_feasible,
    observation_budget_exhausted,
    step_budget_exhausted,
    distributions: dist_state.distributions,
    transitions,
    mixed_indices,
    conflicts,
    suggestions,
    suggestions_truncated,
    incomplete,
    provenance: PROVENANCE_NOTE,
  }
}

///|
/// Public convenience queries.
pub fn conflict_summary(
  session : @session.Session,
  witness_limit~ : Int32 = DEFAULT_WITNESS_LIMIT,
) -> ConflictSummary {
  analyze_session(session, witness_limit~).conflicts
}

///|
pub fn transition_segments(
  session : @session.Session,
) -> Array[TransitionSegment] {
  analyze_session(session).transitions
}

///|
pub fn retest_suggestions(
  session : @session.Session,
  suggestion_limit~ : Int32 = DEFAULT_SUGGESTION_LIMIT,
) -> Array[RetestSuggestion] {
  analyze_session(session, suggestion_limit~).suggestions
}

// ---------------------------------------------------------------------------
// Deterministic JSON serialization (UTF-8, no BOM, fixed key order, LF)
// ---------------------------------------------------------------------------

///|
fn hex_nib(n : Int32) -> Char {
  if n < 10 {
    (48 + n).unsafe_to_char()
  } else {
    (87 + n).unsafe_to_char()
  }
}

///|
fn j_escape(text : String) -> String {
  let out = StringBuilder::StringBuilder()
  for ch in text {
    let code = ch.to_int()
    match ch {
      '"' => out.write_string("\\\"")
      '\\' => out.write_string("\\\\")
      '\b' => out.write_string("\\b")
      '\u{0c}' => out.write_string("\\f")
      '\n' => out.write_string("\\n")
      '\r' => out.write_string("\\r")
      '\t' => out.write_string("\\t")
      _ =>
        if code < 0x20 {
          out.write_string("\\u00")
          out.write_char(hex_nib((code >> 4) & 0x0F))
          out.write_char(hex_nib(code & 0x0F))
        } else {
          out.write_char(ch)
        }
    }
  }
  out.to_string()
}

///|
fn j_str(text : String) -> String {
  "\"" + j_escape(text) + "\""
}

///|
fn j_bool(b : Bool) -> String {
  if b {
    "true"
  } else {
    "false"
  }
}

///|
fn write_int_array(out : StringBuilder, items : Array[Int32]) -> Unit {
  out.write_char('[')
  for i = 0; i < items.length(); i = i + 1 {
    if i > 0 {
      out.write_char(',')
    }
    out.write_string("\{items[i]}")
  }
  out.write_char(']')
}

///|
fn write_str_array(out : StringBuilder, items : Array[String]) -> Unit {
  out.write_char('[')
  for i = 0; i < items.length(); i = i + 1 {
    if i > 0 {
      out.write_char(',')
    }
    out.write_string(j_str(items[i]))
  }
  out.write_char(']')
}

///|
fn write_witness_record_json(out : StringBuilder, r : WitnessRecord) -> Unit {
  out.write_string(
    "{\"obs_id\":\{r.obs_id},\"event_pos\":\{r.event_pos},\"commit_index\":\{r.commit_index},\"commit_id\":\{j_str(r.commit_id)},\"probe\":\{j_str(probe_name(r.probe))}}",
  )
}

///|
fn write_witness_json(out : StringBuilder, w : ConflictWitness) -> Unit {
  out.write_string(
    "{\"kind\":\{j_str(w.kind.code())},\"minimal_cardinality\":\{w.minimal_cardinality},\"commit_distance\":\{w.commit_distance},\"failed\":",
  )
  write_witness_record_json(out, w.failed)
  out.write_string(",\"passed\":")
  write_witness_record_json(out, w.passed)
  out.write_string(",\"explanation\":\{j_str(w.explanation)}}")
}

///|
fn write_suggestion_json(out : StringBuilder, s : RetestSuggestion) -> Unit {
  out.write_string(
    "{\"rank\":\{s.rank},\"priority\":\{j_str(s.priority.code())},\"commit_index\":\{s.commit_index},\"commit_id\":\{j_str(s.commit_id)},\"reason_codes\":",
  )
  write_str_array(out, s.reason_codes)
  out.write_string(
    ",\"explanation\":\{j_str(s.explanation)},\"related_obs_ids\":",
  )
  write_int_array(out, s.related_obs_ids)
  out.write_string(",\"related_span\":")
  match s.related_span {
    Some(sp) => out.write_string("{\"lo\":\{sp.lo},\"hi\":\{sp.hi}}")
    None => out.write_string("null")
  }
  out.write_string(
    ",\"active_observation_count\":\{s.active_observation_count},\"engine_auto_testable\":\{j_bool(s.engine_auto_testable)},\"retest_guidance\":\{j_str(s.retest_guidance)}}",
  )
}

///|
/// Serialize an `AnalysisReport` as deterministic single-line JSON (UTF-8, no BOM).
pub fn analysis_report_json(report : AnalysisReport) -> String {
  let out = StringBuilder::StringBuilder()
  out.write_string(
    "{\"schema_version\":\{report.schema_version},\"analysis_rules\":\{j_str(report.analysis_rules)}",
  )
  out.write_string(
    ",\"commit_count\":\{report.commit_count},\"total_events\":\{report.total_events},\"active_observations\":\{report.active_observations},\"retracted_observations\":\{report.retracted_observations}",
  )
  out.write_string(
    ",\"engine_outcome\":\{j_str(report.engine_outcome_kind)},\"has_sufficient_endpoints\":\{j_bool(report.has_sufficient_endpoints)},\"monotone_feasible\":\{j_bool(report.monotone_feasible)},\"observation_budget_exhausted\":\{j_bool(report.observation_budget_exhausted)},\"step_budget_exhausted\":\{j_bool(report.step_budget_exhausted)},\"incomplete\":\{j_bool(report.incomplete)}",
  )

  // Distributions
  out.write_string(",\"distributions\":[")
  for i = 0; i < report.distributions.length(); i = i + 1 {
    if i > 0 {
      out.write_char(',')
    }
    let d = report.distributions[i]
    out.write_string(
      "{\"commit_index\":\{d.commit_index},\"commit_id\":\{j_str(d.commit_id)},\"total_observations\":\{d.total_observations},\"active_observations\":\{d.active_observations},\"retracted_observations\":\{d.retracted_observations},\"active_probes\":{\"passed\":\{d.active_probes.passed},\"failed\":\{d.active_probes.failed},\"build_failed\":\{d.active_probes.build_failed},\"timed_out\":\{d.active_probes.timed_out},\"skipped\":\{d.active_probes.skipped},\"undetermined\":\{d.active_probes.undetermined}},\"active_passed_ids\":",
    )
    write_int_array(out, d.active_passed_ids)
    out.write_string(",\"active_failed_ids\":")
    write_int_array(out, d.active_failed_ids)
    out.write_string(
      ",\"classification\":\{j_str(d.classification.code())},\"has_direct_conflict\":\{j_bool(d.has_direct_conflict)},\"retry_forbidden\":\{j_bool(d.retry_forbidden)},\"flakiness_status\":\{j_str(d.flakiness_status)}}",
    )
  }
  out.write_string("]")

  // Transitions
  out.write_string(",\"mixed_indices\":")
  write_int_array(out, report.mixed_indices)
  out.write_string(",\"transitions\":[")
  for i = 0; i < report.transitions.length(); i = i + 1 {
    if i > 0 {
      out.write_char(',')
    }
    let t = report.transitions[i]
    out.write_string(
      "{\"kind\":\{j_str(t.kind.code())},\"from_index\":\{t.from_index},\"from_commit_id\":\{j_str(t.from_commit_id)},\"from_obs_ids\":",
    )
    write_int_array(out, t.from_obs_ids)
    out.write_string(
      ",\"to_index\":\{t.to_index},\"to_commit_id\":\{j_str(t.to_commit_id)},\"to_obs_ids\":",
    )
    write_int_array(out, t.to_obs_ids)
    out.write_string(
      ",\"candidate_span\":{\"lo\":\{t.candidate_lo},\"hi\":\{t.candidate_hi}},\"has_evidence_gap\":\{j_bool(t.has_evidence_gap)},\"gap_unobserved_count\":\{t.gap_unobserved_count},\"gap_inconclusive_count\":\{t.gap_inconclusive_count},\"gap_mixed_count\":\{t.gap_mixed_count}}",
    )
  }
  out.write_string("]")

  // Conflicts
  let c = report.conflicts
  out.write_string(
    ",\"conflicts\":{\"monotone_feasible\":\{j_bool(c.monotone_feasible)},\"has_conflict\":\{j_bool(c.has_conflict)},\"same_commit_conflict_commits\":\{c.same_commit_conflict_commits},\"cross_commit_conflict_pairs\":\{c.cross_commit_conflict_pairs},\"same_commit_observation_pairs\":\{c.same_commit_observation_pairs},\"cross_commit_observation_pairs\":\{c.cross_commit_observation_pairs},\"total_observation_pairs\":\{c.total_observation_pairs},\"count_overflowed\":\{j_bool(c.count_overflowed)},\"witnesses_truncated\":\{j_bool(c.witnesses_truncated)},\"witness_scan_incomplete\":\{j_bool(c.witness_scan_incomplete)},\"primary_witness\":",
  )
  match c.primary_witness {
    Some(w) => write_witness_json(out, w)
    None => out.write_string("null")
  }
  out.write_string(",\"same_commit_witnesses\":[")
  for i = 0; i < c.same_commit_witnesses.length(); i = i + 1 {
    if i > 0 {
      out.write_char(',')
    }
    write_witness_json(out, c.same_commit_witnesses[i])
  }
  out.write_string("],\"cross_commit_witnesses\":[")
  for i = 0; i < c.cross_commit_witnesses.length(); i = i + 1 {
    if i > 0 {
      out.write_char(',')
    }
    write_witness_json(out, c.cross_commit_witnesses[i])
  }
  out.write_string("]}")

  // Retest suggestions
  out.write_string(
    ",\"suggestions_truncated\":\{j_bool(report.suggestions_truncated)},\"suggestions\":[",
  )
  for i = 0; i < report.suggestions.length(); i = i + 1 {
    if i > 0 {
      out.write_char(',')
    }
    write_suggestion_json(out, report.suggestions[i])
  }
  out.write_string("],\"provenance\":\{j_str(report.provenance)}}")
  out.to_string()
}

///|
/// Serialize only the retest suggestions section as deterministic single-line JSON.
pub fn retest_suggestions_json(report : AnalysisReport) -> String {
  let out = StringBuilder::StringBuilder()
  out.write_string(
    "{\"schema_version\":\{report.schema_version},\"analysis_rules\":\{j_str(report.analysis_rules)},\"engine_outcome\":\{j_str(report.engine_outcome_kind)},\"monotone_feasible\":\{j_bool(report.monotone_feasible)},\"has_conflict\":\{j_bool(report.conflicts.has_conflict)},\"observation_budget_exhausted\":\{j_bool(report.observation_budget_exhausted)},\"step_budget_exhausted\":\{j_bool(report.step_budget_exhausted)},\"incomplete\":\{j_bool(report.incomplete)},\"suggestions_truncated\":\{j_bool(report.suggestions_truncated)},\"suggestion_count\":\{report.suggestions.length()},\"suggestions\":[",
  )
  for i = 0; i < report.suggestions.length(); i = i + 1 {
    if i > 0 {
      out.write_char(',')
    }
    write_suggestion_json(out, report.suggestions[i])
  }
  out.write_string("],\"provenance\":\{j_str(report.provenance)}}")
  out.to_string()
}

// ---------------------------------------------------------------------------
// Safe Markdown report renderer (reusing Phase 1.2 numeric entity encoding)
// ---------------------------------------------------------------------------

///|
fn md_escape_id(text : String) -> String {
  let out = StringBuilder::StringBuilder()
  for ch in text {
    let code = ch.to_int()
    let is_alnum = (code >= 48 && code <= 57) ||
      (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122)
    if is_alnum || code == 45 {
      out.write_char(ch)
    } else if ch == '\r' || ch == '\n' {
      out.write_char(' ')
    } else if code >= 33 && code <= 126 {
      out.write_string("&#\{code};")
    } else {
      out.write_char(ch)
    }
  }
  out.to_string()
}

///|
/// Render an `AnalysisReport` as safe, deterministic Markdown (LF line endings,
/// no raw HTML injection, no `Observation.note` leakage).
pub fn analysis_report_markdown(report : AnalysisReport) -> String {
  let out = StringBuilder::StringBuilder()
  out.write_string("# FaultTrail conflict and transition analysis\n\n")
  out.write_string(
    "schema_version: \{report.schema_version}, analysis_rules: \{report.analysis_rules}\n\n",
  )
  out.write_string(
    "commits: \{report.commit_count}; events: \{report.total_events}; active observations: \{report.active_observations}; retracted: \{report.retracted_observations}\n\n",
  )
  out.write_string(
    "engine_outcome: \{report.engine_outcome_kind}; monotone_feasible: \{j_bool(report.monotone_feasible)}; has_sufficient_endpoints: \{j_bool(report.has_sufficient_endpoints)}; incomplete: \{j_bool(report.incomplete)}\n\n",
  )

  out.write_string(
    "observation_budget_exhausted: \{j_bool(report.observation_budget_exhausted)} · step_budget_exhausted: \{j_bool(report.step_budget_exhausted)}\n\n",
  )
  out.write_string("## Commit distribution\n\n")
  out.write_string(
    "| index | commit | class | active | retracted | passed | failed | build-failed | timed-out | skipped | undetermined | direct conflict |\n",
  )
  out.write_string(
    "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |\n",
  )
  for d in report.distributions {
    let p = d.active_probes
    out.write_string(
      "| \{d.commit_index} | \{md_escape_id(d.commit_id)} | \{d.classification.code()} | \{d.active_observations} | \{d.retracted_observations} | \{p.passed} | \{p.failed} | \{p.build_failed} | \{p.timed_out} | \{p.skipped} | \{p.undetermined} | \{j_bool(d.has_direct_conflict)} |\n",
    )
  }

  out.write_string("\n## Observed transitions\n\n")
  if report.transitions.length() == 0 {
    out.write_string("No deterministic state transitions observed.\n")
  } else {
    out.write_string(
      "| kind | from | to | candidate span | gap (unobserved/inconclusive/mixed) |\n| --- | --- | --- | --- | --- |\n",
    )
    for t in report.transitions {
      out.write_string(
        "| \{t.kind.code()} | \{md_escape_id(t.from_commit_id)} (\{t.from_index}) | \{md_escape_id(t.to_commit_id)} (\{t.to_index}) | \{t.candidate_lo}..\{t.candidate_hi} | \{t.gap_unobserved_count}/\{t.gap_inconclusive_count}/\{t.gap_mixed_count} |\n",
      )
    }
  }

  out.write_string("\n## Minimal conflict witnesses\n\n")
  let c = report.conflicts
  out.write_string(
    "same_commit_conflict_commits: \{c.same_commit_conflict_commits}; cross_commit_conflict_pairs: \{c.cross_commit_conflict_pairs}; same_commit_observation_pairs: \{c.same_commit_observation_pairs}; cross_commit_observation_pairs: \{c.cross_commit_observation_pairs}; total_observation_pairs: \{c.total_observation_pairs}; truncated: \{j_bool(c.witnesses_truncated)}\n\n",
  )
  match c.primary_witness {
    None => out.write_string("No conflict witnesses.\n")
    Some(w) => {
      out.write_string(
        "primary_witness: \{w.kind.code()} (cardinality \{w.minimal_cardinality}, distance \{w.commit_distance}): Failed #\{w.failed.obs_id} at \{md_escape_id(w.failed.commit_id)} (index \{w.failed.commit_index}, event \{w.failed.event_pos}) vs Passed #\{w.passed.obs_id} at \{md_escape_id(w.passed.commit_id)} (index \{w.passed.commit_index}, event \{w.passed.event_pos})\n",
      )
      if c.same_commit_witnesses.length() + c.cross_commit_witnesses.length() >
        0 {
        out.write_string(
          "\n| kind | failed obs | failed commit | passed obs | passed commit | distance |\n| --- | --- | --- | --- | --- | --- |\n",
        )
        for sw in c.same_commit_witnesses {
          out.write_string(
            "| \{sw.kind.code()} | #\{sw.failed.obs_id} | \{md_escape_id(sw.failed.commit_id)} (\{sw.failed.commit_index}) | #\{sw.passed.obs_id} | \{md_escape_id(sw.passed.commit_id)} (\{sw.passed.commit_index}) | \{sw.commit_distance} |\n",
          )
        }
        for cw in c.cross_commit_witnesses {
          out.write_string(
            "| \{cw.kind.code()} | #\{cw.failed.obs_id} | \{md_escape_id(cw.failed.commit_id)} (\{cw.failed.commit_index}) | #\{cw.passed.obs_id} | \{md_escape_id(cw.passed.commit_id)} (\{cw.passed.commit_index}) | \{cw.commit_distance} |\n",
          )
        }
      }
    }
  }

  out.write_string("\n## Retest suggestions\n\n")
  out.write_string(
    "suggestion_count: \{report.suggestions.length()} · suggestions_truncated: \{j_bool(report.suggestions_truncated)}\n\n",
  )
  if report.suggestions.length() == 0 {
    out.write_string("No retest suggestions.\n")
  } else {
    out.write_string(
      "| rank | priority | commit | reasons | guidance | engine auto-testable |\n| --- | --- | --- | --- | --- | --- |\n",
    )
    for s in report.suggestions {
      let reasons_joined = StringBuilder::StringBuilder()
      for ri = 0; ri < s.reason_codes.length(); ri = ri + 1 {
        if ri > 0 {
          reasons_joined.write_string(", ")
        }
        reasons_joined.write_string(s.reason_codes[ri])
      }
      out.write_string(
        "| \{s.rank} | \{s.priority.code()} | \{md_escape_id(s.commit_id)} (\{s.commit_index}) | \{reasons_joined.to_string()} | \{s.retest_guidance} | \{j_bool(s.engine_auto_testable)} |\n",
      )
    }
  }

  out.write_string("\n## Provenance boundary\n\n")
  out.write_string("\{report.provenance}\n")
  out.to_string()
}
