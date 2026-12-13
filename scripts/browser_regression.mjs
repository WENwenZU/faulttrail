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
import { fileURLToPath } from "node:url";
import { createStaticServer } from "./serve_web.mjs";
import { launchBrowser } from "./cdp_helper.mjs";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const repoRoot = path.resolve(__dirname, "..");

function assert(cond, msg) {
  if (!cond) throw new Error(`Assertion failed: ${msg}`);
}

function sha256(buf) {
  return crypto.createHash("sha256").update(buf).digest("hex");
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
        await browser.waitForCondition(`document.getElementById("session-file-status").textContent.includes("case_b_conflict")`);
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
        await browser.waitForCondition(`document.getElementById("session-file-status").textContent.includes("case_c_tampered")`);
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

async function main() {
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

  const summary = {
    rootAndSubpath: rootAndSub,
    negativeWasm: negative,
    invalidInputs: {
      total: invalidAndStress.invalidTotal,
      passed: invalidAndStress.invalidPassed,
    },
    stress100: invalidAndStress.stress,
    uncaughtExceptions: invalidAndStress.uncaughtExceptions,
  };

  console.log("BROWSER_REGRESSION_PASS");
  console.log(JSON.stringify(summary, null, 2));
}

main().catch((err) => {
  console.error(`browser_regression failed: ${err && err.stack ? err.stack : err}`);
  process.exit(1);
});
