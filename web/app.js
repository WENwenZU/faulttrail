// FaultTrail Phase 4A.1 verification console.
//
// State-management invariants:
//   1. Independent per-slot async generation counters (`sessionSeq`, `manifestSeq`,
//      `fixtureSeq`) plus `resetEpoch` and `engineEpoch` prevent cross-slot
//      cancellation and stale async overwrites.
//   2. Anchor source tracking (`NONE` | `DEMO` | `USER`) isolates built-in demo
//      anchors from user files without ever silently clearing user-entered
//      anchors or auto-filling from an imported manifest.
//   3. Verification state (`lastVerifyJsonBytes`, `lastVerifyDigestKey`, and UI
//      verify display) is immediately invalidated whenever session bytes,
//      manifest bytes, expected SHA-256 input, reset epoch, or engine epoch
//      changes — without discarding still-valid session/analysis/seal outputs
//      when only the manifest or anchor changes.

import {
  FaultTrailWasmBridge,
  MAX_SESSION_BYTES,
  MAX_MANIFEST_BYTES,
} from "./bridge.js";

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

  // Current input bytes
  sessionBytes: null,
  sessionName: null,
  sessionValidated: false,
  manifestBytes: null,
  manifestName: null,

  // Derived raw byte caches (exact Wasm UTF-8 outputs)
  lastOperation: null,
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
  fixtureSelect: document.getElementById("fixture-select"),
  fixtureDesc: document.getElementById("fixture-desc"),
  fileSession: document.getElementById("file-session"),
  fileManifest: document.getElementById("file-manifest"),
  sessionFileStatus: document.getElementById("session-file-status"),
  manifestFileStatus: document.getElementById("manifest-file-status"),
  inputExpectedSha: document.getElementById("input-expected-sha"),
  errorBox: document.getElementById("error-box"),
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

function clearElement(node) {
  while (node.firstChild) {
    node.removeChild(node.firstChild);
  }
}

function renderKvGrid(container, items) {
  clearElement(container);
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

function showError(message) {
  el.errorBox.textContent = message;
  el.errorBox.classList.add("visible");
}

function clearError() {
  el.errorBox.textContent = "";
  el.errorBox.classList.remove("visible");
}

function currentVerifyKey() {
  return `${state.resetEpoch}:${state.engineEpoch}:${state.sessionSeq}:${state.manifestSeq}:${el.inputExpectedSha.value.trim()}`;
}

function invalidateVerifyState(reasonText) {
  revokeAllBlobUrls();
  state.lastVerifyJsonBytes = null;
  state.lastVerifyEpochKey = null;
  if (state.lastOperation === "verify") {
    state.lastOperation = null;
    el.rawOutput.textContent = reasonText || "Verification invalidated; run Verify Seal for current inputs.";
    renderKvGrid(el.summaryGrid, [
      ["Operation", "verify"],
      ["Verify Status", "STALE_OR_PENDING"],
      ["Anchor Source", state.anchorSource],
      ["Reason", reasonText || "Inputs changed since last verification"],
    ]);
  }
  updateControls();
}

function clearAllDerivedOutputs(reasonText) {
  revokeAllBlobUrls();
  state.lastOperation = null;
  state.lastSealRawBytes = null;
  state.lastAnalysisJsonBytes = null;
  state.lastAnalysisMdBytes = null;
  state.lastVerifyJsonBytes = null;
  state.lastVerifyEpochKey = null;
  el.rawOutput.textContent = reasonText || "No operation executed yet.";
  el.markdownOutput.textContent = "Run Analyze to generate Markdown report.";
  clearElement(el.summaryGrid);
  updateControls();
}

function clearDemoContextOnLocalInput() {
  const hadDemoAnchor = state.anchorSource === "DEMO";
  state.activeFixtureId = null;
  el.fixtureSelect.value = "";
  if (hadDemoAnchor) {
    el.inputExpectedSha.value = "";
    state.anchorSource = "NONE";
    el.fixtureDesc.textContent =
      "Switched to local file input: cleared previous demo fixture anchor (expected_anchor is now NOT_PROVIDED unless you enter one).";
  } else {
    el.fixtureDesc.textContent = "";
  }
}

function isSessionPending() {
  return state.localSessionPending || state.fixturePending;
}

function isManifestPending() {
  return state.localManifestPending || (state.fixturePending && state.fixtureHasSeal);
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
  const ready = bridge.getStatus().initialized;
  const sessPending = isSessionPending();
  const manPending = isManifestPending();
  const sessionBlocked = !ready || sessPending;
  const verifyBlocked = sessionBlocked || manPending;

  el.btnInspect.disabled = sessionBlocked;
  el.btnNext.disabled = sessionBlocked;
  el.btnAnalyze.disabled = sessionBlocked;
  el.btnRetest.disabled = sessionBlocked;
  el.btnSeal.disabled = sessionBlocked;
  el.btnVerify.disabled = verifyBlocked;
  el.btnRunAll.disabled = verifyBlocked;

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

async function initAll() {
  state.engineEpoch += 1;
  state.anchorEditSeq += 1;
  state.localSessionPending = false;
  state.localManifestPending = false;
  state.fixturePending = false;
  state.fixtureHasSeal = false;
  clearError();
  clearAllDerivedOutputs("Engine re-initializing; previous outputs cleared.");
  setEngineBadge("warn", "INITIALIZING");
  el.engineSummary.textContent = "Loading ./faulttrail.wasm...";
  const myEngineEpoch = state.engineEpoch;

  try {
    const bmResp = await fetch("./build-manifest.json", { cache: "no-store" });
    if (bmResp.ok && myEngineEpoch === state.engineEpoch) {
      state.buildManifest = await bmResp.json();
    }
  } catch (_) {
    if (myEngineEpoch === state.engineEpoch) {
      state.buildManifest = null;
    }
  }

  const initRes = await bridge.initEngine({ wasmUrl: "./faulttrail.wasm" });
  if (myEngineEpoch !== state.engineEpoch) return;
  renderEngineInfo();
  updateControls();

  if (!initRes.ok) {
    setEngineBadge("err", "ENGINE UNAVAILABLE");
    el.engineSummary.textContent = initRes.error ? initRes.error.message : "Wasm init failed";
    showError(`[${initRes.error.source}/${initRes.error.code}] ${initRes.error.message}`);
    return;
  }
  setEngineBadge("ok", "WASM READY");
  el.engineSummary.textContent = `MoonBit Wasm instantiated (${bridge.getStatus().wasmBytes} bytes, ${bridge.getStatus().exports.length} exports)`;

  try {
    const fxResp = await fetch("./fixtures/index.json", { cache: "no-store" });
    if (fxResp.ok && myEngineEpoch === state.engineEpoch) {
      const fxData = await fxResp.json();
      state.fixtures = Array.isArray(fxData.fixtures) ? fxData.fixtures : [];
      clearElement(el.fixtureSelect);
      const placeholder = document.createElement("option");
      placeholder.value = "";
      placeholder.textContent = "-- Select a synthetic fixture --";
      el.fixtureSelect.appendChild(placeholder);
      for (const fx of state.fixtures) {
        const opt = document.createElement("option");
        opt.value = fx.id;
        opt.textContent = fx.title;
        el.fixtureSelect.appendChild(opt);
      }
    }
  } catch (_) {
    // Fixtures optional when inspecting user files
  }
}

async function loadSelectedFixture() {
  const id = el.fixtureSelect.value;
  if (!id) return;
  const fx = state.fixtures.find((f) => f.id === id);
  if (!fx) return;

  const myFixtureSeq = ++state.fixtureSeq;
  const mySessionSeq = ++state.sessionSeq;
  const myManifestSeq = ++state.manifestSeq;
  const myResetEpoch = state.resetEpoch;
  const myEngineEpoch = state.engineEpoch;
  const startAnchorEditSeq = state.anchorEditSeq;

  state.fixturePending = true;
  state.fixtureHasSeal = Boolean(fx.seal_path);
  state.localSessionPending = false;
  state.localManifestPending = false;
  state.sessionValidated = false;
  state.sessionBytes = null;
  state.sessionName = null;
  state.manifestBytes = null;
  state.manifestName = null;
  state.activeFixtureId = null;

  clearError();
  clearAllDerivedOutputs(`Loading synthetic fixture ${fx.id}...`);
  el.fixtureDesc.textContent = `Loading ${fx.title}...`;
  el.sessionFileStatus.textContent = `Loading ${fx.id}.session...`;
  el.manifestFileStatus.textContent = fx.seal_path
    ? `Loading ${fx.id}.seal.json...`
    : "No seal manifest in fixture";
  updateControls();

  const isCurrent = () =>
    myFixtureSeq === state.fixtureSeq &&
    mySessionSeq === state.sessionSeq &&
    myManifestSeq === state.manifestSeq &&
    myResetEpoch === state.resetEpoch &&
    myEngineEpoch === state.engineEpoch;

  try {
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
    state.sessionName = `${fx.id}.session`;
    el.sessionFileStatus.textContent = `${state.sessionName} (${sBytes.byteLength} bytes)`;

    if (mBytes) {
      state.manifestBytes = mBytes;
      state.manifestName = `${fx.id}.seal.json`;
      el.manifestFileStatus.textContent = `${state.manifestName} (${mBytes.byteLength} bytes)`;
    } else {
      state.manifestBytes = null;
      state.manifestName = null;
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
    el.fixtureDesc.textContent = fx.description;
    updateControls();
    runInspect();
  } catch (err) {
    if (!isCurrent()) return;
    state.fixturePending = false;
    state.fixtureHasSeal = false;
    state.sessionBytes = null;
    state.sessionName = null;
    state.manifestBytes = null;
    state.manifestName = null;
    state.activeFixtureId = null;
    el.sessionFileStatus.textContent = "No session loaded";
    el.manifestFileStatus.textContent = "No seal manifest loaded";
    clearAllDerivedOutputs("Fixture load failed; no partial state retained.");
    showError(`[network/FIXTURE_LOAD_ERROR] ${err && err.message ? err.message : err}`);
    updateControls();
  }
}

async function handleSessionFileChange(evt) {
  const file = evt.target.files && evt.target.files[0];
  if (!file) return;

  // Cancel any in-flight fixture load and release its owned slots without touching local manifest
  cancelPendingFixture();
  const mySessionSeq = ++state.sessionSeq;
  const myResetEpoch = state.resetEpoch;
  const myEngineEpoch = state.engineEpoch;

  clearDemoContextOnLocalInput();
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
    runInspect();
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

async function handleManifestFileChange(evt) {
  const file = evt.target.files && evt.target.files[0];
  if (!file) return;

  // Cancel any in-flight fixture load and release its owned slots without touching local session
  cancelPendingFixture();
  const myManifestSeq = ++state.manifestSeq;
  const myResetEpoch = state.resetEpoch;
  const myEngineEpoch = state.engineEpoch;

  clearDemoContextOnLocalInput();
  clearError();
  state.localManifestPending = true;
  state.manifestBytes = null;
  state.manifestName = null;
  el.manifestFileStatus.textContent = `Loading ${file.name || "manifest"}...`;
  // Immediately invalidate ONLY verification state; preserve valid session/analysis/seal exports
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
    state.manifestBytes = new Uint8Array(buf);
    state.manifestName = file.name || "investigation.seal.json";
    el.manifestFileStatus.textContent = `${state.manifestName} (${state.manifestBytes.byteLength} bytes)`;
    // IMPORTANT: Never auto-fill expectedSha256 from imported manifest!
    invalidateVerifyState(
      `Loaded ${state.manifestName} (${state.manifestBytes.byteLength} bytes). Click Verify Seal to verify against current session.`
    );
    updateControls();
  } catch (err) {
    if (!isCurrent()) return;
    state.localManifestPending = false;
    state.manifestBytes = null;
    state.manifestName = null;
    el.manifestFileStatus.textContent = `Read failed: ${file.name || "manifest"}`;
    invalidateVerifyState("Seal manifest read failed; previous verification cleared.");
    showError(`[file_api/READ_ERROR] ${err && err.message ? err.message : err}`);
    updateControls();
  }
}

function handleExpectedShaInput() {
  state.anchorEditSeq += 1;
  const trimmed = el.inputExpectedSha.value.trim();
  state.anchorSource = trimmed.length === 0 ? "NONE" : "USER";
  invalidateVerifyState("Expected SHA-256 input changed; run Verify Seal to re-verify.");
  renderEngineInfo();
}

function renderEnvelope(env, summaryRows) {
  renderEngineInfo();
  el.rawOutput.textContent = JSON.stringify(env, null, 2);
  if (!env.ok) {
    showError(
      `[${env.error.source}/${env.error.code}] (exit ${env.exit_code}) ${env.error.message}`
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
  const env = bridge.inspectSession(state.sessionBytes);
  state.lastOperation = "inspect";
  state.sessionValidated = Boolean(env.ok);
  updateControls();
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
  state.lastOperation = "next";
  state.sessionValidated = Boolean(env.ok);
  updateControls();
  const r = env.result || {};
  renderEnvelope(env, [
    ["Operation", "next"],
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
  state.lastOperation = "analyze";
  state.sessionValidated = Boolean(env.ok);
  state.lastAnalysisJsonBytes = rawJson.ok ? rawJson.bytes : null;
  state.lastAnalysisMdBytes = rawMd.ok ? rawMd.bytes : null;
  updateControls();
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
  state.lastOperation = "retest";
  state.sessionValidated = Boolean(env.ok);
  updateControls();
  const r = env.result || {};
  const top = Array.isArray(r.suggestions) && r.suggestions[0] ? r.suggestions[0] : null;
  renderEnvelope(env, [
    ["Operation", "retest"],
    ["Exit Code", String(env.exit_code)],
    ["Engine Outcome", r.engine_outcome],
    ["Suggestions", String(Array.isArray(r.suggestions) ? r.suggestions.length : 0)],
    ["Truncated", String(r.suggestions_truncated)],
    ["Top Suggestion", top ? `${top.priority} ${top.commit_id} (auto=${top.engine_auto_testable})` : "none"],
    ["Top Guidance", top ? top.retest_guidance : "none"],
    ["Obs / Step Budget Exhausted", `${r.observation_budget_exhausted} / ${r.step_budget_exhausted}`],
  ]);
  return env;
}

function runSeal() {
  if (!ensureSessionReady("seal")) return null;
  const env = bridge.seal(state.sessionBytes);
  const rawSeal = bridge.exportSealManifestRaw(state.sessionBytes);
  state.lastOperation = "seal";
  state.sessionValidated = Boolean(env.ok);
  state.lastSealRawBytes = rawSeal.ok ? rawSeal.bytes : null;
  updateControls();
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
  state.lastOperation = "verify";
  if (rawVer.ok) {
    state.lastVerifyJsonBytes = rawVer.bytes;
    state.lastVerifyEpochKey = verifyKey;
  } else {
    state.lastVerifyJsonBytes = null;
    state.lastVerifyEpochKey = null;
  }
  updateControls();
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
    ["L1 Expected Anchor", l1.expected_anchor],
    ["L2 Baseline Trusted", String(l2.baseline_trusted)],
    ["L2 Outcome Changed", String(l2.outcome_changed)],
    ["Diff Count", String(r.diff_count)],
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

el.btnReinit.addEventListener("click", () => {
  initAll();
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
  state.manifestBytes = null;
  state.manifestName = null;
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

// Expose read-only UI state inspection for browser regression tests (no mutators)
window.__FAULTTRAIL_UI_STATE__ = () => ({
  anchorSource: state.anchorSource,
  anchorEditSeq: state.anchorEditSeq,
  activeFixtureId: state.activeFixtureId,
  sessionName: state.sessionName,
  sessionBytesLen: state.sessionBytes ? state.sessionBytes.byteLength : 0,
  manifestName: state.manifestName,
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

initAll();
