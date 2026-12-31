// FaultTrail Phase 4B Visual Investigation Workbench controller.
//
// All investigation, conflict, non-monotone transition, retest, seal, and
// verification computations are executed live by the MoonBit Wasm engine via
// `./bridge.js`. JS only manages file/UI state, async epoch isolation, and
// safe DOM rendering via `./render_workbench.js`.

import {
  FaultTrailWasmBridge,
  MAX_SESSION_BYTES,
  MAX_MANIFEST_BYTES,
} from "./bridge.js";
import { usableFixtures } from "./fixture_index.js";
import {
  clearNode,
  buildEventModel,
  formatDiffCount,
  formatExpectedAnchor,
  recordBlockMessage,
  retestAvailability,
  renderOverviewCards,
  renderTimeline,
  renderCommitInspector,
  renderConflictsPanel,
  renderTransitionsPanel,
  renderRetestPanel,
  renderSealComparisonPanel,
} from "./render_workbench.js";

const bridge = new FaultTrailWasmBridge();
window.__FAULTTRAIL_BRIDGE__ = bridge;

const state = {
  // Independent concurrency & lifecycle epochs
  sessionSeq: 0,
  manifestSeq: 0,
  fixtureSeq: 0,
  anchorEditSeq: 0,
  resetEpoch: 0,
  engineEpoch: 0,
  engineLoading: false,

  // Strict pending-state ownership: fixture load vs independent local slots
  localSessionPending: false,
  localManifestPending: false,
  fixturePending: false,
  fixtureHasSeal: false,

  // Anchor source isolation: "NONE" | "DEMO" | "USER"
  anchorSource: "NONE",
  activeFixtureId: null,

  buildManifest: null,
  fixtures: [],

  // Current raw input bytes
  sessionBytes: null,
  sessionName: null,
  sessionValidated: false,
  manifestBytes: null,
  manifestSource: "NONE",
  manifestName: null,

  // Latest Wasm results for workbench visual modules
  inspectRes: null,
  nextRes: null,
  analyzeRes: null,
  retestRes: null,
  sessionSealManifest: null, // Derived from current session ONLY for raw event display; NEVER used as verify baseline!
  eventModel: buildEventModel(null),
  verifyRes: null,

  // Interactive workbench selection & cross-highlighting
  activeTab: "conflicts",
  selectedCommitIndex: 0,
  activeWitnessKey: null,
  highlightSource: null, // "witness" | "transition" | "suggestion" | null
  highlightCommits: new Set(),
  highlightObsIds: new Set(),
  highlightSpan: null,

  // Derived raw byte caches (exact Wasm UTF-8 outputs)
  lastOperation: null,
  displayedErrorCode: null,
  lastSealRawBytes: null,
  lastAnalysisJsonBytes: null,
  lastAnalysisMdBytes: null,
  lastVerifyJsonBytes: null,
  lastVerifyEpochKey: null,
  activeBlobUrls: [],
};

const el = {
  engineBadge: document.getElementById("engine-badge"),
  engineSummary: document.getElementById("engine-summary"),
  engineInfo: document.getElementById("engine-info"),
  demoBanner: document.getElementById("demo-banner"),
  fixtureSelect: document.getElementById("fixture-select"),
  fixtureDesc: document.getElementById("fixture-desc"),
  fileSession: document.getElementById("file-session"),
  fileManifest: document.getElementById("file-manifest"),
  sessionFileStatus: document.getElementById("session-file-status"),
  manifestFileStatus: document.getElementById("manifest-file-status"),
  inputExpectedSha: document.getElementById("input-expected-sha"),
  errorBox: document.getElementById("error-box"),
  overviewGrid: document.getElementById("overview-grid"),
  timelineViewport: document.getElementById("timeline-viewport"),
  transitionsBar: document.getElementById("transitions-bar"),
  commitSearch: document.getElementById("commit-search"),
  commitSearchStatus: document.getElementById("commit-search-status"),
  btnCommitJump: document.getElementById("btn-commit-jump"),
  commitInspector: document.getElementById("commit-inspector"),
  paneConflicts: document.getElementById("pane-conflicts"),
  paneTransitions: document.getElementById("pane-transitions"),
  paneRetest: document.getElementById("pane-retest"),
  paneSeal: document.getElementById("pane-seal"),
  tabButtons: Array.from(document.querySelectorAll(".tab-btn")),
  summaryGrid: document.getElementById("summary-grid"),
  rawOutput: document.getElementById("raw-output"),
  markdownOutput: document.getElementById("markdown-output"),
  btnReinit: document.getElementById("btn-reinit"),
  btnReset: document.getElementById("btn-reset"),
  btnLoadFixture: document.getElementById("btn-load-fixture"),
  btnInspect: document.getElementById("btn-inspect"),
  btnNext: document.getElementById("btn-next"),
  btnAnalyze: document.getElementById("btn-analyze"),
  btnRetest: document.getElementById("btn-retest"),
  btnSeal: document.getElementById("btn-seal"),
  btnVerify: document.getElementById("btn-verify"),
  btnRunAll: document.getElementById("btn-run-all"),
  dlSession: document.getElementById("dl-session"),
  dlSeal: document.getElementById("dl-seal"),
  dlAnalysisJson: document.getElementById("dl-analysis-json"),
  dlAnalysisMd: document.getElementById("dl-analysis-md"),
  dlVerifyJson: document.getElementById("dl-verify-json"),
};

function renderKvGrid(container, items) {
  clearNode(container);
  for (const [label, value] of items) {
    const item = document.createElement("div");
    item.className = "kv-item";
    const lbl = document.createElement("div");
    lbl.className = "kv-label";
    lbl.textContent = String(label);
    const val = document.createElement("div");
    val.className = "kv-value";
    val.textContent = value === null || value === undefined ? "null" : String(value);
    item.appendChild(lbl);
    item.appendChild(val);
    container.appendChild(item);
  }
}

function revokeAllBlobUrls() {
  for (const url of state.activeBlobUrls) {
    URL.revokeObjectURL(url);
  }
  state.activeBlobUrls = [];
}

function showError(message, code = null) {
  state.displayedErrorCode = code;
  el.errorBox.textContent = message;
  el.errorBox.classList.add("visible");
}

function clearError() {
  state.displayedErrorCode = null;
  el.errorBox.textContent = "";
  el.errorBox.classList.remove("visible");
}

function currentVerifyKey() {
  return `${state.resetEpoch}:${state.engineEpoch}:${state.sessionSeq}:${state.manifestSeq}:${el.inputExpectedSha.value.trim()}`;
}

function isSessionPending() {
  return state.localSessionPending || state.fixturePending;
}

function isManifestPending() {
  return state.localManifestPending || (state.fixturePending && state.fixtureHasSeal);
}

function setActiveTab(tabName) {
  state.activeTab = tabName;
  for (const btn of el.tabButtons) {
    const active = btn.dataset.tab === tabName;
    btn.classList.toggle("is-active", active);
    btn.setAttribute("aria-selected", String(active));
    btn.tabIndex = active ? 0 : -1;
  }
  el.paneConflicts.classList.toggle("is-active", tabName === "conflicts");
  el.paneTransitions.classList.toggle("is-active", tabName === "transitions");
  el.paneRetest.classList.toggle("is-active", tabName === "retest");
  el.paneSeal.classList.toggle("is-active", tabName === "seal");
}

function clearHighlights() {
  state.activeWitnessKey = null;
  state.highlightSource = null;
  state.highlightCommits = new Set();
  state.highlightObsIds = new Set();
  state.highlightSpan = null;
}

function scrollTimelineToCommit(commitIndex) {
  const node = el.timelineViewport.querySelector(
    `.commit-node[data-commit-index="${commitIndex}"]`
  );
  if (node && typeof node.scrollIntoView === "function") {
    node.focus({ preventScroll: true });
    node.scrollIntoView({ behavior: "instant", block: "nearest", inline: "center" });
  }
}

function renderWorkbench({ verificationOnly = false } = {}) {
  el.demoBanner.classList.toggle("visible", Boolean(state.activeFixtureId));
  renderEngineInfo();

  const ctx = {
    sessionName: state.sessionName,
    activeFixtureId: state.activeFixtureId,
    inspectRes: state.inspectRes,
    nextRes: state.nextRes,
    analyzeRes: state.analyzeRes,
    retestRes: state.retestRes,
    verifyRes: state.verifyRes,
    anchorSource: state.anchorSource,
    eventModel: state.eventModel,
    selectedCommitIndex: state.selectedCommitIndex,
    activeWitnessKey: state.activeWitnessKey,
    highlightSource: state.highlightSource,
    highlightCommits: state.highlightCommits,
    highlightObsIds: state.highlightObsIds,
    highlightSpan: state.highlightSpan,
  };

  renderOverviewCards(el.overviewGrid, ctx);
  renderSealComparisonPanel(el.paneSeal, ctx);
  // A manifest read can finish while a user is reading or navigating evidence.
  // Preserve those DOM nodes, their focus and any open explanations.
  if (verificationOnly) return;

  const callbacks = {
    onSelectCommit: (idx) => {
      clearHighlights();
      state.selectedCommitIndex = idx;
      renderWorkbench();
      scrollTimelineToCommit(idx);
    },
    onSelectWitness: (key, w) => {
      state.activeWitnessKey = key;
      state.highlightSource = "witness";
      state.highlightCommits = new Set([w.failed.commit_index, w.passed.commit_index]);
      state.highlightObsIds = new Set([w.failed.obs_id, w.passed.obs_id]);
      state.highlightSpan =
        w.failed.commit_index < w.passed.commit_index
          ? { lo: w.failed.commit_index, hi: w.passed.commit_index }
          : null;
      state.selectedCommitIndex = w.failed.commit_index;
      renderWorkbench();
      scrollTimelineToCommit(w.failed.commit_index);
    },
    onClearHighlight: () => {
      clearHighlights();
      renderWorkbench();
      el.tabButtons.find((btn) => btn.dataset.tab === state.activeTab)?.focus();
    },
    onSelectTransition: (tr) => {
      state.activeWitnessKey = null;
      state.highlightSource = "transition";
      state.highlightCommits = new Set([tr.from_index, tr.to_index]);
      state.highlightObsIds = new Set([...(tr.from_obs_ids || []), ...(tr.to_obs_ids || [])]);
      state.highlightSpan = { lo: tr.candidate_span.lo, hi: tr.candidate_span.hi };
      state.selectedCommitIndex = tr.to_index;
      renderWorkbench();
      scrollTimelineToCommit(tr.to_index);
    },
    onSelectSuggestion: (s) => {
      state.activeWitnessKey = null;
      state.highlightSource = "suggestion";
      state.highlightCommits = new Set([s.commit_index]);
      state.highlightObsIds = new Set(s.related_obs_ids || []);
      state.highlightSpan = s.related_span
        ? { lo: s.related_span.lo, hi: s.related_span.hi }
        : null;
      state.selectedCommitIndex = s.commit_index;
      renderWorkbench();
      scrollTimelineToCommit(s.commit_index);
    },
  };

  renderTimeline(el.timelineViewport, el.transitionsBar, ctx, callbacks);
  renderCommitInspector(el.commitInspector, ctx);
  renderConflictsPanel(el.paneConflicts, ctx, callbacks);
  renderTransitionsPanel(el.paneTransitions, ctx, callbacks);
  renderRetestPanel(el.paneRetest, ctx, callbacks);
}

function invalidateVerifyState(reasonText) {
  revokeAllBlobUrls();
  state.verifyRes = null;
  state.lastVerifyJsonBytes = null;
  state.lastVerifyEpochKey = null;
  // Keep the diagnostics in sync through both the start and end of a read.
  // An intervening operation owns its own output.
  if (state.lastOperation === "verify") {
    el.rawOutput.textContent =
      reasonText || "Verification invalidated; run Verify Seal for current inputs.";
    renderKvGrid(el.summaryGrid, [
      ["Operation", "verify"],
      ["Verify Status", "STALE_OR_PENDING"],
      ["Anchor Source", state.anchorSource],
      ["Reason", reasonText || "Inputs changed since last verification"],
    ]);
  }
  updateControls();
  renderWorkbench({ verificationOnly: true });
}

function clearAllDerivedOutputs(reasonText) {
  revokeAllBlobUrls();
  state.lastOperation = null;
  state.inspectRes = null;
  state.nextRes = null;
  state.analyzeRes = null;
  state.retestRes = null;
  state.sessionSealManifest = null;
  state.eventModel = buildEventModel(null);
  state.verifyRes = null;
  state.selectedCommitIndex = 0;
  clearHighlights();
  el.commitSearch.value = "";
  setSearchFeedback("");
  state.lastSealRawBytes = null;
  state.lastAnalysisJsonBytes = null;
  state.lastAnalysisMdBytes = null;
  state.lastVerifyJsonBytes = null;
  state.lastVerifyEpochKey = null;
  el.rawOutput.textContent = reasonText || "No operation executed yet.";
  el.markdownOutput.textContent = "Run Analyze to generate Markdown report.";
  clearNode(el.summaryGrid);
  updateControls();
  renderWorkbench();
}

function clearManifest() {
  state.manifestSource = "NONE";
  state.manifestBytes = null;
  state.manifestName = null;
}

function clearDemoAnchor() {
  if (state.anchorSource !== "DEMO") return false;
  el.inputExpectedSha.value = "";
  state.anchorSource = "NONE";
  return true;
}

function clearDemoContextOnLocalInput({ replaceSession }) {
  if (replaceSession && state.manifestSource === "DEMO") {
    clearManifest();
    el.manifestFileStatus.textContent = "No seal manifest loaded";
  }
  // The source badge describes the session, even with a user-supplied manifest.
  if (replaceSession || !state.activeFixtureId) {
    state.activeFixtureId = null;
    el.fixtureSelect.value = "";
    el.fixtureDesc.textContent = "";
  }
  if (clearDemoAnchor()) {
    el.fixtureDesc.textContent = "已清除样例的演示摘要。请按需提供外部核验摘要。";
  }
}

function cancelPendingFixture() {
  if (!state.fixturePending) return;
  state.fixtureSeq += 1;
  state.fixturePending = false;
  state.fixtureHasSeal = false;
  if (!state.localSessionPending && !state.sessionBytes) {
    el.sessionFileStatus.textContent = "No session loaded";
  }
  if (!state.localManifestPending && !state.manifestBytes) {
    el.manifestFileStatus.textContent = "No seal manifest loaded";
  }
}

function updateControls() {
  const ready = !state.engineLoading && bridge.getStatus().initialized;
  const sessPending = isSessionPending();
  const manPending = isManifestPending();
  const sessionBlocked = !ready || sessPending;
  const verifyBlocked = sessionBlocked || manPending;

  // Local inputs work without the optional fixture index.
  const noFixtures = !ready || !state.fixtures.length;
  el.fixtureSelect.disabled = noFixtures;
  el.btnLoadFixture.disabled = noFixtures;

  el.btnInspect.disabled = sessionBlocked;
  el.btnNext.disabled = sessionBlocked;
  el.btnAnalyze.disabled = sessionBlocked;
  el.btnRetest.disabled = sessionBlocked;
  el.btnSeal.disabled = sessionBlocked;
  el.btnVerify.disabled = verifyBlocked;
  el.btnRunAll.disabled = verifyBlocked;
  const searchBlocked = sessionBlocked || !state.analyzeRes?.ok;
  el.commitSearch.disabled = searchBlocked;
  el.btnCommitJump.disabled = searchBlocked;

  el.dlSession.disabled = !(
    !sessPending &&
    state.sessionValidated &&
    state.sessionBytes
  );
  el.dlSeal.disabled = !(!sessPending && state.lastSealRawBytes);
  el.dlAnalysisJson.disabled = !(!sessPending && state.lastAnalysisJsonBytes);
  el.dlAnalysisMd.disabled = !(!sessPending && state.lastAnalysisMdBytes);
  const verifyFresh =
    !sessPending &&
    !manPending &&
    Boolean(state.lastVerifyJsonBytes) &&
    state.lastVerifyEpochKey === currentVerifyKey();
  el.dlVerifyJson.disabled = !verifyFresh;
}

function setEngineBadge(kind, text) {
  el.engineBadge.className = `badge ${kind}`;
  el.engineBadge.textContent = text;
}

function renderEngineInfo() {
  if (state.engineLoading) {
    renderKvGrid(el.engineInfo, [["Status", "INITIALIZING"]]);
    return;
  }
  const st = bridge.getStatus();
  const bm = state.buildManifest;
  const rows = [
    ["Status", st.initialized ? "READY (REAL WASM)" : "UNAVAILABLE"],
    ["Wasm URL", st.wasmUrl || "n/a"],
    ["Wasm Bytes", String(st.wasmBytes)],
    ["Wasm Magic", st.wasmMagicValid ? "\\0asm (valid)" : "invalid"],
    ["ABI Version", st.abiVersion ?? "n/a"],
    ["Wasm Call Count", String(st.wasmCallCount)],
    ["Linear Memory Pages", String(st.memoryPages)],
    ["Exports Count", String(st.exports.length)],
    ["Anchor Source", state.anchorSource],
    ["moonc Version", bm ? bm.moonc_version : "n/a"],
    ["Wasm SHA-256", bm ? bm.wasm_sha256 : "n/a"],
  ];
  renderKvGrid(el.engineInfo, rows);
}

function triggerDownload(bytes, filename, mimeType) {
  revokeAllBlobUrls();
  const blob = new Blob([bytes], { type: mimeType });
  const url = URL.createObjectURL(blob);
  state.activeBlobUrls.push(url);
  const a = document.createElement("a");
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
}

// Compute all session-scoped workbench views via real Wasm (inspect, next,
// analyze, retest, and internal seal for raw event-log display).
function computeSessionViews() {
  if (!state.sessionBytes) return null;
  const insp = bridge.inspectSession(state.sessionBytes);
  state.inspectRes = insp;
  state.sessionValidated = Boolean(insp.ok);
  if (!insp.ok) {
    state.nextRes = null;
    state.analyzeRes = null;
    state.retestRes = null;
    state.sessionSealManifest = null;
    state.eventModel = buildEventModel(null);
    state.lastAnalysisJsonBytes = null;
    state.lastAnalysisMdBytes = null;
    state.lastSealRawBytes = null;
    state.verifyRes = null;
    state.lastVerifyEpochKey = null;
    state.lastVerifyJsonBytes = null;
    return insp;
  }

  state.nextRes = bridge.next(state.sessionBytes);
  const firstAnalysis = !state.analyzeRes?.ok;
  state.analyzeRes = bridge.analyze(state.sessionBytes);
  state.retestRes = bridge.retest(state.sessionBytes);

  const rawJson = bridge.exportAnalysisJson(state.sessionBytes);
  const rawMd = bridge.exportAnalysisMarkdown(state.sessionBytes);
  state.lastAnalysisJsonBytes = rawJson.ok ? rawJson.bytes : null;
  state.lastAnalysisMdBytes = rawMd.ok ? rawMd.bytes : null;
  if (rawMd.ok) {
    el.markdownOutput.textContent = new TextDecoder("utf-8").decode(rawMd.bytes);
  }

  // Use canonical seal of current session purely to obtain exact raw events for timeline inspection.
  // Strictly isolated from external `state.manifestBytes` and `state.anchorSource`.
  const curSeal = bridge.seal(state.sessionBytes);
  state.sessionSealManifest = curSeal.ok ? curSeal.result : null;
  state.eventModel = buildEventModel(state.sessionSealManifest, curSeal.error?.code);

  // Only new inputs clear the analysis. Re-inspection must keep the selected
  // commit and its highlighted observations together.
  if (firstAnalysis && state.analyzeRes.ok) {
    const ana = state.analyzeRes.result;
    if (ana.conflicts && ana.conflicts.primary_witness) {
      state.selectedCommitIndex = ana.conflicts.primary_witness.failed.commit_index;
    } else if (state.nextRes && state.nextRes.ok && state.nextRes.result.outcome === "located") {
      state.selectedCommitIndex = state.nextRes.result.index;
    } else {
      state.selectedCommitIndex = 0;
    }
  }
  return insp;
}

async function initAll({ autoLoadDefault = false } = {}) {
  // Phase 4B fix: cancel ALL in-flight fixture & local slot reads and synchronize
  // both internal state AND visible slot status text so Loading... never lingers.
  state.engineEpoch += 1;
  state.engineLoading = true;
  // Build metadata and demo paths belong to the previous engine generation.
  // A missing optional response must leave no stale values behind.
  state.buildManifest = null;
  state.fixtures = [];
  el.fixtureSelect.options.length = 1; // keep the placeholder
  el.fixtureSelect.options[0].textContent = "-- 选择合成演示样例 --";
  state.fixtureSeq += 1;
  state.sessionSeq += 1;
  state.manifestSeq += 1;
  state.anchorEditSeq += 1;
  state.localSessionPending = false;
  state.localManifestPending = false;
  state.fixturePending = false;
  state.fixtureHasSeal = false;
  state.activeFixtureId = null;
  state.anchorSource = "NONE";
  state.sessionBytes = null;
  state.sessionName = null;
  state.sessionValidated = false;
  clearManifest();

  if (!autoLoadDefault) {
    el.fileSession.value = "";
    el.fileManifest.value = "";
    el.inputExpectedSha.value = "";
  }
  el.fixtureSelect.value = "";
  el.fixtureDesc.textContent = "";
  el.sessionFileStatus.textContent = "No session loaded";
  el.manifestFileStatus.textContent = "No seal manifest loaded";

  clearError();
  clearAllDerivedOutputs("Engine initializing; previous outputs cleared.");
  setEngineBadge("warn", "INITIALIZING");
  el.engineSummary.textContent = "正在加载 ./faulttrail.wasm...";
  const myEngineEpoch = state.engineEpoch;
  const initialSession = state.sessionSeq;
  const initialManifest = state.manifestSeq;
  const initialAnchor = state.anchorEditSeq;

  // Native inputs can receive a selection before the module attaches listeners.
  // Use the usual handlers after capturing the counters that guard the demo.
  if (autoLoadDefault) {
    if (el.inputExpectedSha.value) handleExpectedShaInput();
    handleSessionFileChange();
    handleManifestFileChange();
  }

  try {
    const bmResp = await fetch("./build-manifest.json", { cache: "no-store" });
    if (bmResp.ok && myEngineEpoch === state.engineEpoch) {
      const manifest = await bmResp.json();
      if (myEngineEpoch !== state.engineEpoch) return;
      state.buildManifest = manifest;
    }
  } catch (_) {
    if (myEngineEpoch === state.engineEpoch) {
      state.buildManifest = null;
    }
  }

  // A late manifest must never reset an engine started by a newer request.
  if (myEngineEpoch !== state.engineEpoch) return;
  const initRes = await bridge.initEngine({ wasmUrl: "./faulttrail.wasm" });
  if (myEngineEpoch !== state.engineEpoch) return;
  state.engineLoading = false;
  renderEngineInfo();
  updateControls();

  if (!initRes.ok) {
    setEngineBadge("err", "ENGINE UNAVAILABLE");
    el.engineSummary.textContent = initRes.error ? initRes.error.message : "Wasm 初始化失败";
    showError(`[${initRes.error.source}/${initRes.error.code}] ${initRes.error.message}`);
    renderWorkbench();
    return;
  }
  setEngineBadge("ok", "WASM READY");
  // Only the current input survives a new selection or reset while Wasm loads.
  if (state.sessionBytes && !isSessionPending()) runInspect();
  el.engineSummary.textContent = `MoonBit Wasm 已就绪（${bridge.getStatus().wasmBytes} bytes，${bridge.getStatus().exports.length} 导出）`;

  try {
    const fxResp = await fetch("./fixtures/index.json", { cache: "no-store" });
    if (fxResp.ok && myEngineEpoch === state.engineEpoch) {
      const fxData = await fxResp.json();
      if (myEngineEpoch !== state.engineEpoch) return;
      state.fixtures = usableFixtures(fxData);
      clearNode(el.fixtureSelect);
      const placeholder = document.createElement("option");
      placeholder.value = "";
      placeholder.textContent = "-- 选择合成演示样例 --";
      el.fixtureSelect.appendChild(placeholder);
      for (const fx of state.fixtures) {
        const opt = document.createElement("option");
        opt.value = fx.id;
        opt.textContent = fx.title;
        el.fixtureSelect.appendChild(opt);
      }
      updateControls();
      if (autoLoadDefault && initialSession === state.sessionSeq &&
          initialManifest === state.manifestSeq && initialAnchor === state.anchorEditSeq) {
        const defFx = state.fixtures.find((f) => f.id === "case_b_conflict") || state.fixtures[0];
        if (defFx) {
          el.fixtureSelect.value = defFx.id;
          await loadSelectedFixture();
        }
      }
    }
  } catch (_) {
    // Fixtures optional when inspecting local files
  } finally {
    if (myEngineEpoch === state.engineEpoch && !state.fixtures.length) {
      el.fixtureSelect.options[0].textContent = "无可用样例，可导入本地会话";
    }
  }
}

async function loadSelectedFixture() {
  const id = el.fixtureSelect.value;
  const fx = state.fixtures.find((f) => f.id === id);
  if (!fx) {
    // A placeholder or expired option must not keep a prior demo export live.
    // Independently imported files and user-supplied anchors remain available.
    if (state.activeFixtureId || state.fixturePending) {
      cancelPendingFixture();
      clearDemoContextOnLocalInput({ replaceSession: true });
      state.sessionBytes = null;
      state.sessionName = null;
      state.sessionValidated = false;
      el.sessionFileStatus.textContent = "No session loaded";
      clearAllDerivedOutputs("No fixture selected.");
    }
    showError("请先选择可用的演示样例。");
    return;
  }

  const myFixtureSeq = ++state.fixtureSeq;
  const mySessionSeq = ++state.sessionSeq;
  const myManifestSeq = ++state.manifestSeq;
  const myResetEpoch = state.resetEpoch;
  const myEngineEpoch = state.engineEpoch;
  const startAnchorEditSeq = state.anchorEditSeq;

  state.fixturePending = true;
  el.fileSession.value = "";
  el.fileManifest.value = "";
  state.fixtureHasSeal = Boolean(fx.seal_path);
  state.localSessionPending = false;
  state.localManifestPending = false;
  state.sessionValidated = false;
  state.sessionBytes = null;
  state.sessionName = null;
  clearManifest();
  clearDemoAnchor();
  state.activeFixtureId = null;

  clearError();
  clearAllDerivedOutputs(`Loading synthetic fixture ${fx.id}...`);

  const isCurrent = () =>
    myFixtureSeq === state.fixtureSeq &&
    mySessionSeq === state.sessionSeq &&
    myManifestSeq === state.manifestSeq &&
    myResetEpoch === state.resetEpoch &&
    myEngineEpoch === state.engineEpoch;

  try {
    const sessionName = fx.session_path.split("/").pop();
    const manifestName = fx.seal_path?.split("/").pop();
    el.fixtureDesc.textContent = `正在加载 ${fx.title}...`;
    el.sessionFileStatus.textContent = `Loading ${sessionName}...`;
    el.manifestFileStatus.textContent = fx.seal_path
      ? `Loading ${manifestName}...`
      : "No seal manifest in fixture";
    const sResp = await fetch(fx.session_path, { cache: "no-store" });
    if (!sResp.ok) throw new Error(`HTTP ${sResp.status} loading ${fx.session_path}`);
    const sBytes = new Uint8Array(await sResp.arrayBuffer());
    if (!isCurrent()) return;

    let mBytes = null;
    if (fx.seal_path) {
      const mResp = await fetch(fx.seal_path, { cache: "no-store" });
      if (!mResp.ok) throw new Error(`HTTP ${mResp.status} loading ${fx.seal_path}`);
      mBytes = new Uint8Array(await mResp.arrayBuffer());
      if (!isCurrent()) return;
    }

    // Atomic commit of fixture session + manifest (+ demo anchor ONLY if user did not edit anchor during load)
    state.fixturePending = false;
    state.fixtureHasSeal = false;
    state.activeFixtureId = fx.id;
    state.sessionBytes = sBytes;
    state.sessionName = sessionName;
    el.sessionFileStatus.textContent = `${state.sessionName} (${sBytes.byteLength} bytes)`;

    if (mBytes) {
      state.manifestSource = "DEMO";
      state.manifestBytes = mBytes;
      state.manifestName = manifestName;
      el.manifestFileStatus.textContent = `${state.manifestName} (${mBytes.byteLength} bytes)`;
    } else {
      clearManifest();
      el.manifestFileStatus.textContent = "No seal manifest in fixture";
    }

    if (state.anchorEditSeq === startAnchorEditSeq) {
      if (fx.demo_expected_sha256) {
        el.inputExpectedSha.value = fx.demo_expected_sha256;
        state.anchorSource = "DEMO";
      } else {
        el.inputExpectedSha.value = "";
        state.anchorSource = "NONE";
      }
    }
    el.fixtureDesc.textContent = fx.description || "";
    updateControls();

    if (!state.engineLoading && bridge.getStatus().initialized) runInspect();
    if (fx.id === "case_c_tampered" && state.manifestBytes) {
      setActiveTab("seal");
    } else if (fx.id.startsWith("case_d_")) {
      setActiveTab("retest");
    } else if (fx.id === "case_e_non_monotone") {
      setActiveTab("transitions");
    } else {
      setActiveTab("conflicts");
    }
  } catch (err) {
    if (!isCurrent()) return;
    state.fixturePending = false;
    state.fixtureHasSeal = false;
    state.sessionBytes = null;
    state.sessionName = null;
    clearManifest();
    state.activeFixtureId = null;
    el.fixtureDesc.textContent = "";
    el.sessionFileStatus.textContent = "No session loaded";
    el.manifestFileStatus.textContent = "No seal manifest loaded";
    clearAllDerivedOutputs("Fixture load failed; no partial state retained.");
    showError(`[network/FIXTURE_LOAD_ERROR] ${err && err.message ? err.message : err}`);
    updateControls();
  }
}

function takeSelectedFile(input) {
  const file = input.files?.[0];
  // Keep the File for this read, but let the picker fire change again for
  // the same path, even after a failed read or while this read is pending.
  if (file) input.value = "";
  return file;
}

async function handleSessionFileChange() {
  const file = takeSelectedFile(el.fileSession);
  if (!file) return;

  cancelPendingFixture();
  const mySessionSeq = ++state.sessionSeq;
  const myResetEpoch = state.resetEpoch;
  const myEngineEpoch = state.engineEpoch;

  clearDemoContextOnLocalInput({ replaceSession: true });
  clearError();
  state.localSessionPending = true;
  state.sessionValidated = false;
  state.sessionBytes = null;
  state.sessionName = null;
  clearAllDerivedOutputs(`Reading local session ${file.name || "file"}...`);
  el.sessionFileStatus.textContent = `Loading ${file.name || "session"}...`;
  updateControls();

  const isCurrent = () =>
    mySessionSeq === state.sessionSeq &&
    myResetEpoch === state.resetEpoch &&
    myEngineEpoch === state.engineEpoch;

  if (file.size > MAX_SESSION_BYTES) {
    state.localSessionPending = false;
    el.sessionFileStatus.textContent = `Rejected: ${file.size} bytes > ${MAX_SESSION_BYTES}`;
    showError(
      `[validation/SESSION_TOO_LARGE] session file is ${file.size} bytes, above the application limit of ${MAX_SESSION_BYTES}`
    );
    updateControls();
    return;
  }

  try {
    const buf = await file.arrayBuffer();
    if (!isCurrent()) return;
    state.localSessionPending = false;
    state.sessionBytes = new Uint8Array(buf);
    state.sessionName = file.name || "investigation.session";
    el.sessionFileStatus.textContent = `${state.sessionName} (${state.sessionBytes.byteLength} bytes)`;
    updateControls();
    if (!state.engineLoading && bridge.getStatus().initialized) runInspect();
  } catch (err) {
    if (!isCurrent()) return;
    state.localSessionPending = false;
    state.sessionBytes = null;
    state.sessionName = null;
    state.sessionValidated = false;
    el.sessionFileStatus.textContent = `Read failed: ${file.name || "session"}`;
    clearAllDerivedOutputs("Session file read failed.");
    showError(`[file_api/READ_ERROR] ${err && err.message ? err.message : err}`);
    updateControls();
  }
}

async function handleManifestFileChange() {
  const file = takeSelectedFile(el.fileManifest);
  if (!file) return;

  cancelPendingFixture();
  const myManifestSeq = ++state.manifestSeq;
  const myResetEpoch = state.resetEpoch;
  const myEngineEpoch = state.engineEpoch;

  clearDemoContextOnLocalInput({ replaceSession: false });
  clearError();
  state.localManifestPending = true;
  clearManifest();
  el.manifestFileStatus.textContent = `Loading ${file.name || "manifest"}...`;
  invalidateVerifyState(`Loading seal manifest ${file.name || "file"}; previous verification cleared.`);

  const isCurrent = () =>
    myManifestSeq === state.manifestSeq &&
    myResetEpoch === state.resetEpoch &&
    myEngineEpoch === state.engineEpoch;

  if (file.size > MAX_MANIFEST_BYTES) {
    state.localManifestPending = false;
    el.manifestFileStatus.textContent = `Rejected: ${file.size} bytes > ${MAX_MANIFEST_BYTES}`;
    invalidateVerifyState("Seal manifest exceeded size limit; previous verification cleared.");
    showError(
      `[validation/MANIFEST_TOO_LARGE] seal manifest is ${file.size} bytes, above the application limit of ${MAX_MANIFEST_BYTES}`
    );
    updateControls();
    return;
  }

  try {
    const buf = await file.arrayBuffer();
    if (!isCurrent()) return;
    state.localManifestPending = false;
    state.manifestSource = "USER";
    state.manifestBytes = new Uint8Array(buf);
    state.manifestName = file.name || "investigation.seal.json";
    el.manifestFileStatus.textContent = `${state.manifestName} (${state.manifestBytes.byteLength} bytes)`;
    invalidateVerifyState(
      `Loaded ${state.manifestName} (${state.manifestBytes.byteLength} bytes). Click Verify Seal to verify against current session.`
    );
    updateControls();
  } catch (err) {
    if (!isCurrent()) return;
    state.localManifestPending = false;
    clearManifest();
    el.manifestFileStatus.textContent = `Read failed: ${file.name || "manifest"}`;
    invalidateVerifyState("Seal manifest read failed; previous verification cleared.");
    showError(`[file_api/READ_ERROR] ${err && err.message ? err.message : err}`);
    updateControls();
  }
}

function handleExpectedShaInput() {
  if (state.displayedErrorCode === "INVALID_EXPECTED_SHA256") clearError();
  state.anchorEditSeq += 1;
  const trimmed = el.inputExpectedSha.value.trim();
  state.anchorSource = trimmed.length === 0 ? "NONE" : "USER";
  invalidateVerifyState("Expected SHA-256 input changed; run Verify Seal to re-verify.");
}

function renderEnvelope(env, summaryRows) {
  renderEngineInfo();
  el.rawOutput.textContent = JSON.stringify(env, null, 2);
  if (!env.ok) {
    showError(
      `[${env.error.source}/${env.error.code}] (exit ${env.exit_code}) ${env.error.message}`,
      env.error.code
    );
    renderKvGrid(el.summaryGrid, [
      ["Operation", env.operation],
      ["OK", "false"],
      ["Exit Code", String(env.exit_code)],
      ["Error Code", env.error.code],
      ["Error Source", env.error.source],
    ]);
    return;
  }
  clearError();
  renderKvGrid(el.summaryGrid, summaryRows);
}

function ensureSessionReady(opName) {
  if (isSessionPending()) {
    showError(`[ui/INPUT_PENDING] Session input is still loading; cannot run ${opName}.`);
    return false;
  }
  if (!state.sessionBytes) {
    showError("[ui/NO_SESSION] Load a fixture or local session file first.");
    return false;
  }
  return true;
}

function runInspect() {
  if (!ensureSessionReady("inspect")) return null;
  const env = computeSessionViews();
  state.lastOperation = "inspect";
  updateControls();
  renderWorkbench();
  const r = env.result || {};
  renderEnvelope(env, [
    ["Operation", "inspect"],
    ["Exit Code", String(env.exit_code)],
    ["Revision", r.revision],
    ["Commits / Events", `${r.commit_count} / ${r.event_count}`],
    ["Active / Retracted", `${r.active_observations} / ${r.retracted_observations}`],
    ["Outcome", r.outcome ? r.outcome.outcome : "n/a"],
    ["Raw Session SHA-256", r.raw_session_sha256],
    ["Canonical Seal SHA-256", r.canonical_seal_sha256],
  ]);
  return env;
}

function runNext() {
  if (!ensureSessionReady("next")) return null;
  const env = bridge.next(state.sessionBytes);
  state.nextRes = env;
  state.lastOperation = "next";
  state.sessionValidated = Boolean(env.ok);
  updateControls();
  renderWorkbench();
  const r = env.result || {};
  const recordBlock = recordBlockMessage(r, state.inspectRes?.result);
  renderEnvelope(env, [
    ["Operation", "next"],
    ...(recordBlock ? [["记录限制", recordBlock]] : []),
    ["Exit Code", String(env.exit_code)],
    ["Outcome", r.outcome],
    ["Commit", r.commit || (r.next ? r.next.commit : "n/a")],
    ["Index", r.index !== undefined ? r.index : r.next ? r.next.index : "n/a"],
    ["Why", r.why || r.detail || "n/a"],
  ]);
  return env;
}

function runAnalyze() {
  if (!ensureSessionReady("analyze")) return null;
  const env = bridge.analyze(state.sessionBytes);
  const rawJson = bridge.exportAnalysisJson(state.sessionBytes);
  const rawMd = bridge.exportAnalysisMarkdown(state.sessionBytes);
  state.analyzeRes = env;
  state.lastOperation = "analyze";
  state.sessionValidated = Boolean(env.ok);
  state.lastAnalysisJsonBytes = rawJson.ok ? rawJson.bytes : null;
  state.lastAnalysisMdBytes = rawMd.ok ? rawMd.bytes : null;
  updateControls();
  setActiveTab("conflicts");
  renderWorkbench();
  if (rawMd.ok) {
    el.markdownOutput.textContent = new TextDecoder("utf-8").decode(rawMd.bytes);
  } else {
    el.markdownOutput.textContent = "Markdown unavailable due to input error.";
  }
  const r = env.result || {};
  const c = r.conflicts || {};
  renderEnvelope(env, [
    ["Operation", "analyze"],
    ["Exit Code", String(env.exit_code)],
    ["Engine Outcome", r.engine_outcome],
    ["Monotone Feasible", String(r.monotone_feasible)],
    ["Has Conflict", String(c.has_conflict)],
    ["Total Conflict Pairs", String(c.total_observation_pairs)],
    ["Suggestions Count", String(Array.isArray(r.suggestions) ? r.suggestions.length : 0)],
    ["Incomplete", String(r.incomplete)],
    ["Provenance", r.provenance],
  ]);
  return env;
}

function runRetest() {
  if (!ensureSessionReady("retest")) return null;
  const env = bridge.retest(state.sessionBytes);
  state.retestRes = env;
  state.lastOperation = "retest";
  state.sessionValidated = Boolean(env.ok);
  updateControls();
  setActiveTab("retest");
  renderWorkbench();
  const r = env.result || {};
  const top = Array.isArray(r.suggestions) && r.suggestions[0] ? r.suggestions[0] : null;
  const recordBlock = recordBlockMessage(state.nextRes?.result, state.inspectRes?.result);
  const availability = top && retestAvailability(top, r, recordBlock);
  renderEnvelope(env, [
    ["Operation", "retest"],
    ["Exit Code", String(env.exit_code)],
    ["Engine Outcome", r.engine_outcome],
    ["Suggestions", String(Array.isArray(r.suggestions) ? r.suggestions.length : 0)],
    ["Truncated", String(r.suggestions_truncated)],
    ["Top Suggestion", top ? `${top.priority} ${top.commit_id} · ${availability.label}` : "none"],
    ...(recordBlock ? [["记录限制", recordBlock]] : []),
    ["Engine Guidance", top ? top.retest_guidance : "none"],
    ["Obs / Step Budget Exhausted", `${r.observation_budget_exhausted} / ${r.step_budget_exhausted}`],
  ]);
  return env;
}

function runSeal() {
  if (!ensureSessionReady("seal")) return null;
  const env = bridge.seal(state.sessionBytes);
  const rawSeal = env.ok ? bridge.exportSealManifestRaw(state.sessionBytes) : null;
  state.lastOperation = "seal";
  // inspect validates the input. The encoded manifest has a separate size limit.
  state.lastSealRawBytes = rawSeal?.ok ? rawSeal.bytes : null;
  state.sessionSealManifest = env.ok ? env.result : null;
  state.eventModel = buildEventModel(state.sessionSealManifest, env.error?.code);
  updateControls();
  renderWorkbench();
  const r = env.result || {};
  const d = r.digests || {};
  renderEnvelope(env, [
    ["Operation", "seal"],
    ["Exit Code", String(env.exit_code)],
    ["Format", `${r.format} v${r.format_version} (canonical v${r.canonical_version})`],
    ["Seal SHA-256", d.seal_sha256],
    ["Raw Session SHA-256", r.metadata ? r.metadata.raw_session_sha256 : "n/a"],
    ["Events Sealed", String(r.events ? r.events.event_count : 0)],
    ["Sealed Outcome", r.outcome ? r.outcome.outcome : "n/a"],
  ]);
  return env;
}

function runVerify() {
  if (!ensureSessionReady("verify")) return null;
  if (isManifestPending()) {
    showError("[ui/INPUT_PENDING] Seal manifest is still loading; cannot run verify.");
    return null;
  }
  if (!state.manifestBytes) {
    showError("[ui/NO_MANIFEST] Load a seal manifest file first (or select a fixture with a seal).");
    return null;
  }
  const verifyKey = currentVerifyKey();
  const expected = el.inputExpectedSha.value.trim();
  const env = bridge.verify(state.sessionBytes, state.manifestBytes, expected);
  const rawVer = bridge.exportVerifyJsonRaw(state.sessionBytes, state.manifestBytes, expected);
  state.verifyRes = env;
  state.lastOperation = "verify";
  if (rawVer.ok) {
    state.lastVerifyJsonBytes = rawVer.bytes;
    state.lastVerifyEpochKey = verifyKey;
  } else {
    state.lastVerifyJsonBytes = null;
    state.lastVerifyEpochKey = null;
  }
  updateControls();
  setActiveTab("seal");
  renderWorkbench({ verificationOnly: true });
  const r = env.result || {};
  const l1 = r.integrity || {};
  const l2 = r.replay || {};
  renderEnvelope(env, [
    ["Operation", "verify"],
    ["Exit Code", String(env.exit_code)],
    ["Verify Status", r.status],
    ["Anchor Source", state.anchorSource],
    ["L1 Manifest Valid", String(l1.manifest_valid)],
    ["L1 Session Matches Seal", String(l1.session_matches_seal)],
    ["L1 Expected Anchor", formatExpectedAnchor(l1)],
    ["L2 Baseline Trusted", String(l2.baseline_trusted)],
    ["L2 Outcome Changed", String(l2.outcome_changed)],
    ["Diff Count", formatDiffCount(r)],
    ["L3 Provenance", r.provenance],
  ]);
  return env;
}

function runFullSuite() {
  if (!ensureSessionReady("run_all")) return;
  if (isManifestPending()) {
    showError("[ui/INPUT_PENDING] Seal manifest is still loading.");
    return;
  }
  runInspect();
  runNext();
  runAnalyze();
  runRetest();
  runSeal();
  if (state.manifestBytes) {
    runVerify();
  }
}

function setSearchFeedback(message) {
  el.commitSearchStatus.hidden = !message;
  el.commitSearchStatus.textContent = message;
}

function jumpToCommitByQuery() {
  if (el.commitSearch.disabled || !state.analyzeRes?.ok) return;
  const q = el.commitSearch.value.trim();
  if (!q) return setSearchFeedback("请输入提交 ID。");
  const dists = state.analyzeRes.result.distributions || [];
  let match = dists.find((d) => d.commit_id === q);
  if (!match) {
    const partial = dists.filter((d) => d.commit_id.includes(q));
    if (partial.length === 0) return setSearchFeedback("未找到匹配的提交。");
    if (partial.length > 1) {
      return setSearchFeedback(`匹配到 ${partial.length} 个提交，请输入更完整的 ID。`);
    }
    match = partial[0];
  }
  setSearchFeedback("");
  clearHighlights();
  state.selectedCommitIndex = match.commit_index;
  renderWorkbench();
  scrollTimelineToCommit(match.commit_index);
}

for (const btn of el.tabButtons) {
  btn.addEventListener("click", () => setActiveTab(btn.dataset.tab));
  btn.addEventListener("keydown", (event) => {
    if (event.altKey || event.ctrlKey || event.metaKey) return;
    const tabs = el.tabButtons;
    const index = tabs.indexOf(btn);
    let next;
    switch (event.key) {
      case "ArrowLeft": next = (index + tabs.length - 1) % tabs.length; break;
      case "ArrowRight": next = (index + 1) % tabs.length; break;
      case "Home": next = 0; break;
      case "End": next = tabs.length - 1; break;
      default: return;
    }
    event.preventDefault();
    setActiveTab(tabs[next].dataset.tab);
    tabs[next].focus();
  });
}
el.btnCommitJump.addEventListener("click", jumpToCommitByQuery);
el.commitSearch.addEventListener("input", () => setSearchFeedback(""));
el.commitSearch.addEventListener("keydown", (e) => {
  if (e.key === "Enter") jumpToCommitByQuery();
});

el.btnReinit.addEventListener("click", () => {
  initAll({ autoLoadDefault: false });
});

el.btnReset.addEventListener("click", () => {
  state.resetEpoch += 1;
  state.sessionSeq += 1;
  state.manifestSeq += 1;
  state.fixtureSeq += 1;
  state.anchorEditSeq += 1;
  state.localSessionPending = false;
  state.localManifestPending = false;
  state.fixturePending = false;
  state.fixtureHasSeal = false;
  state.anchorSource = "NONE";
  state.activeFixtureId = null;
  state.sessionBytes = null;
  state.sessionName = null;
  state.sessionValidated = false;
  clearManifest();
  el.fileSession.value = "";
  el.fileManifest.value = "";
  el.inputExpectedSha.value = "";
  el.fixtureSelect.value = "";
  el.fixtureDesc.textContent = "";
  el.sessionFileStatus.textContent = "No session loaded";
  el.manifestFileStatus.textContent = "No seal manifest loaded";
  bridge.resetBuffers();
  clearError();
  clearAllDerivedOutputs("Reset completed.");
  renderEngineInfo();
});

el.fixtureSelect.addEventListener("change", loadSelectedFixture);
el.btnLoadFixture.addEventListener("click", loadSelectedFixture);
el.fileSession.addEventListener("change", handleSessionFileChange);
el.fileManifest.addEventListener("change", handleManifestFileChange);
el.inputExpectedSha.addEventListener("input", handleExpectedShaInput);
el.btnInspect.addEventListener("click", runInspect);
el.btnNext.addEventListener("click", runNext);
el.btnAnalyze.addEventListener("click", runAnalyze);
el.btnRetest.addEventListener("click", runRetest);
el.btnSeal.addEventListener("click", runSeal);
el.btnVerify.addEventListener("click", runVerify);
el.btnRunAll.addEventListener("click", runFullSuite);

el.dlSession.addEventListener("click", () => {
  if (!el.dlSession.disabled && state.sessionValidated && state.sessionBytes) {
    triggerDownload(state.sessionBytes, "faulttrail-session.session", "text/plain;charset=utf-8");
  }
});
el.dlSeal.addEventListener("click", () => {
  if (!el.dlSeal.disabled && state.lastSealRawBytes) {
    triggerDownload(state.lastSealRawBytes, "faulttrail-seal.json", "application/json;charset=utf-8");
  }
});
el.dlAnalysisJson.addEventListener("click", () => {
  if (!el.dlAnalysisJson.disabled && state.lastAnalysisJsonBytes) {
    triggerDownload(state.lastAnalysisJsonBytes, "faulttrail-analysis.json", "application/json;charset=utf-8");
  }
});
el.dlAnalysisMd.addEventListener("click", () => {
  if (!el.dlAnalysisMd.disabled && state.lastAnalysisMdBytes) {
    triggerDownload(state.lastAnalysisMdBytes, "faulttrail-analysis.md", "text/markdown;charset=utf-8");
  }
});
el.dlVerifyJson.addEventListener("click", () => {
  if (
    !el.dlVerifyJson.disabled &&
    state.lastVerifyJsonBytes &&
    state.lastVerifyEpochKey === currentVerifyKey()
  ) {
    triggerDownload(state.lastVerifyJsonBytes, "faulttrail-verify.json", "application/json;charset=utf-8");
  }
});

// Expose read-only UI state inspection for automated browser tests (no mutators)
window.__FAULTTRAIL_UI_STATE__ = () => ({
  anchorSource: state.anchorSource,
  anchorEditSeq: state.anchorEditSeq,
  activeFixtureId: state.activeFixtureId,
  activeTab: state.activeTab,
  selectedCommitIndex: state.selectedCommitIndex,
  activeWitnessKey: state.activeWitnessKey,
  highlightSource: state.highlightSource,
  highlightedObsIds: Array.from(state.highlightObsIds),
  highlightedCommits: Array.from(state.highlightCommits),
  sessionName: state.sessionName,
  sessionBytesLen: state.sessionBytes ? state.sessionBytes.byteLength : 0,
  manifestName: state.manifestName,
  manifestSource: state.manifestSource,
  manifestBytesLen: state.manifestBytes ? state.manifestBytes.byteLength : 0,
  sessionPending: isSessionPending(),
  manifestPending: isManifestPending(),
  localSessionPending: state.localSessionPending,
  localManifestPending: state.localManifestPending,
  fixturePending: state.fixturePending,
  hasVerifyCache: Boolean(state.lastVerifyJsonBytes),
  verifyFresh:
    Boolean(state.lastVerifyJsonBytes) &&
    state.lastVerifyEpochKey === currentVerifyKey(),
  hasAnalysisCache: Boolean(state.lastAnalysisJsonBytes),
  hasSealCache: Boolean(state.lastSealRawBytes),
});

// Cancellation is available once the handlers above are bound, even while Wasm loads.
el.btnReset.disabled = false;
el.btnReinit.disabled = false;
initAll({ autoLoadDefault: true });
