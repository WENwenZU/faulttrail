#!/usr/bin/env node
// Smoke test executing the documented README CLI workflow twice consecutively
// in independent temporary directories outside the repository (including a path
// with spaces and Chinese characters), verifying exact expected exit codes,
// observation counts, canonical digests, and zero workspace pollution.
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

const CASE_A_SHA = "83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090";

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

function gitPorcelain() {
  const res = spawnSync("git", ["-C", repoRoot, "status", "--porcelain"], {
    encoding: "utf8",
  });
  if (res.status !== 0) return null;
  return res.stdout;
}

function verifyReadmeDocConsistency() {
  const readme = fs.readFileSync(path.join(repoRoot, "README.md"), "utf8");
  assert(!readme.includes("_tmp_demo"), "README.md must not hardcode _tmp_demo");
  assert(readme.includes('DEMO_DIR="$(mktemp -d)"'), "README.md must create an isolated temp dir via mktemp -d");
  assert(readme.includes('test "$rc" -eq 5'), "README.md must explicitly check exit 5 for analyze conflict");
  assert(readme.includes('test "$rc" -eq 7'), "README.md must explicitly check exit 7 for verify mismatch");
  assert(readme.includes('"$DEMO_DIR/a.session"'), "README.md must quote DEMO_DIR paths");
}

function runSingleDemoPass(cliJs, runIndex, dirPrefix) {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), dirPrefix));
  const steps = [];
  const checkStep = (name, args, expectedExit, verifyFn) => {
    const r = runCli(cliJs, args);
    assert(
      r.exitCode === expectedExit,
      `run#${runIndex} ${name}: expected exit ${expectedExit}, got ${r.exitCode} (stderr: ${r.stderr})`
    );
    if (verifyFn) verifyFn(r);
    steps.push({ step: name, exitCode: r.exitCode, status: "PASS" });
  };

  let locatedCommit = null;
  let totalObservations = null;
  let sealSha = null;

  try {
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
      locatedCommit = j.commit;
    });

    checkStep("analyze fresh session (0 conflicts, 3 obs)", ["analyze", "--session", sessPath, "--json"], 0, (r) => {
      const j = JSON.parse(r.stdout);
      assert(
        j.total_events === 3 && j.active_observations === 3,
        `expected total_events=3 & active_observations=3, got ${j.total_events}/${j.active_observations}`
      );
      totalObservations = j.active_observations;
    });

    checkStep("seal --out", ["seal", "--session", sessPath, "--out", sealPath], 0, (r) => {
      assert(r.stdout.includes(CASE_A_SHA), "seal prints canonical Case A SHA-256");
      const m = JSON.parse(fs.readFileSync(sealPath, "utf8"));
      sealSha = m.digests.seal_sha256;
      assert(sealSha === CASE_A_SHA, `expected seal_sha256 ${CASE_A_SHA}, got ${sealSha}`);
    });

    const before = fs.readFileSync(sessPath);
    const bad = "0".repeat(64);
    for (const [first, last] of [[bad, CASE_A_SHA], [CASE_A_SHA, bad], [CASE_A_SHA, CASE_A_SHA]]) {
      const r = runCli(cliJs, ["verify", "--session", sessPath, "--seal", sealPath,
        "--expected-sha256", first, "--expected-sha256", last, "--json"]);
      assert(r.exitCode === 2 && r.stdout === "" && r.stderr.includes("duplicate option: --expected-sha256"),
        "duplicate anchor must fail in either order before verification");
    }
    const missing = path.join(tmpDir, "not-created.session");
    const readError = runCli(cliJs, ["next", "--session", missing, "--json"]);
    assert(readError.exitCode === 1 && readError.stdout === "" && readError.stderr.includes("error:"),
      "JSON read errors go to stderr only");
    const duplicate = runCli(cliJs, ["retract", "--session", missing, "--session", sessPath, "--observation", "0"]);
    assert(duplicate.exitCode === 2 && duplicate.stdout === "" && duplicate.stderr.includes("duplicate option"),
      "an ambiguous session must not be modified");
    assert(before.equals(fs.readFileSync(sessPath)) && !fs.existsSync(missing), "no session changes");

    if (runIndex === 1) {
      const fullPath = path.join(tmpDir, "full.session");
      const header = fs.readFileSync(path.join(repoRoot, "web/fixtures/case_d_obs_budget.session"), "utf8")
        .replaceAll("\r\n", "\n").replace("limits 2 ", "limits 10000 ").replace("events 2", "events 10000")
        .split("\nend")[0];
      const events = Array.from({ length: 4999 }, (_, i) =>
        `record ${i + 2} 1 passed 1 0\nretract ${i + 2}`).join("\n");
      const full = header + "\n" + events + "\nend\n";
      fs.writeFileSync(fullPath, full);
      const next = runCli(cliJs, ["next", "--session", fullPath, "--json"]);
      assert(next.exitCode === 0 && JSON.parse(next.stdout).event_limit_reached, "exactly 10000 events readable");
      for (const args of [["record", "--commit", "v1", "--probe", "passed"], ["retract", "--observation", "0"]]) {
        const r = runCli(cliJs, [...args, "--session", fullPath]);
        assert(r.exitCode === 1 && r.stdout === "" && r.stderr.includes("event limit reached"),
          "full session returns a clear append error");
        assert(fs.readFileSync(fullPath, "utf8") === full, "full session preserved");
      }
    }

    checkStep(
      "verify --expected-sha256 --json (VERIFIED/MATCH)",
      ["verify", "--session", sessPath, "--seal", sealPath, "--expected-sha256", CASE_A_SHA, "--json"],
      0,
      (r) => {
        const j = JSON.parse(r.stdout);
        assert(j.status === "VERIFIED" && j.integrity.expected_anchor === "MATCH" && j.diff_count === 0, "verify VERIFIED/MATCH");
      }
    );

    const caseBSess = path.join(repoRoot, "web", "fixtures", "case_b_conflict.session");
    checkStep("analyze case_b_conflict (exit 5)", ["analyze", "--session", caseBSess, "--json"], 5, (r) => {
      const j = JSON.parse(r.stdout);
      assert(j.conflicts.total_observation_pairs === 3, "case B 3 conflict pairs");
    });
    checkStep("retest case_b_conflict (exit 0)", ["retest", "--session", caseBSess, "--json"], 0, (r) => {
      const j = JSON.parse(r.stdout);
      assert(j.suggestions[0].priority === "P1" && j.suggestions[0].commit_id === "v1", "case B P1 v1");
    });

    const caseCSess = path.join(repoRoot, "web", "fixtures", "case_c_tampered.session");
    const caseASeal = path.join(repoRoot, "web", "fixtures", "case_a_located.seal.json");
    checkStep(
      "verify case_c_tampered (exit 7)",
      ["verify", "--session", caseCSess, "--seal", caseASeal, "--expected-sha256", CASE_A_SHA, "--json"],
      7,
      (r) => {
        const j = JSON.parse(r.stdout);
        assert(
          j.status === "CHANGED_OR_MISMATCH" &&
            j.integrity.expected_anchor === "MATCH" &&
            j.replay.outcome_changed === true &&
            j.diff_count === 2,
          "case C CHANGED_OR_MISMATCH"
        );
      }
    );

    return {
      run: runIndex,
      locatedCommit,
      totalObservations,
      sealSha,
      analyzeConflictExit: 5,
      verifyTamperedExit: 7,
      stepsCount: steps.length,
    };
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
}

function main() {
  verifyReadmeDocConsistency();

  const cliJs = path.join(repoRoot, "_build", "js", "debug", "build", "cmd", "faulttrail", "faulttrail.js");
  if (!fs.existsSync(cliJs)) {
    execFileSync("moon", ["build", "--target", "js"], { cwd: repoRoot, stdio: "inherit" });
  }

  const statusBefore = gitPorcelain();

  // Help entrypoints
  for (const flag of ["help", "--help", "-h"]) {
    const r = runCli(cliJs, [flag]);
    assert(r.exitCode === 0, `${flag}: expected exit 0, got ${r.exitCode}`);
    if (flag === "help") {
      assert(r.stdout.includes("faulttrail verify") && r.stdout.includes("faulttrail analyze"), "help lists commands");
    }
  }

  // Run twice consecutively: Run 1 standard ASCII path, Run 2 path with spaces + Chinese chars
  const run1 = runSingleDemoPass(cliJs, 1, "ft-readme-smoke-run1-");
  const run2 = runSingleDemoPass(cliJs, 2, "ft-readme 演示 run2-");

  assert(run1.locatedCommit === "v2" && run2.locatedCommit === "v2", "both runs locate v2");
  assert(run1.totalObservations === 3 && run2.totalObservations === 3, "both runs have exactly 3 observations");
  assert(run1.sealSha === run2.sealSha && run1.sealSha === CASE_A_SHA, "both runs produce identical canonical seal_sha256");

  const statusAfter = gitPorcelain();
  if (statusBefore !== null && statusAfter !== null) {
    assert(statusBefore === statusAfter, `workspace modified by README smoke test: before=${statusBefore} after=${statusAfter}`);
  }

  console.log("README_SMOKE_PASS");
  console.log(
    JSON.stringify(
      {
        docConsistency: "PASS",
        workspaceUnchanged: statusBefore === statusAfter,
        runs: [run1, run2],
      },
      null,
      2
    )
  );
}

main();
