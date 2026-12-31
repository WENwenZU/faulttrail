// Pure safe-DOM renderers for the FaultTrail Phase 4B Investigation Workbench.
//
// Security invariant:
//   ALL external strings (commit IDs, filenames, diagnostics, diffs, probes)
//   are rendered strictly via `textContent` / `createElement`. Never uses
//   `innerHTML` or string-interpolated HTML/SVG markup.
//
// Computation invariant:
//   Zero business algorithms live here. Every outcome, distribution, conflict
//   witness, transition span, retest suggestion, digest, and verification diff
//   comes directly from the MoonBit Wasm engine.

export function clearNode(node) {
  while (node && node.firstChild) {
    node.removeChild(node.firstChild);
  }
}

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined && text !== null) node.textContent = String(text);
  return node;
}

const CLASS_META = {
  GOOD_ONLY: { label: "仅通过", sym: "✓", cls: "st-good" },
  BAD_ONLY: { label: "仅失败", sym: "✕", cls: "st-bad" },
  MIXED: { label: "同提交冲突", sym: "!", cls: "st-mixed" },
  INCONCLUSIVE_ONLY: { label: "无确定结果", sym: "?", cls: "st-inconc" },
  UNOBSERVED: { label: "未观察", sym: "○", cls: "st-unobs" },
};

const PROBE_LABEL = {
  passed: "passed（通过 → Good）",
  failed: "failed（失败 → Bad）",
  "build-failed": "build-failed（构建失败 → Skip）",
  "timed-out": "timed-out（超时 → Skip）",
  skipped: "skipped（跳过 → Skip）",
  undetermined: "undetermined（未定 → Unknown）",
};

const REASON_ZH = {
  SAME_COMMIT_DIRECT_CONFLICT: "同一提交同时存在有效 Passed 与 Failed，需人工复核",
  INVERSION_FAILED_ENDPOINT: "位于 Bad→Good 跨提交逆序冲突的失败端",
  INVERSION_PASSED_ENDPOINT: "位于 Bad→Good 跨提交逆序冲突的通过端",
  TRANSITION_GAP_MIDPOINT: "位于状态切换候选区间内的中点位置，可缩小范围",
  RETRY_FORBIDDEN_BY_OBSERVATION: "已有非决定性观察标记 may_retry=false，禁止自动重试",
  ATTEMPT_LIMIT_REACHED: "该提交已达单提交尝试次数上限（attempt_limit）",
  OBSERVATION_BUDGET_EXHAUSTED: "会话总观察记录预算已耗尽（含已撤回记录）",
  ENGINE_STEP_BUDGET_EXHAUSTED: "引擎计算步数预算已耗尽（engine_outcome=budget）",
};

const GUIDANCE_ZH = {
  eligible_under_attempt_limit: "该位置符合尝试次数限制",
  manual_review_required: "仅建议人工复核或重跑（不自动执行）",
  blocked_by_retry_forbidden: "受 may_retry=false 阻断，需人工复核",
  blocked_by_attempt_limit: "已达 attempt_limit 上限，需人工复核",
  manual_review_or_increase_observation_budget: "观察预算已耗尽，需人工复核或提高 max_observations",
  manual_review_or_increase_step_budget: "步数预算已耗尽，需人工复核或提高 max_steps",
};

// The inspect envelope carries storage limits independently of the outcome.
// Older bundles reported them only when the engine offered a candidate.
export function recordBlockMessage(next, inspection) {
  const reasons = [];
  if (inspection?.observation_budget_exhausted || next?.observation_budget_exhausted) reasons.push("观察预算已耗尽");
  if (inspection?.event_limit_reached || next?.event_limit_reached) reasons.push("会话事件数已达上限");
  if (inspection?.revision_limit_reached || next?.revision_limit_reached) reasons.push("会话修订号已达上限");
  if (!reasons.length && next?.can_record !== false) return "";
  return [...reasons, "无法追加记录（撤回不恢复额度）"].join("，");
}

// A suggestion's eligibility describes one commit. Conflicts and persistence
// limits apply to the whole session, including the first suggestion.
export function retestAvailability(suggestion, report, blockMessage) {
  if (report.has_conflict) return { label: "先人工处理冲突", available: false };
  if (blockMessage || report.observation_budget_exhausted) {
    return { label: "无法追加记录", available: false };
  }
  return suggestion.engine_auto_testable
    ? { label: "符合继续测试条件", available: true }
    : { label: "仅人工复核 / 受限", available: false };
}

export function formatOutcomeShort(outcomeObj) {
  if (!outcomeObj) return "暂无";
  const kind = outcomeObj.outcome;
  if (kind === "located") {
    const c = outcomeObj.located ? outcomeObj.located.commit : outcomeObj.commit;
    const idx = outcomeObj.located ? outcomeObj.located.index : outcomeObj.index;
    return `已定位 ${c} (#${idx})`;
  }
  if (kind === "need-observation") {
    if (outcomeObj.can_record === false) return recordBlockMessage(outcomeObj);
    const n = outcomeObj.next;
    return n ? `待观察 ${n.commit} (#${n.index})` : "待继续观察";
  }
  if (kind === "conflict") return "存在证据冲突 (Conflict)";
  if (kind === "ambiguous") return "候选区间歧义 (Ambiguous)";
  if (kind === "insufficient") return "端点证据不足 (Insufficient)";
  if (kind === "budget") return "调查预算耗尽 (Budget)";
  return String(kind || "未知");
}

export function buildEventModel(sealManifest, errorCode = null) {
  const items =
    sealManifest && sealManifest.events && Array.isArray(sealManifest.events.items)
      ? sealManifest.events.items
      : [];
  const byObsId = new Map();
  const byCommitIndex = new Map();
  const retractedBy = new Map(); // obs_id -> retract event seq

  for (const ev of items) {
    if (ev.type === "recorded") {
      byObsId.set(ev.id, ev);
      if (!byCommitIndex.has(ev.index)) byCommitIndex.set(ev.index, []);
      byCommitIndex.get(ev.index).push(ev);
    } else if (ev.type === "retracted") {
      retractedBy.set(ev.target_id, ev.seq);
    }
  }
  return { items, byObsId, byCommitIndex, retractedBy, errorCode };
}

// v1 also reports MISMATCH when an anchor was supplied but no digest could be computed.
export function formatExpectedAnchor(integrity) {
  if (integrity.expected_anchor === "MISMATCH" && integrity.manifest_valid === false &&
      integrity.recomputed_seal_sha256 == null) {
    return "清单未解码，无法比较";
  }
  return integrity.expected_anchor;
}

export function formatDiffCount(report) {
  return report.diff_truncated
    ? `已返回 ${report.diff_count} 项，差异未列全`
    : `差异 ${report.diff_count} 项`;
}

export function renderOverviewCards(container, ctx) {
  clearNode(container);
  const { sessionName, activeFixtureId, inspectRes, nextRes, analyzeRes, verifyRes, anchorSource } = ctx;

  const sourceLabel = activeFixtureId
    ? `合成演示样例：${activeFixtureId}`
    : sessionName
    ? `本地文件：${sessionName}`
    : "未加载会话";

  const cards = [];
  cards.push({
    title: "会话来源",
    value: sourceLabel,
    sub: inspectRes && inspectRes.ok
      ? `提交 ${inspectRes.result.commit_count} · 有效观察 ${inspectRes.result.active_observations} · 已撤回 ${inspectRes.result.retracted_observations}`
      : "选择演示样例或导入本地 .session 文件",
    tone: activeFixtureId ? "tone-demo" : "tone-neutral",
  });

  const nextOutcome = nextRes && nextRes.ok ? nextRes.result : null;
  cards.push({
    title: "回归定位结论",
    value: nextOutcome ? formatOutcomeShort(nextOutcome) : "暂无",
    sub: nextRes && nextRes.ok
      ? `exit_code=${nextRes.exit_code}${nextOutcome.candidates ? ` · 候选 [${nextOutcome.candidates.lo}, ${nextOutcome.candidates.hi}]` : ""}`
      : "等待引擎计算",
    tone: !nextOutcome
      ? "tone-neutral"
      : nextOutcome.outcome === "located"
      ? "tone-ok"
      : nextOutcome.outcome === "conflict" || nextOutcome.outcome === "budget"
      ? "tone-err"
      : "tone-warn",
  });

  const ana = analyzeRes && analyzeRes.ok ? analyzeRes.result : null;
  const conf = ana ? ana.conflicts : null;
  let anaTitle = "暂无";
  let anaSub = "基于 Wasm 实时分析";
  let anaTone = "tone-neutral";
  if (ana) {
    if (ana.incomplete) {
      const reasonPart = ana.step_budget_exhausted
        ? "步数预算耗尽"
        : conf.witness_scan_incomplete
        ? "冲突扫描受限"
        : conf.count_overflowed
        ? "计数溢出保护"
        : "受限中止";
      anaTitle = conf.has_conflict
        ? `分析未完成（${reasonPart} · 已发现 ${conf.total_observation_pairs} 对冲突）`
        : `分析未完成（${reasonPart}）`;
      anaSub = `${ana.monotone_feasible ? "已知观察与单调假设兼容" : "存在单调冲突"} · incomplete=true · exit_code=${analyzeRes.exit_code} · 复测建议 ${ana.suggestions.length} 条`;
      anaTone = conf.has_conflict ? "tone-err" : "tone-warn";
    } else if (conf.has_conflict) {
      anaTitle = `发现 ${conf.total_observation_pairs} 对冲突观察`;
      anaSub = `同提交 ${conf.same_commit_observation_pairs} 对 · 跨提交 ${conf.cross_commit_observation_pairs} 对 · 复测建议 ${ana.suggestions.length} 条`;
      anaTone = "tone-err";
    } else if (ana.observation_budget_exhausted) {
      anaTitle = "已知观察与单调假设兼容（观察预算耗尽）";
      anaSub = `observation_budget_exhausted=true · 复测建议 ${ana.suggestions.length} 条`;
      anaTone = "tone-warn";
    } else {
      anaTitle = "当前观察与单调假设兼容";
      anaSub = `同提交 0 对 · 跨提交 0 对 · 复测建议 ${ana.suggestions.length} 条`;
      anaTone = "tone-ok";
    }
  }
  cards.push({
    title: "冲突与分析状态",
    value: anaTitle,
    sub: anaSub,
    tone: anaTone,
  });

  const ver = verifyRes && verifyRes.ok ? verifyRes.result : null;
  const verTone = !ver
    ? "tone-neutral"
    : ver.status === "VERIFIED" && ver.integrity.expected_anchor === "MATCH"
    ? "tone-ok"
    : ver.status === "VERIFIED" && ver.integrity.expected_anchor === "NOT_PROVIDED"
    ? "tone-warn"
    : "tone-err";
  cards.push({
    title: "封存核验状态",
    value: ver
      ? `${ver.status}（anchor: ${formatExpectedAnchor(ver.integrity)}）`
      : "未核验 / 已失效",
    sub: ver
      ? `${formatDiffCount(ver)} · 结论变化=${String(ver.replay.outcome_changed)} · 摘要来源=${anchorSource}`
      : `摘要来源=${anchorSource}（加载封存清单后点击“核验封存”）`,
    tone: verTone,
  });

  for (const c of cards) {
    const box = el("div", `ov-card ${c.tone}`);
    box.appendChild(el("div", "ov-title", c.title));
    box.appendChild(el("div", "ov-value", c.value));
    box.appendChild(el("div", "ov-sub", c.sub));
    container.appendChild(box);
  }
}

// Both strips may contain thousands of buttons. Arrow keys move focus within
// each strip, while Tab leaves it and Enter or Space activates the button.
function setupTimelineToolbar(strip, label) {
  strip.setAttribute("role", "toolbar");
  strip.setAttribute("aria-label", label + "，左右方向键移动，回车选择");
  const first = strip.querySelector("button");
  if (!strip.querySelector('button[tabindex="0"]')) first.tabIndex = 0;
  strip.addEventListener("keydown", (event) => {
    const current = event.target.closest("button");
    if (!current || event.altKey || event.ctrlKey || event.metaKey) return;
    let next;
    switch (event.key) {
      case "ArrowLeft": next = current.previousElementSibling; break;
      case "ArrowRight": next = current.nextElementSibling; break;
      case "Home": next = first; break;
      case "End": next = strip.lastElementChild; break;
      default: return;
    }
    event.preventDefault();
    if (!next?.matches("button")) return;
    current.tabIndex = -1;
    next.tabIndex = 0;
    next.focus({ preventScroll: true });
    next.scrollIntoView({ block: "nearest", inline: "nearest" });
  });
}

export function renderTimeline(container, transitionsBar, ctx, callbacks) {
  const previousScroll = container.scrollLeft;
  clearNode(container);
  clearNode(transitionsBar);

  const ana = ctx.analyzeRes && ctx.analyzeRes.ok ? ctx.analyzeRes.result : null;
  if (!ana || !Array.isArray(ana.distributions) || ana.distributions.length === 0) {
    container.appendChild(el("div", "empty-state", "暂无提交序列，请先选择演示样例或导入合法会话文件。"));
    return;
  }

  const candSpan =
    ctx.nextRes && ctx.nextRes.ok && ctx.nextRes.result && ctx.nextRes.result.candidates
      ? ctx.nextRes.result.candidates
      : null;
  const locatedIdx =
    ctx.nextRes && ctx.nextRes.ok && ctx.nextRes.result && ctx.nextRes.result.outcome === "located"
      ? ctx.nextRes.result.index
      : null;

  const track = el("div", "timeline-track");
  for (const d of ana.distributions) {
    const meta = CLASS_META[d.classification] || CLASS_META.UNOBSERVED;
    const isSelected = ctx.selectedCommitIndex === d.commit_index;
    const isHlCommit = ctx.highlightCommits.has(d.commit_index);
    const inSpan =
      ctx.highlightSpan &&
      d.commit_index >= ctx.highlightSpan.lo &&
      d.commit_index <= ctx.highlightSpan.hi;
    const inCand =
      candSpan && d.commit_index >= candSpan.lo && d.commit_index <= candSpan.hi;

    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = [
      "commit-node",
      meta.cls,
      isSelected ? "is-selected" : "",
      isHlCommit ? "is-highlighted" : "",
      inSpan ? "is-in-span" : "",
      inCand ? "is-in-candidate" : "",
      locatedIdx === d.commit_index ? "is-located" : "",
    ]
      .filter(Boolean)
      .join(" ");
    btn.tabIndex = isSelected ? 0 : -1;
    btn.dataset.commitIndex = String(d.commit_index);
    btn.dataset.commitId = d.commit_id;
    btn.setAttribute("aria-pressed", isSelected ? "true" : "false");

    const top = el("span", "cn-top");
    top.appendChild(el("span", "cn-idx", `#${d.commit_index}`));
    top.appendChild(el("span", "cn-sym", meta.sym));
    btn.appendChild(top);

    const idEl = el("span", "cn-id", d.commit_id);
    idEl.title = d.commit_id;
    btn.appendChild(idEl);

    btn.appendChild(el("span", "cn-label", meta.label));

    const counts = el("span", "cn-counts");
    const p = d.active_probes;
    const parts = [];
    if (p.passed > 0) parts.push(`P:${p.passed}`);
    if (p.failed > 0) parts.push(`F:${p.failed}`);
    const inc = p.build_failed + p.timed_out + p.skipped + p.undetermined;
    if (inc > 0) parts.push(`非决:${inc}`);
    if (parts.length === 0) parts.push("无有效记录");
    counts.textContent = parts.join(" ");
    btn.appendChild(counts);

    if (d.retracted_observations > 0) {
      btn.appendChild(el("span", "cn-retract-badge", `↺ 已撤回 ${d.retracted_observations}`));
    }
    if (d.retry_forbidden) {
      btn.appendChild(el("span", "cn-flag-badge", "禁止重试"));
    }
    if (locatedIdx === d.commit_index) {
      btn.appendChild(el("span", "cn-located-badge", "单调定位点"));
    }

    btn.addEventListener("click", () => callbacks.onSelectCommit(d.commit_index));
    track.appendChild(btn);
  }
  setupTimelineToolbar(track, "提交序列");
  container.appendChild(track);
  // Inspect can select a witness far into the history. Only scroll the
  // timeline here, leaving page position and keyboard focus to the user.
  container.scrollLeft = previousScroll;
  const selected = track.querySelector(".is-selected");
  if (selected) {
    const view = container.getBoundingClientRect();
    const item = selected.getBoundingClientRect();
    if (item.left < view.left || item.right > view.right) {
      container.scrollLeft += (item.left + item.right - view.left - view.right) / 2;
    }
  }

  // Transition interval strip beneath timeline
  if (Array.isArray(ana.transitions) && ana.transitions.length > 0) {
    const strip = el("div", "transitions-strip");
    strip.appendChild(el("span", "strip-label", "状态切换区间："));
    ana.transitions.forEach((tr, idx) => {
      const isGoodToBad = tr.kind === "GOOD_TO_BAD";
      const chip = document.createElement("button");
      chip.type = "button";
      const activeSpan =
        ctx.highlightSpan &&
        ctx.highlightSpan.lo === tr.candidate_span.lo &&
        ctx.highlightSpan.hi === tr.candidate_span.hi;
      chip.className = `tr-chip ${isGoodToBad ? "tr-g2b" : "tr-b2g"} ${activeSpan ? "is-active" : ""}`;
      chip.tabIndex = activeSpan ? 0 : -1;
      chip.dataset.transitionIndex = String(idx);
      const arrow = isGoodToBad ? "通过 → 失败" : "失败 → 通过";
      const gapNote = tr.has_evidence_gap
        ? ` · 缺口(未测${tr.gap_unobserved_count}/非决${tr.gap_inconclusive_count}/混合${tr.gap_mixed_count})`
        : "";
      chip.textContent = `${arrow} [${tr.candidate_span.lo}, ${tr.candidate_span.hi}] (${tr.from_commit_id}→${tr.to_commit_id})${gapNote}`;
      chip.addEventListener("click", () => callbacks.onSelectTransition(tr));
      strip.appendChild(chip);
    });
    setupTimelineToolbar(strip, "状态切换区间");
    transitionsBar.appendChild(strip);
  } else {
    transitionsBar.appendChild(
      el("div", "note", "当前尚无已观测到的确定性状态切换区间。")
    );
  }
}

export function renderCommitInspector(container, ctx) {
  clearNode(container);
  const ana = ctx.analyzeRes && ctx.analyzeRes.ok ? ctx.analyzeRes.result : null;
  if (!ana) {
    container.appendChild(el("div", "empty-state", "加载会话后点击任意提交节点查看明细与原始观察记录。"));
    return;
  }

  const idx =
    ctx.selectedCommitIndex !== null &&
    ctx.selectedCommitIndex >= 0 &&
    ctx.selectedCommitIndex < ana.distributions.length
      ? ctx.selectedCommitIndex
      : 0;
  const dist = ana.distributions[idx];
  const meta = CLASS_META[dist.classification] || CLASS_META.UNOBSERVED;

  const head = el("div", "inspector-head");
  head.appendChild(el("span", `pill ${meta.cls}`, `${meta.sym} ${meta.label}`));
  head.appendChild(el("span", "mono-strong", dist.commit_id));
  head.appendChild(el("span", "muted-mono", `commit_index=${dist.commit_index}`));
  if (dist.retry_forbidden) {
    head.appendChild(el("span", "pill st-bad", "may_retry=false"));
  }
  container.appendChild(head);

  const p = dist.active_probes;
  const distLine = el(
    "div",
    "meta-line",
    `有效观察 ${dist.active_observations} 条（Passed=${p.passed}, Failed=${p.failed}, BuildFailed=${p.build_failed}, TimedOut=${p.timed_out}, Skipped=${p.skipped}, Undetermined=${p.undetermined}）· 已撤回 ${dist.retracted_observations} 条 · 状态=${dist.flakiness_status}`
  );
  container.appendChild(distLine);

  // Raw observation records for this commit (plus any highlighted obs from cross-commit witness)
  const evModel = ctx.eventModel;
  const commitEvents = evModel.byCommitIndex.get(dist.commit_index) || [];

  // Also include highlighted observations from partner commit when a cross-commit witness is active
  const extraObs = [];
  for (const oid of ctx.highlightObsIds) {
    const ev = evModel.byObsId.get(oid);
    if (ev && ev.index !== dist.commit_index) {
      extraObs.push(ev);
    }
  }

  const obsSection = el("div", "obs-list");
  if (evModel.errorCode) {
    obsSection.appendChild(el("div", "warn-banner", `无法生成封存清单（${evModel.errorCode}）。请下载原始会话查看观察记录。`));
  } else if (commitEvents.length === 0 && extraObs.length === 0) {
    obsSection.appendChild(el("div", "empty-state", "该提交尚无观察记录。"));
  } else {
    const renderObsRow = (ev, isPartner) => {
      const retractSeq = evModel.retractedBy.get(ev.id);
      const isRetracted = retractSeq !== undefined;
      const isHl = ctx.highlightObsIds.has(ev.id);
      const row = el(
        "div",
        `obs-row ${isRetracted ? "is-retracted" : ""} ${isHl ? "is-hl-obs" : ""}`
      );
      row.dataset.obsId = String(ev.id);
      row.dataset.eventPos = String(ev.seq);

      const left = el("div", "obs-row-main");
      left.appendChild(el("span", "mono-badge", `obs #${ev.id}`));
      left.appendChild(el("span", "muted-mono", `event_pos=${ev.seq}`));
      if (isPartner) {
        left.appendChild(el("span", "pill st-mixed", `关联提交 ${ev.commit} (#${ev.index})`));
      }
      left.appendChild(el("span", `probe-tag probe-${ev.probe}`, PROBE_LABEL[ev.probe] || ev.probe));
      row.appendChild(left);

      const right = el("div", "obs-row-meta");
      right.textContent = `attempt=${ev.attempt} · may_retry=${String(ev.may_retry)}${
        isRetracted ? ` · 已于事件 #${retractSeq} 撤回` : " · 当前有效"
      }`;
      row.appendChild(right);
      obsSection.appendChild(row);
    };

    for (const ev of commitEvents) renderObsRow(ev, false);
    if (extraObs.length > 0) {
      const dividerText =
        ctx.highlightSource === "witness"
          ? "关联冲突观察（另一端记录）："
          : ctx.highlightSource === "transition"
          ? "区间另一端的观察记录："
          : ctx.highlightSource === "suggestion"
          ? "复测建议关联的观察记录："
          : "相关观察记录：";
      obsSection.appendChild(el("div", "sub-divider", dividerText));
      for (const ev of extraObs) renderObsRow(ev, true);
    }
  }
  container.appendChild(obsSection);
}

// The disclosure has its own keyboard action. It cannot be nested inside
// the button that selects a commit and replaces the surrounding view.
function appendEvidence(list, card, explanation) {
  const entry = el("div", "evidence-entry");
  const details = el("details", "raw-explain");
  details.append(el("summary", "", "原始引擎说明"), el("div", "mono-small", explanation));
  entry.append(card, details);
  list.appendChild(entry);
}

export function renderConflictsPanel(container, ctx, callbacks) {
  clearNode(container);
  const ana = ctx.analyzeRes && ctx.analyzeRes.ok ? ctx.analyzeRes.result : null;
  if (!ana) {
    container.appendChild(el("div", "empty-state", "暂无分析结果。"));
    return;
  }

  const c = ana.conflicts;
  const stats = el(
    "div",
    "meta-line",
    `单调可行=${String(c.monotone_feasible)} · 同提交冲突提交=${c.same_commit_conflict_commits} · 同提交观察对=${c.same_commit_observation_pairs} · 跨提交观察对=${c.cross_commit_observation_pairs} · 总冲突观察对=${c.total_observation_pairs}`
  );
  container.appendChild(stats);

  if (c.witnesses_truncated || c.witness_scan_incomplete || c.count_overflowed) {
    const warnParts = [];
    if (c.witnesses_truncated) warnParts.push("代表冲突证据列表已按上限截断（witnesses_truncated=true），下方仅为代表性样本，非全部冲突");
    if (c.witness_scan_incomplete) warnParts.push("冲突扫描触发步数上限（witness_scan_incomplete=true）");
    if (c.count_overflowed) warnParts.push("冲突计数发生溢出保护（count_overflowed=true）");
    container.appendChild(el("div", "warn-banner", warnParts.join("；")));
  }

  if (!c.has_conflict) {
    container.appendChild(
      el("div", "empty-state ok-box", "当前有效观察中未检测到单调性冲突（注意：有限观察仅表示与单调假设兼容，不等于已证明完整历史单调）。")
    );
    return;
  }

  if (ctx.activeWitnessKey) {
    const clearBtn = el("button", "btn-small", "取消冲突高亮");
    clearBtn.type = "button";
    clearBtn.id = "btn-clear-highlight";
    clearBtn.addEventListener("click", () => callbacks.onClearHighlight());
    container.appendChild(clearBtn);
  }

  // Deduplicate witness pairs so primary_witness is never shown twice
  const witnessKeyOf = (w) =>
    `${w.kind}|${w.failed.obs_id}|${w.passed.obs_id}|${w.failed.commit_index}|${w.passed.commit_index}`;
  const primarySig = c.primary_witness ? witnessKeyOf(c.primary_witness) : null;
  const seenSigs = new Set();
  const uniqueWitnesses = [];

  const addWitness = (w, isPrimary) => {
    const sig = witnessKeyOf(w);
    if (seenSigs.has(sig)) return;
    seenSigs.add(sig);
    uniqueWitnesses.push({
      w,
      isPrimary,
      key: isPrimary ? "primary" : `w-${uniqueWitnesses.length}`,
    });
  };

  if (c.primary_witness) addWitness(c.primary_witness, true);
  for (const w of c.same_commit_witnesses || []) {
    addWitness(w, primarySig !== null && witnessKeyOf(w) === primarySig);
  }
  for (const w of c.cross_commit_witnesses || []) {
    addWitness(w, primarySig !== null && witnessKeyOf(w) === primarySig);
  }

  const list = el("div", "witness-list");
  uniqueWitnesses.forEach((item, idx) => {
    const w = item.w;
    const isActive = ctx.activeWitnessKey === item.key;
    const card = document.createElement("button");
    card.type = "button";
    card.className = `witness-card ${isActive ? "is-active" : ""} ${item.isPrimary ? "is-primary-witness" : ""}`;
    card.setAttribute("aria-pressed", String(isActive));
    card.dataset.witnessKey = item.key;
    card.dataset.witnessKind = w.kind;
    card.dataset.isPrimary = item.isPrimary ? "true" : "false";
    card.dataset.failedObsId = String(w.failed.obs_id);
    card.dataset.passedObsId = String(w.passed.obs_id);

    const hdr = el("span", "wc-head");
    if (item.isPrimary) {
      hdr.appendChild(el("span", "pill st-bad", "主冲突证据"));
    }
    const kindLabel =
      w.kind === "SAME_COMMIT_CONFLICT" ? "同提交冲突" : "跨提交逆序";
    hdr.appendChild(el("span", "pill st-mixed", `${kindLabel} #${idx + 1}`));
    hdr.appendChild(
      el(
        "span",
        "muted-mono",
        `${w.kind} · 最小基数 ${w.minimal_cardinality} · 提交距离 ${w.commit_distance}`
      )
    );
    card.appendChild(hdr);

    const pair = el(
      "span",
      "wc-pair",
      `Failed obs #${w.failed.obs_id} @ ${w.failed.commit_id} (提交 #${w.failed.commit_index}, 事件 ${w.failed.event_pos})  vs  Passed obs #${w.passed.obs_id} @ ${w.passed.commit_id} (提交 #${w.passed.commit_index}, 事件 ${w.passed.event_pos})`
    );
    card.appendChild(pair);

    const zhSummary =
      w.kind === "SAME_COMMIT_CONFLICT"
        ? `提交 ${w.failed.commit_id} 同时存在有效失败观察 #${w.failed.obs_id} 与通过观察 #${w.passed.obs_id}，无法满足单一单调边界。`
        : `较早提交 ${w.failed.commit_id} 的失败观察 #${w.failed.obs_id} 与较晚提交 ${w.passed.commit_id} 的通过观察 #${w.passed.obs_id} 构成逆序，无法满足单调回归假设。`;
    card.appendChild(el("span", "wc-why", zhSummary));

    card.addEventListener("click", () => callbacks.onSelectWitness(item.key, w));
    appendEvidence(list, card, w.explanation);
  });
  container.appendChild(list);
}

export function renderTransitionsPanel(container, ctx, callbacks) {
  clearNode(container);
  const ana = ctx.analyzeRes && ctx.analyzeRes.ok ? ctx.analyzeRes.result : null;
  if (!ana) {
    container.appendChild(el("div", "empty-state", "暂无非单调区段分析。"));
    return;
  }

  if (ana.mixed_indices && ana.mixed_indices.length > 0) {
    container.appendChild(
      el(
        "div",
        "meta-line",
        `同提交混合（MIXED）位置索引：${ana.mixed_indices.map((i) => `#${i}`).join(", ")}（不通过多数投票压平为单一状态）`
      )
    );
  }

  if (!ana.transitions || ana.transitions.length === 0) {
    container.appendChild(el("div", "empty-state", "当前尚无确定性状态切换区段（需要至少一个 GOOD_ONLY 与一个 BAD_ONLY 提交）。"));
    return;
  }

  container.appendChild(
    el(
      "div",
      "note",
      "说明：以下区间均为与已有观察兼容的候选切换范围，不等同于已证明的根因提交；存在非单调切换时不得强行收敛到唯一故障点。"
    )
  );

  const list = el("div", "transition-list");
  ana.transitions.forEach((tr, i) => {
    const isG2B = tr.kind === "GOOD_TO_BAD";
    const card = document.createElement("button");
    card.type = "button";
    card.className = `tr-card ${isG2B ? "tr-g2b" : "tr-b2g"}`;
    card.dataset.transitionIndex = String(i);
    card.dataset.spanLo = String(tr.candidate_span.lo);
    card.dataset.spanHi = String(tr.candidate_span.hi);

    const hdr = el("span", "wc-head");
    hdr.appendChild(el("span", `pill ${isG2B ? "st-bad" : "st-good"}`, isG2B ? "通过 → 失败 (GOOD_TO_BAD)" : "失败 → 通过 (BAD_TO_GOOD)"));
    hdr.appendChild(el("span", "mono-strong", `候选区间 [${tr.candidate_span.lo}, ${tr.candidate_span.hi}]`));
    card.appendChild(hdr);

    card.appendChild(
      el(
        "span",
        "wc-pair",
        `起点 ${tr.from_commit_id} (#${tr.from_index}, obs ${tr.from_obs_ids.map((x) => `#${x}`).join(",")})  →  终点 ${tr.to_commit_id} (#${tr.to_index}, obs ${tr.to_obs_ids.map((x) => `#${x}`).join(",")})`
      )
    );
    const gapText = tr.has_evidence_gap
      ? `存在中间证据缺口：未测 ${tr.gap_unobserved_count} · 非决定性 ${tr.gap_inconclusive_count} · 混合 ${tr.gap_mixed_count}`
      : "相邻确定性端点，无中间缺口";
    card.appendChild(el("span", "wc-why", gapText));

    card.addEventListener("click", () => callbacks.onSelectTransition(tr));
    list.appendChild(card);
  });
  container.appendChild(list);
}

export function renderRetestPanel(container, ctx, callbacks) {
  clearNode(container);
  const ret = ctx.retestRes && ctx.retestRes.ok ? ctx.retestRes.result : null;
  if (!ret) {
    container.appendChild(el("div", "empty-state", "暂无复测建议。"));
    return;
  }

  const insp = ctx.inspectRes && ctx.inspectRes.ok ? ctx.inspectRes.result : null;
  if (insp) {
    container.appendChild(
      el(
        "div",
        "meta-line",
        `会话限制配置：attempt_limit=${insp.attempt_limit} · max_observations=${insp.max_observations}（已记录 ${insp.active_observations + insp.retracted_observations} 条，含撤回 ${insp.retracted_observations} 条）· max_steps=${insp.max_steps}`
      )
    );
  }

  const budgetFlags = [];
  const recordBlock = recordBlockMessage(ctx.nextRes?.result, insp);
  if (recordBlock) budgetFlags.push(recordBlock + (ret.observation_budget_exhausted ? "（OBSERVATION_BUDGET_EXHAUSTED）" : ""));
  if (ret.has_conflict) budgetFlags.push("存在证据冲突，请先人工处理。局部测试资格不代表可以立即执行。");
  if (ret.observation_budget_exhausted && !recordBlock) budgetFlags.push("观察预算已耗尽（OBSERVATION_BUDGET_EXHAUSTED）");
  if (ret.step_budget_exhausted) budgetFlags.push("步数预算已耗尽（ENGINE_STEP_BUDGET_EXHAUSTED）");
  if (ret.suggestions_truncated) budgetFlags.push("复测建议列表已截断（suggestions_truncated=true）");
  if (ret.incomplete) budgetFlags.push("分析标记为不完整（incomplete=true，exit_code=8）");

  if (budgetFlags.length > 0) {
    container.appendChild(el("div", "warn-banner", budgetFlags.join(" · ")));
  }

  if (!Array.isArray(ret.suggestions) || ret.suggestions.length === 0) {
    container.appendChild(
      el("div", "empty-state ok-box", "当前无复测建议（未发现矛盾证据，且不存在待细化的开放切换区间）。")
    );
    return;
  }

  const list = el("div", "retest-list");
  for (const s of ret.suggestions) {
    const card = document.createElement("button");
    card.type = "button";
    card.className = `retest-card prio-${s.priority}`;
    card.dataset.rank = String(s.rank);
    card.dataset.priority = s.priority;
    card.dataset.commitIndex = String(s.commit_index);
    card.dataset.autoTestable = String(s.engine_auto_testable);
    const availability = retestAvailability(s, ret, recordBlock);

    const hdr = el("span", "wc-head");
    hdr.appendChild(el("span", `pill prio-pill-${s.priority}`, `#${s.rank} ${s.priority}`));
    hdr.appendChild(el("span", "mono-strong", `${s.commit_id} (index ${s.commit_index})`));
    hdr.appendChild(
      el(
        "span",
        `pill ${availability.available ? "st-good" : "st-mixed"}`,
        availability.label
      )
    );
    card.appendChild(hdr);

    const guidanceZh = GUIDANCE_ZH[s.retest_guidance] || s.retest_guidance;
    card.appendChild(
      el(
        "span",
        "wc-pair",
        `处理指引：${guidanceZh}（${s.retest_guidance}） · 已有有效观察=${s.active_observation_count}${
          s.related_span ? ` · 关联区间 [${s.related_span.lo}, ${s.related_span.hi}]` : ""
        }${
          s.related_obs_ids && s.related_obs_ids.length > 0
            ? ` · 关联观察 ${s.related_obs_ids.map((id) => `#${id}`).join(", ")}`
            : ""
        }`
      )
    );

    const reasonWrap = el("span", "reason-list");
    for (const rc of s.reason_codes || []) {
      const zh = REASON_ZH[rc] ? `${REASON_ZH[rc]} ` : "";
      reasonWrap.appendChild(el("span", "reason-item", `${zh}[${rc}]`));
    }
    card.appendChild(reasonWrap);

    card.addEventListener("click", () => callbacks.onSelectSuggestion(s));
    appendEvidence(list, card, s.explanation);
  }
  container.appendChild(list);
}

// A reorder can supply only the event position on one side. Keep IDs local to their side.
function formatDiffSide(diff, side) {
  const obs = diff[side + "_obs_id"];
  const event = diff[side + "_event_pos"];
  const commit = diff[side + "_commit"];
  const index = diff[side + "_commit_index"];
  const parts = [];
  if (obs != null) parts.push(`obs #${obs}`);
  if (event != null) parts.push(`ev ${event}`);
  if (commit != null) {
    parts.push(index == null ? `提交 ${commit}` : `提交 ${commit} (#${index})`);
  } else if (index != null) {
    parts.push(`提交 #${index}`);
  }
  return parts.join(" · ");
}

export function renderSealComparisonPanel(container, ctx) {
  clearNode(container);
  const verEnv = ctx.verifyRes;

  // Always show the 3-layer provenance boundary note
  const boundaryNote = el(
    "div",
    "trust-boundary-note",
    "可信边界说明：摘要核验验证的是“封存清单完整性”与“重放结论一致性”，依赖用户独立保存的可信基准 SHA-256；不能单独证明原始测试真实执行，也不能证明记录者身份。"
  );

  if (!verEnv) {
    container.appendChild(boundaryNote);
    container.appendChild(
      el(
        "div",
        "empty-state",
        "当前尚未执行外部封存核验（或输入变更后旧核验已失效）。导入封存清单并点击“核验封存”以查看前后对照。"
      )
    );
    return;
  }

  if (!verEnv.ok) {
    container.appendChild(boundaryNote);
    container.appendChild(
      el(
        "div",
        "err-banner",
        `核验调用返回错误 [${verEnv.error.source}/${verEnv.error.code}] (exit_code=${verEnv.exit_code})：${verEnv.error.message}`
      )
    );
    return;
  }

  const v = verEnv.result;
  const l1 = v.integrity;
  const l2 = v.replay;

  // Status banner (never green unless VERIFIED + MATCH)
  const isStrictGreen = v.status === "VERIFIED" && l1.expected_anchor === "MATCH";
  const isWarnOnly = v.status === "VERIFIED" && l1.expected_anchor === "NOT_PROVIDED";
  const bannerCls = isStrictGreen ? "ok-box" : isWarnOnly ? "warn-banner" : "err-banner";
  const banner = el(
    "div",
    bannerCls,
    `核验结论：${v.status}（exit_code=${verEnv.exit_code}） · 外部摘要锚点：${formatExpectedAnchor(l1)}（来源=${ctx.anchorSource}） · 结论变化：${String(l2.outcome_changed)} · ${formatDiffCount(v)}` +
      (v.diff_truncated ? "。撤回对象的变化也可能未列出，请对照原始日志。" : "")
  );
  container.appendChild(banner);

  // Before vs After comparison columns
  const cols = el("div", "compare-grid");

  const leftCol = el("div", "compare-col");
  leftCol.appendChild(el("div", "compare-title", "封存基线（Sealed Baseline）"));
  leftCol.appendChild(
    el("div", "compare-val", formatOutcomeShort(l2.sealed_outcome))
  );
  leftCol.appendChild(
    el(
      "div",
      "meta-line",
      `基线可信=${String(l2.baseline_trusted)} · 基线重放一致=${String(l2.baseline_replay_consistent)} · 重放结果=${formatOutcomeShort(l2.baseline_replayed_outcome)}`
    )
  );
  leftCol.appendChild(
    el("div", "mono-small", `manifest_seal_sha256: ${l1.manifest_seal_sha256 || "null"}`)
  );
  leftCol.appendChild(
    el("div", "mono-small", `基线重算 recomputed_seal_sha256: ${l1.recomputed_seal_sha256 || "null"}`)
  );
  cols.appendChild(leftCol);

  const rightCol = el("div", "compare-col");
  rightCol.appendChild(el("div", "compare-title", "当前会话（Current Session）"));
  const driftText =
    l2.outcome_changed === true && l2.sealed_outcome && l2.current_outcome
      ? `${formatOutcomeShort(l2.sealed_outcome)}  →  ${formatOutcomeShort(l2.current_outcome)}`
      : formatOutcomeShort(l2.current_outcome);
  rightCol.appendChild(
    el("div", `compare-val ${l2.outcome_changed === true ? "text-err" : ""}`, driftText)
  );
  rightCol.appendChild(
    el(
      "div",
      "meta-line",
      `当前会话合法=${String(l1.session_valid)} · 与封存一致=${String(l1.session_matches_seal)}`
    )
  );
  cols.appendChild(rightCol);
  container.appendChild(cols);

  // Three-layer trust breakdown
  const layers = el("div", "layers-grid");
  const l1Box = el("div", "layer-box");
  l1Box.appendChild(el("div", "layer-title", "第一层：文件与封存完整性"));
  l1Box.appendChild(
    el(
      "div",
      "meta-line",
      `manifest_valid=${String(l1.manifest_valid)} · sequence=${String(l1.sequence_digest_ok)} · rules=${String(l1.rules_digest_ok)} · events=${String(l1.events_digest_ok)} · outcome=${String(l1.outcome_digest_ok)} · seal=${String(l1.seal_digest_ok)} · 锚点比较=${formatExpectedAnchor(l1)}`
    )
  );
  layers.appendChild(l1Box);

  const l2Box = el("div", "layer-box");
  l2Box.appendChild(el("div", "layer-title", "第二层：重放结论一致性"));
  l2Box.appendChild(
    el(
      "div",
      "meta-line",
      `baseline_trusted=${String(l2.baseline_trusted)} · baseline_replay_consistent=${String(l2.baseline_replay_consistent)} · outcome_changed=${String(l2.outcome_changed)}`
    )
  );
  layers.appendChild(l2Box);

  const l3Box = el("div", "layer-box");
  l3Box.appendChild(el("div", "layer-title", "第三层：证据来源可信边界"));
  l3Box.appendChild(el("div", "meta-line", v.provenance));
  layers.appendChild(l3Box);
  container.appendChild(layers);

  // Diffs table
  if (Array.isArray(v.diffs) && v.diffs.length > 0) {
    const tblWrap = el("div", "diff-table-wrap");
    const tbl = document.createElement("table");
    tbl.className = "diff-table";
    const thead = document.createElement("thead");
    const hr = document.createElement("tr");
    for (const h of ["诊断码", "分区", "封存基线", "当前会话", "字段变更", "详细说明"]) {
      hr.appendChild(el("th", "", h));
    }
    thead.appendChild(hr);
    tbl.appendChild(thead);

    const tbody = document.createElement("tbody");
    for (const d of v.diffs) {
      const tr = document.createElement("tr");
      tr.dataset.diffKind = d.kind;
      tr.appendChild(el("td", "mono-strong", d.kind));
      tr.appendChild(el("td", "muted-mono", d.section));
      tr.appendChild(el("td", "mono-small", formatDiffSide(d, "baseline")));
      tr.appendChild(el("td", "mono-small", formatDiffSide(d, "current")));
      // v1 pairs the external and recomputed values even if only the declared digest differs.
      const declaredMismatch = d.kind === "MANIFEST_DIGEST_MISMATCH" &&
        d.field === "expected_sha256" && l1.seal_digest_ok === false &&
        d.old_value != null && d.old_value === d.new_value && d.new_value === l1.recomputed_seal_sha256;
      let changeStr = d.field ?? "";
      if (declaredMismatch) {
        changeStr += `: ${d.old_value}`;
      } else if (d.old_value != null || d.new_value != null) {
        changeStr += `${d.field ? ": " : ""}${d.old_value ?? ""} → ${d.new_value ?? ""}`;
      }
      tr.appendChild(el("td", "mono-strong", changeStr));
      tr.appendChild(el("td", "", declaredMismatch
        ? "外部摘要与基线重算值一致，但清单声明的总摘要不同。"
        : d.detail));
      tbody.appendChild(tr);
    }
    tbl.appendChild(tbody);
    tblWrap.appendChild(tbl);
    container.appendChild(tblWrap);
  }
  container.appendChild(boundaryNote);
}
