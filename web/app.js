// FaultTrail Phase 4A minimal verification console.
// Strictly uses safe textContent DOM updates (zero innerHTML with untrusted data),
// raw File.arrayBuffer() bytes, monotonic request tokens for race safety, and
// real MoonBit Wasm outputs via ./bridge.js.

import {
  FaultTrailWasmBridge,
  MAX_SESSION_BYTES,
  MAX_MANIFEST_BYTES,
} from "./bridge.js";

const bridge = new FaultTrailWasmBridge();
window.__FAULTTRAIL_BRIDGE__ = bridge;

const state = {
  requestSeq: 0,
  buildManifest: null,
  fixtures: [],
  sessionBytes: null,
  sessionName: null,
  sessionValidated: false,
  manifestBytes: null,
  manifestName: null,
  lastSealRawBytes: null,
  lastAnalysisJsonBytes: null,
  lastAnalysisMdBytes: null,
  lastVerifyJsonBytes: null,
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

function clearDerivedOutputs() {
  revokeAllBlobUrls();
  state.lastSealRawBytes = null;
  state.lastAnalysisJsonBytes = null;
  state.lastAnalysisMdBytes = null;
  state.lastVerifyJsonBytes = null;
  el.rawOutput.textContent = "No operation executed yet.";
  el.markdownOutput.textContent = "Run Analyze to generate Markdown report.";
  clearElement(el.summaryGrid);
  updateDownloadButtons();
}

function updateDownloadButtons() {
  el.dlSession.disabled = !(state.sessionValidated && state.sessionBytes);
  el.dlSeal.disabled = !state.lastSealRawBytes;
  el.dlAnalysisJson.disabled = !state.lastAnalysisJsonBytes;
  el.dlAnalysisMd.disabled = !state.lastAnalysisMdBytes;
  el.dlVerifyJson.disabled = !state.lastVerifyJsonBytes;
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
  clearError();
  setEngineBadge("warn", "INITIALIZING");
  el.engineSummary.textContent = "Loading ./faulttrail.wasm...";
  try {
    const bmResp = await fetch("./build-manifest.json", { cache: "no-store" });
    if (bmResp.ok) {
      state.buildManifest = await bmResp.json();
    }
  } catch (_) {
    state.buildManifest = null;
  }

  const initRes = await bridge.initEngine({ wasmUrl: "./faulttrail.wasm" });
  renderEngineInfo();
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
    if (fxResp.ok) {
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

  const seq = ++state.requestSeq;
  clearError();
  clearDerivedOutputs();
  state.sessionValidated = false;
  el.fixtureDesc.textContent = fx.description;

  try {
    const sResp = await fetch(fx.session_path, { cache: "no-store" });
    if (!sResp.ok) throw new Error(`HTTP ${sResp.status} loading ${fx.session_path}`);
    const sBytes = new Uint8Array(await sResp.arrayBuffer());
    if (seq !== state.requestSeq) return;

    state.sessionBytes = sBytes;
    state.sessionName = `${fx.id}.session`;
    el.sessionFileStatus.textContent = `${state.sessionName} (${sBytes.byteLength} bytes)`;

    if (fx.seal_path) {
      const mResp = await fetch(fx.seal_path, { cache: "no-store" });
      if (!mResp.ok) throw new Error(`HTTP ${mResp.status} loading ${fx.seal_path}`);
      const mBytes = new Uint8Array(await mResp.arrayBuffer());
      if (seq !== state.requestSeq) return;
      state.manifestBytes = mBytes;
      state.manifestName = `${fx.id}.seal.json`;
      el.manifestFileStatus.textContent = `${state.manifestName} (${mBytes.byteLength} bytes)`;
    } else {
      state.manifestBytes = null;
      state.manifestName = null;
      el.manifestFileStatus.textContent = "No seal manifest in fixture";
    }

    // Demo fixture explicitly loads its pre-saved independent demo anchor
    el.inputExpectedSha.value = fx.demo_expected_sha256 || "";
    runInspect();
  } catch (err) {
    if (seq !== state.requestSeq) return;
    showError(`[network/FIXTURE_LOAD_ERROR] ${err && err.message ? err.message : err}`);
  }
}

async function handleSessionFileChange(evt) {
  const file = evt.target.files && evt.target.files[0];
  if (!file) return;
  const seq = ++state.requestSeq;
  clearError();
  clearDerivedOutputs();
  state.sessionValidated = false;

  if (file.size > MAX_SESSION_BYTES) {
    state.sessionBytes = null;
    state.sessionName = null;
    el.sessionFileStatus.textContent = `Rejected: ${file.size} bytes > ${MAX_SESSION_BYTES}`;
    showError(
      `[validation/SESSION_TOO_LARGE] session file is ${file.size} bytes, above the application limit of ${MAX_SESSION_BYTES}`
    );
    updateDownloadButtons();
    return;
  }

  try {
    const buf = await file.arrayBuffer();
    if (seq !== state.requestSeq) return;
    state.sessionBytes = new Uint8Array(buf);
    state.sessionName = file.name || "investigation.session";
    el.sessionFileStatus.textContent = `${state.sessionName} (${state.sessionBytes.byteLength} bytes)`;
    runInspect();
  } catch (err) {
    if (seq !== state.requestSeq) return;
    showError(`[file_api/READ_ERROR] ${err && err.message ? err.message : err}`);
  }
}

async function handleManifestFileChange(evt) {
  const file = evt.target.files && evt.target.files[0];
  if (!file) return;
  const seq = ++state.requestSeq;
  clearError();

  if (file.size > MAX_MANIFEST_BYTES) {
    state.manifestBytes = null;
    state.manifestName = null;
    el.manifestFileStatus.textContent = `Rejected: ${file.size} bytes > ${MAX_MANIFEST_BYTES}`;
    showError(
      `[validation/MANIFEST_TOO_LARGE] seal manifest is ${file.size} bytes, above the application limit of ${MAX_MANIFEST_BYTES}`
    );
    return;
  }

  try {
    const buf = await file.arrayBuffer();
    if (seq !== state.requestSeq) return;
    state.manifestBytes = new Uint8Array(buf);
    state.manifestName = file.name || "investigation.seal.json";
    el.manifestFileStatus.textContent = `${state.manifestName} (${state.manifestBytes.byteLength} bytes)`;
    // IMPORTANT: Never auto-fill expectedSha256 from imported manifest!
  } catch (err) {
    if (seq !== state.requestSeq) return;
    showError(`[file_api/READ_ERROR] ${err && err.message ? err.message : err}`);
  }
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

function runInspect() {
  if (!state.sessionBytes) {
    showError("[ui/NO_SESSION] Load a fixture or local session file first.");
    return null;
  }
  const env = bridge.inspectSession(state.sessionBytes);
  state.sessionValidated = Boolean(env.ok);
  updateDownloadButtons();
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
  if (!state.sessionBytes) {
    showError("[ui/NO_SESSION] Load a fixture or local session file first.");
    return null;
  }
  const env = bridge.next(state.sessionBytes);
  state.sessionValidated = Boolean(env.ok);
  updateDownloadButtons();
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
  if (!state.sessionBytes) {
    showError("[ui/NO_SESSION] Load a fixture or local session file first.");
    return null;
  }
  const env = bridge.analyze(state.sessionBytes);
  const rawJson = bridge.exportAnalysisJson(state.sessionBytes);
  const rawMd = bridge.exportAnalysisMarkdown(state.sessionBytes);
  state.sessionValidated = Boolean(env.ok);
  state.lastAnalysisJsonBytes = rawJson.ok ? rawJson.bytes : null;
  state.lastAnalysisMdBytes = rawMd.ok ? rawMd.bytes : null;
  updateDownloadButtons();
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
  if (!state.sessionBytes) {
    showError("[ui/NO_SESSION] Load a fixture or local session file first.");
    return null;
  }
  const env = bridge.retest(state.sessionBytes);
  state.sessionValidated = Boolean(env.ok);
  updateDownloadButtons();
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
  if (!state.sessionBytes) {
    showError("[ui/NO_SESSION] Load a fixture or local session file first.");
    return null;
  }
  const env = bridge.seal(state.sessionBytes);
  const rawSeal = bridge.exportSealManifestRaw(state.sessionBytes);
  state.sessionValidated = Boolean(env.ok);
  state.lastSealRawBytes = rawSeal.ok ? rawSeal.bytes : null;
  updateDownloadButtons();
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
  if (!state.sessionBytes) {
    showError("[ui/NO_SESSION] Load a fixture or local session file first.");
    return null;
  }
  if (!state.manifestBytes) {
    showError("[ui/NO_MANIFEST] Load a seal manifest file first (or select a fixture with a seal).");
    return null;
  }
  const expected = el.inputExpectedSha.value.trim();
  const env = bridge.verify(state.sessionBytes, state.manifestBytes, expected);
  const rawVer = bridge.exportVerifyJsonRaw(state.sessionBytes, state.manifestBytes, expected);
  state.lastVerifyJsonBytes = rawVer.ok ? rawVer.bytes : null;
  updateDownloadButtons();
  const r = env.result || {};
  const l1 = r.integrity || {};
  const l2 = r.replay || {};
  renderEnvelope(env, [
    ["Operation", "verify"],
    ["Exit Code", String(env.exit_code)],
    ["Verify Status", r.status],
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
  if (!state.sessionBytes) {
    showError("[ui/NO_SESSION] Load a fixture or local session file first.");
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
  state.requestSeq += 1;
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
  clearDerivedOutputs();
  renderEngineInfo();
});
el.btnLoadFixture.addEventListener("click", loadSelectedFixture);
el.fileSession.addEventListener("change", handleSessionFileChange);
el.fileManifest.addEventListener("change", handleManifestFileChange);
el.btnInspect.addEventListener("click", runInspect);
el.btnNext.addEventListener("click", runNext);
el.btnAnalyze.addEventListener("click", runAnalyze);
el.btnRetest.addEventListener("click", runRetest);
el.btnSeal.addEventListener("click", runSeal);
el.btnVerify.addEventListener("click", runVerify);
el.btnRunAll.addEventListener("click", runFullSuite);

el.dlSession.addEventListener("click", () => {
  if (state.sessionValidated && state.sessionBytes) {
    triggerDownload(state.sessionBytes, "faulttrail-session.session", "text/plain;charset=utf-8");
  }
});
el.dlSeal.addEventListener("click", () => {
  if (state.lastSealRawBytes) {
    triggerDownload(state.lastSealRawBytes, "faulttrail-seal.json", "application/json;charset=utf-8");
  }
});
el.dlAnalysisJson.addEventListener("click", () => {
  if (state.lastAnalysisJsonBytes) {
    triggerDownload(state.lastAnalysisJsonBytes, "faulttrail-analysis.json", "application/json;charset=utf-8");
  }
});
el.dlAnalysisMd.addEventListener("click", () => {
  if (state.lastAnalysisMdBytes) {
    triggerDownload(state.lastAnalysisMdBytes, "faulttrail-analysis.md", "text/markdown;charset=utf-8");
  }
});
el.dlVerifyJson.addEventListener("click", () => {
  if (state.lastVerifyJsonBytes) {
    triggerDownload(state.lastVerifyJsonBytes, "faulttrail-verify.json", "application/json;charset=utf-8");
  }
});

initAll();
