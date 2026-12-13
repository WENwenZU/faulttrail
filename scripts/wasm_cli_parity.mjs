#!/usr/bin/env node
// Real Browser Wasm vs Node.js CLI parity verification for FaultTrail Phase 4A.
//
// Compares:
//   Path 1: Compiled Node.js CLI (`_build/js/debug/build/cmd/faulttrail/faulttrail.js`)
//   Path 2: Real Chromium/Edge loading `./faulttrail.wasm` over local HTTP
//
// Covers:
//   - All built-in synthetic fixtures (Cases A, B, C, D1, D2, D3, E)
//   - A dynamically generated non-fixture session (proving zero hardcoded answers)
//   - CRLF vs LF session raw-digest vs canonical-seal-digest separation
//   - Bidirectional seal/report interop (CLI -> Browser and Browser -> CLI)

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import crypto from "node:crypto";
import { spawnSync, execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { createStaticServer } from "./serve_web.mjs";
import { launchBrowser } from "./cdp_helper.mjs";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const repoRoot = path.resolve(__dirname, "..");

function sha256(buf) {
  return crypto.createHash("sha256").update(buf).digest("hex");
}

function normLf(buf) {
  return Buffer.from(buf.toString("utf8").replace(/\r\n/g, "\n"), "utf8");
}

function runCli(cliJs, args) {
  const res = spawnSync(process.execPath, [cliJs, ...args], {
    cwd: repoRoot,
    encoding: "buffer",
  });
  return {
    exitCode: res.status ?? -1,
    stdout: res.stdout || Buffer.alloc(0),
    stderr: res.stderr || Buffer.alloc(0),
  };
}

function assertEqual(actual, expected, label) {
  if (actual !== expected) {
    throw new Error(`Parity mismatch [${label}]: expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
  }
}

async function browserCallRaw(browser, method, sessionBuf, manifestBuf = null, expectedSha = "") {
  const sB64 = sessionBuf.toString("base64");
  const mB64 = manifestBuf ? manifestBuf.toString("base64") : null;
  const expr = `(() => {
    const b64ToU8 = (s) => {
      const bin = atob(s);
      const u = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i);
      return u;
    };
    const u8ToB64 = (u) => {
      let s = "";
      for (let i = 0; i < u.length; i++) s += String.fromCharCode(u[i]);
      return btoa(s);
    };
    const br = window.__FAULTTRAIL_BRIDGE__;
    const sBytes = b64ToU8(${JSON.stringify(sB64)});
    const mBytes = ${mB64 ? `b64ToU8(${JSON.stringify(mB64)})` : "null"};
    const exp = ${JSON.stringify(expectedSha)};
    let rawRes;
    if (${JSON.stringify(method)} === "next") rawRes = br.exportNextJsonRaw(sBytes);
    else if (${JSON.stringify(method)} === "analyze") rawRes = br.exportAnalysisJson(sBytes);
    else if (${JSON.stringify(method)} === "retest") rawRes = br.exportRetestJsonRaw(sBytes);
    else if (${JSON.stringify(method)} === "markdown") rawRes = br.exportAnalysisMarkdown(sBytes);
    else if (${JSON.stringify(method)} === "seal") rawRes = br.exportSealManifestRaw(sBytes);
    else if (${JSON.stringify(method)} === "verify") rawRes = br.exportVerifyJsonRaw(sBytes, mBytes, exp);
    else throw new Error("unknown method");
    return {
      ok: rawRes.ok,
      exit_code: rawRes.exit_code,
      bytes_b64: u8ToB64(rawRes.bytes),
      error: rawRes.error,
      wasmCallCount: br.getStatus().wasmCallCount,
    };
  })()`;
  const r = await browser.evaluate(expr);
  return {
    ok: r.ok,
    exitCode: r.exit_code,
    bytes: Buffer.from(r.bytes_b64, "base64"),
    error: r.error,
    wasmCallCount: r.wasmCallCount,
  };
}

async function main() {
  const cliJs = path.join(repoRoot, "_build", "js", "debug", "build", "cmd", "faulttrail", "faulttrail.js");
  if (!fs.existsSync(cliJs)) {
    execFileSync("moon", ["build", "--target", "js"], { cwd: repoRoot, stdio: "inherit" });
  }
  const distDir = path.join(repoRoot, "web", "dist");
  if (!fs.existsSync(path.join(distDir, "faulttrail.wasm"))) {
    throw new Error("web/dist/faulttrail.wasm not found. Run 'node scripts/build_web.mjs' first.");
  }

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "ft-parity-"));
  const server = await createStaticServer({ rootDir: distDir, basePath: "/", port: 0 });
  const browser = await launchBrowser();

  const rows = [];
  let checks = 0;

  try {
    await browser.navigateAndWait(server.url);
    await browser.waitForCondition("window.__FAULTTRAIL_BRIDGE__ && window.__FAULTTRAIL_BRIDGE__.getStatus().initialized === true");

    const initStatus = await browser.evaluate("window.__FAULTTRAIL_BRIDGE__.getStatus()");
    console.log(`Browser: ${browser.browserVersion}`);
    console.log(`Wasm URL: ${initStatus.wasmUrl} (${initStatus.wasmBytes} bytes, ${initStatus.exports.length} exports)`);

    // Construct a dynamic non-fixture session via real CLI to prove zero hardcoding
    const dynSeq = path.join(tmpDir, "dyn.seq");
    const dynSession = path.join(tmpDir, "dyn.session");
    const dynSeal = path.join(tmpDir, "dyn.seal.json");
    fs.writeFileSync(dynSeq, "dyn-a\ndyn-b\ndyn-c\ndyn-d\ndyn-e\n", "utf8");
    assertEqual(runCli(cliJs, ["start", "--sequence", dynSeq, "--session", dynSession, "--attempt-limit", "2"]).exitCode, 0, "dyn start");
    assertEqual(runCli(cliJs, ["record", "--session", dynSession, "--commit", "dyn-a", "--probe", "passed"]).exitCode, 0, "dyn r0");
    assertEqual(runCli(cliJs, ["record", "--session", dynSession, "--commit", "dyn-b", "--probe", "timed-out"]).exitCode, 0, "dyn r1");
    assertEqual(runCli(cliJs, ["record", "--session", dynSession, "--commit", "dyn-c", "--probe", "failed"]).exitCode, 0, "dyn r2");
    assertEqual(runCli(cliJs, ["record", "--session", dynSession, "--commit", "dyn-d", "--probe", "passed"]).exitCode, 0, "dyn r3");
    assertEqual(runCli(cliJs, ["retract", "--session", dynSession, "--observation", "1"]).exitCode, 0, "dyn retract");
    assertEqual(runCli(cliJs, ["seal", "--session", dynSession, "--out", dynSeal]).exitCode, 0, "dyn seal");
    const dynAnchor = JSON.parse(fs.readFileSync(dynSeal, "utf8")).digests.seal_sha256;

    const fixDir = path.join(repoRoot, "web", "fixtures");
    const scenarios = [
      {
        name: "Case A (Located v2)",
        sessionPath: path.join(fixDir, "case_a_located.session"),
        sealPath: path.join(fixDir, "case_a_located.seal.json"),
        anchor: "83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090",
      },
      {
        name: "Case B (Conflict P1+P2)",
        sessionPath: path.join(fixDir, "case_b_conflict.session"),
        sealPath: path.join(fixDir, "case_b_conflict.seal.json"),
        anchor: "d6a41ab6d3f12090915dd4bf27d55acc7ba63ccb1489de7c78495c85e79b1ab9",
      },
      {
        name: "Case C (Tampered v2->v1)",
        sessionPath: path.join(fixDir, "case_c_tampered.session"),
        sealPath: path.join(fixDir, "case_a_located.seal.json"),
        anchor: "83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090",
      },
      {
        name: "Case D1 (may_retry=false)",
        sessionPath: path.join(fixDir, "case_d_retry_forbidden.session"),
        sealPath: null,
        anchor: "",
      },
      {
        name: "Case D2 (max_steps=1)",
        sessionPath: path.join(fixDir, "case_d_step_budget.session"),
        sealPath: null,
        anchor: "",
      },
      {
        name: "Case D3 (max_observations=2)",
        sessionPath: path.join(fixDir, "case_d_obs_budget.session"),
        sealPath: null,
        anchor: "",
      },
      {
        name: "Case E (Non-monotone P,P,F,F,P,F)",
        sessionPath: path.join(fixDir, "case_e_non_monotone.session"),
        sealPath: path.join(fixDir, "case_e_non_monotone.seal.json"),
        anchor: "26635084377f12cb2643c97aed3dfb21a70fb20a027152aa8616ecdc6ffac9cc",
      },
      {
        name: "Dynamic Runtime Session",
        sessionPath: dynSession,
        sealPath: dynSeal,
        anchor: dynAnchor,
      },
    ];

    for (let idx = 0; idx < scenarios.length; idx++) {
      const sc = scenarios[idx];
      const sBytes = fs.readFileSync(sc.sessionPath);
      const inSha = sha256(sBytes);

      const ops = [
        { op: "next --json", cliArgs: ["next", "--session", sc.sessionPath, "--json"], brMethod: "next", isJson: true },
        { op: "analyze --json", cliArgs: ["analyze", "--session", sc.sessionPath, "--json"], brMethod: "analyze", isJson: true },
        { op: "retest --json", cliArgs: ["retest", "--session", sc.sessionPath, "--json"], brMethod: "retest", isJson: true },
        { op: "analyze --markdown", cliArgs: ["analyze", "--session", sc.sessionPath, "--markdown"], brMethod: "markdown", isJson: false },
      ];

      for (const item of ops) {
        const cliRes = runCli(cliJs, item.cliArgs);
        const brRes = await browserCallRaw(browser, item.brMethod, sBytes);
        assertEqual(brRes.ok, true, `${sc.name} ${item.op} ok`);
        assertEqual(brRes.exitCode, cliRes.exitCode, `${sc.name} ${item.op} exit_code`);

        const cliNorm = normLf(cliRes.stdout);
        const brNorm = normLf(brRes.bytes);
        const rawEqual = Buffer.compare(cliNorm, brNorm) === 0;
        let structEqual = rawEqual;
        if (item.isJson) {
          structEqual = JSON.stringify(JSON.parse(cliNorm.toString("utf8"))) === JSON.stringify(JSON.parse(brNorm.toString("utf8")));
        }
        assertEqual(structEqual, true, `${sc.name} ${item.op} structured equality`);
        assertEqual(rawEqual, true, `${sc.name} ${item.op} raw byte equality`);

        rows.push({
          scenario: sc.name,
          op: item.op,
          inputSha: inSha.slice(0, 12),
          cliExit: cliRes.exitCode,
          brExit: brRes.exitCode,
          cliSha: sha256(cliNorm).slice(0, 12),
          brSha: sha256(brNorm).slice(0, 12),
          structEqual,
          rawEqual,
        });
        checks++;
      }

      // Seal parity (exact raw file bytes!)
      const cliSealOut = path.join(tmpDir, `cli_seal_${idx}.json`);
      const cliSealRes = runCli(cliJs, ["seal", "--session", sc.sessionPath, "--out", cliSealOut]);
      const cliSealBytes = fs.readFileSync(cliSealOut);
      const brSealRes = await browserCallRaw(browser, "seal", sBytes);
      assertEqual(brSealRes.ok, true, `${sc.name} seal ok`);
      assertEqual(brSealRes.exitCode, cliSealRes.exitCode, `${sc.name} seal exit_code`);
      const sealByteEq = Buffer.compare(cliSealBytes, brSealRes.bytes) === 0;
      assertEqual(sealByteEq, true, `${sc.name} seal raw byte equality`);
      rows.push({
        scenario: sc.name,
        op: "seal --out",
        inputSha: inSha.slice(0, 12),
        cliExit: cliSealRes.exitCode,
        brExit: brSealRes.exitCode,
        cliSha: sha256(cliSealBytes).slice(0, 12),
        brSha: sha256(brSealRes.bytes).slice(0, 12),
        structEqual: true,
        rawEqual: sealByteEq,
      });
      checks++;

      // Verify parity (without anchor and with anchor)
      if (sc.sealPath) {
        const mBytes = fs.readFileSync(sc.sealPath);
        for (const anchor of ["", sc.anchor]) {
          const label = anchor ? "verify --expected-sha256 --json" : "verify --json";
          const args = ["verify", "--session", sc.sessionPath, "--seal", sc.sealPath, "--json"];
          if (anchor) args.push("--expected-sha256", anchor);
          const cliVer = runCli(cliJs, args);
          const brVer = await browserCallRaw(browser, "verify", sBytes, mBytes, anchor);
          assertEqual(brVer.ok, true, `${sc.name} ${label} ok`);
          assertEqual(brVer.exitCode, cliVer.exitCode, `${sc.name} ${label} exit_code`);
          const cliNorm = normLf(cliVer.stdout);
          const brNorm = normLf(brVer.bytes);
          const eq = Buffer.compare(cliNorm, brNorm) === 0;
          assertEqual(eq, true, `${sc.name} ${label} raw byte equality`);
          rows.push({
            scenario: sc.name,
            op: label,
            inputSha: inSha.slice(0, 12),
            cliExit: cliVer.exitCode,
            brExit: brVer.exitCode,
            cliSha: sha256(cliNorm).slice(0, 12),
            brSha: sha256(brNorm).slice(0, 12),
            structEqual: eq,
            rawEqual: eq,
          });
          checks++;
        }
      }
    }

    // Bidirectional Interop A & B: Browser generates seal for Case A -> CLI verifies it!
    const caseASession = path.join(fixDir, "case_a_located.session");
    const caseABytes = fs.readFileSync(caseASession);
    const brCaseASeal = await browserCallRaw(browser, "seal", caseABytes);
    const brSealFile = path.join(tmpDir, "from_browser_case_a.seal.json");
    fs.writeFileSync(brSealFile, brCaseASeal.bytes);
    const cliVerifyBrowserSeal = runCli(cliJs, [
      "verify",
      "--session",
      caseASession,
      "--seal",
      brSealFile,
      "--expected-sha256",
      "83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090",
      "--json",
    ]);
    assertEqual(cliVerifyBrowserSeal.exitCode, 0, "Interop B: CLI verify browser-generated seal");
    const interopParsed = JSON.parse(cliVerifyBrowserSeal.stdout.toString("utf8"));
    assertEqual(interopParsed.status, "VERIFIED", "Interop B status");
    assertEqual(interopParsed.integrity.expected_anchor, "MATCH", "Interop B anchor");

    // Bidirectional Interop C: Browser analysis JSON & Markdown match CLI --out files byte-for-byte
    const caseBSession = path.join(fixDir, "case_b_conflict.session");
    const caseBBytes = fs.readFileSync(caseBSession);
    const cliAnaJsonFile = path.join(tmpDir, "cli_b_ana.json");
    const cliAnaMdFile = path.join(tmpDir, "cli_b_ana.md");
    assertEqual(runCli(cliJs, ["analyze", "--session", caseBSession, "--json", "--out", cliAnaJsonFile]).exitCode, 5, "Interop C cli json");
    assertEqual(runCli(cliJs, ["analyze", "--session", caseBSession, "--markdown", "--out", cliAnaMdFile]).exitCode, 5, "Interop C cli md");
    const brBAnaJson = await browserCallRaw(browser, "analyze", caseBBytes);
    const brBAnaMd = await browserCallRaw(browser, "markdown", caseBBytes);
    assertEqual(Buffer.compare(fs.readFileSync(cliAnaJsonFile), brBAnaJson.bytes), 0, "Interop C analysis JSON exact bytes");
    assertEqual(Buffer.compare(fs.readFileSync(cliAnaMdFile), brBAnaMd.bytes), 0, "Interop C analysis Markdown exact bytes");

    // CRLF vs LF separation: different raw_session_sha256, identical canonical seal_sha256
    const caseALfText = caseABytes.toString("utf8").replace(/\r\n/g, "\n");
    const caseALfBytes = Buffer.from(caseALfText, "utf8");
    const caseACrlfBytes = Buffer.from(caseALfText.replace(/\n/g, "\r\n"), "utf8");
    const caseACrlfPath = path.join(tmpDir, "case_a_crlf.session");
    fs.writeFileSync(caseACrlfPath, caseACrlfBytes);
    const brCrlfSeal = await browserCallRaw(browser, "seal", caseACrlfBytes);
    assertEqual(brCrlfSeal.ok, true, "CRLF seal ok");
    const crlfManifest = JSON.parse(brCrlfSeal.bytes.toString("utf8"));
    assertEqual(crlfManifest.digests.seal_sha256, "83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090", "CRLF canonical seal_sha256 preserved");
    if (crlfManifest.metadata.raw_session_sha256 === sha256(caseALfBytes)) {
      throw new Error("Expected CRLF raw_session_sha256 to differ from LF raw_session_sha256");
    }
    assertEqual(crlfManifest.metadata.raw_session_sha256, sha256(caseACrlfBytes), "CRLF raw_session_sha256 matches CRLF bytes");
    const cliCrlfSealPath = path.join(tmpDir, "cli_crlf.seal.json");
    assertEqual(runCli(cliJs, ["seal", "--session", caseACrlfPath, "--out", cliCrlfSealPath]).exitCode, 0, "CLI CRLF seal");
    assertEqual(Buffer.compare(fs.readFileSync(cliCrlfSealPath), brCrlfSeal.bytes), 0, "CRLF seal bytes match CLI");

    const finalStatus = await browser.evaluate("window.__FAULTTRAIL_BRIDGE__.getStatus()");
    console.log(`\nPARITY_SUMMARY: checks=${checks} failures=0 wasmCallCount=${finalStatus.wasmCallCount} memoryPages=${finalStatus.memoryPages}`);
    console.log("INTEROP_SUMMARY: CLI->Browser=PASS Browser->CLI=PASS ReportsByteExact=PASS CRLF_vs_LF=PASS");
    console.log("\nPARITY_TABLE_JSON_START");
    console.log(JSON.stringify(rows, null, 2));
    console.log("PARITY_TABLE_JSON_END");
  } finally {
    await browser.close();
    await server.close();
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
}

main().catch((err) => {
  console.error(`wasm_cli_parity failed: ${err && err.stack ? err.stack : err}`);
  process.exit(1);
});
