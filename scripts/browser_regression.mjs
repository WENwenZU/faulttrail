#!/usr/bin/env node
// Real browser regression suite for FaultTrail Phase 4A.
//
// Verifies in a real Chromium/Edge browser over local HTTP:
//   1. Root (`/`) and subpath (`/faulttrail/`) static loading & MIME types
//   2. Real Wasm network fetch, \0asm magic header, WebAssembly instantiation, exports, call counter
//   3. Real UI flows + 3 authentic screenshots (Case A, Case B, Case C)
//   4. Negative Wasm tests (404 missing wasm, corrupted wasm, uninitialized call) -> zero JS fallback
//   5. 30 invalid/boundary input tests + clean error recovery
//   6. 100-round continuous Wasm calls + memory page & uncaught exception tracking
//
// Usage:
//   node scripts/browser_regression.mjs [--screenshots-dir <dir>]

import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { throws } from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { createStaticServer } from "./serve_web.mjs";
import { findBrowserExecutable, launchBrowser } from "./cdp_helper.mjs";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const repoRoot = path.resolve(__dirname, "..");

function assert(cond, msg) {
  if (!cond) throw new Error(`Assertion failed: ${msg}`);
}

function sha256(buf) {
  return crypto.createHash("sha256").update(buf).digest("hex");
}

// Wasm becomes ready before the menu and the default example finish loading.
// Only the tests that select an example need the latter precondition.
async function waitForFixtureMenu(browser) {
  await browser.waitForCondition(`(() => {
    const state = window.__FAULTTRAIL_UI_STATE__?.();
    const menu = document.getElementById("fixture-select");
    return window.__FAULTTRAIL_BRIDGE__?.getStatus().initialized === true &&
      state?.activeFixtureId === "case_b_conflict" &&
      !state.fixturePending && !state.sessionPending && !state.manifestPending &&
      !!menu?.querySelector('option[value="case_a_located"]');
  })()`);
}

async function runRootAndSubpath(distDir, screenshotsDir) {
  const results = {};
  for (const basePath of ["/", "/faulttrail/"]) {
    const server = await createStaticServer({ rootDir: distDir, basePath, port: 0 });
    const browser = await launchBrowser();
    const exceptions = [];
    const responses = [];

    browser.on("Runtime.exceptionThrown", (p) => {
      exceptions.push(p.exceptionDetails?.text || "uncaught exception");
    });
    browser.on("Network.responseReceived", (p) => {
      responses.push({
        url: p.response.url,
        status: p.response.status,
        mimeType: p.response.mimeType,
      });
    });

    try {
      await browser.navigateAndWait(server.url);
      await browser.waitForCondition(
        "window.__FAULTTRAIL_BRIDGE__ && window.__FAULTTRAIL_BRIDGE__.getStatus().initialized === true"
      );

      const wasmResp = responses.find((r) => r.url.endsWith("/faulttrail.wasm"));
      assert(wasmResp && wasmResp.status === 200, `${basePath}: faulttrail.wasm HTTP 200`);
      assert(wasmResp.mimeType === "application/wasm", `${basePath}: wasm MIME application/wasm, got ${wasmResp.mimeType}`);

      const status = await browser.evaluate("window.__FAULTTRAIL_BRIDGE__.getStatus()");
      assert(status.initialized === true, `${basePath}: initialized`);
      assert(status.wasmMagicValid === true, `${basePath}: wasm magic valid`);
      assert(status.exports.length >= 28, `${basePath}: >=28 exports`);

      // Drive real UI on root path to capture the 3 required real screenshots
      if (basePath === "/") {
        await waitForFixtureMenu(browser);
        // Screenshot 1: Case A (Located v2)
        await browser.evaluate(`(() => {
          const sel = document.getElementById("fixture-select");
          sel.value = "case_a_located";
          document.getElementById("btn-load-fixture").click();
        })()`);
        await browser.waitForCondition(`document.getElementById("raw-output").textContent.includes("83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090")`);
        await browser.evaluate(`document.getElementById("btn-next").click()`);
        await browser.waitForCondition(`document.getElementById("raw-output").textContent.includes('"outcome": "located"')`);
        if (screenshotsDir) {
          await browser.screenshot(path.join(screenshotsDir, "01_case_a_located.png"));
        }

        // Screenshot 2: Case B (Conflict analysis & P1 retest suggestion)
        await browser.evaluate(`(() => {
          const sel = document.getElementById("fixture-select");
          sel.value = "case_b_conflict";
          document.getElementById("btn-load-fixture").click();
        })()`);
        await browser.waitForCondition(`!window.__FAULTTRAIL_UI_STATE__().fixturePending && window.__FAULTTRAIL_UI_STATE__().activeFixtureId === "case_b_conflict"`);
        await browser.evaluate(`document.getElementById("btn-analyze").click()`);
        await browser.waitForCondition(`document.getElementById("raw-output").textContent.includes('"total_observation_pairs": 3')`);
        if (screenshotsDir) {
          await browser.screenshot(path.join(screenshotsDir, "02_case_b_conflict_retest.png"));
        }

        // Screenshot 3: Case C (Tampered verification: CHANGED_OR_MISMATCH, exit 7, EVENT_MODIFIED + OUTCOME_CHANGED)
        await browser.evaluate(`(() => {
          const sel = document.getElementById("fixture-select");
          sel.value = "case_c_tampered";
          document.getElementById("btn-load-fixture").click();
        })()`);
        await browser.waitForCondition(`!window.__FAULTTRAIL_UI_STATE__().fixturePending && window.__FAULTTRAIL_UI_STATE__().activeFixtureId === "case_c_tampered"`);
        await browser.evaluate(`document.getElementById("btn-verify").click()`);
        await browser.waitForCondition(`document.getElementById("raw-output").textContent.includes("CHANGED_OR_MISMATCH")`);
        if (screenshotsDir) {
          await browser.screenshot(path.join(screenshotsDir, "03_case_c_tampered_verify.png"));
        }
      } else {
        // Subpath check: load Case A fixture and verify real Wasm calculation works under /faulttrail/
        await browser.evaluate(`(() => {
          const sel = document.getElementById("fixture-select");
          sel.value = "case_a_located";
          document.getElementById("btn-load-fixture").click();
        })()`);
        await browser.waitForCondition(`document.getElementById("raw-output").textContent.includes("83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090")`);
      }

      assert(exceptions.length === 0, `${basePath}: uncaught exceptions: ${exceptions.join("; ")}`);
      const endStatus = await browser.evaluate("window.__FAULTTRAIL_BRIDGE__.getStatus()");
      results[basePath] = {
        url: server.url,
        browserVersion: browser.browserVersion,
        wasmStatus: wasmResp.status,
        wasmMime: wasmResp.mimeType,
        wasmBytes: endStatus.wasmBytes,
        wasmCallCount: endStatus.wasmCallCount,
        exportsCount: endStatus.exports.length,
        uncaughtExceptions: exceptions.length,
      };
    } finally {
      await browser.close();
      await server.close();
    }
  }
  return results;
}

async function runNegativeWasmTests(distDir) {
  const out = {};

  // N1: Missing Wasm (HTTP 404)
  {
    const server = await createStaticServer({
      rootDir: distDir,
      basePath: "/",
      port: 0,
      overrideHandler: (req, res, pathname) => {
        if (pathname.endsWith("/faulttrail.wasm")) {
          res.writeHead(404, { "Content-Type": "text/plain" });
          res.end("Not Found");
          return true;
        }
        return false;
      },
    });
    const browser = await launchBrowser();
    try {
      await browser.navigateAndWait(server.url);
      await browser.waitForCondition(`document.getElementById("engine-badge").textContent === "ENGINE UNAVAILABLE"`);
      const callRes = await browser.evaluate(`window.__FAULTTRAIL_BRIDGE__.next(new Uint8Array([1,2,3]))`);
      assert(callRes.ok === false, "N1: next must fail");
      assert(callRes.error.code === "ENGINE_NOT_INITIALIZED", `N1: expected ENGINE_NOT_INITIALIZED, got ${callRes.error.code}`);
      out.missing_wasm = { badge: "ENGINE UNAVAILABLE", ok: callRes.ok, code: callRes.error.code };
    } finally {
      await browser.close();
      await server.close();
    }
  }

  // N2: Corrupted Wasm bytes
  {
    const server = await createStaticServer({
      rootDir: distDir,
      basePath: "/",
      port: 0,
      overrideHandler: (req, res, pathname) => {
        if (pathname.endsWith("/faulttrail.wasm")) {
          res.writeHead(200, { "Content-Type": "application/wasm" });
          res.end(Buffer.from("CORRUPTED_WASM_PAYLOAD_BYTES"));
          return true;
        }
        return false;
      },
    });
    const browser = await launchBrowser();
    try {
      await browser.navigateAndWait(server.url);
      await browser.waitForCondition(`document.getElementById("engine-badge").textContent === "ENGINE UNAVAILABLE"`);
      const errText = await browser.evaluate(`document.getElementById("error-box").textContent`);
      assert(errText.includes("WASM_INVALID_HEADER"), `N2: expected WASM_INVALID_HEADER, got ${errText}`);
      const callRes = await browser.evaluate(`window.__FAULTTRAIL_BRIDGE__.analyze(new Uint8Array([1,2,3]))`);
      assert(callRes.ok === false && callRes.error.code === "ENGINE_NOT_INITIALIZED", "N2: analyze refused");
      out.corrupted_wasm = { badge: "ENGINE UNAVAILABLE", errText, callCode: callRes.error.code };
    } finally {
      await browser.close();
      await server.close();
    }
  }

  // N3: Uninitialized bridge instance call
  {
    const server = await createStaticServer({ rootDir: distDir, basePath: "/", port: 0 });
    const browser = await launchBrowser();
    try {
      await browser.navigateAndWait(server.url);
      await browser.waitForCondition("window.__FAULTTRAIL_BRIDGE__ && window.__FAULTTRAIL_BRIDGE__.getStatus().initialized === true");
      const res = await browser.evaluate(`(async () => {
        const mod = await import("./bridge.js");
        const fresh = new mod.FaultTrailWasmBridge();
        return fresh.next(new Uint8Array(0));
      })()`);
      assert(res.ok === false && res.error.code === "ENGINE_NOT_INITIALIZED", "N3: uninitialized call rejected");
      out.uninitialized_call = { ok: res.ok, code: res.error.code, source: res.error.source };
    } finally {
      await browser.close();
      await server.close();
    }
  }

  return out;
}

async function runInvalidInputsAndStress(distDir) {
  const server = await createStaticServer({ rootDir: distDir, basePath: "/", port: 0 });
  const browser = await launchBrowser();
  const exceptions = [];
  browser.on("Runtime.exceptionThrown", (p) => {
    exceptions.push(p.exceptionDetails?.text || "uncaught exception");
  });

  try {
    await browser.navigateAndWait(server.url);
    await browser.waitForCondition("window.__FAULTTRAIL_BRIDGE__ && window.__FAULTTRAIL_BRIDGE__.getStatus().initialized === true");

    const fixDir = path.join(repoRoot, "web", "fixtures");
    const caseASessionB64 = fs.readFileSync(path.join(fixDir, "case_a_located.session")).toString("base64");
    const caseASealB64 = fs.readFileSync(path.join(fixDir, "case_a_located.seal.json")).toString("base64");
    const caseBSessionB64 = fs.readFileSync(path.join(fixDir, "case_b_conflict.session")).toString("base64");
    const caseCSessionB64 = fs.readFileSync(path.join(fixDir, "case_c_tampered.session")).toString("base64");

    // Run all 30 invalid/boundary tests inside the real browser Wasm instance
    const invalidReport = await browser.evaluate(`(() => {
      const enc = new TextEncoder();
      const b64ToU8 = (s) => {
        const bin = atob(s);
        const u = new Uint8Array(bin.length);
        for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i);
        return u;
      };
      const br = window.__FAULTTRAIL_BRIDGE__;
      const caseA = b64ToU8(${JSON.stringify(caseASessionB64)});
      const caseASeal = b64ToU8(${JSON.stringify(caseASealB64)});
      const caseAText = new TextDecoder().decode(caseA);
      const caseASealText = new TextDecoder().decode(caseASeal);
      const results = [];
      const rec = (id, name, ok, detail) => results.push({ id, name, pass: Boolean(ok), detail });

      // 1. Empty session
      let r = br.next(new Uint8Array(0));
      rec(1, "empty_session", !r.ok && r.exit_code === 1 && r.error.code === "SESSION_DECODE_ERROR", r.error?.code);

      // 2. Empty manifest
      r = br.verify(caseA, new Uint8Array(0), "");
      rec(2, "empty_manifest", r.ok && r.exit_code === 1 && r.result.status === "INVALID_INPUT", r.result?.status);

      // 3. Corrupted session header
      r = br.next(enc.encode("bad-header\\n"));
      rec(3, "corrupt_header", !r.ok && r.exit_code === 1 && r.error.code === "SESSION_DECODE_ERROR", r.error?.message);

      // 4. Unsupported session format version
      r = br.next(enc.encode(caseAText.replace("faulttrail-session 1", "faulttrail-session 99")));
      rec(4, "unsupported_session_format", !r.ok && r.exit_code === 1, r.error?.message);

      // 5. Unsupported semantic version
      r = br.next(enc.encode(caseAText.replace("semantic 1", "semantic 99")));
      rec(5, "unsupported_semantic_version", !r.ok && r.exit_code === 1, r.error?.message);

      // 6. Truncated session
      r = br.next(caseA.slice(0, Math.floor(caseA.length / 2)));
      rec(6, "truncated_session", !r.ok && r.exit_code === 1, r.error?.message);

      // 7. Commit count mismatch
      r = br.next(enc.encode(caseAText.replace("sequence 3", "sequence 5")));
      rec(7, "commit_count_mismatch", !r.ok && r.exit_code === 1, r.error?.message);

      // 8. Invalid observation ID
      r = br.next(enc.encode(caseAText.replace("record 2 1", "record 99 1")));
      rec(8, "invalid_obs_id", !r.ok && r.exit_code === 1, r.error?.message);

      // 9. Invalid commit index
      r = br.next(enc.encode(caseAText.replace("record 2 1", "record 2 99")));
      rec(9, "invalid_commit_index", !r.ok && r.exit_code === 1, r.error?.message);

      // 10. Invalid retraction event
      r = br.next(enc.encode(caseAText.replace("end", "retract 99\\nend")));
      rec(10, "invalid_retraction", !r.ok && r.exit_code === 1, r.error?.message);

      // 11. Wrong sequence digest
      r = br.next(enc.encode(caseAText.replace(/digest [0-9a-f]+/, "digest 0000000000000000")));
      rec(11, "wrong_sequence_digest", !r.ok && r.exit_code === 1, r.error?.message);

      // 12. Invalid UTF-8 single byte
      r = br.next(new Uint8Array([0xff]));
      rec(12, "invalid_utf8_single", !r.ok && r.error.code === "INVALID_UTF8", r.error?.code);

      // 13. Truncated UTF-8 multi-byte
      r = br.next(new Uint8Array([0xe4, 0xb8]));
      rec(13, "truncated_utf8_multibyte", !r.ok && r.error.code === "INVALID_UTF8", r.error?.code);

      // 14. Invalid UTF-8 continuation byte
      r = br.next(new Uint8Array([0x80, 0x80]));
      rec(14, "invalid_utf8_continuation", !r.ok && r.error.code === "INVALID_UTF8", r.error?.code);

      // 15. UTF-8 overlong encoding
      r = br.next(new Uint8Array([0xc0, 0xaf]));
      rec(15, "utf8_overlong", !r.ok && r.error.code === "INVALID_UTF8", r.error?.code);

      // 16. Leading UTF-8 BOM
      const withBom = new Uint8Array(3 + caseA.length);
      withBom.set([0xef, 0xbb, 0xbf], 0);
      withBom.set(caseA, 3);
      r = br.next(withBom);
      rec(16, "leading_bom_rejected", !r.ok && r.exit_code === 1 && r.error.code === "SESSION_DECODE_ERROR", r.error?.code);

      // 17. Valid UTF-8 Chinese commit ID (valid UTF-8, rejected by core ASCII ID rule, NOT UTF-8 error)
      r = br.next(enc.encode(caseAText.replace("commit v1", "commit 提交1")));
      rec(17, "chinese_id_ascii_rule", !r.ok && r.error.code === "SESSION_DECODE_ERROR", r.error?.message);

      // 18. Valid UTF-8 U+FFFD (0xEF 0xBF 0xBD) — must pass UTF-8 decoder and hit session decode rule
      const fffdBytes = enc.encode(caseAText.replace("commit v1", "commit v\uFFFD1"));
      r = br.next(fffdBytes);
      rec(18, "valid_utf8_fffd_not_utf8_error", !r.ok && r.error.code === "SESSION_DECODE_ERROR", r.error?.code);

      // 19. Special ASCII IDs (|, <>, backticks) parsed as valid ASCII IDs (only fails digest check on handcrafted digest)
      const spSession = enc.encode(
        "faulttrail-session 1\\nsemantic 1\\nrevision 1\\nattempt-limit 1\\nlimits 10000 1000000\\nsequence 2\\ncommit v|1\\ncommit <b>\`x\`</b>\\ndigest 0000000000000000\\nevents 0\\nend\\n"
      );
      r = br.next(spSession);
      rec(19, "special_ascii_ids_parsed", !r.ok && r.error.message.includes("digest"), r.error?.message);

      // 20. Corrupted seal JSON
      r = br.verify(caseA, enc.encode("{not-json"), "");
      rec(20, "corrupt_seal_json", r.ok && r.exit_code === 1 && r.result.status === "INVALID_INPUT", r.result?.status);

      // 21. Duplicate field in manifest JSON
      const dupManifest = caseASealText.replace('"format_version": 1', '"format_version": 1, "format_version": 1');
      r = br.verify(caseA, enc.encode(dupManifest), "");
      rec(21, "duplicate_manifest_field", r.ok && r.exit_code === 1 && r.result.status === "INVALID_INPUT", r.result?.status);

      // 22. Wrong field type in manifest JSON
      const badTypeManifest = caseASealText.replace('"format_version": 1', '"format_version": "1"');
      r = br.verify(caseA, enc.encode(badTypeManifest), "");
      rec(22, "wrong_manifest_field_type", r.ok && r.exit_code === 1 && r.result.status === "INVALID_INPUT", r.result?.status);

      // 23. Unsupported canonical_version
      const badCanManifest = caseASealText.replace('"canonical_version": 1', '"canonical_version": 99');
      r = br.verify(caseA, enc.encode(badCanManifest), "");
      rec(23, "unsupported_canonical_version", r.ok && r.exit_code === 8 && r.result.status === "UNSUPPORTED_OR_INCOMPLETE", r.result?.status);

      // 24. Invalid external SHA-256 format
      r = br.verify(caseA, caseASeal, "not-valid-hex");
      rec(24, "invalid_expected_sha256", !r.ok && r.exit_code === 2 && r.error.code === "INVALID_EXPECTED_SHA256", r.error?.code);

      // 25. Valid-format mismatched external SHA-256
      r = br.verify(caseA, caseASeal, "0000000000000000000000000000000000000000000000000000000000000000");
      rec(25, "mismatched_expected_sha256", r.ok && r.exit_code === 7 && r.result.integrity.expected_anchor === "MISMATCH", r.result?.integrity?.expected_anchor);

      // 26. Session > 4 MiB (4194305 bytes) -> SESSION_TOO_LARGE
      const over4M = new Uint8Array(4194305);
      over4M.fill(0x20);
      r = br.next(over4M);
      rec(26, "session_over_4mib", !r.ok && r.exit_code === 1 && r.error.code === "SESSION_TOO_LARGE", r.error?.code);

      // 27. Manifest > 8 MiB (8388609 bytes) -> MANIFEST_TOO_LARGE
      const over8M = new Uint8Array(8388609);
      over8M.fill(0x20);
      r = br.verify(caseA, over8M, "");
      rec(27, "manifest_over_8mib", !r.ok && r.exit_code === 1 && r.error.code === "MANIFEST_TOO_LARGE", r.error?.code);

      // 28. Exact size limit (4194304 bytes invalid session & 8388608 bytes invalid manifest) -> NOT TOO_LARGE
      const exact4M = new Uint8Array(4194304);
      exact4M.fill(0x61); // 'a'
      const rExactS = br.next(exact4M);
      const exact8M = new Uint8Array(8388608);
      exact8M.fill(0x61);
      const rExactM = br.verify(caseA, exact8M, "");
      rec(
        28,
        "exact_limit_not_too_large",
        !rExactS.ok && rExactS.error.code === "SESSION_DECODE_ERROR" && rExactM.ok && rExactM.result.status === "INVALID_INPUT",
        "s=" + rExactS.error?.code + ",m=" + rExactM.result?.status
      );

      // 29. Repeated sequential imports of same session
      const r29a = br.inspectSession(caseA);
      const r29b = br.inspectSession(caseA);
      rec(29, "repeated_same_session", r29a.ok && r29b.ok && r29a.result.canonical_seal_sha256 === r29b.result.canonical_seal_sha256, r29b.result?.canonical_seal_sha256?.slice(0, 12));

      // 30. Valid -> Invalid -> Valid recovery
      const r30a = br.next(caseA);
      const r30b = br.next(new Uint8Array([0xff, 0xfe]));
      const r30c = br.next(caseA);
      rec(30, "valid_invalid_valid_recovery", r30a.ok && !r30b.ok && r30c.ok && r30c.result.commit === "v2", r30c.result?.commit);

      return results;
    })()`);

    const failedInvalid = invalidReport.filter((x) => !x.pass);
    assert(failedInvalid.length === 0, `Invalid/boundary failures: ${JSON.stringify(failedInvalid)}`);

    // 100-round continuous stress test on the same Wasm instance
    const stressReport = await browser.evaluate(`(() => {
      const b64ToU8 = (s) => {
        const bin = atob(s);
        const u = new Uint8Array(bin.length);
        for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i);
        return u;
      };
      const br = window.__FAULTTRAIL_BRIDGE__;
      const caseA = b64ToU8(${JSON.stringify(caseASessionB64)});
      const caseASeal = b64ToU8(${JSON.stringify(caseASealB64)});
      const caseB = b64ToU8(${JSON.stringify(caseBSessionB64)});
      const caseC = b64ToU8(${JSON.stringify(caseCSessionB64)});
      const bad = new Uint8Array([0xff, 0x00, 0xfe]);

      const start = br.getStatus();
      let okCount = 0;
      let errCount = 0;
      for (let i = 0; i < 100; i++) {
        const mod = i % 5;
        if (mod === 0) {
          const r = br.next(caseA);
          if (!r.ok || r.exit_code !== 0 || r.result.commit !== "v2") throw new Error("round " + i + " caseA failed");
          okCount++;
        } else if (mod === 1) {
          const r = br.analyze(caseB);
          if (!r.ok || r.exit_code !== 5 || r.result.conflicts.total_observation_pairs !== 3) throw new Error("round " + i + " caseB failed");
          okCount++;
        } else if (mod === 2) {
          const r = br.verify(caseC, caseASeal, "83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090");
          if (!r.ok || r.exit_code !== 7 || r.result.status !== "CHANGED_OR_MISMATCH") throw new Error("round " + i + " caseC failed");
          okCount++;
        } else if (mod === 3) {
          const r = br.next(bad);
          if (r.ok || r.exit_code !== 1) throw new Error("round " + i + " bad failed");
          errCount++;
        } else {
          const r = br.seal(caseA);
          if (!r.ok || r.result.digests.seal_sha256 !== "83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090") throw new Error("round " + i + " seal failed");
          okCount++;
        }
      }
      br.resetBuffers();
      const end = br.getStatus();
      return {
        rounds: 100,
        okCount,
        errCount,
        startCalls: start.wasmCallCount,
        endCalls: end.wasmCallCount,
        startPages: start.memoryPages,
        endPages: end.memoryPages,
      };
    })()`);

    assert(exceptions.length === 0, `Uncaught exceptions during invalid/stress: ${exceptions.join("; ")}`);
    return {
      invalidTotal: invalidReport.length,
      invalidPassed: invalidReport.filter((x) => x.pass).length,
      invalidDetails: invalidReport,
      stress: stressReport,
      uncaughtExceptions: exceptions.length,
    };
  } finally {
    await browser.close();
    await server.close();
  }
}

async function runPhase4A1StateRegression(distDir) {
  const server = await createStaticServer({ rootDir: distDir, basePath: "/", port: 0 });
  const browser = await launchBrowser();
  const exceptions = [];
  browser.on("Runtime.exceptionThrown", (p) => {
    exceptions.push(p.exceptionDetails?.text || "uncaught exception");
  });

  try {
    await browser.navigateAndWait(server.url);
    await waitForFixtureMenu(browser);

    const fixDir = path.join(repoRoot, "web", "fixtures");
    const fixturesB64 = {
      caseASess: fs.readFileSync(path.join(fixDir, "case_a_located.session")).toString("base64"),
      caseASeal: fs.readFileSync(path.join(fixDir, "case_a_located.seal.json")).toString("base64"),
      caseBSess: fs.readFileSync(path.join(fixDir, "case_b_conflict.session")).toString("base64"),
      caseBSeal: fs.readFileSync(path.join(fixDir, "case_b_conflict.seal.json")).toString("base64"),
      caseCSess: fs.readFileSync(path.join(fixDir, "case_c_tampered.session")).toString("base64"),
      caseESess: fs.readFileSync(path.join(fixDir, "case_e_non_monotone.session")).toString("base64"),
      caseESeal: fs.readFileSync(path.join(fixDir, "case_e_non_monotone.seal.json")).toString("base64"),
    };

    const report = await browser.evaluate(`(async () => {
      const fx = ${JSON.stringify(fixturesB64)};
      const b64ToU8 = (s) => {
        const bin = atob(s);
        const u = new Uint8Array(bin.length);
        for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i);
        return u;
      };
      const assert = (cond, msg) => {
        if (!cond) throw new Error("Phase 4A.1 assert failed: " + msg);
      };
      const waitUntil = async (fn, label, timeoutMs = 5000) => {
        const end = Date.now() + timeoutMs;
        while (Date.now() < end) {
          if (fn()) return;
          await new Promise((r) => setTimeout(r, 10));
        }
        throw new Error("Timeout waiting for: " + label);
      };
      const pickFile = (inputId, name, bytes, mime = "application/octet-stream") => {
        const inp = document.getElementById(inputId);
        const dt = new DataTransfer();
        dt.items.add(new File([bytes], name, { type: mime }));
        inp.files = dt.files;
        inp.dispatchEvent(new Event("change", { bubbles: true }));
      };
      const setExpectedSha = (val) => {
        const inp = document.getElementById("input-expected-sha");
        inp.value = val;
        inp.dispatchEvent(new Event("input", { bubbles: true }));
      };
      // Reinitializing clears the old menu and fetches a new index after
      // the Wasm engine is ready. Do not click a missing option.
      const waitForOption = (id) => waitUntil(
        () => Array.from(document.getElementById("fixture-select").options).some(opt => opt.value === id),
        "fixture option " + id
      );
      const loadFixture = async (id) => {
        await waitForOption(id);
        const sel = document.getElementById("fixture-select");
        sel.value = id;
        document.getElementById("btn-load-fixture").click();
        await waitUntil(() => {
          const st = window.__FAULTTRAIL_UI_STATE__();
          return !st.fixturePending && !st.sessionPending && !st.manifestPending && st.activeFixtureId === id;
        }, "loadFixture " + id);
      };

      // Intercept anchor clicks to capture real downloaded Blob bytes without OS dialog
      let lastDownload = null;
      const origAnchorClick = HTMLAnchorElement.prototype.click;
      HTMLAnchorElement.prototype.click = function () {
        if (this.download && this.href && this.href.startsWith("blob:")) {
          const href = this.href;
          const filename = this.download;
          lastDownload = fetch(href).then((r) => r.text()).then((text) => ({ filename, text }));
          return;
        }
        return origAnchorClick.apply(this, arguments);
      };

      // Controlled File.prototype.arrayBuffer hook for deterministic async ordering tests
      const origArrayBuffer = File.prototype.arrayBuffer;
      const deferredMap = new Map();
      const rejectSet = new Set();
      File.prototype.arrayBuffer = function () {
        if (rejectSet.has(this.name)) {
          return Promise.reject(new Error("Simulated File.arrayBuffer read failure for " + this.name));
        }
        if (deferredMap.has(this.name)) {
          const entry = deferredMap.get(this.name);
          const self = this;
          return new Promise((resolve, reject) => {
            entry.trigger = () => origArrayBuffer.call(self).then(resolve, reject);
            if (entry.readyToResolve) entry.trigger();
          });
        }
        return origArrayBuffer.call(this);
      };
      const deferFile = (name) => {
        const entry = { trigger: null, readyToResolve: false };
        deferredMap.set(name, entry);
        return () => {
          entry.readyToResolve = true;
          if (entry.trigger) entry.trigger();
        };
      };

      const caseASess = b64ToU8(fx.caseASess);
      const caseASeal = b64ToU8(fx.caseASeal);
      const caseBSess = b64ToU8(fx.caseBSess);
      const caseBSeal = b64ToU8(fx.caseBSeal);
      const caseCSess = b64ToU8(fx.caseCSess);
      const caseESess = b64ToU8(fx.caseESess);
      const caseESeal = b64ToU8(fx.caseESeal);
      const brokenJson = new TextEncoder().encode("{");
      const out = {};

      // === A. Manifest replacement invalidates stale VERIFIED + download button ===
      await loadFixture("case_a_located");
      document.getElementById("btn-analyze").click();
      document.getElementById("btn-verify").click();
      assert(document.getElementById("raw-output").textContent.includes('"status": "VERIFIED"'), "A: initial VERIFIED");
      assert(document.getElementById("dl-verify-json").disabled === false, "A: dlVerify enabled");
      assert(document.getElementById("dl-analysis-json").disabled === false, "A: dlAnalysis enabled");

      pickFile("file-manifest", "broken.json", brokenJson, "application/json");
      await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().manifestPending && window.__FAULTTRAIL_UI_STATE__().manifestName === "broken.json", "A: broken.json loaded");
      assert(!document.getElementById("summary-grid").textContent.includes("VERIFIED"), "A: stale VERIFIED cleared from summary");
      assert(!document.getElementById("raw-output").textContent.includes('"status": "VERIFIED"'), "A: stale VERIFIED cleared from raw");
      assert(document.getElementById("raw-output").textContent.includes("Loaded broken.json") &&
        !document.getElementById("summary-grid").textContent.includes("Loading"), "A: completed read replaces the pending message");
      assert(document.getElementById("dl-verify-json").disabled === true, "A: dlVerify disabled after manifest replace");
      assert(window.__FAULTTRAIL_UI_STATE__().hasVerifyCache === false, "A: verify cache cleared");
      // Session unchanged -> analysis download still valid
      assert(document.getElementById("dl-analysis-json").disabled === false, "A: analysis cache preserved when only manifest changed");
      document.getElementById("btn-verify").click();
      assert(document.getElementById("raw-output").textContent.includes('"status": "INVALID_INPUT"'), "A: re-verify shows INVALID_INPUT");
      out.A_manifest_replace_invalidates = "PASS";

      // === B. Editing expected SHA-256 via real input event invalidates stale VERIFIED ===
      await loadFixture("case_a_located");
      document.getElementById("btn-verify").click();
      assert(document.getElementById("raw-output").textContent.includes('"expected_anchor": "MATCH"'), "B: initial MATCH");
      assert(document.getElementById("dl-verify-json").disabled === false, "B: dlVerify enabled");
      setExpectedSha("0".repeat(64));
      assert(document.getElementById("dl-verify-json").disabled === true, "B: dlVerify disabled on input");
      assert(!document.getElementById("summary-grid").textContent.includes("VERIFIED"), "B: stale VERIFIED cleared");
      assert(window.__FAULTTRAIL_UI_STATE__().anchorSource === "USER", "B: anchorSource=USER");
      document.getElementById("btn-verify").click();
      assert(document.getElementById("raw-output").textContent.includes('"expected_anchor": "MISMATCH"'), "B: re-verify MISMATCH");
      setExpectedSha("83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090");
      assert(document.getElementById("dl-verify-json").disabled === true, "B: disabled again until re-verify");
      document.getElementById("btn-verify").click();
      assert(document.getElementById("raw-output").textContent.includes('"status": "VERIFIED"'), "B: restored VERIFIED");
      out.B_expected_sha_input_invalidates = "PASS";

      // === C. Switching from Demo Case A to local Case B clears DEMO anchor ===
      await loadFixture("case_a_located");
      assert(window.__FAULTTRAIL_UI_STATE__().anchorSource === "DEMO", "C: initial DEMO");
      pickFile("file-session", "case_b_conflict.session", caseBSess);
      await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending && window.__FAULTTRAIL_UI_STATE__().sessionName === "case_b_conflict.session", "C: B session");
      pickFile("file-manifest", "case_b_conflict.seal.json", caseBSeal);
      await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().manifestPending && window.__FAULTTRAIL_UI_STATE__().manifestName === "case_b_conflict.seal.json", "C: B manifest");
      assert(document.getElementById("input-expected-sha").value === "", "C: demo anchor cleared");
      assert(window.__FAULTTRAIL_UI_STATE__().anchorSource === "NONE", "C: anchorSource=NONE");
      document.getElementById("btn-verify").click();
      const verC = JSON.parse(document.getElementById("raw-output").textContent);
      assert(verC.result.status === "VERIFIED" && verC.result.integrity.expected_anchor === "NOT_PROVIDED", "C: VERIFIED + NOT_PROVIDED");
      document.getElementById("btn-analyze").click();
      const anaC = JSON.parse(document.getElementById("raw-output").textContent);
      assert(anaC.result.conflicts.total_observation_pairs === 3, "C: Case B still reports 3 conflict pairs");
      out.C_demo_to_local_clears_demo_anchor = "PASS";

      // === D. User-entered wrong anchor is NOT silently cleared -> real MISMATCH ===
      document.getElementById("btn-reset").click();
      pickFile("file-session", "case_b_conflict.session", caseBSess);
      pickFile("file-manifest", "case_b_conflict.seal.json", caseBSeal);
      await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending && !window.__FAULTTRAIL_UI_STATE__().manifestPending, "D: files loaded");
      setExpectedSha("1".repeat(64));
      assert(window.__FAULTTRAIL_UI_STATE__().anchorSource === "USER", "D: anchorSource=USER");
      document.getElementById("btn-verify").click();
      const verD = JSON.parse(document.getElementById("raw-output").textContent);
      assert(verD.result.status === "CHANGED_OR_MISMATCH" && verD.result.integrity.expected_anchor === "MISMATCH", "D: user wrong anchor -> MISMATCH");
      assert(document.getElementById("input-expected-sha").value === "1".repeat(64), "D: user anchor preserved");
      out.D_user_wrong_anchor_preserved = "PASS";

      // === E. Rapid consecutive picks of BOTH slots in same event turn (session then manifest) ===
      await loadFixture("case_a_located");
      pickFile("file-session", "B.session", caseBSess);
      pickFile("file-manifest", "B.json", caseBSeal);
      await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending && !window.__FAULTTRAIL_UI_STATE__().manifestPending, "E: both slots ready");
      const stE = window.__FAULTTRAIL_UI_STATE__();
      assert(stE.sessionName === "B.session" && stE.sessionBytesLen === caseBSess.byteLength, "E: session is B.session");
      assert(stE.manifestName === "B.json" && stE.manifestBytesLen === caseBSeal.byteLength, "E: manifest is B.json");
      document.getElementById("btn-verify").click();
      const verE = JSON.parse(document.getElementById("raw-output").textContent);
      assert(verE.result.status === "VERIFIED" && verE.result.integrity.manifest_seal_sha256 === "d6a41ab6d3f12090915dd4bf27d55acc7ba63ccb1489de7c78495c85e79b1ab9", "E: Case B verified cleanly");
      out.E_rapid_session_then_manifest = "PASS";

      // === F. Reverse order (manifest then session) ===
      await loadFixture("case_a_located");
      pickFile("file-manifest", "B_rev.json", caseBSeal);
      pickFile("file-session", "B_rev.session", caseBSess);
      await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending && !window.__FAULTTRAIL_UI_STATE__().manifestPending, "F: both slots ready");
      const stF = window.__FAULTTRAIL_UI_STATE__();
      assert(stF.sessionName === "B_rev.session" && stF.manifestName === "B_rev.json", "F: both B_rev files active");
      document.getElementById("btn-verify").click();
      const verF = JSON.parse(document.getElementById("raw-output").textContent);
      assert(verF.result.status === "VERIFIED" && verF.result.integrity.manifest_seal_sha256 === "d6a41ab6d3f12090915dd4bf27d55acc7ba63ccb1489de7c78495c85e79b1ab9", "F: reverse order matches E");
      out.F_reverse_manifest_then_session = "PASS";

      // === G. Same-slot 3-file out-of-order race (both session slot and manifest slot) ===
      const relS1 = deferFile("race_s1.session");
      const relS2 = deferFile("race_s2.session");
      const relS3 = deferFile("race_s3.session");
      pickFile("file-session", "race_s1.session", caseASess);
      pickFile("file-session", "race_s2.session", caseBSess);
      pickFile("file-session", "race_s3.session", caseESess);
      // Resolve out-of-order: s2 first, then s3 (winner), then s1 (late stale)
      relS2();
      await new Promise((r) => setTimeout(r, 20));
      relS3();
      await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending && window.__FAULTTRAIL_UI_STATE__().sessionName === "race_s3.session", "G: s3 won");
      relS1();
      await new Promise((r) => setTimeout(r, 30));
      assert(window.__FAULTTRAIL_UI_STATE__().sessionName === "race_s3.session" && window.__FAULTTRAIL_UI_STATE__().sessionBytesLen === caseESess.byteLength, "G: late s1 did not overwrite s3");

      const relM1 = deferFile("race_m1.json");
      const relM2 = deferFile("race_m2.json");
      const relM3 = deferFile("race_m3.json");
      pickFile("file-manifest", "race_m1.json", caseASeal);
      pickFile("file-manifest", "race_m2.json", caseBSeal);
      pickFile("file-manifest", "race_m3.json", caseESeal);
      relM3();
      await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().manifestPending && window.__FAULTTRAIL_UI_STATE__().manifestName === "race_m3.json", "G: m3 won");
      relM1();
      relM2();
      await new Promise((r) => setTimeout(r, 30));
      assert(window.__FAULTTRAIL_UI_STATE__().manifestName === "race_m3.json" && window.__FAULTTRAIL_UI_STATE__().manifestBytesLen === caseESeal.byteLength, "G: late m1/m2 did not overwrite m3");
      deferredMap.clear();
      out.G_same_slot_3way_race = "PASS";

      // === H. Delayed fixture fetch vs local file selection (strengthened: also checks other slot pending=false) ===
      const origFetch = window.fetch;
      let releaseFixtureFetch = null;
      window.fetch = function (url, opts) {
        if (typeof url === "string" && url.includes("case_e_non_monotone.session")) {
          return new Promise((resolve) => {
            releaseFixtureFetch = () => resolve(origFetch.call(window, url, opts));
          });
        }
        return origFetch.call(window, url, opts);
      };
      document.getElementById("fixture-select").value = "case_e_non_monotone";
      document.getElementById("btn-load-fixture").click();
      await waitUntil(() => releaseFixtureFetch !== null, "H: fixture fetch intercepted");
      // User picks local Case B while Case E fixture is still in flight
      pickFile("file-session", "local_wins.session", caseBSess);
      await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending && window.__FAULTTRAIL_UI_STATE__().sessionName === "local_wins.session", "H: local session won");
      const stHMid = window.__FAULTTRAIL_UI_STATE__();
      assert(stHMid.fixturePending === false && stHMid.manifestPending === false, "H: cancelled fixture released manifestPending");
      releaseFixtureFetch();
      await new Promise((r) => setTimeout(r, 40));
      window.fetch = origFetch;
      const stHEnd = window.__FAULTTRAIL_UI_STATE__();
      assert(stHEnd.sessionName === "local_wins.session" && !stHEnd.sessionPending && !stHEnd.manifestPending && !stHEnd.fixturePending, "H: late fixture did not overwrite local file or leave pending");
      out.H_fixture_vs_local_race = "PASS";

      // === I. Reset during pending read prevents late resurrection ===
      const relResetS = deferFile("reset_late.session");
      const relResetM = deferFile("reset_late.json");
      pickFile("file-session", "reset_late.session", caseASess);
      pickFile("file-manifest", "reset_late.json", caseASeal);
      document.getElementById("btn-reset").click();
      relResetS();
      relResetM();
      await new Promise((r) => setTimeout(r, 40));
      deferredMap.clear();
      const stI = window.__FAULTTRAIL_UI_STATE__();
      assert(stI.sessionName === null && stI.manifestName === null && !stI.hasVerifyCache && document.getElementById("dl-verify-json").disabled === true, "I: reset state intact after late reads");
      out.I_reset_blocks_late_reads = "PASS";

      // === J. Over-limit manifest and simulated File.arrayBuffer failure clear stale verify ===
      await loadFixture("case_a_located");
      document.getElementById("btn-verify").click();
      assert(document.getElementById("dl-verify-json").disabled === false, "J: initial dlVerify enabled");
      // Over-limit manifest (> 8 MiB)
      const over8M = new Uint8Array(8388609);
      pickFile("file-manifest", "too_big.json", over8M);
      await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().manifestPending, "J: over-limit handled");
      assert(document.getElementById("dl-verify-json").disabled === true && !window.__FAULTTRAIL_UI_STATE__().hasVerifyCache, "J: over-limit cleared verify");
      assert(document.getElementById("raw-output").textContent.includes("exceeded size limit"), "J: rejected read replaces the pending message");

      // Re-verify Case A, then simulate File.arrayBuffer rejection
      await loadFixture("case_a_located");
      document.getElementById("btn-verify").click();
      assert(document.getElementById("dl-verify-json").disabled === false, "J2: initial dlVerify enabled");
      rejectSet.add("unreadable.json");
      pickFile("file-manifest", "unreadable.json", caseASeal);
      await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().manifestPending && document.getElementById("error-box").textContent.includes("READ_ERROR"), "J2: read error surfaced");
      rejectSet.delete("unreadable.json");
      assert(document.getElementById("dl-verify-json").disabled === true && !window.__FAULTTRAIL_UI_STATE__().hasVerifyCache, "J2: read error cleared verify");
      assert(document.getElementById("summary-grid").textContent.includes("read failed"), "J2: failed read replaces the pending message");
      out.J_overlimit_and_read_failure = "PASS";

      // === K. Real download button Blob content verification ===
      await loadFixture("case_c_tampered");
      assert(window.__FAULTTRAIL_UI_STATE__().manifestName === "case_a_located.seal.json" &&
        document.getElementById("manifest-file-status").textContent.includes("case_a_located.seal.json"),
        "K: case C identifies case A as its baseline");
      document.getElementById("btn-verify").click();
      lastDownload = null;
      document.getElementById("dl-verify-json").click();
      assert(lastDownload !== null, "K: download triggered");
      const dlObj = await lastDownload;
      const dlParsed = JSON.parse(dlObj.text);
      const liveEnv = JSON.parse(document.getElementById("raw-output").textContent);
      assert(dlObj.filename === "faulttrail-verify.json", "K: filename");
      assert(dlParsed.status === "CHANGED_OR_MISMATCH" && dlParsed.status === liveEnv.result.status, "K: downloaded status matches live");
      assert(dlParsed.integrity.expected_anchor === "MATCH", "K: downloaded expected_anchor matches");
      assert(dlParsed.replay.outcome_changed === true, "K: downloaded outcome_changed=true");
      assert(dlParsed.diff_count === liveEnv.result.diff_count && dlParsed.diff_count >= 2, "K: downloaded diffs match live");
      out.K_real_blob_download_verified = {
        filename: dlObj.filename,
        status: dlParsed.status,
        expected_anchor: dlParsed.integrity.expected_anchor,
        outcome_changed: dlParsed.replay.outcome_changed,
        diff_count: dlParsed.diff_count,
      };

      // === L. Controlled delay permutations + 10x repeated concurrency stress ===
      let concurrentRuns = 0;
      let concurrentFailures = 0;
      const orderModes = ["session_first", "manifest_first", "old_last", "new_last", "reset_during"];
      for (let rep = 0; rep < 2; rep++) {
        for (const mode of orderModes) {
          concurrentRuns++;
          try {
            if (mode === "session_first") {
              const rS = deferFile("l_s.session");
              const rM = deferFile("l_m.json");
              pickFile("file-session", "l_s.session", caseBSess);
              pickFile("file-manifest", "l_m.json", caseBSeal);
              rS();
              await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending, "L session_first s");
              rM();
              await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().manifestPending, "L session_first m");
              assert(window.__FAULTTRAIL_UI_STATE__().sessionName === "l_s.session" && window.__FAULTTRAIL_UI_STATE__().manifestName === "l_m.json", "L session_first names");
            } else if (mode === "manifest_first") {
              const rS = deferFile("l_s2.session");
              const rM = deferFile("l_m2.json");
              pickFile("file-session", "l_s2.session", caseBSess);
              pickFile("file-manifest", "l_m2.json", caseBSeal);
              rM();
              await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().manifestPending, "L manifest_first m");
              rS();
              await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending, "L manifest_first s");
              assert(window.__FAULTTRAIL_UI_STATE__().sessionName === "l_s2.session" && window.__FAULTTRAIL_UI_STATE__().manifestName === "l_m2.json", "L manifest_first names");
            } else if (mode === "old_last") {
              const rOld = deferFile("l_old.session");
              const rNew = deferFile("l_new.session");
              pickFile("file-session", "l_old.session", caseASess);
              pickFile("file-session", "l_new.session", caseCSess);
              rNew();
              await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending && window.__FAULTTRAIL_UI_STATE__().sessionName === "l_new.session", "L old_last new");
              rOld();
              await new Promise((r) => setTimeout(r, 20));
              assert(window.__FAULTTRAIL_UI_STATE__().sessionName === "l_new.session", "L old_last preserved new");
            } else if (mode === "new_last") {
              const rOld = deferFile("l_old2.session");
              const rNew = deferFile("l_new2.session");
              pickFile("file-session", "l_old2.session", caseASess);
              pickFile("file-session", "l_new2.session", caseCSess);
              rOld();
              await new Promise((r) => setTimeout(r, 20));
              rNew();
              await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending && window.__FAULTTRAIL_UI_STATE__().sessionName === "l_new2.session", "L new_last new");
              assert(window.__FAULTTRAIL_UI_STATE__().sessionName === "l_new2.session", "L new_last preserved new");
            } else if (mode === "reset_during") {
              const rS = deferFile("l_rst.session");
              pickFile("file-session", "l_rst.session", caseASess);
              document.getElementById("btn-reset").click();
              rS();
              await new Promise((r) => setTimeout(r, 20));
              assert(window.__FAULTTRAIL_UI_STATE__().sessionName === null, "L reset_during stayed empty");
            }
          } catch (e) {
            concurrentFailures++;
            throw e;
          } finally {
            deferredMap.clear();
          }
        }
      }
      // === Phase 4A.2: M1-M5 & N1-N7 (2 full rounds each with controlled async fetch/File resolution) ===
      const fetchHook = (substr) => {
        const entry = { intercepted: false, release: null, done: null };
        const baseFetch = origFetch;
        window.fetch = function (url, opts) {
          if (typeof url === "string" && url.includes(substr) && !entry.intercepted) {
            entry.intercepted = true;
            let resOuter;
            const p = new Promise((r) => { resOuter = r; });
            entry.release = (response) => {
              const realP = response ? Promise.resolve(response) : baseFetch.call(window, url, opts);
              entry.done = realP.then(() => {}, () => {});
              resOuter(realP);
            };
            return p;
          }
          return baseFetch.call(window, url, opts);
        };
        return entry;
      };
      const restoreFetch = () => { window.fetch = origFetch; };
      const resetClean = () => {
        document.getElementById("btn-reset").click();
      };

      // A failed fixture must not keep the previous demo digest or discard a manual edit.
      for (const edit of ["", "1".repeat(64)]) {
        await loadFixture("case_b_conflict");
        document.getElementById("btn-verify").click();
        const h = fetchHook("case_a_located.seal.json");
        document.getElementById("fixture-select").value = "case_c_tampered";
        document.getElementById("btn-load-fixture").click();
        await waitUntil(() => h.intercepted, "case C baseline pending");
        assert(document.getElementById("manifest-file-status").textContent.includes("case_a_located.seal.json"),
          "pending baseline has the real filename");
        if (edit) setExpectedSha(edit);
        h.release(new Response("", { status: 404 }));
        await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().fixturePending, "case C baseline failed");
        restoreFetch();
        const failed = window.__FAULTTRAIL_UI_STATE__();
        assert(document.getElementById("error-box").textContent.includes("FIXTURE_LOAD_ERROR") &&
          !document.getElementById("fixture-desc").textContent.includes("正在加载"), "failed fixture is no longer loading");
        assert(!failed.activeFixtureId && !failed.hasVerifyCache && !failed.sessionName && !failed.manifestName &&
          document.getElementById("dl-verify-json").disabled, "failed fixture has no verification to download");
        assert(failed.anchorSource === (edit ? "USER" : "NONE") &&
          document.getElementById("input-expected-sha").value === edit, "only a manual digest survives a failed fixture");
      }
      out.fixture_failure_anchor_isolation = "PASS";

      const p4a2 = {
        rounds: 2,
        totalCaseRuns: 0,
        failures: 0,
        cases: {},
      };

      for (let round = 0; round < 2; round++) {
        // --- M1: Delayed fixture seal fetch + user types 64 '1's -> user anchor preserved -> MISMATCH + Blob MISMATCH ---
        p4a2.totalCaseRuns++;
        try {
          resetClean();
          const h = fetchHook("case_a_located.seal.json");
          document.getElementById("fixture-select").value = "case_a_located";
          document.getElementById("btn-load-fixture").click();
          await waitUntil(() => h.intercepted, "M1: seal fetch intercepted");
          setExpectedSha("1".repeat(64));
          h.release();
          await h.done;
          await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().fixturePending && window.__FAULTTRAIL_UI_STATE__().activeFixtureId === "case_a_located", "M1: fixture finished");
          restoreFetch();
          assert(document.getElementById("input-expected-sha").value === "1".repeat(64), "M1: user anchor preserved");
          assert(window.__FAULTTRAIL_UI_STATE__().anchorSource === "USER", "M1: anchorSource=USER");
          document.getElementById("btn-verify").click();
          const envM1 = JSON.parse(document.getElementById("raw-output").textContent);
          assert(envM1.exit_code === 7 && envM1.result.status === "CHANGED_OR_MISMATCH" && envM1.result.integrity.expected_anchor === "MISMATCH", "M1: verify MISMATCH");
          lastDownload = null;
          document.getElementById("dl-verify-json").click();
          const dlM1 = JSON.parse((await lastDownload).text);
          assert(dlM1.status === "CHANGED_OR_MISMATCH" && dlM1.integrity.expected_anchor === "MISMATCH", "M1: downloaded Blob MISMATCH");
          p4a2.cases.M1_delayed_fixture_user_anchor_preserved = "PASS";
        } catch (e) { restoreFetch(); p4a2.failures++; throw e; }

        // --- M2: Delayed fixture seal fetch + user clears anchor -> stays empty, NONE, NOT_PROVIDED ---
        p4a2.totalCaseRuns++;
        try {
          await loadFixture("case_a_located");
          const h = fetchHook("case_a_located.seal.json");
          document.getElementById("fixture-select").value = "case_a_located";
          document.getElementById("btn-load-fixture").click();
          await waitUntil(() => h.intercepted, "M2: seal fetch intercepted");
          setExpectedSha("");
          h.release();
          await h.done;
          await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().fixturePending && window.__FAULTTRAIL_UI_STATE__().activeFixtureId === "case_a_located", "M2: fixture finished");
          restoreFetch();
          assert(document.getElementById("input-expected-sha").value === "", "M2: cleared anchor stayed empty");
          assert(window.__FAULTTRAIL_UI_STATE__().anchorSource === "NONE", "M2: anchorSource=NONE");
          document.getElementById("btn-verify").click();
          const envM2 = JSON.parse(document.getElementById("raw-output").textContent);
          assert(envM2.exit_code === 0 && envM2.result.integrity.expected_anchor === "NOT_PROVIDED", "M2: NOT_PROVIDED");
          p4a2.cases.M2_delayed_fixture_user_clear_preserved = "PASS";
        } catch (e) { restoreFetch(); p4a2.failures++; throw e; }

        // --- M3: Normal fixture load without editing anchor -> DEMO anchor filled -> MATCH ---
        p4a2.totalCaseRuns++;
        try {
          resetClean();
          await loadFixture("case_a_located");
          assert(document.getElementById("input-expected-sha").value === "83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090", "M3: demo anchor filled");
          assert(window.__FAULTTRAIL_UI_STATE__().anchorSource === "DEMO", "M3: anchorSource=DEMO");
          document.getElementById("btn-verify").click();
          const envM3 = JSON.parse(document.getElementById("raw-output").textContent);
          assert(envM3.exit_code === 0 && envM3.result.integrity.expected_anchor === "MATCH", "M3: MATCH");
          p4a2.cases.M3_normal_fixture_demo_anchor_match = "PASS";
        } catch (e) { p4a2.failures++; throw e; }

        // --- M4: Multiple anchor edits during delayed fixture -> last edit wins ---
        p4a2.totalCaseRuns++;
        try {
          resetClean();
          const h = fetchHook("case_a_located.seal.json");
          document.getElementById("fixture-select").value = "case_a_located";
          document.getElementById("btn-load-fixture").click();
          await waitUntil(() => h.intercepted, "M4: seal fetch intercepted");
          setExpectedSha("1".repeat(64));
          setExpectedSha("2".repeat(64));
          setExpectedSha("3".repeat(64));
          h.release();
          await h.done;
          await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().fixturePending && window.__FAULTTRAIL_UI_STATE__().activeFixtureId === "case_a_located", "M4: fixture finished");
          restoreFetch();
          assert(document.getElementById("input-expected-sha").value === "3".repeat(64), "M4: last edit won");
          assert(window.__FAULTTRAIL_UI_STATE__().anchorSource === "USER", "M4: anchorSource=USER");
          p4a2.cases.M4_multi_edit_last_wins = "PASS";
        } catch (e) { restoreFetch(); p4a2.failures++; throw e; }

        // --- M5: Edit anchor then Reset while fixture in flight -> stays empty after late response ---
        p4a2.totalCaseRuns++;
        try {
          resetClean();
          const h = fetchHook("case_a_located.seal.json");
          document.getElementById("fixture-select").value = "case_a_located";
          document.getElementById("btn-load-fixture").click();
          await waitUntil(() => h.intercepted, "M5: seal fetch intercepted");
          setExpectedSha("4".repeat(64));
          document.getElementById("btn-reset").click();
          h.release();
          await h.done;
          await new Promise((r) => setTimeout(r, 25));
          restoreFetch();
          const stM5 = window.__FAULTTRAIL_UI_STATE__();
          assert(document.getElementById("input-expected-sha").value === "" && stM5.anchorSource === "NONE" && stM5.sessionName === null && stM5.manifestName === null && !stM5.fixturePending && !stM5.sessionPending && !stM5.manifestPending, "M5: reset kept clean");
          p4a2.cases.M5_edit_then_reset_stays_empty = "PASS";
        } catch (e) { restoreFetch(); p4a2.failures++; throw e; }

        // --- N1: Delayed fixture seal fetch + local session ONLY -> manifestPending=false, session usable ---
        p4a2.totalCaseRuns++;
        try {
          await loadFixture("case_a_located");
          document.getElementById("btn-verify").click();
          const h = fetchHook("case_a_located.seal.json");
          document.getElementById("fixture-select").value = "case_a_located";
          document.getElementById("btn-load-fixture").click();
          await waitUntil(() => h.intercepted, "N1: seal fetch intercepted");
          pickFile("file-session", "local_n1.session", caseBSess);
          await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending && window.__FAULTTRAIL_UI_STATE__().sessionName === "local_n1.session", "N1: local session ready");
          h.release();
          await h.done;
          await new Promise((r) => setTimeout(r, 25));
          restoreFetch();
          const stN1 = window.__FAULTTRAIL_UI_STATE__();
          assert(!stN1.fixturePending && !stN1.sessionPending && !stN1.manifestPending, "N1: no orphaned pending");
          assert(stN1.sessionName === "local_n1.session" && stN1.manifestName === null, "N1: names exact");
          assert(document.getElementById("manifest-file-status").textContent === "No seal manifest loaded", "N1: manifest status reset");
          assert(!stN1.hasVerifyCache && document.getElementById("dl-verify-json").disabled === true, "N1: old verify invalidated");
          assert(document.getElementById("btn-analyze").disabled === false && document.getElementById("btn-seal").disabled === false, "N1: session ops enabled");
          document.getElementById("btn-analyze").click();
          assert(JSON.parse(document.getElementById("raw-output").textContent).result.conflicts.total_observation_pairs === 3, "N1: analyze works on local_n1");
          p4a2.cases.N1_delayed_seal_local_session_only = "PASS";
        } catch (e) { restoreFetch(); p4a2.failures++; throw e; }

        // --- N2: Delayed fixture seal fetch + local manifest ONLY -> sessionPending=false ---
        p4a2.totalCaseRuns++;
        try {
          resetClean();
          const h = fetchHook("case_a_located.seal.json");
          document.getElementById("fixture-select").value = "case_a_located";
          document.getElementById("btn-load-fixture").click();
          await waitUntil(() => h.intercepted, "N2: seal fetch intercepted");
          pickFile("file-manifest", "local_n2.json", caseBSeal);
          await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().manifestPending && window.__FAULTTRAIL_UI_STATE__().manifestName === "local_n2.json", "N2: local manifest ready");
          h.release();
          await h.done;
          await new Promise((r) => setTimeout(r, 25));
          restoreFetch();
          const stN2 = window.__FAULTTRAIL_UI_STATE__();
          assert(!stN2.fixturePending && !stN2.sessionPending && !stN2.manifestPending, "N2: no orphaned pending");
          assert(stN2.sessionName === null && stN2.manifestName === "local_n2.json", "N2: names exact");
          assert(document.getElementById("session-file-status").textContent === "No session loaded", "N2: session status reset");
          assert(!stN2.hasVerifyCache && document.getElementById("dl-verify-json").disabled === true, "N2: verify disabled");
          p4a2.cases.N2_delayed_seal_local_manifest_only = "PASS";
        } catch (e) { restoreFetch(); p4a2.failures++; throw e; }

        // --- N3: Delayed fixture SESSION fetch -> local session only, then local manifest only ---
        p4a2.totalCaseRuns++;
        try {
          resetClean();
          const h3a = fetchHook("case_a_located.session");
          document.getElementById("fixture-select").value = "case_a_located";
          document.getElementById("btn-load-fixture").click();
          await waitUntil(() => h3a.intercepted, "N3a: session fetch intercepted");
          pickFile("file-session", "local_n3a.session", caseBSess);
          await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending && window.__FAULTTRAIL_UI_STATE__().sessionName === "local_n3a.session", "N3a: local session ready");
          h3a.release();
          await h3a.done;
          await new Promise((r) => setTimeout(r, 20));
          restoreFetch();
          let st3 = window.__FAULTTRAIL_UI_STATE__();
          assert(!st3.fixturePending && !st3.sessionPending && !st3.manifestPending && st3.sessionName === "local_n3a.session" && st3.manifestName === null, "N3a: clean");

          resetClean();
          const h3b = fetchHook("case_a_located.session");
          document.getElementById("fixture-select").value = "case_a_located";
          document.getElementById("btn-load-fixture").click();
          await waitUntil(() => h3b.intercepted, "N3b: session fetch intercepted");
          pickFile("file-manifest", "local_n3b.json", caseBSeal);
          await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().manifestPending && window.__FAULTTRAIL_UI_STATE__().manifestName === "local_n3b.json", "N3b: local manifest ready");
          h3b.release();
          await h3b.done;
          await new Promise((r) => setTimeout(r, 20));
          restoreFetch();
          st3 = window.__FAULTTRAIL_UI_STATE__();
          assert(!st3.fixturePending && !st3.sessionPending && !st3.manifestPending && st3.sessionName === null && st3.manifestName === "local_n3b.json", "N3b: clean");
          p4a2.cases.N3_delayed_session_each_local_slot = "PASS";
        } catch (e) { restoreFetch(); p4a2.failures++; throw e; }

        // --- N4: Delayed fixture + BOTH local slots start concurrently ---
        p4a2.totalCaseRuns++;
        try {
          resetClean();
          const h = fetchHook("case_a_located.seal.json");
          document.getElementById("fixture-select").value = "case_a_located";
          document.getElementById("btn-load-fixture").click();
          await waitUntil(() => h.intercepted, "N4: seal fetch intercepted");
          const rS = deferFile("n4_both.session");
          const rM = deferFile("n4_both.json");
          pickFile("file-session", "n4_both.session", caseBSess);
          pickFile("file-manifest", "n4_both.json", caseBSeal);
          h.release();
          await h.done;
          rM();
          await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().manifestPending, "N4: manifest finished");
          assert(window.__FAULTTRAIL_UI_STATE__().sessionPending === true, "N4: session still pending until rS");
          rS();
          await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending, "N4: session finished");
          deferredMap.clear();
          restoreFetch();
          const stN4 = window.__FAULTTRAIL_UI_STATE__();
          assert(!stN4.fixturePending && !stN4.sessionPending && !stN4.manifestPending && stN4.sessionName === "n4_both.session" && stN4.manifestName === "n4_both.json", "N4: both local files active");
          document.getElementById("btn-verify").click();
          assert(JSON.parse(document.getElementById("raw-output").textContent).result.status === "VERIFIED", "N4: verified");
          p4a2.cases.N4_delayed_fixture_both_local_concurrent = "PASS";
        } catch (e) { deferredMap.clear(); restoreFetch(); p4a2.failures++; throw e; }

        // --- N5: Local file read fails, then late fixture response arrives -> late fixture does not resurrect ---
        p4a2.totalCaseRuns++;
        try {
          resetClean();
          const h = fetchHook("case_a_located.seal.json");
          document.getElementById("fixture-select").value = "case_a_located";
          document.getElementById("btn-load-fixture").click();
          await waitUntil(() => h.intercepted, "N5: seal fetch intercepted");
          rejectSet.add("n5_fail.session");
          pickFile("file-session", "n5_fail.session", caseBSess);
          await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending && document.getElementById("error-box").textContent.includes("READ_ERROR"), "N5: read error");
          rejectSet.delete("n5_fail.session");
          h.release();
          await h.done;
          await new Promise((r) => setTimeout(r, 25));
          restoreFetch();
          const stN5 = window.__FAULTTRAIL_UI_STATE__();
          assert(!stN5.fixturePending && !stN5.sessionPending && !stN5.manifestPending && stN5.sessionName === null && stN5.manifestName === null, "N5: late fixture did not resurrect after local failure");
          p4a2.cases.N5_local_read_fail_late_fixture_ignored = "PASS";
        } catch (e) { rejectSet.delete("n5_fail.session"); restoreFetch(); p4a2.failures++; throw e; }

        // --- N6: Local manifest alone after cancelled fixture, then supply local session -> real VERIFIED ---
        p4a2.totalCaseRuns++;
        try {
          resetClean();
          const h = fetchHook("case_a_located.seal.json");
          document.getElementById("fixture-select").value = "case_a_located";
          document.getElementById("btn-load-fixture").click();
          await waitUntil(() => h.intercepted, "N6: seal fetch intercepted");
          pickFile("file-manifest", "n6.seal.json", caseBSeal);
          await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().manifestPending && window.__FAULTTRAIL_UI_STATE__().manifestName === "n6.seal.json", "N6: manifest ready");
          h.release();
          await h.done;
          restoreFetch();
          pickFile("file-session", "n6.session", caseBSess);
          await waitUntil(() => !window.__FAULTTRAIL_UI_STATE__().sessionPending && window.__FAULTTRAIL_UI_STATE__().sessionName === "n6.session", "N6: session ready");
          document.getElementById("btn-verify").click();
          const envN6 = JSON.parse(document.getElementById("raw-output").textContent);
          assert(envN6.exit_code === 0 && envN6.result.status === "VERIFIED" && envN6.result.integrity.expected_anchor === "NOT_PROVIDED", "N6: paired verify VERIFIED");
          p4a2.cases.N6_supply_other_slot_verifies = "PASS";
        } catch (e) { restoreFetch(); p4a2.failures++; throw e; }

        // --- N7: Reset then load a complete fixture cleanly ---
        p4a2.totalCaseRuns++;
        try {
          resetClean();
          await loadFixture("case_b_conflict");
          const stN7 = window.__FAULTTRAIL_UI_STATE__();
          assert(!stN7.fixturePending && !stN7.sessionPending && !stN7.manifestPending && stN7.activeFixtureId === "case_b_conflict" && stN7.anchorSource === "DEMO", "N7: fixture loaded cleanly after reset");
          document.getElementById("btn-verify").click();
          const envN7 = JSON.parse(document.getElementById("raw-output").textContent);
          assert(envN7.exit_code === 0 && envN7.result.status === "VERIFIED" && envN7.result.integrity.expected_anchor === "MATCH", "N7: verified MATCH");
          p4a2.cases.N7_reset_then_full_fixture = "PASS";
        } catch (e) { p4a2.failures++; throw e; }
      }

      File.prototype.arrayBuffer = origArrayBuffer;
      HTMLAnchorElement.prototype.click = origAnchorClick;

      // === Phase 4B: Re-initialize Wasm during pending fixture/local reads clears Loading... ===
      const reinitCases = {};
      // R1: Fixture session fetch pending -> click Re-initialize -> no Loading..., late response ignored
      {
        const h = fetchHook("case_a_located.session");
        document.getElementById("fixture-select").value = "case_a_located";
        document.getElementById("btn-load-fixture").click();
        await waitUntil(() => h.intercepted, "R1: session fetch intercepted");
        assert(document.getElementById("session-file-status").textContent.includes("Loading"), "R1: loading visible");
        document.getElementById("btn-reinit").click();
        await waitUntil(() => window.__FAULTTRAIL_BRIDGE__.getStatus().initialized === true && document.getElementById("engine-badge").textContent === "WASM READY", "R1: reinit ready");
        h.release();
        await h.done;
        await new Promise((r) => setTimeout(r, 30));
        restoreFetch();
        const st = window.__FAULTTRAIL_UI_STATE__();
        assert(!st.fixturePending && !st.sessionPending && !st.manifestPending, "R1: no pending");
        assert(document.getElementById("session-file-status").textContent === "No session loaded", "R1: session status cleared");
        assert(document.getElementById("manifest-file-status").textContent === "No seal manifest loaded", "R1: manifest status cleared");
        assert(document.getElementById("dl-session").disabled === true && document.getElementById("dl-verify-json").disabled === true, "R1: downloads disabled");
        reinitCases.R1_reinit_during_fixture_session_fetch = "PASS";
      }
      // R2: Fixture seal fetch pending -> click Re-initialize -> no Loading..., late response ignored
      {
        await waitForOption("case_a_located");
        const h = fetchHook("case_a_located.seal.json");
        document.getElementById("fixture-select").value = "case_a_located";
        document.getElementById("btn-load-fixture").click();
        await waitUntil(() => h.intercepted, "R2: seal fetch intercepted");
        assert(document.getElementById("manifest-file-status").textContent.includes("Loading"), "R2: loading visible");
        document.getElementById("btn-reinit").click();
        await waitUntil(() => window.__FAULTTRAIL_BRIDGE__.getStatus().initialized === true && document.getElementById("engine-badge").textContent === "WASM READY", "R2: reinit ready");
        h.release();
        await h.done;
        await new Promise((r) => setTimeout(r, 30));
        restoreFetch();
        const st = window.__FAULTTRAIL_UI_STATE__();
        assert(!st.fixturePending && !st.sessionPending && !st.manifestPending, "R2: no pending");
        assert(document.getElementById("session-file-status").textContent === "No session loaded", "R2: session status cleared");
        assert(document.getElementById("manifest-file-status").textContent === "No seal manifest loaded", "R2: manifest status cleared");
        reinitCases.R2_reinit_during_fixture_seal_fetch = "PASS";
      }
      // R3: Both local session & local manifest pending -> click Re-initialize -> late reads ignored -> normal fixture works
      {
        File.prototype.arrayBuffer = function () {
          if (deferredMap.has(this.name)) {
            const entry = deferredMap.get(this.name);
            const self = this;
            return new Promise((resolve, reject) => {
              entry.trigger = () => origArrayBuffer.call(self).then(resolve, reject);
              if (entry.readyToResolve) entry.trigger();
            });
          }
          return origArrayBuffer.call(this);
        };
        const relS = deferFile("r3_both.session");
        const relM = deferFile("r3_both.json");
        pickFile("file-session", "r3_both.session", caseBSess);
        pickFile("file-manifest", "r3_both.json", caseBSeal);
        assert(document.getElementById("session-file-status").textContent.includes("Loading"), "R3: session loading");
        assert(document.getElementById("manifest-file-status").textContent.includes("Loading"), "R3: manifest loading");
        document.getElementById("btn-reinit").click();
        await waitUntil(() => window.__FAULTTRAIL_BRIDGE__.getStatus().initialized === true && document.getElementById("engine-badge").textContent === "WASM READY", "R3: reinit ready");
        relS();
        relM();
        await new Promise((r) => setTimeout(r, 30));
        deferredMap.clear();
        File.prototype.arrayBuffer = origArrayBuffer;
        const st = window.__FAULTTRAIL_UI_STATE__();
        assert(!st.sessionPending && !st.manifestPending && st.sessionName === null && st.manifestName === null, "R3: late local reads ignored");
        assert(document.getElementById("session-file-status").textContent === "No session loaded" && document.getElementById("manifest-file-status").textContent === "No seal manifest loaded", "R3: both statuses reset");
        // Subsequent normal fixture load works cleanly
        await loadFixture("case_a_located");
        document.getElementById("btn-verify").click();
        const envR3 = JSON.parse(document.getElementById("raw-output").textContent);
        assert(envR3.exit_code === 0 && envR3.result.status === "VERIFIED", "R3: recovery after reinit works");
        reinitCases.R3_reinit_during_both_local_and_recovery = "PASS";
      }

      out.L_controlled_delay_concurrency = { runs: concurrentRuns, failures: concurrentFailures };
      out.phase4A2_M1_M5_N1_N7 = p4a2;
      out.phase4B_reinit_loading_fix = reinitCases;
      return out;
    })()`);

    assert(exceptions.length === 0, `Phase 4A.1 uncaught exceptions: ${exceptions.join("; ")}`);
    return report;
  } finally {
    await browser.close();
    await server.close();
  }
}

async function main() {
  // Never let a broken override turn into a passing run on a different browser.
  throws(() => findBrowserExecutable(path.join(__filename, "missing")), /FAULTTRAIL_BROWSER/);
  throws(() => findBrowserExecutable(__dirname), /FAULTTRAIL_BROWSER/);
  assert(findBrowserExecutable(process.execPath) === path.resolve(process.execPath),
    "an explicit executable takes priority over browser discovery");
  findBrowserExecutable();
  const distDir = path.join(repoRoot, "web", "dist");
  if (!fs.existsSync(path.join(distDir, "faulttrail.wasm"))) {
    throw new Error("web/dist/faulttrail.wasm not found. Run 'node scripts/build_web.mjs' first.");
  }
  let screenshotsDir = null;
  const args = process.argv.slice(2);
  for (let i = 0; i < args.length; i++) {
    if (args[i] === "--screenshots-dir" && args[i + 1]) {
      screenshotsDir = path.resolve(args[++i]);
    }
  }

  const rootAndSub = await runRootAndSubpath(distDir, screenshotsDir);
  const negative = await runNegativeWasmTests(distDir);
  const invalidAndStress = await runInvalidInputsAndStress(distDir);
  const phase4A1 = await runPhase4A1StateRegression(distDir);

  const summary = {
    rootAndSubpath: rootAndSub,
    negativeWasm: negative,
    invalidInputs: {
      total: invalidAndStress.invalidTotal,
      passed: invalidAndStress.invalidPassed,
    },
    stress100: invalidAndStress.stress,
    phase4A1StateRegression: phase4A1,
    uncaughtExceptions: invalidAndStress.uncaughtExceptions,
  };

  console.log("BROWSER_REGRESSION_PASS");
  console.log(JSON.stringify(summary, null, 2));
}

main().catch((err) => {
  console.error(`browser_regression failed: ${err && err.stack ? err.stack : err}`);
  process.exit(1);
});
