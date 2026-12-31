#!/usr/bin/env node
// End-to-end real Chrome regression suite for FaultTrail Phase 4B Workbench.
//
// Covers all 23 Phase 4B acceptance items (01..23), monitors uncaught
// exceptions / console errors / failed network resources, cross-checks live
// dynamic non-fixture sessions against the real Node.js CLI, and optionally
// captures the 3 official 1440x900 documentation screenshots.
//
// Usage:
//   node scripts/workbench_regression.mjs [--capture-screenshots]

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync, execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { createStaticServer } from "./serve_web.mjs";
import { launchBrowser } from "./cdp_helper.mjs";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const repoRoot = path.resolve(__dirname, "..");

function assert(cond, msg) {
  if (!cond) throw new Error(`Workbench assertion failed: ${msg}`);
}

class VerifyAssertionError extends Error {
  constructor(code, message) {
    super(`[${code}] ${message}`);
    this.name = "VerifyAssertionError";
    this.code = code;
  }
}

function assertVerifyField(cond, code, message) {
  if (!cond) throw new VerifyAssertionError(code, message);
}

function assertVerifyStateExact(actual, expected, label) {
  assertVerifyField(actual && actual.env && actual.env.ok === true, "VERIFY_ENVELOPE_NOT_OK", `${label}: verify envelope ok`);
  const env = actual.env;
  const res = env.result;
  assertVerifyField(
    env.exit_code === expected.exit_code,
    "VERIFY_EXIT_CODE_MISMATCH",
    `${label}: exit_code expected ${expected.exit_code}, got ${env.exit_code}`
  );
  assertVerifyField(
    res.status === expected.status,
    "VERIFY_STATUS_MISMATCH",
    `${label}: status expected ${expected.status}, got ${res.status}`
  );
  assertVerifyField(
    res.integrity.expected_anchor === expected.expected_anchor,
    "VERIFY_EXPECTED_ANCHOR_MISMATCH",
    `${label}: expected_anchor expected ${expected.expected_anchor}, got ${res.integrity.expected_anchor}`
  );
  assertVerifyField(
    res.replay.outcome_changed === expected.outcome_changed,
    "VERIFY_OUTCOME_CHANGED_MISMATCH",
    `${label}: outcome_changed expected ${expected.outcome_changed}, got ${res.replay.outcome_changed}`
  );
  assertVerifyField(
    res.diff_count === expected.diff_count,
    "VERIFY_DIFF_COUNT_MISMATCH",
    `${label}: diff_count expected ${expected.diff_count}, got ${res.diff_count}`
  );
  assertVerifyField(
    actual.bannerClass === expected.bannerClass,
    "VERIFY_BANNER_CLASS_MISMATCH",
    `${label}: UI banner class expected ${expected.bannerClass}, got ${actual.bannerClass}`
  );
  assertVerifyField(
    actual.bannerText.includes(`核验结论：${expected.status}（`),
    "VERIFY_BANNER_STATUS_TOKEN_MISMATCH",
    `${label}: UI banner status token '核验结论：${expected.status}（' missing in '${actual.bannerText}'`
  );
  assertVerifyField(
    actual.bannerText.includes(`外部摘要锚点：${expected.expected_anchor}（`),
    "VERIFY_BANNER_ANCHOR_TOKEN_MISMATCH",
    `${label}: UI banner anchor token '外部摘要锚点：${expected.expected_anchor}（' missing in '${actual.bannerText}'`
  );
}

function runVerifyAssertionNegativeSelfTests() {
  const mkFromExpected = (exp, overrides = {}) => {
    const status = overrides.status !== undefined ? overrides.status : exp.status;
    const anchor = overrides.expected_anchor !== undefined ? overrides.expected_anchor : exp.expected_anchor;
    const exitCode = overrides.exit_code !== undefined ? overrides.exit_code : exp.exit_code;
    const outcomeChanged = overrides.outcome_changed !== undefined ? overrides.outcome_changed : exp.outcome_changed;
    const diffCount = overrides.diff_count !== undefined ? overrides.diff_count : exp.diff_count;
    const bannerClass = overrides.bannerClass !== undefined ? overrides.bannerClass : exp.bannerClass;
    const bannerStatus = overrides.bannerStatus !== undefined ? overrides.bannerStatus : exp.status;
    const bannerAnchor = overrides.bannerAnchor !== undefined ? overrides.bannerAnchor : exp.expected_anchor;
    return {
      env: {
        ok: true,
        exit_code: exitCode,
        result: {
          status,
          integrity: { expected_anchor: anchor },
          replay: { outcome_changed: outcomeChanged },
          diff_count: diffCount,
        },
      },
      bannerClass,
      bannerText: `核验结论：${bannerStatus}（exit_code=${exitCode}） · 外部摘要锚点：${bannerAnchor}（来源=USER）`,
    };
  };

  const mustThrowCode = (fn, expectedCode, name) => {
    let caught = null;
    try {
      fn();
    } catch (e) {
      caught = e;
    }
    assert(caught !== null, `Negative self-test '${name}' did not throw`);
    assert(
      caught instanceof VerifyAssertionError && caught.code === expectedCode,
      `Negative self-test '${name}' expected VerifyAssertionError(${expectedCode}), got ${caught?.name}(${caught?.code}): ${caught?.message}`
    );
    return { case: name, expectedCode, actualCode: caught.code, rejected: true, reason: caught.message };
  };

  const expMatch = {
    status: "VERIFIED",
    expected_anchor: "MATCH",
    exit_code: 0,
    outcome_changed: false,
    diff_count: 0,
    bannerClass: "ok-box",
  };
  const expMismatch = {
    status: "CHANGED_OR_MISMATCH",
    expected_anchor: "MISMATCH",
    exit_code: 7,
    outcome_changed: null,
    diff_count: 1,
    bannerClass: "err-banner",
  };

  // Sanity: unmutated baseline passes
  assertVerifyStateExact(mkFromExpected(expMatch), expMatch, "baseline_match");
  assertVerifyStateExact(mkFromExpected(expMismatch), expMismatch, "baseline_mismatch");

  const results = [
    // 1-4: Single-variable structured expected_anchor mutations (all other fields identical to expected)
    mustThrowCode(
      () => assertVerifyStateExact(mkFromExpected(expMismatch, { expected_anchor: "MATCH" }), expMismatch, "sv_anchor_match_vs_mismatch"),
      "VERIFY_EXPECTED_ANCHOR_MISMATCH",
      "structured_anchor_MATCH_rejected_by_MISMATCH"
    ),
    mustThrowCode(
      () => assertVerifyStateExact(mkFromExpected(expMatch, { expected_anchor: "MISMATCH" }), expMatch, "sv_anchor_mismatch_vs_match"),
      "VERIFY_EXPECTED_ANCHOR_MISMATCH",
      "structured_anchor_MISMATCH_rejected_by_MATCH"
    ),
    mustThrowCode(
      () => assertVerifyStateExact(mkFromExpected(expMatch, { expected_anchor: "NOT_PROVIDED" }), expMatch, "sv_anchor_not_provided_vs_match"),
      "VERIFY_EXPECTED_ANCHOR_MISMATCH",
      "structured_anchor_NOT_PROVIDED_rejected_by_MATCH"
    ),
    mustThrowCode(
      () => assertVerifyStateExact(mkFromExpected(expMismatch, { expected_anchor: "NOT_PROVIDED" }), expMismatch, "sv_anchor_not_provided_vs_mismatch"),
      "VERIFY_EXPECTED_ANCHOR_MISMATCH",
      "structured_anchor_NOT_PROVIDED_rejected_by_MISMATCH"
    ),
    // 5-6: Single-variable visible banner anchor mutations (all structured fields & bannerClass identical)
    mustThrowCode(
      () => assertVerifyStateExact(mkFromExpected(expMatch, { bannerAnchor: "MISMATCH" }), expMatch, "sv_banner_anchor_mismatch_vs_match"),
      "VERIFY_BANNER_ANCHOR_TOKEN_MISMATCH",
      "banner_anchor_MISMATCH_rejected_by_MATCH"
    ),
    mustThrowCode(
      () => assertVerifyStateExact(mkFromExpected(expMismatch, { bannerAnchor: "MATCH" }), expMismatch, "sv_banner_anchor_match_vs_mismatch"),
      "VERIFY_BANNER_ANCHOR_TOKEN_MISMATCH",
      "banner_anchor_MATCH_rejected_by_MISMATCH"
    ),
    // 7: Single-variable bannerClass mutation (all structured fields & bannerText identical)
    mustThrowCode(
      () => assertVerifyStateExact(mkFromExpected(expMatch, { bannerClass: "err-banner" }), expMatch, "sv_banner_class_err_vs_ok"),
      "VERIFY_BANNER_CLASS_MISMATCH",
      "banner_class_err_rejected_by_ok_box"
    ),
  ];

  return {
    totalSingleVariableCases: results.length,
    allRejectedWithExpectedCode: results.every((r) => r.rejected && r.actualCode === r.expectedCode),
    cases: results,
  };
}

function runCli(cliJs, args) {
  const res = spawnSync(process.execPath, [cliJs, ...args], {
    cwd: repoRoot,
    encoding: "utf8",
  });
  return { exitCode: res.status ?? -1, stdout: res.stdout || "", stderr: res.stderr || "" };
}

function buildDynamicSessions(cliJs, tmpDir) {
  const mkSeq = (name, ids) => {
    const p = path.join(tmpDir, name);
    fs.writeFileSync(p, ids.join("\n") + "\n", "utf8");
    return p;
  };
  const mustOk = (args, label) => {
    const r = runCli(cliJs, args);
    assert(r.exitCode === 0, `CLI ${label} failed (${r.exitCode}): ${r.stderr || r.stdout}`);
  };

  // 1. Gap session: v0 Passed, v1..v2 unobserved, v3 Failed, v4 Passed, v5 Failed -> [1,3] gap
  const gapSeq = mkSeq("gap.seq", ["v0", "v1", "v2", "v3", "v4", "v5"]);
  const gapPath = path.join(tmpDir, "gap.session");
  mustOk(["start", "--sequence", gapSeq, "--session", gapPath], "gap start");
  mustOk(["record", "--session", gapPath, "--commit", "v0", "--probe", "passed"], "gap r0");
  mustOk(["record", "--session", gapPath, "--commit", "v3", "--probe", "failed"], "gap r1");
  mustOk(["record", "--session", gapPath, "--commit", "v4", "--probe", "passed"], "gap r2");
  mustOk(["record", "--session", gapPath, "--commit", "v5", "--probe", "failed"], "gap r3");

  // 2. Retracted + active session: v0 P, v1 F (retracted), v1 P (active), v2 F
  const retSeq = mkSeq("ret.seq", ["v0", "v1", "v2"]);
  const retPath = path.join(tmpDir, "ret.session");
  mustOk(["start", "--sequence", retSeq, "--session", retPath, "--attempt-limit", "3"], "ret start");
  mustOk(["record", "--session", retPath, "--commit", "v0", "--probe", "passed"], "ret r0");
  mustOk(["record", "--session", retPath, "--commit", "v1", "--probe", "failed"], "ret r1");
  mustOk(["retract", "--session", retPath, "--observation", "1"], "ret retract");
  mustOk(["record", "--session", retPath, "--commit", "v1", "--probe", "passed"], "ret r2");
  mustOk(["record", "--session", retPath, "--commit", "v2", "--probe", "failed"], "ret r3");

  // 3. Truncation session: 51 commits, 73 conflict pairs -> witnesses_truncated=true
  const ids51 = [];
  for (let i = 0; i <= 50; i++) ids51.push(`v${i}`);
  const trSeq = mkSeq("tr51.seq", ids51);
  const trPath = path.join(tmpDir, "tr51.session");
  mustOk(["start", "--sequence", trSeq, "--session", trPath], "tr51 start");
  for (let i = 0; i <= 7; i++) mustOk(["record", "--session", trPath, "--commit", `v${i}`, "--probe", "failed"], `tr f${i}`);
  for (let i = 8; i <= 15; i++) mustOk(["record", "--session", trPath, "--commit", `v${i}`, "--probe", "passed"], `tr p${i}`);
  mustOk(["record", "--session", trPath, "--commit", "v30", "--probe", "failed"], "tr f30");
  mustOk(["record", "--session", trPath, "--commit", "v50", "--probe", "passed"], "tr p50");

  // 4. Evidence changed WITHOUT outcome change (Case A + extra v0 Passed)
  const sameOutSeq = mkSeq("same_out.seq", ["v0", "v1", "v2"]);
  const sameOutPath = path.join(tmpDir, "same_out.session");
  mustOk(["start", "--sequence", sameOutSeq, "--session", sameOutPath], "same_out start");
  mustOk(["record", "--session", sameOutPath, "--commit", "v0", "--probe", "passed"], "so r0");
  mustOk(["record", "--session", sameOutPath, "--commit", "v2", "--probe", "failed"], "so r1");
  mustOk(["record", "--session", sameOutPath, "--commit", "v1", "--probe", "passed"], "so r2");
  mustOk(["record", "--session", sameOutPath, "--commit", "v0", "--probe", "passed"], "so r3");

  // 5. Special ASCII characters + long commit ID
  const longId = "commit_" + "0123456789abcdef".repeat(4);
  const spSeq = mkSeq("special.seq", ["v|1", "<b>x</b>", "`q`", "a\\b", longId]);
  const spPath = path.join(tmpDir, "special.session");
  mustOk(["start", "--sequence", spSeq, "--session", spPath], "sp start");
  mustOk(["record", "--session", spPath, "--commit", "v|1", "--probe", "passed"], "sp r0");
  mustOk(["record", "--session", spPath, "--commit", "<b>x</b>", "--probe", "failed"], "sp r1");
  mustOk(["record", "--session", spPath, "--commit", "<b>x</b>", "--probe", "passed"], "sp r2");
  mustOk(["record", "--session", spPath, "--commit", longId, "--probe", "failed"], "sp r3");

  return {
    gap: fs.readFileSync(gapPath),
    retracted: fs.readFileSync(retPath),
    truncated51: fs.readFileSync(trPath),
    sameOutcomeChanged: fs.readFileSync(sameOutPath),
    specialChars: fs.readFileSync(spPath),
    specialPath: spPath,
    longId,
  };
}

async function main() {
  const captureScreenshots = process.argv.includes("--capture-screenshots");
  const distDir = path.join(repoRoot, "web", "dist");
  if (!fs.existsSync(path.join(distDir, "faulttrail.wasm"))) {
    throw new Error("web/dist/faulttrail.wasm not found. Run 'node scripts/build_web.mjs' first.");
  }
  const cliJs = path.join(repoRoot, "_build", "js", "debug", "build", "cmd", "faulttrail", "faulttrail.js");
  if (!fs.existsSync(cliJs)) {
    execFileSync("moon", ["build", "--target", "js"], { cwd: repoRoot, stdio: "inherit" });
  }

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "ft-wb-"));
  const dyn = buildDynamicSessions(cliJs, tmpDir);

  // CLI ground-truth for item 23 (dynamic non-fixture special-chars session)
  const cliSpecialAna = JSON.parse(runCli(cliJs, ["analyze", "--session", dyn.specialPath, "--json"]).stdout);
  const cliSpecialNext = JSON.parse(runCli(cliJs, ["next", "--session", dyn.specialPath, "--json"]).stdout);

  const checks = {};
  let passed = 0;
  const mark = (key, detail = "PASS") => {
    checks[key] = detail;
    passed += 1;
  };

  // === Main root-path workbench session ===
  const server = await createStaticServer({ rootDir: distDir, basePath: "/", port: 0 });
  const browser = await launchBrowser();
  const exceptions = [];
  const consoleErrors = [];
  const failedResources = [];

  browser.on("Runtime.exceptionThrown", (p) => {
    exceptions.push(p.exceptionDetails?.text || "uncaught exception");
  });
  browser.on("Runtime.consoleAPICalled", (p) => {
    if (p.type === "error") consoleErrors.push(p.args.map((a) => a.value || a.description).join(" "));
  });
  browser.on("Network.responseReceived", (p) => {
    if (p.response.status >= 400) failedResources.push(`${p.response.status} ${p.response.url}`);
  });

  try {
    await browser.send("Emulation.setDeviceMetricsOverride", {
      width: 1440,
      height: 900,
      deviceScaleFactor: 1,
      mobile: false,
    });
    await browser.navigateAndWait(server.url);
    await browser.waitForCondition(
      `window.__FAULTTRAIL_BRIDGE__ && window.__FAULTTRAIL_BRIDGE__.getStatus().initialized === true && window.__FAULTTRAIL_UI_STATE__().activeFixtureId === "case_b_conflict"`
    );

    // 01. Normal startup, Wasm init, default case_b_conflict + synthetic demo banner
    const st01 = await browser.evaluate(`({
      wasm: window.__FAULTTRAIL_BRIDGE__.getStatus(),
      ui: window.__FAULTTRAIL_UI_STATE__(),
      demoVisible: document.getElementById("demo-banner").classList.contains("visible"),
      demoText: document.getElementById("demo-banner").textContent,
    })`);
    assert(st01.wasm.initialized && st01.wasm.wasmCallCount >= 4, "01: Wasm initialized & invoked");
    assert(st01.demoVisible && st01.demoText.includes("合成演示数据"), "01: synthetic demo banner visible");
    mark("01_startup_and_wasm_init", `wasmCallCount=${st01.wasm.wasmCallCount}`);

    // 05. Same-commit conflict dual-record highlighting + deduplicated unique witness cards (case_b_conflict) + Screenshot 1
    const st05 = await browser.evaluate(`(() => {
      const cards = Array.from(document.querySelectorAll("#pane-conflicts .witness-card"));
      const primaryCards = cards.filter(c => c.dataset.isPrimary === "true");
      const sameCards = cards.filter(c => c.dataset.witnessKind === "SAME_COMMIT_CONFLICT");
      const crossCards = cards.filter(c => c.dataset.witnessKind === "CROSS_COMMIT_INVERSION");
      const pairs = cards.map(c => c.dataset.failedObsId + ":" + c.dataset.passedObsId);
      const primaryBtn = document.querySelector('.witness-card[data-witness-key="primary"]');
      if (!primaryBtn) throw new Error("05: primary witness card missing");
      primaryBtn.click();
      const hlNodes = Array.from(document.querySelectorAll(".commit-node.is-highlighted")).map(n => n.dataset.commitId);
      const hlObs = Array.from(document.querySelectorAll(".obs-row.is-hl-obs")).map(n => Number(n.dataset.obsId));
      return { totalCards: cards.length, primaryCount: primaryCards.length, sameCount: sameCards.length, crossCount: crossCards.length, pairs, hlNodes, hlObs };
    })()`);
    assert(st05.totalCards === 3, `05: Case B must show exactly 3 unique witness cards (no duplicate primary), got ${st05.totalCards}`);
    assert(st05.primaryCount === 1 && st05.sameCount === 1 && st05.crossCount === 2, `05: expected 1 primary/same + 2 cross, got ${JSON.stringify(st05)}`);
    assert(st05.hlNodes.includes("v1"), "05: v1 highlighted on timeline");
    assert(st05.hlObs.includes(1) && st05.hlObs.includes(2) && st05.hlObs.length === 2, `05: dual obs #1 & #2 highlighted, got ${st05.hlObs}`);
    if (captureScreenshots) {
      await browser.screenshot(path.join(repoRoot, "docs", "screenshots", "investigation-conflict.png"));
    }
    mark("05_same_commit_dual_obs_highlight", `uniqueCards=${st05.totalCards} pairs=[${st05.pairs.join(",")}] hlObs=[${st05.hlObs.join(",")}]`);

    // 06. Cross-commit conflict linkage, normal commit click clears highlight, search jump clears highlight
    const st06 = await browser.evaluate(`(() => {
      const crossBtn = document.querySelector('.witness-card[data-witness-kind="CROSS_COMMIT_INVERSION"]');
      if (!crossBtn) throw new Error("06: cross witness card missing");
      crossBtn.click();
      const hlNodes = Array.from(document.querySelectorAll(".commit-node.is-highlighted")).map(n => n.dataset.commitId);
      const hlObs = Array.from(document.querySelectorAll(".obs-row.is-hl-obs")).map(n => Number(n.dataset.obsId));
      const witnessDivider = document.querySelector("#commit-inspector .sub-divider")?.textContent || "";
      // Clicking a normal commit node clears conflict highlight
      document.querySelector('.commit-node[data-commit-index="0"]').click();
      const afterCommitClick = document.querySelectorAll(".obs-row.is-hl-obs").length;
      const afterCommitDivider = document.querySelector("#commit-inspector .sub-divider");
      // Re-select cross witness, then search-jump to v4 -> must also clear highlight
      document.querySelector('.witness-card[data-witness-kind="CROSS_COMMIT_INVERSION"]').click();
      const search = document.getElementById("commit-search");
      search.value = "v4";
      document.getElementById("btn-commit-jump").click();
      const afterJump = document.querySelectorAll(".obs-row.is-hl-obs").length;
      const selectedAfterJump = window.__FAULTTRAIL_UI_STATE__().selectedCommitIndex;
      return { hlNodes, hlObs, witnessDivider, afterCommitClick, hasDividerAfterCommit: Boolean(afterCommitDivider), afterJump, selectedAfterJump };
    })()`);
    assert(st06.hlNodes.length === 2 && st06.hlObs.length === 2 && st06.witnessDivider.includes("关联冲突观察"), "06: cross-commit highlight & witness divider");
    assert(st06.afterCommitClick === 0 && !st06.hasDividerAfterCommit, "06: normal commit click cleared conflict highlight");
    assert(st06.afterJump === 0 && st06.selectedAfterJump === 4, "06: search jump cleared conflict highlight and selected v4");
    mark("06_cross_commit_linkage_and_clear");

    const jump = await browser.evaluate(`(() => {
      const input = document.getElementById("commit-search");
      const action = document.getElementById("btn-commit-jump");
      const run = (q) => {
        input.value = q;
        input.dispatchEvent(new Event("input", { bubbles: true }));
        const cleared = !document.getElementById("commit-search-status")?.textContent;
        action.click();
        return {
          index: window.__FAULTTRAIL_UI_STATE__().selectedCommitIndex,
          message: document.getElementById("commit-search-status")?.textContent || "",
          cleared,
        };
      };
      const ambiguous = run("v");
      const missing = run("unknown");
      const unique = run("3");
      const exact = run("v1");
      const blank = run(" ");
      return { ambiguous, missing, unique, exact, blank };
    })()`);
    assert(jump.ambiguous.index === 4 && jump.ambiguous.message.includes("5 个"), "ambiguous search must preserve v4 and explain the match count");
    assert(jump.missing.index === 4 && jump.missing.message.includes("未找到"), "missing ID must preserve the selection");
    assert(jump.unique.index === 3 && !jump.unique.message && jump.unique.cleared, "unique partial ID must select v3 and clear feedback");
    assert(jump.exact.index === 1 && !jump.exact.message, "exact ID must select v1");
    assert(jump.blank.index === 1 && jump.blank.message.includes("输入"), "empty search must prompt for an ID");

    // Helper inside browser to switch fixture and wait until loaded
    const loadFx = async (id) => {
      await browser.evaluate(`(() => {
        const sel = document.getElementById("fixture-select");
        sel.value = ${JSON.stringify(id)};
        sel.dispatchEvent(new Event("change", { bubbles: true }));
      })()`);
      await browser.waitForCondition(
        `!window.__FAULTTRAIL_UI_STATE__().fixturePending && window.__FAULTTRAIL_UI_STATE__().activeFixtureId === ${JSON.stringify(id)}`
      );
    };

    // 03 & 04. Switch all 7 fixtures + check case_a_located monotone localization & normal transition wording (NO conflict text!)
    await loadFx("case_a_located");
    assert(await browser.evaluate('document.getElementById("commit-search").value === "" && document.getElementById("commit-search-status").textContent === ""'), "new session clears the previous search and its feedback");
    mark("29_commit_search_requires_an_unambiguous_match");
    const st04 = await browser.evaluate(`(() => {
      const trChip = document.querySelector("#transitions-bar .tr-chip");
      if (trChip) trChip.click();
      const divider = document.querySelector("#commit-inspector .sub-divider")?.textContent || "";
      return {
        overview: document.getElementById("overview-grid").textContent,
        locatedNode: document.querySelector(".commit-node.is-located")?.dataset.commitId,
        retestText: document.getElementById("pane-retest").textContent,
        divider,
        source: window.__FAULTTRAIL_UI_STATE__().highlightSource,
      };
    })()`);
    assert(st04.locatedNode === "v2" && st04.overview.includes("已定位 v2"), "04: case_a_located shows Located v2");
    assert(st04.retestText.includes("当前无复测建议"), "04: empty retest state on monotone case A");
    assert(st04.source === "transition" && st04.divider.includes("区间另一端的观察记录") && !st04.divider.includes("冲突"), `04: Case A transition must NOT say conflict, got '${st04.divider}'`);
    mark("04_monotone_localization_case_a", `divider='${st04.divider}'`);

    // 07 & 10. case_e_non_monotone transitions [2,2],[4,4],[5,5] + unique 2 witnesses + recovery transition + retest linkage + Screenshot 2
    await loadFx("case_e_non_monotone");
    const rechecked = await browser.evaluate(`(() => {
      document.querySelector("#transitions-bar .tr-chip.tr-g2b").click();
      const before = window.__FAULTTRAIL_UI_STATE__().selectedCommitIndex;
      document.getElementById("btn-inspect").click();
      const selected = document.querySelector(".commit-node.is-selected.is-highlighted")?.dataset.commitId;
      const rows = Array.from(document.querySelectorAll("#commit-inspector .obs-row"), row => row.dataset.obsId);
      return { before, selected, rows };
    })()`);
    assert(rechecked.before === 2 && rechecked.selected === "v2" && rechecked.rows.length === 2 &&
      rechecked.rows.includes("1") && rechecked.rows.includes("2"),
      "07: inspecting the same session keeps the selected transition and its two observations together");
    const st07 = await browser.evaluate(`(() => {
      const uniqueWitnesses = document.querySelectorAll("#pane-conflicts .witness-card").length;
      const primaryWitnesses = document.querySelectorAll('#pane-conflicts .witness-card[data-is-primary="true"]').length;
      const trs = Array.from(document.querySelectorAll("#pane-transitions .tr-card")).map(c => c.dataset.spanLo + "," + c.dataset.spanHi);
      // Click recovery transition [4,4] -> must say 区间另一端的观察记录 (NOT conflict)
      const recChip = document.querySelector('#transitions-bar .tr-chip.tr-b2g');
      if (recChip) recChip.click();
      const trDivider = document.querySelector("#commit-inspector .sub-divider")?.textContent || "";
      // Click retest tab and first suggestion -> must say 复测建议关联的观察记录
      document.getElementById("tab-retest").click();
      const firstRetest = document.querySelector("#pane-retest .retest-card");
      if (firstRetest) firstRetest.click();
      const sugDivider = document.querySelector("#commit-inspector .sub-divider")?.textContent || "";
      return { uniqueWitnesses, primaryWitnesses, trs, trDivider, sugDivider, retestCount: document.querySelectorAll("#pane-retest .retest-card").length, hlCommits: window.__FAULTTRAIL_UI_STATE__().highlightedCommits };
    })()`);
    assert(st07.uniqueWitnesses === 2 && st07.primaryWitnesses === 1, `07: Case E must show 2 unique witnesses (1 primary), got ${st07.uniqueWitnesses}/${st07.primaryWitnesses}`);
    assert(
      st07.trs.includes("2,2") && st07.trs.includes("4,4") && st07.trs.includes("5,5"),
      `07: expected [2,2],[4,4],[5,5], got ${st07.trs}`
    );
    assert(st07.trDivider.includes("区间另一端的观察记录") && !st07.trDivider.includes("冲突"), `07: recovery transition divider='${st07.trDivider}'`);
    assert(st07.sugDivider.includes("复测建议关联的观察记录"), `10: suggestion divider='${st07.sugDivider}'`);
    assert(st07.retestCount > 0 && st07.hlCommits.length > 0, "10: retest suggestion click links to timeline");
    if (captureScreenshots) {
      await browser.screenshot(path.join(repoRoot, "docs", "screenshots", "retest-analysis.png"));
    }
    mark("07_non_monotone_case_e", `uniqueWitnesses=${st07.uniqueWitnesses} spans=[${st07.trs.join(" | ")}]`);
    mark("10_retest_priority_and_linkage", `suggestions=${st07.retestCount}`);

    // 11. case_d_retry_forbidden, case_d_step_budget (incomplete overview NOT green!), case_d_obs_budget
    await loadFx("case_d_retry_forbidden");
    const d1 = await browser.evaluate(`({ text: document.getElementById("pane-retest").textContent, auto: document.querySelector(".retest-card")?.dataset.autoTestable })`);
    assert(d1.text.includes("RETRY_FORBIDDEN_BY_OBSERVATION") && d1.text.includes("attempt_limit=3") && d1.auto === "false", "11: D1 retry forbidden & attempt_limit");

    await loadFx("case_d_step_budget");
    const d2 = await browser.evaluate(`(() => {
      const ovCards = Array.from(document.querySelectorAll("#overview-grid .ov-card"));
      const anaCard = ovCards[2];
      return {
        anaText: anaCard ? anaCard.textContent : "",
        anaClass: anaCard ? anaCard.className : "",
        retestText: document.getElementById("pane-retest").textContent,
        auto: document.querySelector(".retest-card")?.dataset.autoTestable,
      };
    })()`);
    assert(d2.anaText.includes("分析未完成") && d2.anaText.includes("步数预算耗尽") && d2.anaText.includes("已知观察与单调假设兼容"), `11: D2 overview incomplete text: ${d2.anaText}`);
    assert(!d2.anaClass.includes("tone-ok") && d2.anaClass.includes("tone-warn"), `11: D2 overview must be tone-warn (not tone-ok), got ${d2.anaClass}`);
    assert(d2.retestText.includes("ENGINE_STEP_BUDGET_EXHAUSTED") && d2.retestText.includes("max_steps=1") && d2.auto === "false", "11: D2 step budget & limits");

    await loadFx("case_d_obs_budget");
    const d3 = await browser.evaluate(`({ text: document.getElementById("pane-retest").textContent, auto: document.querySelector(".retest-card")?.dataset.autoTestable })`);
    assert(d3.text.includes("OBSERVATION_BUDGET_EXHAUSTED") && d3.text.includes("max_observations=2") && d3.auto === "false", "11: D3 obs budget & limits");
    assert(await browser.evaluate(`document.querySelector("#overview-grid").textContent.includes("无法追加记录")`), "W2: blocked next");
    mark("11_retry_forbidden_and_budgets", "D1/D2(incomplete=warn)/D3 PASS");

    // 13 & 15. Exact 6-case verification matrix (Case A & Case C x {correct, wrong, empty}) + Screenshot 3
    const negSelfTests = runVerifyAssertionNegativeSelfTests();
    const runVerifyWithAnchor = async (anchorValue) => {
      await browser.evaluate(`(() => {
        const inp = document.getElementById("input-expected-sha");
        if (${JSON.stringify(anchorValue)} !== null) {
          inp.value = ${JSON.stringify(anchorValue)};
          inp.dispatchEvent(new Event("input", { bubbles: true }));
        }
        document.getElementById("btn-verify").click();
      })()`);
      return await browser.evaluate(`(() => {
        const env = JSON.parse(document.getElementById("raw-output").textContent);
        const banner = document.querySelector("#pane-seal > div");
        return {
          env,
          bannerClass: banner ? banner.className : "",
          bannerText: banner ? banner.textContent : "",
          paneText: document.getElementById("pane-seal").textContent,
        };
      })()`);
    };

    const verifyMatrix = [];
    const CASE_A_ANCHOR = "83265656253c102ae7932a9bcf3a6ffef7d1ec1f654746c921e0a780940bf090";
    const WRONG_ANCHOR = "0".repeat(64);

    // Case C (Tampered) #4: correct original anchor -> CHANGED_OR_MISMATCH, MATCH, exit 7, outcome_changed=true, diff_count=2
    await loadFx("case_c_tampered");
    const m4 = await runVerifyWithAnchor(null); // uses Case C demo anchor (= Case A original anchor)
    assertVerifyStateExact(
      m4,
      { status: "CHANGED_OR_MISMATCH", expected_anchor: "MATCH", exit_code: 7, outcome_changed: true, diff_count: 2, bannerClass: "err-banner" },
      "matrix_4_case_c_correct_anchor"
    );
    assert(
      m4.paneText.includes("EVENT_MODIFIED") &&
        m4.paneText.includes("OUTCOME_CHANGED") &&
        m4.paneText.includes("obs #2") &&
        m4.paneText.includes("passed → failed") &&
        !m4.paneText.includes("undefined") &&
        m4.paneText.includes("v2") &&
        m4.paneText.includes("v1"),
      "13: case_c_tampered comparison complete (no undefined)"
    );
    if (captureScreenshots) {
      await browser.screenshot(path.join(repoRoot, "docs", "screenshots", "seal-comparison.png"));
    }
    verifyMatrix.push({ id: 4, case: "Case C", anchor: "correct", status: m4.env.result.status, expected_anchor: m4.env.result.integrity.expected_anchor, exit_code: m4.env.exit_code, outcome_changed: m4.env.result.replay.outcome_changed, diff_count: m4.env.result.diff_count, bannerClass: m4.bannerClass });

    // Case C #5: wrong anchor -> CHANGED_OR_MISMATCH, MISMATCH, exit 7, outcome_changed=null, diff_count=2
    const m5 = await runVerifyWithAnchor(WRONG_ANCHOR);
    assertVerifyStateExact(
      m5,
      { status: "CHANGED_OR_MISMATCH", expected_anchor: "MISMATCH", exit_code: 7, outcome_changed: null, diff_count: 2, bannerClass: "err-banner" },
      "matrix_5_case_c_wrong_anchor"
    );
    verifyMatrix.push({ id: 5, case: "Case C", anchor: "wrong", status: m5.env.result.status, expected_anchor: m5.env.result.integrity.expected_anchor, exit_code: m5.env.exit_code, outcome_changed: m5.env.result.replay.outcome_changed, diff_count: m5.env.result.diff_count, bannerClass: m5.bannerClass });

    // Case C #6: empty anchor -> CHANGED_OR_MISMATCH, NOT_PROVIDED, exit 7, outcome_changed=true, diff_count=2
    const m6 = await runVerifyWithAnchor("");
    assertVerifyStateExact(
      m6,
      { status: "CHANGED_OR_MISMATCH", expected_anchor: "NOT_PROVIDED", exit_code: 7, outcome_changed: true, diff_count: 2, bannerClass: "err-banner" },
      "matrix_6_case_c_empty_anchor"
    );
    verifyMatrix.push({ id: 6, case: "Case C", anchor: "empty", status: m6.env.result.status, expected_anchor: m6.env.result.integrity.expected_anchor, exit_code: m6.env.exit_code, outcome_changed: m6.env.result.replay.outcome_changed, diff_count: m6.env.result.diff_count, bannerClass: m6.bannerClass });

    // Case A (Normal) #1: correct anchor -> VERIFIED, MATCH, exit 0, outcome_changed=false, diff_count=0, ok-box
    await loadFx("case_a_located");
    const m1 = await runVerifyWithAnchor(CASE_A_ANCHOR);
    assertVerifyStateExact(
      m1,
      { status: "VERIFIED", expected_anchor: "MATCH", exit_code: 0, outcome_changed: false, diff_count: 0, bannerClass: "ok-box" },
      "matrix_1_case_a_correct_anchor"
    );
    verifyMatrix.unshift({ id: 1, case: "Case A", anchor: "correct", status: m1.env.result.status, expected_anchor: m1.env.result.integrity.expected_anchor, exit_code: m1.env.exit_code, outcome_changed: m1.env.result.replay.outcome_changed, diff_count: m1.env.result.diff_count, bannerClass: m1.bannerClass });

    // Case A #2: wrong anchor -> CHANGED_OR_MISMATCH, MISMATCH, exit 7, outcome_changed=null, diff_count=1, err-banner
    const m2 = await runVerifyWithAnchor(WRONG_ANCHOR);
    assertVerifyStateExact(
      m2,
      { status: "CHANGED_OR_MISMATCH", expected_anchor: "MISMATCH", exit_code: 7, outcome_changed: null, diff_count: 1, bannerClass: "err-banner" },
      "matrix_2_case_a_wrong_anchor"
    );
    verifyMatrix.splice(1, 0, { id: 2, case: "Case A", anchor: "wrong", status: m2.env.result.status, expected_anchor: m2.env.result.integrity.expected_anchor, exit_code: m2.env.exit_code, outcome_changed: m2.env.result.replay.outcome_changed, diff_count: m2.env.result.diff_count, bannerClass: m2.bannerClass });

    // Case A #3: empty anchor -> VERIFIED, NOT_PROVIDED, exit 0, outcome_changed=false, diff_count=0, warn-banner (NOT green!)
    const m3 = await runVerifyWithAnchor("");
    assertVerifyStateExact(
      m3,
      { status: "VERIFIED", expected_anchor: "NOT_PROVIDED", exit_code: 0, outcome_changed: false, diff_count: 0, bannerClass: "warn-banner" },
      "matrix_3_case_a_empty_anchor"
    );
    verifyMatrix.splice(2, 0, { id: 3, case: "Case A", anchor: "empty", status: m3.env.result.status, expected_anchor: m3.env.result.integrity.expected_anchor, exit_code: m3.env.exit_code, outcome_changed: m3.env.result.replay.outcome_changed, diff_count: m3.env.result.diff_count, bannerClass: m3.bannerClass });

    mark("03_all_7_fixtures_switched");
    mark("13_tampered_v2_to_v1_comparison");
    mark("15_anchor_6_case_matrix_and_negative_self_tests", { negativeSelfTests: negSelfTests, matrix: verifyMatrix });

    // Helper to inject a local file into file-session or file-manifest
    const pickLocal = async (inputId, name, buf) => {
      const b64 = buf.toString("base64");
      await browser.evaluate(`(() => {
        const bin = atob(${JSON.stringify(b64)});
        const u = new Uint8Array(bin.length);
        for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i);
        const inp = document.getElementById(${JSON.stringify(inputId)});
        const dt = new DataTransfer();
        dt.items.add(new File([u], ${JSON.stringify(name)}));
        inp.files = dt.files;
        inp.dispatchEvent(new Event("change", { bubbles: true }));
      })()`);
      if (inputId === "file-session") {
        await browser.waitForCondition(`!window.__FAULTTRAIL_UI_STATE__().sessionPending && window.__FAULTTRAIL_UI_STATE__().sessionName === ${JSON.stringify(name)}`);
      } else {
        await browser.waitForCondition(`!window.__FAULTTRAIL_UI_STATE__().manifestPending && window.__FAULTTRAIL_UI_STATE__().manifestName === ${JSON.stringify(name)}`);
      }
    };

    const fixtureBytes = name => fs.readFileSync(path.join(repoRoot, "web", "fixtures", name));
    const budget = fixtureBytes("case_d_obs_budget.session").toString();
    const click = id => browser.evaluate(`document.getElementById("${id}").click()`);
    const checkTopSuggestion = async (label, eligible) => {
      await click("btn-retest");
      const top = await browser.evaluate(`(() => {
        const card = document.querySelector("#pane-retest .retest-card");
        const summary = [...document.querySelectorAll("#summary-grid .kv-item")]
          .find(item => item.querySelector(".kv-label").textContent === "Top Suggestion");
        return {
          detail: card?.querySelector(".wc-head")?.textContent,
          local: card?.dataset.autoTestable,
          summary: summary?.querySelector(".kv-value")?.textContent
        };
      })()`);
      assert(top.local === String(eligible) && top.detail?.includes(label),
        "retest control: " + JSON.stringify(top));
      assert(top.summary?.includes(label) && !top.summary.includes("auto=true"),
        "retest summary must match the decision on the card: " + JSON.stringify(top));
    };
    const uiState = () => browser.evaluate("window.__FAULTTRAIL_UI_STATE__()");
    for (const limit of [3, 4]) {
      const text = budget.replace("limits 2 ", `limits ${limit} `).replace("events 2", "events 4")
        .replace("\nend", "\nrecord 2 1 passed 1 0\nretract 2\nend");
      const file = path.join(tmpDir, `limit-${limit}.session`);
      fs.writeFileSync(file, text);
      const next = runCli(cliJs, ["next", "--session", file]);
      assert(next.exitCode === 0 && next.stdout.includes("cannot record") === (limit === 3), "W2: CLI after retraction");
      await pickLocal("file-session", path.basename(file), Buffer.from(text));
      await click("btn-next");
      assert(await browser.evaluate(`document.querySelector("#overview-grid").textContent.includes("无法追加记录")`) === (limit === 3), "W2: UI after retraction");
    }
    const atRevisionLimit = budget.replace("limits 2 ", "limits 3 ").replace("revision 3", "revision 1000000000");
    const revisionFile = path.join(tmpDir, "revision.session");
    fs.writeFileSync(revisionFile, atRevisionLimit);
    const atCap = runCli(cliJs, ["next", "--session", revisionFile, "--json"]);
    const capResult = JSON.parse(atCap.stdout);
    assert(atCap.exitCode === 0 && capResult.revision_limit_reached &&
      capResult.can_record === false && !capResult.observation_budget_exhausted, "revision cap is distinct from observation budget");
    await pickLocal("file-session", "revision.session", Buffer.from(atRevisionLimit));
    await click("btn-next");
    assert(await browser.evaluate(`document.querySelector("#overview-grid").textContent.includes("修订号已达上限") &&
      !document.querySelector("#pane-retest").textContent.includes("符合继续测试条件")`), "revision cap blocks continued testing");
    await checkTopSuggestion("无法追加记录", true);
    await pickLocal("file-session", "available.session", Buffer.from(budget.replace("limits 2 ", "limits 3 ")));
    await checkTopSuggestion("符合继续测试条件", true);
    await pickLocal("file-session", "exhausted.session", Buffer.from(budget));
    await checkTopSuggestion("无法追加记录", false);
    mark("42_retest_summary_matches_session_limits");
    // A stopped or blocked engine does not erase a separate file limit.
    const steps = fixtureBytes("case_d_step_budget.session").toString();
    const retry = fixtureBytes("case_d_retry_forbidden.session").toString();
    const capRevision = data => data.replace(/^revision \d+$/m, "revision 1000000000");
    const events = [];
    for (let i = 2; i < 5001; i++) {
      events.push("record " + i + " 1 timed-out 1 1", "retract " + i);
    }
    const atEvents = steps.replace("limits 10000 1", "limits 5002 1")
      .replace("events 2", "events 10000").replace("\nend", "\n" + events.join("\n") + "\nend");
    for (const [name, data, reason] of [
      ["step-revision", capRevision(steps), "修订号已达上限"],
      ["retry-revision", capRevision(retry), "修订号已达上限"],
      ["step-events", atEvents, "事件数已达上限"],
      ["step-observations", steps.replace("limits 10000 1", "limits 2 1"), "观察预算已耗尽"],
    ]) {
      await pickLocal("file-session", name + ".session", Buffer.from(data));
      await checkTopSuggestion("无法追加记录", false);
      const why = await browser.evaluate(`["summary-grid","pane-retest"].map(id => document.getElementById(id).textContent)`);
      assert(why.every(text => text.includes(reason)), name + ": missing append limit");
      await click("btn-next");
      const nextSummary = await browser.evaluate('document.getElementById("summary-grid").textContent');
      assert(nextSummary.includes(reason), name + ": Next dropped the session-level limit");
    }
    await pickLocal("file-session", "conflict-cap.session", Buffer.from(capRevision(fixtureBytes("case_b_conflict.session").toString())));
    await click("btn-retest");
    assert(await browser.evaluate(`["summary-grid","pane-retest"].every(id => {
      const text = document.getElementById(id).textContent;
      return text.includes("先人工处理冲突") && text.includes("修订号已达上限");
    })`), "44: conflict stays primary but must not hide the file limit");
    await pickLocal("file-session", "step-only.session", Buffer.from(steps));
    await checkTopSuggestion("仅人工复核 / 受限", false);
    assert(!await browser.evaluate('document.querySelector("#pane-retest").textContent.includes("无法追加记录")'),
      "44: no stale file limits");
    mark("44_retest_combinations_and_clear");
    const longSeq = path.join(tmpDir, "long.seq");
    const longFile = path.join(tmpDir, "long.session");
    fs.writeFileSync(longSeq, "x".repeat(66000) + "\ny\n");
    assert(runCli(cliJs, ["start", "--sequence", longSeq, "--session", longFile]).exitCode === 0, "W3: long sequence");
    const records = Array.from({ length: 128 }, (_, i) => `record ${i} 0 passed ${i + 1} 0`);
    const large = fs.readFileSync(longFile, "utf8").replace("events 0", ["events 128", ...records].join("\n"));
    await pickLocal("file-session", "long.session", Buffer.from(large));
    await click("btn-seal");
    assert(await browser.evaluate(`document.querySelector("#dl-seal").disabled && document.body.textContent.includes("MANIFEST_TOO_LARGE")`), "W3: oversized download blocked");
    assert(await browser.evaluate(`!document.querySelector("#dl-session").disabled &&
      document.querySelector("#commit-inspector").textContent.includes("MANIFEST_TOO_LARGE") &&
      !document.querySelector("#commit-inspector").textContent.includes("尚无观察记录")`), "valid session retained when the event preview is unavailable");
    await loadFx("case_a_located");
    await pickLocal("file-session", "local.session", Buffer.from(budget.replace("limits 2 ", "limits 3 ")));
    await click("btn-run-all");
    const local = await uiState();
    assert(local.manifestSource === "NONE" && !local.manifestBytesLen && !local.hasVerifyCache && local.anchorSource === "NONE", "W7: run all drops demo");
    assert(await browser.evaluate(`document.querySelector("#overview-grid").textContent.includes("待观察") && document.querySelector("#pane-retest").textContent.includes("符合继续测试条件")`), "W2/W4: actionable when capacity remains");
    await click("btn-verify");
    assert(await browser.evaluate(`document.querySelector("#error-box").textContent.includes("NO_MANIFEST")`), "W7: single verify without manifest");
    await loadFx("case_a_located");
    await click("btn-verify");
    const demo = await uiState();
    assert(demo.manifestSource === "DEMO" && demo.anchorSource === "DEMO" && demo.verifyFresh, "W7: demo restored");
    await pickLocal("file-manifest", "case_a_located.seal.json", fixtureBytes("case_a_located.seal.json"));
    const mixed = await uiState();
    assert(mixed.activeFixtureId === "case_a_located" && mixed.manifestSource === "USER" &&
      mixed.anchorSource === "NONE" && !mixed.verifyFresh, "manifest-only switch retains demo session identity");
    assert(await browser.evaluate(`document.getElementById("demo-banner").classList.contains("visible") &&
      document.getElementById("overview-grid").textContent.includes("合成演示样例")`), "demo label stays visible");
    await pickLocal("file-session", "a.session", fixtureBytes("case_a_located.session"));
    await click("btn-run-all");
    const user = await uiState();
    assert(user.manifestSource === "USER" && user.verifyFresh && user.anchorSource === "NONE", "W7: same-name user manifest retained");

    // Use the native file input. Dispatching change ourselves would hide a
    // browser suppressing it when the user chooses the same path twice.
    const pickDisk = async (slot, fixture) => {
      const name = slot === "session" ? "repeat.session" : "repeat.seal.json";
      const file = path.join(tmpDir, name);
      fs.writeFileSync(file, fixtureBytes(fixture));
      const { root } = await browser.send("DOM.getDocument");
      const { nodeId } = await browser.send("DOM.querySelector", {
        nodeId: root.nodeId, selector: "#file-" + slot,
      });
      await browser.send("DOM.setFileInputFiles", { nodeId, files: [file] });
      await browser.waitForCondition(`!window.__FAULTTRAIL_UI_STATE__().${slot}Pending`);
      const state = await uiState();
      assert(!state.hasVerifyCache && !state.verifyFresh &&
        await browser.evaluate('document.getElementById("dl-verify-json").disabled'),
        "29: selecting " + slot + " invalidates the previous verification");
      assert(state[slot + "Name"] === name && await browser.evaluate(
        `document.getElementById("${slot}-file-status").textContent.includes("${name}")`),
        "29: loaded " + slot + " remains identifiable");
    };
    await pickDisk("session", "case_a_located.session");
    await pickDisk("manifest", "case_a_located.seal.json");
    assert((await runVerifyWithAnchor(CASE_A_ANCHOR)).env.result.status === "VERIFIED", "29: baseline");
    await pickDisk("session", "case_c_tampered.session");
    const newSession = (await runVerifyWithAnchor(null)).env;
    assert(newSession.exit_code === 7 && newSession.result.status === "CHANGED_OR_MISMATCH" &&
      newSession.result.integrity.expected_anchor === "MATCH", "29: read changed session at same path");
    await pickDisk("session", "case_a_located.session");
    assert((await runVerifyWithAnchor(null)).env.result.status === "VERIFIED", "29: restored session");
    await pickDisk("manifest", "case_b_conflict.seal.json");
    const newManifest = (await runVerifyWithAnchor(null)).env;
    assert(newManifest.exit_code === 7 && newManifest.result.status === "CHANGED_OR_MISMATCH" &&
      newManifest.result.integrity.expected_anchor === "MISMATCH", "29: read changed manifest at same path");
    await pickDisk("manifest", "case_a_located.seal.json");
    const restored = await uiState();
    assert(restored.anchorSource === "USER" && restored.manifestSource === "USER" &&
      (await runVerifyWithAnchor(null)).env.result.status === "VERIFIED", "29: restored manifest and manual anchor");
    mark("30_reselect_local_files_at_same_path");

    // Anchor edits invalidate an obsolete validation alert, never another diagnostic.
    const editAnchor = async text => {
      await browser.evaluate('document.getElementById("input-expected-sha").select()');
      await browser.send("Input.insertText", { text });
    };
    const alertText = () => browser.evaluate('document.querySelector("#error-box.visible")?.textContent || ""');
    for (const invalid of ["bad", "a".repeat(1025)]) {
      const rejected = (await runVerifyWithAnchor(invalid)).env;
      assert(rejected.exit_code === 2 && rejected.error.code === "INVALID_EXPECTED_SHA256" &&
        (await alertText()).includes("INVALID_EXPECTED_SHA256"), "37: invalid anchor is reported");
      await editAnchor(CASE_A_ANCHOR);
      const edited = await uiState();
      assert(!await alertText(), "37: stale anchor error after correction");
      assert(!edited.hasVerifyCache && !edited.verifyFresh && await browser.evaluate(
        'document.getElementById("dl-verify-json").disabled && document.getElementById("summary-grid").textContent.includes("STALE_OR_PENDING")'),
        "37: editing does not restore a verification");
      assert((await runVerifyWithAnchor(null)).env.result.status === "VERIFIED" &&
        (await uiState()).verifyFresh && !await alertText(), "37: explicit verification restores the report");
    }
    mark("37_anchor_error_expires_on_edit");

    // Compare the two sides of a real reorder without borrowing a missing observation ID.
    const swapped = fixtureBytes("case_a_located.session").toString()
      .replace("record 0 0 passed 1 0\nrecord 1 2 failed 1 0", "record 0 2 failed 1 0\nrecord 1 0 passed 1 0");
    await pickLocal("file-session", "swap.session", Buffer.from(swapped));
    const swapReport = (await runVerifyWithAnchor(CASE_A_ANCHOR)).env.result;
    const swapRow = swapReport.diffs[0];
    const sides = await browser.evaluate(`Array.from(document.querySelector(".diff-table tbody tr").cells, c => c.textContent)`);
    assert(swapRow.kind === "EVENT_REORDERED" && swapRow.baseline_obs_id === null &&
      swapRow.baseline_event_pos === 1 && swapRow.current_obs_id === 0 && swapRow.current_event_pos === 0 &&
      sides[2] === "ev 1" && sides[3] === "obs #0 · ev 0 · 提交 v2 (#2)", "38: keep event and observation on the same side");
    const columns = await browser.evaluate(`Array.from(document.querySelectorAll("#pane-seal .compare-col"), c => c.textContent)`);
    assert(columns[0].includes("recomputed_seal_sha256") && columns[0].includes(swapReport.integrity.recomputed_seal_sha256) &&
      !columns[1].includes("recomputed_seal_sha256") && !columns[1].includes(CASE_A_ANCHOR), "38: recomputation belongs to the baseline");
    mark("38_separate_diff_sides_and_baseline_digest");

    // A complete 256-entry report and a truncated one have the same length.
    const diffSeq = path.join(tmpDir, "diff.seq");
    const emptyPath = path.join(tmpDir, "empty-diff.session");
    const indices = Array.from({ length: 256 }, (_, i) => i);
    fs.writeFileSync(diffSeq, indices.map(i => "q" + i).join("\n") + "\n");
    assert(runCli(cliJs, ["start", "--sequence", diffSeq, "--session", emptyPath]).exitCode === 0, "39: empty session");
    const diffSession = ids => {
      const events = ids.map((idx, i) => `record ${i} ${idx} passed 1 0`);
      events.push("retract 0");
      return fs.readFileSync(emptyPath, "utf8").replace("revision 1", "revision " + (events.length + 1))
        .replace("events 0", "events " + events.length + "\n" + events.join("\n"));
    };
    for (const [n, count, truncated] of [[128, 1, true], [255, 256, false], [256, 256, true]]) {
      const ids = indices.slice(0, n);
      const current = n === 128 ? [128, ...ids] : [...ids.slice(1), 0];
      const base = path.join(tmpDir, "base-" + n + ".session");
      const manifest = base + ".json";
      fs.writeFileSync(base, diffSession(ids));
      assert(runCli(cliJs, ["seal", "--session", base, "--out", manifest]).exitCode === 0, "39: baseline seal");
      const bytes = fs.readFileSync(manifest);
      await pickLocal("file-session", "rotated.session", Buffer.from(diffSession(current)));
      await pickLocal("file-manifest", "base.json", bytes);
      const { env, bannerText } = await runVerifyWithAnchor(JSON.parse(bytes).digests.seal_sha256);
      assert(env.exit_code === (truncated ? 8 : 7) && env.result.diff_count === count &&
        env.result.diff_truncated === truncated, "39: expected comparison boundary " + n);
      const labels = await browser.evaluate(`["overview-grid", "summary-grid"].map(id => document.getElementById(id).textContent)`);
      const expected = truncated ? `已返回 ${count} 项，差异未列全` : `差异 ${count} 项`;
      assert([...labels, bannerText].every(t => t.includes(expected) && t.includes("差异未列全") === truncated) &&
        bannerText.includes("撤回对象") === truncated, "39: show truncation on every surface " + n);
    }
    mark("39_visible_diff_truncation");


    await click("btn-reset");
    await loadFx("case_a_located");

    // 08. Non-singleton evidence gap [1, 3]
    await pickLocal("file-session", "gap.session", dyn.gap);
    assert(await browser.evaluate(`document.querySelector('#pane-retest [data-auto-testable="true"]')?.textContent.includes("先人工处理冲突")`), "W4: conflict takes precedence over local eligibility");
    await checkTopSuggestion("先人工处理冲突", false);
    const st08 = await browser.evaluate(`document.getElementById("pane-transitions").textContent`);
    assert(st08.includes("[1, 3]") && st08.includes("存在中间证据缺口"), "08: non-singleton gap [1, 3] rendered");
    mark("08_evidence_gap_non_singleton");

    // 09. Retracted + active observation displayed together
    await pickLocal("file-session", "ret.session", dyn.retracted);
    const st09 = await browser.evaluate(`(() => {
      document.querySelector('.commit-node[data-commit-index="1"]').click();
      return {
        badge: document.querySelector('.commit-node[data-commit-index="1"] .cn-retract-badge')?.textContent || "",
        retractedRows: document.querySelectorAll(".obs-row.is-retracted").length,
        totalRows: document.querySelectorAll(".obs-row").length,
      };
    })()`);
    assert(st09.badge.includes("已撤回 1") && st09.retractedRows === 1 && st09.totalRows === 2, "09: retracted + active shown together");
    mark("09_retracted_and_active_observations");

    // 12. Truncation warning banner (51-commit 73-pair session)
    await pickLocal("file-session", "tr51.session", dyn.truncated51);
    const st12 = await browser.evaluate(`document.getElementById("pane-conflicts").textContent`);
    assert(st12.includes("witnesses_truncated=true"), "12: truncation banner visible");
    mark("12_truncation_banner_shown");

    // 14. Evidence changed WITHOUT outcome change
    const caseASealBuf = fs.readFileSync(path.join(repoRoot, "web", "fixtures", "case_a_located.seal.json"));
    await pickLocal("file-session", "same_out.session", dyn.sameOutcomeChanged);
    await pickLocal("file-manifest", "case_a.seal.json", caseASealBuf);
    await browser.evaluate(`document.getElementById("btn-verify").click()`);
    const st14 = await browser.evaluate(`document.getElementById("pane-seal").textContent`);
    assert(st14.includes("CHANGED_OR_MISMATCH") && st14.includes("结论变化：false") && st14.includes("EVENT_ADDED"), "14: evidence changed but outcome_changed=false");
    mark("14_evidence_changed_outcome_unchanged");

    // 16. Corrupted session & corrupted manifest
    await pickLocal("file-manifest", "bad.json", Buffer.from("{corrupt"));
    await browser.evaluate(`document.getElementById("btn-verify").click()`);
    const st16m = await browser.evaluate(`({ text: document.getElementById("pane-seal").textContent, okBoxes: document.querySelectorAll("#pane-seal .ok-box").length })`);
    assert(st16m.text.includes("INVALID_INPUT") && st16m.okBoxes === 0, "16: corrupt manifest not green");
    await pickLocal("file-session", "bad.session", Buffer.from("not-a-valid-session\n"));
    assert((await browser.evaluate(`document.getElementById("error-box").textContent`)).includes("SESSION_DECODE_ERROR"), "16: corrupt session error");
    const sessionError = await alertText();
    await editAnchor(CASE_A_ANCHOR);
    assert(sessionError.includes("SESSION_DECODE_ERROR") && (await alertText()) === sessionError,
      "16: editing the anchor preserves the session diagnostic");
    mark("16_corrupt_session_and_manifest");

    // The v1 wire value alone cannot distinguish an unreadable seal from a mismatch.
    await pickLocal("file-manifest", "broken.json", Buffer.from("{"));
    const checkAnchorView = async (anchor, code, rawAnchor, displayed, decoded) => {
      const { env, bannerText } = await runVerifyWithAnchor(anchor);
      const info = env.result.integrity;
      assert(env.exit_code === code && info.expected_anchor === rawAnchor &&
        info.manifest_valid === decoded && (info.recomputed_seal_sha256 !== null) === decoded,
        "40: preserve v1 anchor and decoding status");
      const fields = await browser.evaluate(`(() => {
        const summary = Array.from(document.querySelectorAll("#summary-grid .kv-item"))
          .find(row => row.querySelector(".kv-label").textContent === "L1 Expected Anchor");
        return [document.querySelector("#overview-grid .ov-card:last-child .ov-value").textContent,
          document.querySelector("#pane-seal .layer-box .meta-line").textContent,
          summary.querySelector(".kv-value").textContent];
      })()`);
      assert([...fields, bannerText].every(t => displayed === "无法比较"
        ? t.includes(displayed) && !t.includes("MISMATCH")
        : t.split(/[^A-Z_]+/).includes(displayed)), "40: anchor presentation " + displayed);
    };
    await pickLocal("file-session", "valid.session", fixtureBytes("case_a_located.session"));
    await checkAnchorView(CASE_A_ANCHOR, 1, "MISMATCH", "无法比较", false);
    await checkAnchorView("", 1, "NOT_PROVIDED", "NOT_PROVIDED", false);
    await pickLocal("file-manifest", "future.json", Buffer.from(JSON.stringify({
      ...JSON.parse(caseASealBuf), format_version: 2,
    })));
    await checkAnchorView(CASE_A_ANCHOR, 8, "MISMATCH", "无法比较", false);
    await pickLocal("file-manifest", "valid.json", caseASealBuf);
    assert(!(await uiState()).verifyFresh, "40: replacement requires re-verification");
    await checkAnchorView(WRONG_ANCHOR, 7, "MISMATCH", "MISMATCH", true);
    await checkAnchorView(CASE_A_ANCHOR, 0, "MATCH", "MATCH", true);
    await pickLocal("file-session", "bad.session", Buffer.from("invalid\n"));
    await checkAnchorView(WRONG_ANCHOR, 1, "MISMATCH", "MISMATCH", true);
    mark("40_anchor_unavailable_only_without_manifest_comparison");

    // The declared digest can differ even when the external and recomputed values agree.
    await pickLocal("file-session", "valid.session", fixtureBytes("case_a_located.session"));
    const alteredSeal = JSON.parse(caseASealBuf);
    alteredSeal.digests.seal_sha256 = WRONG_ANCHOR;
    await pickLocal("file-manifest", "altered.json", Buffer.from(JSON.stringify(alteredSeal)));
    const altered = await runVerifyWithAnchor(CASE_A_ANCHOR);
    const anchorDiff = altered.env.result.diffs.find(d => d.field === "expected_sha256");
    assert(altered.env.exit_code === 7 && altered.env.result.integrity.expected_anchor === "MISMATCH" &&
      anchorDiff.old_value === CASE_A_ANCHOR && anchorDiff.new_value === CASE_A_ANCHOR &&
      altered.paneText.includes("外部摘要与基线重算值一致") && !altered.paneText.includes(anchorDiff.detail),
      "41: identify the differing declared digest");
    const changedAnchor = await runVerifyWithAnchor(WRONG_ANCHOR);
    assert(changedAnchor.env.exit_code === 7 && changedAnchor.paneText.includes(anchorDiff.detail) &&
      !changedAnchor.paneText.includes("外部摘要与基线重算值一致"), "41: retain actual anchor mismatch");
    mark("41_distinguish_declared_digest_from_recomputed_value");

    // 17 & 23. Special ASCII chars safe DOM + dynamic non-fixture session cross-checked against CLI
    await pickLocal("file-session", "special.session", dyn.specialChars);
    const st17 = await browser.evaluate(`(() => {
      const injectedB = document.querySelectorAll("#timeline-viewport b, #commit-inspector b, #pane-conflicts b").length;
      const ids = Array.from(document.querySelectorAll(".commit-node")).map(n => n.dataset.commitId);
      const ana = window.__FAULTTRAIL_BRIDGE__.analyze(new Uint8Array(0)); // untouched check
      document.getElementById("btn-analyze").click();
      const rawAna = JSON.parse(document.getElementById("raw-output").textContent).result;
      document.getElementById("btn-next").click();
      const rawNext = JSON.parse(document.getElementById("raw-output").textContent).result;
      return { injectedB, ids, rawAna, rawNext };
    })()`);
    assert(st17.injectedB === 0, "17: zero injected <b> HTML tags");
    assert(st17.ids.includes("v|1") && st17.ids.includes("<b>x</b>") && st17.ids.includes("`q`") && st17.ids.includes("a\\b") && st17.ids.includes(dyn.longId), "17: all special & long IDs preserved verbatim");
    assert(JSON.stringify(st17.rawAna) === JSON.stringify(cliSpecialAna), "23: dynamic session analyze matches CLI");
    assert(JSON.stringify(st17.rawNext) === JSON.stringify(cliSpecialNext), "23: dynamic session next matches CLI");
    mark("17_special_chars_safe_dom");
    mark("23_dynamic_non_fixture_matches_cli");

    // 18. Real export Blob content check
    await browser.evaluate(`document.getElementById("btn-seal").click()`);
    const st18 = await browser.evaluate(`(async () => {
      let captured = null;
      const orig = HTMLAnchorElement.prototype.click;
      HTMLAnchorElement.prototype.click = function () {
        if (this.download && this.href.startsWith("blob:")) {
          captured = fetch(this.href).then(r => r.text()).then(t => ({ name: this.download, text: t }));
          return;
        }
        return orig.apply(this, arguments);
      };
      document.getElementById("dl-analysis-md").click();
      const md = await captured;
      document.getElementById("dl-seal").click();
      const seal = await captured;
      HTMLAnchorElement.prototype.click = orig;
      return { mdName: md.name, mdHasHeader: md.text.includes("# FaultTrail"), sealName: seal.name, sealFmt: JSON.parse(seal.text).format };
    })()`);
    assert(st18.mdHasHeader && st18.sealFmt === "faulttrail-seal", "18: real exported Markdown & Seal Blobs verified");
    mark("18_real_file_import_and_export_review");

    // 19 & 20. Rapid fixture switching & Re-initialize Loading... check
    await browser.evaluate(`(() => {
      const sel = document.getElementById("fixture-select");
      sel.value = "case_a_located";
      sel.dispatchEvent(new Event("change", { bubbles: true }));
      sel.value = "case_e_non_monotone";
      sel.dispatchEvent(new Event("change", { bubbles: true }));
    })()`);
    await browser.waitForCondition(`!window.__FAULTTRAIL_UI_STATE__().fixturePending && window.__FAULTTRAIL_UI_STATE__().activeFixtureId === "case_e_non_monotone"`);
    await browser.evaluate(`document.getElementById("btn-reinit").click()`);
    await browser.waitForCondition(`window.__FAULTTRAIL_BRIDGE__.getStatus().initialized === true && document.getElementById("engine-badge").textContent === "WASM READY"`);
    assert(!(await browser.evaluate(`document.getElementById("session-file-status").textContent`)).includes("Loading"), "19: no residual Loading... after reinit");
    mark("19_reinit_loading_reset");
    mark("20_rapid_fixture_switch_invalidation");

    // 21. 4 desktop viewports layout check (zero page-level horizontal overflow)
    await loadFx("case_b_conflict");
    const viewports = [
      [1280, 720],
      [1366, 768],
      [1440, 900],
      [1920, 1080],
    ];
    const vpReport = {};
    for (const [w, h] of viewports) {
      await browser.send("Emulation.setDeviceMetricsOverride", {
        width: w,
        height: h,
        deviceScaleFactor: 1,
        mobile: false,
      });
      const metrics = await browser.evaluate(`({
        innerWidth: window.innerWidth,
        scrollWidth: document.documentElement.scrollWidth,
      })`);
      assert(metrics.scrollWidth <= metrics.innerWidth, `21: horizontal overflow at ${w}x${h}: scrollWidth=${metrics.scrollWidth} > innerWidth=${metrics.innerWidth}`);
      vpReport[`${w}x${h}`] = `ok (${metrics.scrollWidth}/${metrics.innerWidth})`;
    }
    mark("21_four_desktop_viewports", vpReport);

    // The page clips horizontal overflow. Check each control, not just scrollWidth.
    await loadFx("case_b_conflict");
    await browser.evaluate('document.querySelector("#btn-run-all").click()');
    await browser.waitForCondition('document.querySelector("#pane-conflicts .witness-card") && document.querySelector("#pane-retest .retest-card")');
    for (const width of [390, 320]) {
      await browser.send("Emulation.setDeviceMetricsOverride", { width, height: 820, deviceScaleFactor: 1, mobile: false });
      const fits = await browser.evaluate(`(() => {
        const items = document.querySelectorAll("#fixture-select, input, .tab-btn, .ov-card");
        return items.length > 9 && [...items].every(el => {
          const r = el.getBoundingClientRect();
          return r.width > 0 && r.left >= -0.5 && r.right <= document.documentElement.clientWidth + 0.5;
        });
      })()`);
      assert(fits, "31: fields or results clipped at width " + width);
    }
    mark("31_narrow_controls_and_overview");

    const pressKey = async (key, windowsVirtualKeyCode) => {
      for (const type of ["keyDown", "keyUp"]) {
        const text = type === "keyDown" && key === "Enter" ? "\r" : "";
        await browser.send("Input.dispatchKeyEvent", { type, key, code: key, windowsVirtualKeyCode, text });
      }
    };
    await browser.evaluate('document.querySelector("#tab-conflicts").click(); document.querySelector("#tab-conflicts").focus()');
    for (const [key, code, target] of [["ArrowRight", 39, "transitions"], ["End", 35, "seal"], ["Home", 36, "conflicts"]]) {
      await pressKey(key, code);
      const tab = await browser.evaluate(`(() => {
        const t = document.activeElement;
        const panel = document.getElementById(t.getAttribute("aria-controls"));
        return t.getAttribute("aria-selected") === "true" && panel?.getClientRects().length
          && document.querySelectorAll('.tab-btn[tabindex="0"]').length === 1 && t.dataset.tab;
      })()`);
      assert(tab === target, "32: wrong focus, selection or panel after " + key);
    }
    for (const name of ["conflicts", "retest"]) {
      await browser.evaluate(`document.querySelector("#tab-${name}").click()`);
      assert(await browser.evaluate('!document.querySelector("button summary, button details")'), "32: nested disclosure");
      const before = await browser.evaluate('window.__FAULTTRAIL_UI_STATE__().selectedCommitIndex');
      await browser.evaluate(`document.querySelector("#pane-${name} details summary").focus()`);
      await pressKey("Enter", 13);
      assert(await browser.evaluate('document.activeElement.closest("details")?.open && window.__FAULTTRAIL_UI_STATE__().selectedCommitIndex === ' + JSON.stringify(before)), "32: disclosure must open without selecting a commit in " + name);
      await browser.evaluate(`document.querySelector("#pane-${name} button.witness-card, #pane-${name} button.retest-card").focus()`);
      await pressKey("Enter", 13);
      assert(await browser.evaluate('document.activeElement.matches(".commit-node.is-selected.is-highlighted")'), "32: lost focus after " + name);
      await pressKey("End", 35);
      assert(await browser.evaluate('document.activeElement.dataset.commitIndex === "4" && document.querySelectorAll(\'.commit-node[tabindex="0"]\').length === 1'), "32: commit toolbar must be one Tab stop");
      await pressKey("Enter", 13);
      assert(await browser.evaluate('window.__FAULTTRAIL_UI_STATE__().selectedCommitIndex === 4 && document.activeElement.matches(".commit-node.is-selected")'), "32: Enter must select and retain focus");
    }
    mark("32_keyboard_tabs_evidence_and_commit_focus");

    // Long local histories have full-width Git IDs and may select an off-screen witness.
    const historyIds = Array.from({ length: 400 }, (_, i) => i.toString(16).padStart(40, "0"));
    const historySeq = path.join(tmpDir, "history.seq");
    const historyFile = path.join(tmpDir, "history.session");
    fs.writeFileSync(historySeq, historyIds.join("\n") + "\n");
    assert(runCli(cliJs, ["start", "--sequence", historySeq, "--session", historyFile]).exitCode === 0, "33: start");
    for (const i of [0, 396, 397, 398, 399]) {
      const probe = i === 396 || i === 398 ? "failed" : "passed";
      assert(runCli(cliJs, ["record", "--session", historyFile, "--commit", historyIds[i], "--probe", probe]).exitCode === 0, "33: record");
    }
    await pickLocal("file-session", "history.session", fs.readFileSync(historyFile));
    const history = await uiState();
    assert(!history.activeFixtureId && history.anchorSource === "NONE" && history.manifestSource === "NONE" &&
      !history.hasVerifyCache && !history.highlightSource && history.selectedCommitIndex === 396, "33: replace demo");
    const selectedInView = () => browser.evaluate(`(() => {
      const r = document.querySelector(".commit-node.is-selected").getBoundingClientRect();
      const v = document.getElementById("timeline-viewport").getBoundingClientRect();
      return r.left >= v.left && r.right <= v.right;
    })()`);
    for (const width of [320, 390]) {
      await browser.send("Emulation.setDeviceMetricsOverride", { width, height: 820, deviceScaleFactor: 1, mobile: false });
      assert(await browser.evaluate(`(() => {
        const chips = [...document.querySelectorAll(".tr-chip")];
        return chips.length === 4 && chips.every(chip => {
          const r = chip.getBoundingClientRect();
          return r.left >= 0 && r.right <= document.documentElement.clientWidth && chip.scrollWidth <= chip.clientWidth;
        });
      })()`), "33: transition IDs clipped at " + width);
      assert(await selectedInView(), "33: initial selection outside the timeline");
    }
    await browser.evaluate('document.querySelector(".commit-node.is-selected").focus()');
    await pressKey("End", 35);
    await pressKey("Enter", 13);
    await pressKey("Tab", 9);
    assert(await browser.evaluate('document.activeElement.matches(".tr-chip")'), "33: enter interval strip");
    await pressKey("End", 35);
    assert(await browser.evaluate('document.activeElement.dataset.transitionIndex === "3"') &&
      (await uiState()).selectedCommitIndex === 399, "33: interval navigation without selection");
    await pressKey("Tab", 9);
    assert(await browser.evaluate('document.activeElement.matches(".tab-btn")'), "33: leave interval strip with Tab");
    await browser.evaluate('document.querySelector("#btn-inspect").focus()');
    await pressKey("Enter", 13);
    assert(await selectedInView() && (await uiState()).selectedCommitIndex === 399 &&
      await browser.evaluate('document.activeElement.id === "btn-inspect"'), "33: inspect keeps selection visible without stealing focus");
    mark("33_local_history_navigation_and_wrapping");

    // Finish an asynchronous manifest read while a user examines the session evidence.
    await click("tab-conflicts");
    await browser.evaluate(`(() => {
      const read = File.prototype.arrayBuffer;
      File.prototype.arrayBuffer = async function () {
        File.prototype.arrayBuffer = read;
        const bytes = await read.call(this);
        await new Promise(resolve => { window.finishManifestRead = resolve; });
        return bytes;
      };
    })()`);
    const reading = pickLocal("file-manifest", "external.json", caseASealBuf);
    await browser.waitForCondition("!!window.finishManifestRead");
    await browser.evaluate('document.querySelector("#pane-conflicts summary").focus()');
    await pressKey("Enter", 13);
    await browser.evaluate("window.finishManifestRead()");
    await reading;
    assert(await browser.evaluate('document.activeElement.matches("#pane-conflicts details[open] summary")'),
      "34: completing the read must preserve focus and the open explanation");
    await browser.evaluate('document.querySelector("#input-expected-sha").focus()');
    await browser.send("Input.insertText", { text: CASE_A_ANCHOR });
    assert(await browser.evaluate('!!document.querySelector("#pane-conflicts details[open]")') &&
      await selectedInView() && (await uiState()).anchorSource === "USER", "34: editing anchor preserves the investigation");
    await click("btn-reset");
    assert(await browser.evaluate('!document.querySelector(".commit-node, .tr-chip, .raw-explain")'), "34: reset clears old evidence");
    mark("34_manifest_read_preserves_keyboard_focus");

    // Page overflow is hidden. Measure the text itself inside each evidence card.
    const checkInspectorIds = async (ids, index, paired, width) => {
      const partner = paired ? "关联提交 " + ids[1 - index] + " (#" + (1 - index) + ")" : null;
      const fits = await browser.evaluate(`(() => {
        const inspector = document.getElementById("commit-inspector");
        const panel = inspector.closest(".panel");
        const contains = (box, rect) =>
          rect.left >= box.left - 0.5 && rect.right <= box.right + 0.5 &&
          rect.top >= box.top - 0.5 && rect.bottom <= box.bottom + 0.5;
        const inside = (label, card, expected) => {
          const range = document.createRange();
          range.selectNodeContents(label);
          const text = range.getBoundingClientRect();
          const badge = label.getBoundingClientRect();
          const selection = getSelection();
          selection.removeAllRanges();
          selection.addRange(range);
          const exact = selection.toString() === expected;
          selection.removeAllRanges();
          return exact && text.width > 0 && text.height > 0 &&
            text.left >= -0.5 && text.right <= document.documentElement.clientWidth + 0.5 &&
            contains(badge, text) && [card, panel].every(el => {
              const box = el.getBoundingClientRect();
              return contains(box, text) && contains(box, badge);
            });
        };
        const head = inspector.querySelector(".inspector-head");
        const linked = inspector.querySelector(".obs-row-main .pill");
        const expected = ${JSON.stringify(partner)};
        return inside(head.querySelector(".mono-strong"), head, ${JSON.stringify(ids[index])}) &&
          (expected === null ? !linked : linked && inside(linked, linked.closest(".obs-row"), expected));
      })()`);
      assert(fits, `35: inspector text changed or clipped at ${width}, ID length ${ids[index].length}, paired=${paired}`);
    };
    const idPairs = [
      ["d".repeat(40), "0123456789abcdef".repeat(4)],
      ["a" + "!".repeat(100), "b" + ")".repeat(100)],
      ["tag/<b>&'|+\"".repeat(8), "z".repeat(4096)],
    ];
    for (const [n, ids] of idPairs.entries()) {
      const seq = path.join(tmpDir, "pair-" + n + ".seq");
      const session = path.join(tmpDir, "pair-" + n + ".session");
      fs.writeFileSync(seq, ids.join("\n") + "\n");
      assert(runCli(cliJs, ["start", "--sequence", seq, "--session", session]).exitCode === 0, "35: start");
      for (const [i, probe] of ["failed", "passed"].entries()) {
        assert(runCli(cliJs, ["record", "--session", session, "--commit", ids[i], "--probe", probe]).exitCode === 0, "35: record");
      }
      await pickLocal("file-session", path.basename(session), fs.readFileSync(session));
      await click("tab-conflicts");
      for (const width of [320, 390, 1280]) {
        await browser.send("Emulation.setDeviceMetricsOverride", { width, height: 820, deviceScaleFactor: 1, mobile: false });
        for (const [selector, i, paired] of [[".commit-node", 0, false], [".witness-card", 0, true], [".tr-chip", 1, true]]) {
          await browser.evaluate(`document.querySelector("${selector}").focus()`);
          await pressKey("Enter", 13);
          assert((await uiState()).selectedCommitIndex === i &&
            await browser.evaluate('document.activeElement.matches(".commit-node.is-selected")'), "35: selection and focus");
          await checkInspectorIds(ids, i, paired, width);
        }
      }
    }
    mark("35_inspector_commit_text_bounds");

    assert(exceptions.length === 0, `Uncaught exceptions: ${exceptions.join("; ")}`);
    assert(consoleErrors.length === 0, `Unexpected console.error: ${consoleErrors.join("; ")}`);
    assert(failedResources.length === 0, `Failed network resources: ${failedResources.join("; ")}`);
  } finally {
    await browser.close();
    await server.close();
  }

  // === 02. Subpath /faulttrail/ verification ===
  {
    const subServer = await createStaticServer({ rootDir: distDir, basePath: "/faulttrail/", port: 0 });
    const subBrowser = await launchBrowser();
    const subErrs = [];
    subBrowser.on("Runtime.exceptionThrown", (p) => subErrs.push(p.exceptionDetails?.text || "err"));
    try {
      await subBrowser.navigateAndWait(subServer.url);
      await subBrowser.waitForCondition(
        `window.__FAULTTRAIL_BRIDGE__ && window.__FAULTTRAIL_BRIDGE__.getStatus().initialized === true && window.__FAULTTRAIL_UI_STATE__().activeFixtureId === "case_b_conflict"`
      );
      await subBrowser.evaluate(`(() => {
        const sel = document.getElementById("fixture-select");
        sel.value = "case_a_located";
        sel.dispatchEvent(new Event("change", { bubbles: true }));
      })()`);
      await subBrowser.waitForCondition(`!window.__FAULTTRAIL_UI_STATE__().fixturePending && window.__FAULTTRAIL_UI_STATE__().activeFixtureId === "case_a_located"`);
      assert(subErrs.length === 0, `02 subpath exceptions: ${subErrs.join("; ")}`);
      mark("02_root_and_subpath_loading", "/ and /faulttrail/ OK");
    } finally {
      await subBrowser.close();
      await subServer.close();
    }
  }

  // === 22. Engine unavailable (HTTP 404 Wasm) & recovery ===
  {
    let blockWasm = false;
    let testIndex = null;
    const entry = Promise.withResolvers();
    const negServer = await createStaticServer({
      rootDir: distDir,
      basePath: "/",
      port: 0,
      overrideHandler: (req, res, pathname) => {
        if (pathname === "/app.js") {
          entry.promise.then(() => {
            res.writeHead(200, { "Content-Type": "text/javascript", "Cache-Control": "no-store" });
            res.end(fs.readFileSync(path.join(distDir, "app.js")));
          });
          return true;
        }
        if (testIndex && pathname === "/fixtures/index.json") {
          res.writeHead(200, { "Content-Type": "application/json", "Cache-Control": "no-store" });
          res.end(JSON.stringify(testIndex));
          return true;
        }
        if (blockWasm && pathname.endsWith("/faulttrail.wasm")) {
          res.writeHead(404, { "Content-Type": "text/plain" });
          res.end("Not Found");
          return true;
        }
        return false;
      },
    });
    const negBrowser = await launchBrowser();
    const checkControls = async (phase, canCompute, hasExamples) => {
      const states = await negBrowser.evaluate(`(() => {
        const enabled = id => !document.getElementById(id).matches(":disabled");
        const commands = ["inspect", "next", "analyze", "retest", "seal", "verify", "run-all"];
        return {
          compute: commands.map(name => enabled("btn-" + name)),
          examples: ["fixture-select", "btn-load-fixture"].map(enabled),
          inputs: ["file-session", "file-manifest", "input-expected-sha"].map(enabled),
        };
      })()`);
      assert(states.compute.every(on => on === canCompute) &&
        states.examples.every(on => on === hasExamples) && states.inputs.every(Boolean),
        "43: unexpected controls " + phase + ": " + JSON.stringify(states));
    };
    try {
      // The parser exposes native controls before the entry module runs.
      await negBrowser.send("Page.navigate", { url: negServer.url });
      await negBrowser.waitForCondition('!!document.getElementById("btn-run-all") && !window.__FAULTTRAIL_UI_STATE__');
      assert(await negBrowser.evaluate('document.getElementById("btn-reset").disabled && document.getElementById("btn-reinit").disabled'),
        "36: cancellation controls enabled before listeners");
      await checkControls("before module", false, false);
      const { root } = await negBrowser.send("DOM.getDocument", { depth: 0 });
      for (const [selector, name] of [
        ["#file-session", "case_c_tampered.session"],
        ["#file-session", "case_a_located.session"],
        ["#file-manifest", "case_a_located.seal.json"],
      ]) {
        const { nodeId } = await negBrowser.send("DOM.querySelector", { nodeId: root.nodeId, selector });
        await negBrowser.send("DOM.setFileInputFiles", { nodeId, files: [path.join(distDir, "fixtures", name)] });
      }
      const sealA = JSON.parse(fs.readFileSync(path.join(distDir, "fixtures", "case_a_located.seal.json"), "utf8"));
      await negBrowser.evaluate('document.getElementById("input-expected-sha").focus()');
      await negBrowser.send("Input.insertText", { text: sealA.digests.seal_sha256 });
      entry.resolve();
      await negBrowser.waitForCondition(`(() => {
        const s = window.__FAULTTRAIL_UI_STATE__?.();
        return s && !s.sessionPending && !s.manifestPending && document.getElementById("fixture-select").options.length > 1;
      })()`);
      await checkControls("local input and index ready", true, true);
      const first = await negBrowser.evaluate("window.__FAULTTRAIL_UI_STATE__()");
      assert(!first.activeFixtureId && first.sessionName === "case_a_located.session" && first.hasAnalysisCache &&
        first.manifestSource === "USER" && first.anchorSource === "USER", "36: startup replaced local input");
      await negBrowser.evaluate('document.getElementById("btn-verify").click()');
      assert(await negBrowser.evaluate('JSON.parse(document.getElementById("raw-output").textContent).result.status === "VERIFIED"'),
        "36: startup verification");
      mark("36_native_input_before_entry_module");

      blockWasm = true;
      await negBrowser.navigateAndWait(negServer.url);
      await negBrowser.waitForCondition(`document.getElementById("engine-badge").textContent === "ENGINE UNAVAILABLE"`);
      const disabledBtn = await negBrowser.evaluate(`document.getElementById("btn-analyze").disabled`);
      assert(disabledBtn === true, "22: operations disabled when Wasm unavailable");
      // Restore Wasm and click Re-initialize to verify recovery
      blockWasm = false;
      await negBrowser.evaluate(`document.getElementById("btn-reinit").click()`);
      await negBrowser.waitForCondition(`document.getElementById("engine-badge").textContent === "WASM READY"`);
      mark("22_engine_unavailable_and_recovery");

      // Simulate editing the anchor between engine startup and fixture discovery.
      await negBrowser.send("Page.addScriptToEvaluateOnNewDocument", { source: `
        const originalFetch = window.fetch;
        window.fetch = function(url, options) {
          if (String(url).endsWith("fixtures/index.json")) {
            const anchor = document.getElementById("input-expected-sha");
            anchor.value = "a".repeat(64);
            anchor.dispatchEvent(new Event("input", { bubbles: true }));
          }
          return originalFetch.call(window, url, options);
        };` });
      await negBrowser.navigateAndWait(negServer.url);
      await negBrowser.waitForCondition('document.getElementById("fixture-select").options.length > 1');
      const early = await negBrowser.evaluate("window.__FAULTTRAIL_UI_STATE__()");
      assert(early.anchorSource === "USER" && !early.fixturePending && !early.activeFixtureId &&
        !early.sessionName, "startup demo must not override user input");
      mark("24_manual_input_before_fixture_index");

      // Hold one completed response. Let the next initialization run normally.
      await negBrowser.evaluate(`(() => {
        const fetchNow = window.fetch.bind(window);
        window.delayOne = suffix => {
          window.releaseResponse = null;
          window.wasmRequests = 0;
          let held = false;
          window.fetch = async (url, options) => {
            if (String(url).endsWith("faulttrail.wasm")) window.wasmRequests++;
            const res = await fetchNow(url, options);
            if (!held && String(url).endsWith(suffix)) {
              held = true;
              await new Promise(resolve => { window.releaseResponse = resolve; });
            }
            return res;
          };
          document.querySelector("#btn-reinit").click();
        };
        window.pickSession = async name => {
          const input = document.querySelector("#file-session");
          const dt = new DataTransfer();
          const bytes = await (await fetchNow("./fixtures/" + name)).arrayBuffer();
          dt.items.add(new File([bytes], name));
          input.files = dt.files;
          input.dispatchEvent(new Event("change", { bubbles: true }));
        };
      })()`);
      const delayInit = async suffix => {
        await negBrowser.evaluate(`window.delayOne(${JSON.stringify(suffix)})`);
        await negBrowser.waitForCondition('typeof window.releaseResponse === "function"');
      };
      const ready = 'document.querySelector("#engine-badge").textContent === "WASM READY"';
      for (const reset of [false, true]) {
        await delayInit("faulttrail.wasm");
        await checkControls("reinitializing", false, false);
        await negBrowser.evaluate('window.pickSession("case_b_conflict.session")');
        await negBrowser.evaluate('window.pickSession("case_a_located.session")');
        await negBrowser.waitForCondition('window.__FAULTTRAIL_UI_STATE__().sessionName === "case_a_located.session"');
        if (reset) await negBrowser.evaluate('document.querySelector("#btn-reset").click()');
        await negBrowser.evaluate("window.releaseResponse()");
        await negBrowser.waitForCondition(ready);
        const count = await negBrowser.evaluate('document.querySelectorAll(".commit-node").length');
        assert(count === (reset ? 0 : 3), "25: inspect only the last surviving input");
        assert(await negBrowser.evaluate('document.querySelector("#dl-session").disabled') === reset, "25: session download");
      }
      mark("25_early_session_replacement_and_reset");

      await delayInit("build-manifest.json");
      await negBrowser.evaluate('document.querySelector("#btn-reinit").click()');
      await negBrowser.waitForCondition(ready);
      await negBrowser.evaluate('window.pickSession("case_a_located.session")');
      await negBrowser.waitForCondition('document.querySelectorAll(".commit-node").length === 3');
      await negBrowser.evaluate('window.releaseResponse(); new Promise(resolve => setTimeout(resolve, 0))');
      assert(await negBrowser.evaluate('window.wasmRequests === 1 && window.__FAULTTRAIL_BRIDGE__.getStatus().initialized'),
        "26: obsolete manifest must not restart Wasm");
      await negBrowser.evaluate('document.querySelector("#btn-inspect").click()');
      assert(await negBrowser.evaluate('!document.querySelector("#btn-inspect").disabled && document.querySelectorAll(".commit-node").length === 3'),
        "26: newer engine remains usable");
      mark("26_stale_manifest_cannot_restart_engine");

      // An old successful Wasm response must not undo the latest failure.
      await delayInit("faulttrail.wasm");
      blockWasm = true;
      await negBrowser.evaluate('document.querySelector("#btn-reinit").click()');
      await negBrowser.waitForCondition('document.querySelector("#engine-badge").textContent === "ENGINE UNAVAILABLE"');
      await negBrowser.evaluate('window.releaseResponse(); new Promise(resolve => setTimeout(resolve, 0))');
      assert(await negBrowser.evaluate('!window.__FAULTTRAIL_BRIDGE__.getStatus().initialized && document.querySelector("#btn-inspect").disabled'),
        "27: late success must not revive an obsolete engine");
      blockWasm = false;
      await negBrowser.evaluate('document.querySelector("#btn-reinit").click()');
      await negBrowser.waitForCondition(ready);
      mark("27_late_wasm_after_newer_failure");

      // Start with a populated workbench, lose both optional files, then recover.
      const hasDemos = 'document.querySelector("#fixture-select").options.length > 1';
      const hasHash = '/[0-9a-f]{64}/i.test(document.querySelector("#engine-info").textContent)';
      await negBrowser.waitForCondition(hasDemos + " && " + hasHash);
      await negBrowser.evaluate(`(() => {
        const fetchNormally = window.fetch.bind(window);
        window.fetch = async (url, options) => {
          if (String(url).endsWith("build-manifest.json")) return new Response("", { status: 404 });
          if (String(url).endsWith("fixtures/index.json")) {
            window.indexMiss = true;
            return new Response("", { status: 404 });
          }
          return fetchNormally(url, options);
        };
        window.restoreFetch = () => { window.fetch = fetchNormally; };
        document.querySelector("#btn-reinit").click();
      })()`);
      await negBrowser.waitForCondition(ready + " && window.indexMiss");
      assert(!await negBrowser.evaluate(hasHash), "28: previous Wasm SHA must be cleared");
      assert(!await negBrowser.evaluate(hasDemos), "28: previous fixture list must be cleared");
      await negBrowser.waitForCondition('document.querySelector("#fixture-select option").textContent.includes("无可用")');
      await negBrowser.evaluate('window.pickSession("case_a_located.session")');
      await negBrowser.waitForCondition('document.querySelectorAll(".commit-node").length === 3');
      assert(!await negBrowser.evaluate(hasHash), "28: local inspect must not restore stale metadata");
      await checkControls("local session without index", true, false);
      await negBrowser.evaluate('window.restoreFetch(); document.querySelector("#btn-reinit").click()');
      await negBrowser.waitForCondition(ready + " && " + hasDemos + " && " + hasHash);
      mark("28_missing_optional_metadata_and_recovery");
      await negBrowser.evaluate(`(() => {
        document.getElementById("fixture-select").value = "case_a_located";
        document.getElementById("btn-load-fixture").click();
      })()`);
      await negBrowser.waitForCondition('window.__FAULTTRAIL_UI_STATE__().activeFixtureId === "case_a_located"');
      await checkControls("index recovered", true, true);
      mark("43_startup_controls_follow_engine_and_index");
      const complete = JSON.parse(fs.readFileSync(path.join(distDir, "fixtures", "index.json"), "utf8"));
      const good = complete.fixtures.find(row => row.id === "case_a_located");
      const invalid = [
        { id: "draft", title: "No path" },
        { ...good, id: "no-title", title: "  " },
        { ...good, id: "bad-seal", seal_path: 123 },
        { ...good, id: "bad-description", description: {} },
        { ...good, id: "bad-digest", demo_expected_sha256: "invalid" },
        { ...good, id: "empty-file", session_path: " " },
        { ...good, id: "dup" }, { ...good, id: "dup" },
        null,
      ];
      testIndex = { ...complete, fixtures: [good, ...invalid,
        { ...good, id: "missing", session_path: "./fixtures/absent.session" }] };
      const reinit = () => negBrowser.evaluate('document.getElementById("btn-reinit").click()');
      const pick = id => negBrowser.evaluate(`(() => {
        const field = document.getElementById("fixture-select");
        field.value = ${JSON.stringify(id)};
        field.dispatchEvent(new Event("change"));
      })()`);
      await reinit();
      await negBrowser.waitForCondition(ready + " && " + hasDemos);
      const values = await negBrowser.evaluate('Array.from(document.querySelector("#fixture-select").options, x => x.value)');
      assert(values.join(",") === ",case_a_located,missing", "45: missing or ambiguous fixture paths must not be selectable");
      for (const bad of ["draft", "missing"]) {
        await pick("case_a_located");
        await negBrowser.waitForCondition('window.__FAULTTRAIL_UI_STATE__().activeFixtureId === "case_a_located"');
        await negBrowser.evaluate('document.querySelector("#btn-verify").click()');
        await negBrowser.waitForCondition('window.__FAULTTRAIL_UI_STATE__().verifyFresh');
        await pick(bad);
        await negBrowser.waitForCondition('!window.__FAULTTRAIL_UI_STATE__().fixturePending');
        const cleared = await negBrowser.evaluate(`(() => {
          const s=window.__FAULTTRAIL_UI_STATE__();
          return !s.activeFixtureId && !s.sessionName && !s.hasVerifyCache && !s.verifyFresh &&
            document.getElementById("dl-verify-json").disabled &&
            !document.getElementById("raw-output").textContent.includes("VERIFIED");
        })()`);
        assert(cleared, "45: " + bad + " must not leave a different sample's verification available");
      }
      testIndex = { ...complete, fixtures: invalid };
      await reinit();
      await negBrowser.waitForCondition(ready + ' && document.querySelector("#fixture-select option").textContent.includes("无可用")');
      await checkControls("all fixtures invalid", true, false);
      await negBrowser.evaluate('window.pickSession("case_a_located.session")');
      await negBrowser.waitForCondition('window.__FAULTTRAIL_UI_STATE__().hasAnalysisCache');
      testIndex = null;
      await reinit();
      await negBrowser.waitForCondition(ready + ' && document.querySelector("#fixture-select").options.length === 8');
      await checkControls("valid fixtures restored", true, true);
      mark("45_filter_incomplete_fixture_index_and_clear_stale_results");
    } finally {
      entry.resolve();
      await negBrowser.close();
      await negServer.close();
    }
  }

  fs.rmSync(tmpDir, { recursive: true, force: true });

  console.log("WORKBENCH_REGRESSION_PASS");
  console.log(
    JSON.stringify(
      {
        passed,
        failed: 0,
        uncaughtExceptions: 0,
        consoleErrors: 0,
        failedResources: 0,
        screenshotsCaptured: captureScreenshots,
        checks,
      },
      null,
      2
    )
  );
}

main().catch((err) => {
  console.error(`workbench_regression failed: ${err && err.stack ? err.stack : err}`);
  process.exit(1);
});
