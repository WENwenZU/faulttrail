#!/usr/bin/env node
// Build the FaultTrail static web bundle with the real MoonBit Wasm engine.
// Usage: node scripts/build_web.mjs

import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { usableFixtures } from "../web/fixture_index.js";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const repoRoot = path.resolve(__dirname, "..");

const EXPECTED_MOONC_FRAGMENT = "1.0.0-rc3+59b6157b9";
const REQUIRED_FIXTURES = [
  "index.json",
  "case_a_located.session",
  "case_a_located.seal.json",
  "case_b_conflict.session",
  "case_b_conflict.seal.json",
  "case_c_tampered.session",
  "case_d_retry_forbidden.session",
  "case_d_step_budget.session",
  "case_d_obs_budget.session",
  "case_e_non_monotone.session",
  "case_e_non_monotone.seal.json",
];
const STATIC_FILES = ["index.html", "bridge.js", "render_workbench.js", "fixture_index.js", "app.js", "styles.css"];

function runCmd(cmd, args) {
  return execFileSync(cmd, args, {
    cwd: repoRoot,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
  }).trim();
}

function sha256Hex(buf) {
  return crypto.createHash("sha256").update(buf).digest("hex");
}

function main() {
  // 1. Verify exact MoonBit RC3 toolchain
  const mooncVersion = runCmd("moonc", ["-v"]);
  if (mooncVersion.split(/\s+/)[0] !== "v" + EXPECTED_MOONC_FRAGMENT) {
    throw new Error(
      `Expected moonc containing '${EXPECTED_MOONC_FRAGMENT}', got '${mooncVersion}'`
    );
  }

  // 2. Remove stale dist directory BEFORE building so old artifacts can never mask a failed build
  const distDir = path.join(repoRoot, "web", "dist");
  fs.rmSync(distDir, { recursive: true, force: true });

  // 3. Remove previous cmd/web wasm output to force a fresh link
  const builtWasmPath = path.join(
    repoRoot,
    "_build",
    "wasm",
    "release",
    "build",
    "cmd",
    "web",
    "web.wasm"
  );
  if (fs.existsSync(builtWasmPath)) {
    fs.rmSync(builtWasmPath, { force: true });
  }

  // 4. Execute real MoonBit Wasm release build
  execFileSync("moon", ["build", "--target", "wasm", "--release"], {
    cwd: repoRoot,
    stdio: "inherit",
  });

  if (!fs.existsSync(builtWasmPath)) {
    throw new Error(`Expected Wasm artifact not found: ${builtWasmPath}`);
  }

  const wasmBytes = fs.readFileSync(builtWasmPath);
  if (
    wasmBytes.length < 8 ||
    wasmBytes[0] !== 0x00 ||
    wasmBytes[1] !== 0x61 ||
    wasmBytes[2] !== 0x73 ||
    wasmBytes[3] !== 0x6d
  ) {
    throw new Error("Compiled artifact does not have a valid Wasm magic header (\\0asm)");
  }

  // Validate module compiles cleanly with WebAssembly.Module
  const mod = new WebAssembly.Module(wasmBytes);
  const exportsList = WebAssembly.Module.exports(mod).map((e) => `${e.name}:${e.kind}`);
  const importsList = WebAssembly.Module.imports(mod).map((i) => `${i.module}.${i.name}:${i.kind}`);

  // 5. Verify required static files and fixtures exist
  const webDir = path.join(repoRoot, "web");
  for (const name of STATIC_FILES) {
    const p = path.join(webDir, name);
    if (!fs.existsSync(p)) {
      throw new Error(`Missing required web asset: web/${name}`);
    }
  }
  const fixturesSrc = path.join(webDir, "fixtures");
  for (const name of REQUIRED_FIXTURES) {
    const p = path.join(fixturesSrc, name);
    if (!fs.existsSync(p)) {
      throw new Error(`Missing required synthetic fixture: web/fixtures/${name}`);
    }
  }

  const index = JSON.parse(fs.readFileSync(path.join(fixturesSrc, "index.json"), "utf8"));
  const fixtures = usableFixtures(index);
  if (!fixtures.length || fixtures.length !== index.fixtures.length) {
    throw new Error("Invalid or duplicate entry in web/fixtures/index.json");
  }
  for (const fixture of fixtures) {
    for (const file of [fixture.session_path, fixture.seal_path]) {
      if (file && !REQUIRED_FIXTURES.includes(path.basename(file))) {
        throw new Error(`Fixture ${fixture.id} references a file outside the static bundle`);
      }
    }
  }

  // 6. Populate web/dist cleanly
  fs.mkdirSync(path.join(distDir, "fixtures"), { recursive: true });
  const distWasmPath = path.join(distDir, "faulttrail.wasm");
  fs.writeFileSync(distWasmPath, wasmBytes);

  for (const name of STATIC_FILES) {
    fs.copyFileSync(path.join(webDir, name), path.join(distDir, name));
  }
  for (const name of REQUIRED_FIXTURES) {
    fs.copyFileSync(
      path.join(fixturesSrc, name),
      path.join(distDir, "fixtures", name)
    );
  }

  const wasmSha256 = sha256Hex(wasmBytes);
  const manifest = {
    schema_version: 1,
    bridge_version: "faulttrail-browser-v1",
    moonc_version: mooncVersion,
    wasm_file: "faulttrail.wasm",
    wasm_bytes: wasmBytes.length,
    wasm_sha256: wasmSha256,
    wasm_imports: importsList,
    wasm_exports: exportsList,
    static_files: STATIC_FILES,
    fixtures: REQUIRED_FIXTURES,
  };
  fs.writeFileSync(
    path.join(distDir, "build-manifest.json"),
    JSON.stringify(manifest, null, 2) + "\n",
    "utf8"
  );

  console.log(`Built web/dist successfully.`);
  console.log(`  moonc:       ${mooncVersion}`);
  console.log(`  wasm_file:   web/dist/faulttrail.wasm`);
  console.log(`  wasm_bytes:  ${wasmBytes.length}`);
  console.log(`  wasm_sha256: ${wasmSha256}`);
  console.log(`  exports:     ${exportsList.length}`);
  console.log(`  fixtures:    ${REQUIRED_FIXTURES.length}`);
}

try {
  main();
} catch (err) {
  console.error(`build_web failed: ${err && err.message ? err.message : err}`);
  process.exit(1);
}
