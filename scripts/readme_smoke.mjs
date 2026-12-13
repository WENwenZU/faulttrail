#!/usr/bin/env node
// Smoke test executing the documented README CLI workflow in an isolated
// temporary directory, asserting exact expected exit codes and outputs.
//
// Usage: node scripts/readme_smoke.mjs

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync, execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const repoRoot = path.resolve(__dirname, "..");

function assert(cond, msg) {
  if (!cond) throw new Error(`README smoke assertion failed: ${msg}`);
}

function runCli(cliJs, args) {
  const res = spawnSync(process.execPath, [cliJs, ...args], {
    cwd: repoRoot,
    encoding: "utf8",
  });
  return { exitCode: res.status ?? -1, stdout: res.stdout || "", stderr: res.stderr || "" };
}

function main() {
  const cliJs = path.join(repoRoot, "_build", "js", "debug", "build", "cmd", "faulttrail", "faulttrail.js");
  if (!fs.existsSync(cliJs)) {
    execFileSync("moon", ["build", "--target", "js"], { cwd: repoRoot, stdio: "inherit" });
  }

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "ft-readme-smoke-"));
  const results = [];
  const checkStep = (name, args, expectedExit, verifyFn) => {
    const r = runCli(cliJs, args);
    assert(r.exitCode === expectedExit, `${name}: expected exit ${expectedExit}, got ${r.exitCode} (stderr: ${r.stderr})`);
    if (verifyFn) verifyFn(r);
    results.push({ step: name, exitCode: r.exitCode, status: "PASS" });
  };

  try {
    // Help entrypoints
    checkStep("help", ["help"], 0, (r) => assert(r.stdout.includes("faulttrail verify") && r.stdout.includes("faulttrail analyze"), "help lists commands"));
    checkStep("--help", ["--help"], 0);
    checkStep("-h", ["-h"], 0);

    // README minimal reproducible example in isolated temp dir
    const seqPath = path.join(tmpDir, "seq.txt");
    const sessPath = path.join(tmpDir, "a.session");
    const sealPath = path.join(tmpDir, "a.seal.json");
    fs.writeFileSync(seqPath, "v0\nv1\nv2\n", "utf8");

    checkStep("start", ["start", "--sequence", seqPath, "--session", sessPath], 0);
    checkStep("record #0 v0 passed", ["record", "--session", sessPath, "--commit", "v0", "--probe", "passed"], 0);
    checkStep("record #1 v2 failed", ["record", "--session", sessPath, "--commit", "v2", "--probe", "failed"], 0);
    checkStep("record #2 v1 passed", ["record", "--session", sessPath, "--commit", "v1", "--probe", "passed"], 0);

    checkStep("next --json (Located v2)", ["next", "--session", sessPath, "--json"], 0, (r) => {
      const j = JSON.parse(r.stdout);
      assert(j.outcome === "located" && j.commit === "v2" && j.index === 2, "next locates v2");
    });

    const CASE_A_SHA = "83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090";
    checkStep("seal --out", ["seal", "--session", sessPath, "--out", sealPath], 0, (r) => {
      assert(r.stdout.includes(CASE_A_SHA), "seal prints canonical Case A SHA-256");
    });

    checkStep("verify --expected-sha256 --json (VERIFIED/MATCH)", [
      "verify",
      "--session",
      sessPath,
      "--seal",
      sealPath,
      "--expected-sha256",
      CASE_A_SHA,
      "--json",
    ], 0, (r) => {
      const j = JSON.parse(r.stdout);
      assert(j.status === "VERIFIED" && j.integrity.expected_anchor === "MATCH" && j.diff_count === 0, "verify VERIFIED/MATCH");
    });

    // Built-in conflict analysis & retest
    const caseBSess = path.join(repoRoot, "web", "fixtures", "case_b_conflict.session");
    checkStep("analyze case_b_conflict (exit 5)", ["analyze", "--session", caseBSess, "--json"], 5, (r) => {
      const j = JSON.parse(r.stdout);
      assert(j.conflicts.total_observation_pairs === 3, "case B 3 conflict pairs");
    });
    checkStep("retest case_b_conflict (exit 0)", ["retest", "--session", caseBSess, "--json"], 0, (r) => {
      const j = JSON.parse(r.stdout);
      assert(j.suggestions[0].priority === "P1" && j.suggestions[0].commit_id === "v1", "case B P1 v1");
    });

    // Tampered Case C verified against Case A seal & anchor
    const caseCSess = path.join(repoRoot, "web", "fixtures", "case_c_tampered.session");
    const caseASeal = path.join(repoRoot, "web", "fixtures", "case_a_located.seal.json");
    checkStep("verify case_c_tampered (exit 7)", [
      "verify",
      "--session",
      caseCSess,
      "--seal",
      caseASeal,
      "--expected-sha256",
      CASE_A_SHA,
      "--json",
    ], 7, (r) => {
      const j = JSON.parse(r.stdout);
      assert(
        j.status === "CHANGED_OR_MISMATCH" &&
          j.integrity.expected_anchor === "MATCH" &&
          j.replay.outcome_changed === true &&
          j.diff_count === 2,
        "case C CHANGED_OR_MISMATCH"
      );
    });

    console.log("README_SMOKE_PASS");
    console.log(JSON.stringify({ steps: results.length, passed: results.length, failed: 0, results }, null, 2));
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
}

main();
