///| Bounded fine-grained diffing between a baseline `SealManifest` and a current
/// `Session` (sequence, rules, events, retractions, and outcomes).

///|
const MAX_DIFF_ENTRIES : Int32 = 256

///|
const MAX_DIFF_WINDOW : Int32 = 256

///|
#derive(Eq, Debug)
pub(all) enum DiffKind {
  SequenceChanged
  RulesChanged
  EventModified
  EventAdded
  EventRemoved
  EventReordered
  RetractionChanged
  OutcomeChanged
  ManifestInvalid
  ManifestDigestMismatch
  SessionInvalid
  UnsupportedVersion
  UnsupportedAlgorithm
  UnsupportedNote
}

///|
pub fn DiffKind::code(self : DiffKind) -> String {
  match self {
    SequenceChanged => "SEQUENCE_CHANGED"
    RulesChanged => "RULES_CHANGED"
    EventModified => "EVENT_MODIFIED"
    EventAdded => "EVENT_ADDED"
    EventRemoved => "EVENT_REMOVED"
    EventReordered => "EVENT_REORDERED"
    RetractionChanged => "RETRACTION_CHANGED"
    OutcomeChanged => "OUTCOME_CHANGED"
    ManifestInvalid => "MANIFEST_INVALID"
    ManifestDigestMismatch => "MANIFEST_DIGEST_MISMATCH"
    SessionInvalid => "SESSION_INVALID"
    UnsupportedVersion => "UNSUPPORTED_VERSION"
    UnsupportedAlgorithm => "UNSUPPORTED_ALGORITHM"
    UnsupportedNote => "UNSUPPORTED_NOTE"
  }
}

///|
#derive(Eq, Debug)
pub(all) struct DiffEntry {
  kind : DiffKind
  section : String
  baseline_event_pos : Int32?
  current_event_pos : Int32?
  baseline_obs_id : Int32?
  current_obs_id : Int32?
  baseline_commit : String?
  baseline_commit_index : Int32?
  current_commit : String?
  current_commit_index : Int32?
  field : String?
  old_value : String?
  new_value : String?
  detail : String
}

///|
fn make_diff(
  kind : DiffKind,
  section : String,
  detail : String,
  baseline_event_pos~ : Int32? = None,
  current_event_pos~ : Int32? = None,
  baseline_obs_id~ : Int32? = None,
  current_obs_id~ : Int32? = None,
  baseline_commit~ : String? = None,
  baseline_commit_index~ : Int32? = None,
  current_commit~ : String? = None,
  current_commit_index~ : Int32? = None,
  field~ : String? = None,
  old_value~ : String? = None,
  new_value~ : String? = None,
) -> DiffEntry {
  {
    kind,
    section,
    baseline_event_pos,
    current_event_pos,
    baseline_obs_id,
    current_obs_id,
    baseline_commit,
    baseline_commit_index,
    current_commit,
    current_commit_index,
    field,
    old_value,
    new_value,
    detail,
  }
}

///|
fn push_diff(
  diffs : Array[DiffEntry],
  entry : DiffEntry,
  truncated : Ref[Bool],
) -> Unit {
  if diffs.length() < MAX_DIFF_ENTRIES {
    diffs.push(entry)
  } else {
    truncated.val = true
  }
}

///|
fn compare_sequences(
  baseline : Array[String],
  current : Array[String],
  diffs : Array[DiffEntry],
  truncated : Ref[Bool],
) -> Unit {
  if baseline == current {
    return
  }
  if baseline.length() != current.length() {
    push_diff(
      diffs,
      make_diff(
        SequenceChanged,
        "sequence",
        "commit sequence length changed from \{baseline.length()} to \{current.length()}",
        field=Some("commit_count"),
        old_value=Some("\{baseline.length()}"),
        new_value=Some("\{current.length()}"),
      ),
      truncated,
    )
  }
  let shared = if baseline.length() < current.length() {
    baseline.length()
  } else {
    current.length()
  }
  for i = 0; i < shared; i = i + 1 {
    if baseline[i] != current[i] {
      push_diff(
        diffs,
        make_diff(
          SequenceChanged,
          "sequence",
          "commit at position \{i} changed from '\{baseline[i]}' to '\{current[i]}'",
          baseline_commit=Some(baseline[i]),
          baseline_commit_index=Some(i),
          current_commit=Some(current[i]),
          current_commit_index=Some(i),
          field=Some("commit"),
          old_value=Some(baseline[i]),
          new_value=Some(current[i]),
        ),
        truncated,
      )
    }
  }
  for i = shared; i < baseline.length(); i = i + 1 {
    push_diff(
      diffs,
      make_diff(
        SequenceChanged,
        "sequence",
        "commit '\{baseline[i]}' at position \{i} removed from sequence",
        baseline_commit=Some(baseline[i]),
        baseline_commit_index=Some(i),
        field=Some("commit"),
        old_value=Some(baseline[i]),
      ),
      truncated,
    )
  }
  for i = shared; i < current.length(); i = i + 1 {
    push_diff(
      diffs,
      make_diff(
        SequenceChanged,
        "sequence",
        "commit '\{current[i]}' added at position \{i}",
        current_commit=Some(current[i]),
        current_commit_index=Some(i),
        field=Some("commit"),
        new_value=Some(current[i]),
      ),
      truncated,
    )
  }
}

///|
fn compare_rules(
  baseline : SealRules,
  current : SealRules,
  diffs : Array[DiffEntry],
  truncated : Ref[Bool],
) -> Unit {
  if baseline.semantic_version != current.semantic_version {
    push_diff(
      diffs,
      make_diff(
        RulesChanged,
        "rules",
        "semantic_version changed from \{baseline.semantic_version} to \{current.semantic_version}",
        field=Some("semantic_version"),
        old_value=Some("\{baseline.semantic_version}"),
        new_value=Some("\{current.semantic_version}"),
      ),
      truncated,
    )
  }
  if baseline.attempt_limit != current.attempt_limit {
    push_diff(
      diffs,
      make_diff(
        RulesChanged,
        "rules",
        "attempt_limit changed from \{baseline.attempt_limit} to \{current.attempt_limit}",
        field=Some("attempt_limit"),
        old_value=Some("\{baseline.attempt_limit}"),
        new_value=Some("\{current.attempt_limit}"),
      ),
      truncated,
    )
  }
  if baseline.max_observations != current.max_observations {
    push_diff(
      diffs,
      make_diff(
        RulesChanged,
        "rules",
        "max_observations changed from \{baseline.max_observations} to \{current.max_observations}",
        field=Some("max_observations"),
        old_value=Some("\{baseline.max_observations}"),
        new_value=Some("\{current.max_observations}"),
      ),
      truncated,
    )
  }
  if baseline.max_steps != current.max_steps {
    push_diff(
      diffs,
      make_diff(
        RulesChanged,
        "rules",
        "max_steps changed from \{baseline.max_steps} to \{current.max_steps}",
        field=Some("max_steps"),
        old_value=Some("\{baseline.max_steps}"),
        new_value=Some("\{current.max_steps}"),
      ),
      truncated,
    )
  }
}

///|
/// Business content signature of an event independent of its log sequence number
/// and renumbered observation ID (used to detect legal reorders and middle edits).
fn event_business_sig(ev : SealedEvent) -> String {
  match ev {
    SealedRecorded(
      seq=_,
      id=_,
      index~,
      commit_id~,
      probe~,
      attempt=_,
      may_retry~,
    ) => "R|\{index}|\{commit_id}|\{probe_token(probe)}|\{json_bool(may_retry)}"
    SealedRetracted(seq=_, target_id~) => "X|\{target_id}"
  }
}

///|
fn event_exact_content_eq(a : SealedEvent, b : SealedEvent) -> Bool {
  match (a, b) {
    (
      SealedRecorded(
        seq=_,
        id=id_a,
        index=idx_a,
        commit_id=c_a,
        probe=p_a,
        attempt=att_a,
        may_retry=mr_a,
      ),
      SealedRecorded(
        seq=_,
        id=id_b,
        index=idx_b,
        commit_id=c_b,
        probe=p_b,
        attempt=att_b,
        may_retry=mr_b,
      ),
    ) =>
      id_a == id_b &&
      idx_a == idx_b &&
      c_a == c_b &&
      p_a == p_b &&
      att_a == att_b &&
      mr_a == mr_b
    (SealedRetracted(seq=_, target_id=ta), SealedRetracted(seq=_, target_id=tb)) =>
      ta == tb
    _ => false
  }
}

///|
fn emit_event_added(
  ev : SealedEvent,
  diffs : Array[DiffEntry],
  truncated : Ref[Bool],
) -> Unit {
  match ev {
    SealedRecorded(seq~, id~, index~, commit_id~, probe~, attempt~, may_retry~) =>
      push_diff(
        diffs,
        make_diff(
          EventAdded,
          "events",
          "added observation #\{id} (\{probe_token(probe)} on \{commit_id} at position \{index}, attempt \{attempt}, may_retry=\{json_bool(may_retry)})",
          current_event_pos=Some(seq),
          current_obs_id=Some(id),
          current_commit=Some(commit_id),
          current_commit_index=Some(index),
          field=Some("event"),
          new_value=Some(probe_token(probe)),
        ),
        truncated,
      )
    SealedRetracted(seq~, target_id~) =>
      push_diff(
        diffs,
        make_diff(
          EventAdded,
          "events",
          "added retraction of observation #\{target_id}",
          current_event_pos=Some(seq),
          field=Some("retract_target"),
          new_value=Some("\{target_id}"),
        ),
        truncated,
      )
  }
}

///|
fn emit_event_removed(
  ev : SealedEvent,
  diffs : Array[DiffEntry],
  truncated : Ref[Bool],
) -> Unit {
  match ev {
    SealedRecorded(seq~, id~, index~, commit_id~, probe~, attempt~, may_retry~) =>
      push_diff(
        diffs,
        make_diff(
          EventRemoved,
          "events",
          "removed observation #\{id} (\{probe_token(probe)} on \{commit_id} at position \{index}, attempt \{attempt}, may_retry=\{json_bool(may_retry)})",
          baseline_event_pos=Some(seq),
          baseline_obs_id=Some(id),
          baseline_commit=Some(commit_id),
          baseline_commit_index=Some(index),
          field=Some("event"),
          old_value=Some(probe_token(probe)),
        ),
        truncated,
      )
    SealedRetracted(seq~, target_id~) =>
      push_diff(
        diffs,
        make_diff(
          EventRemoved,
          "events",
          "removed retraction of observation #\{target_id}",
          baseline_event_pos=Some(seq),
          field=Some("retract_target"),
          old_value=Some("\{target_id}"),
        ),
        truncated,
      )
  }
}

///|
fn diff_event_pair(
  b : SealedEvent,
  c : SealedEvent,
  diffs : Array[DiffEntry],
  truncated : Ref[Bool],
) -> Unit {
  match (b, c) {
    (
      SealedRecorded(
        seq=bseq,
        id=bid,
        index=bidx,
        commit_id=bc,
        probe=bp,
        attempt=batt,
        may_retry=bmr,
      ),
      SealedRecorded(
        seq=cseq,
        id=cid,
        index=cidx,
        commit_id=cc,
        probe=cp,
        attempt=catt,
        may_retry=cmr,
      ),
    ) => {
      if bp != cp {
        push_diff(
          diffs,
          make_diff(
            EventModified,
            "events",
            "observation #\{bid} (\{bc}) probe changed from \{probe_token(bp)} to \{probe_token(cp)}",
            baseline_event_pos=Some(bseq),
            current_event_pos=Some(cseq),
            baseline_obs_id=Some(bid),
            current_obs_id=Some(cid),
            baseline_commit=Some(bc),
            baseline_commit_index=Some(bidx),
            current_commit=Some(cc),
            current_commit_index=Some(cidx),
            field=Some("probe"),
            old_value=Some(probe_token(bp)),
            new_value=Some(probe_token(cp)),
          ),
          truncated,
        )
      }
      if bc != cc || bidx != cidx {
        push_diff(
          diffs,
          make_diff(
            EventModified,
            "events",
            "observation #\{bid} target commit changed from \{bc} (pos \{bidx}) to \{cc} (pos \{cidx})",
            baseline_event_pos=Some(bseq),
            current_event_pos=Some(cseq),
            baseline_obs_id=Some(bid),
            current_obs_id=Some(cid),
            baseline_commit=Some(bc),
            baseline_commit_index=Some(bidx),
            current_commit=Some(cc),
            current_commit_index=Some(cidx),
            field=Some("commit"),
            old_value=Some(bc),
            new_value=Some(cc),
          ),
          truncated,
        )
      }
      if bmr != cmr {
        push_diff(
          diffs,
          make_diff(
            EventModified,
            "events",
            "observation #\{bid} may_retry changed from \{json_bool(bmr)} to \{json_bool(cmr)}",
            baseline_event_pos=Some(bseq),
            current_event_pos=Some(cseq),
            baseline_obs_id=Some(bid),
            current_obs_id=Some(cid),
            baseline_commit=Some(bc),
            baseline_commit_index=Some(bidx),
            current_commit=Some(cc),
            current_commit_index=Some(cidx),
            field=Some("may_retry"),
            old_value=Some(json_bool(bmr)),
            new_value=Some(json_bool(cmr)),
          ),
          truncated,
        )
      }
      if batt != catt {
        push_diff(
          diffs,
          make_diff(
            EventModified,
            "events",
            "observation #\{bid} attempt changed from \{batt} to \{catt}",
            baseline_event_pos=Some(bseq),
            current_event_pos=Some(cseq),
            baseline_obs_id=Some(bid),
            current_obs_id=Some(cid),
            baseline_commit=Some(bc),
            baseline_commit_index=Some(bidx),
            current_commit=Some(cc),
            current_commit_index=Some(cidx),
            field=Some("attempt"),
            old_value=Some("\{batt}"),
            new_value=Some("\{catt}"),
          ),
          truncated,
        )
      }
      if bid != cid {
        push_diff(
          diffs,
          make_diff(
            EventModified,
            "events",
            "event at position \{bseq} observation id changed from #\{bid} to #\{cid}",
            baseline_event_pos=Some(bseq),
            current_event_pos=Some(cseq),
            baseline_obs_id=Some(bid),
            current_obs_id=Some(cid),
            baseline_commit=Some(bc),
            baseline_commit_index=Some(bidx),
            current_commit=Some(cc),
            current_commit_index=Some(cidx),
            field=Some("id"),
            old_value=Some("\{bid}"),
            new_value=Some("\{cid}"),
          ),
          truncated,
        )
      }
    }
    (
      SealedRetracted(seq=bseq, target_id=bt),
      SealedRetracted(seq=cseq, target_id=ct),
    ) =>
      if bt != ct {
        push_diff(
          diffs,
          make_diff(
            RetractionChanged,
            "events",
            "retraction at event position \{bseq} changed target from #\{bt} to #\{ct}",
            baseline_event_pos=Some(bseq),
            current_event_pos=Some(cseq),
            field=Some("target_id"),
            old_value=Some("\{bt}"),
            new_value=Some("\{ct}"),
          ),
          truncated,
        )
      }
    (
      SealedRecorded(seq=bseq, id=bid, index=bidx, commit_id=bc, ..),
      SealedRetracted(seq=cseq, target_id=ct),
    ) =>
      push_diff(
        diffs,
        make_diff(
          EventModified,
          "events",
          "event at position \{bseq} changed from recorded #\{bid} (\{bc}) to retracted #\{ct}",
          baseline_event_pos=Some(bseq),
          current_event_pos=Some(cseq),
          baseline_obs_id=Some(bid),
          baseline_commit=Some(bc),
          baseline_commit_index=Some(bidx),
          field=Some("type"),
          old_value=Some("recorded"),
          new_value=Some("retracted"),
        ),
        truncated,
      )
    (
      SealedRetracted(seq=bseq, target_id=bt),
      SealedRecorded(seq=cseq, id=cid, index=cidx, commit_id=cc, ..),
    ) =>
      push_diff(
        diffs,
        make_diff(
          EventModified,
          "events",
          "event at position \{bseq} changed from retracted #\{bt} to recorded #\{cid} (\{cc})",
          baseline_event_pos=Some(bseq),
          current_event_pos=Some(cseq),
          current_obs_id=Some(cid),
          current_commit=Some(cc),
          current_commit_index=Some(cidx),
          field=Some("type"),
          old_value=Some("retracted"),
          new_value=Some("recorded"),
        ),
        truncated,
      )
  }
}

///|
/// Check whether two equal-length event slices contain the exact same multiset
/// of business signatures in a different order.
fn is_business_permutation(
  baseline : Array[SealedEvent],
  current : Array[SealedEvent],
  lo : Int32,
  hi : Int32,
) -> Bool {
  let counts : Map[String, Int32] = Map([])
  for i = lo; i <= hi; i = i + 1 {
    let sig = event_business_sig(baseline[i])
    let prev = match counts.get(sig) {
      Some(n) => n
      None => 0
    }
    counts.set(sig, prev + 1)
  }
  for i = lo; i <= hi; i = i + 1 {
    let sig = event_business_sig(current[i])
    match counts.get(sig) {
      Some(n) if n > 0 => counts.set(sig, n - 1)
      _ => return false
    }
  }
  true
}

///|
/// A numeric target can stay unchanged while a preceding insertion, removal
/// or reorder changes what it revokes. Only pair unambiguous histories.
fn retraction_targets(
  events : Array[SealedEvent],
  repeated : Map[String, Unit],
) -> Map[Int32, (Int32, Int32, String)] {
  let targets = Map([])
  let records = []
  let seen = Map([])
  for ev in events {
    match ev {
      SealedRecorded(id~, index~, commit_id~, ..) => {
        if id != records.length() {
          return Map([])
        }
        if seen.contains(commit_id) {
          repeated[commit_id] = ()
        }
        seen[commit_id] = ()
        records.push((index, commit_id))
      }
      SealedRetracted(seq~, target_id~) => {
        guard !targets.contains(target_id) &&
          records.get(target_id) is Some((index, commit_id)) else {
          return Map([])
        }
        targets[target_id] = (seq, index, commit_id)
      }
    }
  }
  targets
}

///|
/// Called only after proving a permutation or complete in-order embedding.
/// Inspect the full logs, including an otherwise identical retraction suffix.
fn compare_retained_retractions(
  baseline : Array[SealedEvent],
  current : Array[SealedEvent],
  diffs : Array[DiffEntry],
  truncated : Ref[Bool],
) -> Unit {
  if !baseline.any(e => e is SealedRetracted(..)) ||
    !current.any(e => e is SealedRetracted(..)) {
    return
  }
  let repeated = Map([])
  let before = retraction_targets(baseline, repeated)
  let now = retraction_targets(current, repeated)
  for id, (bpos, bi, bc) in before {
    if now.get(id) is Some((cpos, ci, cc)) &&
      bc != cc &&
      !repeated.contains(bc) &&
      !repeated.contains(cc) {
      push_diff(
        diffs,
        make_diff(
          RetractionChanged,
          "events",
          "retraction of #\{id} at events \{bpos} and \{cpos} now revokes \{cc} instead of \{bc}",
          baseline_event_pos=Some(bpos),
          current_event_pos=Some(cpos),
          baseline_obs_id=Some(id),
          current_obs_id=Some(id),
          baseline_commit=Some(bc),
          baseline_commit_index=Some(bi),
          current_commit=Some(cc),
          current_commit_index=Some(ci),
          field=Some("target_commit"),
          old_value=Some(bc),
          new_value=Some(cc),
        ),
        truncated,
      )
    }
  }
}

///|
fn compare_events(
  baseline : Array[SealedEvent],
  current : Array[SealedEvent],
  diffs : Array[DiffEntry],
  truncated : Ref[Bool],
) -> Unit {
  let b_len = baseline.length()
  let c_len = current.length()
  // 1. Strip identical prefix
  let mut p : Int32 = 0
  while p < b_len &&
        p < c_len &&
        event_exact_content_eq(baseline[p], current[p]) {
    p = p + 1
  }
  if p == b_len && p == c_len {
    return
  }
  // 2. Strip identical suffix
  let mut b_end = b_len - 1
  let mut c_end = c_len - 1
  while b_end >= p &&
        c_end >= p &&
        event_exact_content_eq(baseline[b_end], current[c_end]) {
    b_end = b_end - 1
    c_end = c_end - 1
  }
  let bw = b_end - p + 1
  let cw = c_end - p + 1

  // 3. Pure additions
  if bw <= 0 && cw > 0 {
    for i = p; i <= c_end; i = i + 1 {
      emit_event_added(current[i], diffs, truncated)
    }
    return
  }
  // 4. Pure removals
  if cw <= 0 && bw > 0 {
    for i = p; i <= b_end; i = i + 1 {
      emit_event_removed(baseline[i], diffs, truncated)
    }
    return
  }
  // 5. Same-length differing window: check reorder first, else field-level diff
  if bw == cw {
    if bw > 1 && is_business_permutation(baseline, current, p, b_end) {
      // Check for duplicate signatures (ambiguous movement)
      let seen : Map[String, Int32] = Map([])
      let mut has_dup = false
      for i = p; i <= b_end; i = i + 1 {
        let sig = event_business_sig(baseline[i])
        match seen.get(sig) {
          Some(_) => has_dup = true
          None => seen.set(sig, i)
        }
      }
      if has_dup {
        push_diff(
          diffs,
          make_diff(
            EventReordered,
            "events",
            "events in positions \{p}..\{b_end} were reordered (duplicate records present; exact 1-to-1 movement is ambiguous)",
            baseline_event_pos=Some(p),
            current_event_pos=Some(p),
            field=Some("order"),
          ),
          truncated,
        )
      } else {
        for i = p; i <= b_end; i = i + 1 {
          if event_business_sig(baseline[i]) != event_business_sig(current[i]) {
            let new_pos = match seen.get(event_business_sig(current[i])) {
              Some(orig) => Some(orig)
              None => None
            }
            match current[i] {
              SealedRecorded(seq~, id~, index~, commit_id~, probe~, ..) =>
                push_diff(
                  diffs,
                  make_diff(
                    EventReordered,
                    "events",
                    "event moved to position \{seq} (now #\{id} \{probe_token(probe)} on \{commit_id})",
                    baseline_event_pos=new_pos,
                    current_event_pos=Some(seq),
                    current_obs_id=Some(id),
                    current_commit=Some(commit_id),
                    current_commit_index=Some(index),
                    field=Some("order"),
                  ),
                  truncated,
                )
              SealedRetracted(seq~, target_id~) =>
                push_diff(
                  diffs,
                  make_diff(
                    EventReordered,
                    "events",
                    "retraction of #\{target_id} moved to event position \{seq}",
                    baseline_event_pos=new_pos,
                    current_event_pos=Some(seq),
                    field=Some("order"),
                  ),
                  truncated,
                )
            }
          }
        }
      }
      compare_retained_retractions(baseline, current, diffs, truncated)
      return
    }
    for i = p; i <= b_end; i = i + 1 {
      diff_event_pair(baseline[i], current[i], diffs, truncated)
    }
    return
  }

  // 6. General differing window of unequal lengths: bounded business-signature matching
  if bw + cw > MAX_DIFF_WINDOW {
    truncated.val = true
    push_diff(
      diffs,
      make_diff(
        EventModified,
        "events",
        "event diff window (\{bw} baseline vs \{cw} current starting at pos \{p}) exceeds bounded comparison limit \{MAX_DIFF_WINDOW}",
        baseline_event_pos=Some(p),
        current_event_pos=Some(p),
        field=Some("events"),
        old_value=Some("\{b_len}"),
        new_value=Some("\{c_len}"),
      ),
      truncated,
    )
    return
  }
  // Prefer a complete in-order embedding, even when a duplicate was inserted
  // before its original occurrence. Absolute shifts do not imply a reorder.
  let bs = Array::makei(bw, i => event_business_sig(baseline[p + i]))
  let cs = Array::makei(cw, i => event_business_sig(current[p + i]))
  let (short, long) = if bw < cw { (bs, cs) } else { (cs, bs) }
  let mut cursor = 0
  let extras = []
  for i, sig in long {
    if cursor < short.length() && short[cursor] == sig {
      cursor += 1
    } else {
      extras.push(i)
    }
  }
  if cursor == short.length() {
    for i in extras {
      if bw < cw {
        emit_event_added(current[p + i], diffs, truncated)
      } else {
        emit_event_removed(baseline[p + i], diffs, truncated)
      }
    }
    compare_retained_retractions(baseline, current, diffs, truncated)
    return
  }
  let used_cur : Array[Bool] = Array::make(cw, false)
  let matched_base : Array[Bool] = Array::make(bw, false)
  let mut last = -1
  let mut reordered = false
  for bi = 0; bi < bw; bi = bi + 1 {
    for ci = 0; ci < cw; ci = ci + 1 {
      if !used_cur[ci] && cs[ci] == bs[bi] {
        if ci < last {
          reordered = true
        }
        last = ci
        used_cur[ci] = true
        matched_base[bi] = true
        break
      }
    }
  }
  if reordered {
    push_diff(
      diffs,
      make_diff(
        EventReordered,
        "events",
        "shared events changed relative order in baseline \{p}..\{b_end} vs current \{p}..\{c_end}. Exact movement may be ambiguous with duplicates. Recheck retraction targets because observation IDs follow record order.",
        baseline_event_pos=Some(p),
        current_event_pos=Some(p),
        field=Some("order"),
      ),
      truncated,
    )
  }
  for bi = 0; bi < bw; bi = bi + 1 {
    if !matched_base[bi] {
      emit_event_removed(baseline[p + bi], diffs, truncated)
    }
  }
  for ci = 0; ci < cw; ci = ci + 1 {
    if !used_cur[ci] {
      emit_event_added(current[p + ci], diffs, truncated)
    }
  }
}
