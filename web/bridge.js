// FaultTrail thin browser JS bridge over the real MoonBit Wasm module.
//
// Responsibilities (strictly transport & lifecycle only):
//   - Fetch, validate, and instantiate `./faulttrail.wasm`
//   - Stage raw Uint8Array bytes into Wasm and read raw UTF-8 output bytes back
//   - Expose typed async/sync bridge operations matching CLI exit semantics
//
// Zero investigation, conflict, retest, or sealing logic lives in JS.

export const BRIDGE_SCHEMA_VERSION = 1;
export const BRIDGE_VERSION = "faulttrail-browser-v1";
export const MAX_SESSION_BYTES = 4194304;
export const MAX_MANIFEST_BYTES = 8388608;
const STAGE_HARD_CAP = 8388608 + 1024;

const utf8Encoder = new TextEncoder();
const utf8Decoder = new TextDecoder("utf-8", { fatal: false });

function makeBridgeError(operation, exitCode, code, source, message) {
  return {
    schema_version: BRIDGE_SCHEMA_VERSION,
    bridge_version: BRIDGE_VERSION,
    operation,
    ok: false,
    exit_code: exitCode,
    result: null,
    error: { code, source, message },
  };
}

function toUint8Array(input) {
  if (input instanceof Uint8Array) return input;
  if (input instanceof ArrayBuffer) return new Uint8Array(input);
  if (ArrayBuffer.isView(input)) {
    return new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
  }
  throw new TypeError("Expected Uint8Array or ArrayBuffer");
}

function hasWasmMagic(bytes) {
  return (
    bytes.length >= 8 &&
    bytes[0] === 0x00 &&
    bytes[1] === 0x61 &&
    bytes[2] === 0x73 &&
    bytes[3] === 0x6d
  );
}

export class FaultTrailWasmBridge {
  constructor() {
    this._initId = 0;
    this._instance = null;
    this._exports = null;
    this._initialized = false;
    this._wasmUrl = null;
    this._wasmBytes = 0;
    this._wasmMagicValid = false;
    this._abiVersion = null;
    this._exportNames = [];
    this._wasmCallCount = 0;
    this._lastError = null;
  }

  getStatus() {
    let memoryPages = 0;
    if (this._exports && this._exports.memory && this._exports.memory.buffer) {
      memoryPages = Math.floor(this._exports.memory.buffer.byteLength / 65536);
    }
    return {
      initialized: this._initialized,
      wasmUrl: this._wasmUrl,
      wasmBytes: this._wasmBytes,
      wasmMagicValid: this._wasmMagicValid,
      abiVersion: this._abiVersion,
      exports: this._exportNames.slice(),
      wasmCallCount: this._wasmCallCount,
      memoryPages,
      lastError: this._lastError,
    };
  }

  async initEngine({ wasmUrl = "./faulttrail.wasm" } = {}) {
    const id = ++this._initId;
    const superseded = () =>
      makeBridgeError("init", 1, "INIT_SUPERSEDED", "engine", "A newer initialization took precedence");
    this._initialized = false;
    this._instance = null;
    this._exports = null;
    this._wasmUrl = wasmUrl;
    this._wasmBytes = 0;
    this._wasmMagicValid = false;
    this._abiVersion = null;
    this._exportNames = [];
    this._lastError = null;

    let response;
    try {
      response = await fetch(wasmUrl, { cache: "no-store" });
      if (id !== this._initId) return superseded();
    } catch (err) {
      if (id !== this._initId) return superseded();
      const msg = `Failed to fetch Wasm module (${wasmUrl}): ${err && err.message ? err.message : err}`;
      this._lastError = msg;
      return makeBridgeError("init", 1, "WASM_FETCH_FAILED", "network", msg);
    }

    if (!response.ok) {
      const msg = `HTTP ${response.status} while fetching Wasm module (${wasmUrl})`;
      this._lastError = msg;
      return makeBridgeError("init", 1, "WASM_HTTP_ERROR", "network", msg);
    }

    let rawBuf;
    try {
      rawBuf = await response.arrayBuffer();
      if (id !== this._initId) return superseded();
    } catch (err) {
      if (id !== this._initId) return superseded();
      const msg = `Failed to read Wasm response bytes: ${err && err.message ? err.message : err}`;
      this._lastError = msg;
      return makeBridgeError("init", 1, "WASM_READ_FAILED", "network", msg);
    }

    const wasmBytes = new Uint8Array(rawBuf);
    this._wasmBytes = wasmBytes.byteLength;
    this._wasmMagicValid = hasWasmMagic(wasmBytes);
    if (!this._wasmMagicValid) {
      const msg = `Invalid Wasm binary header (${wasmBytes.byteLength} bytes)`;
      this._lastError = msg;
      return makeBridgeError("init", 1, "WASM_INVALID_HEADER", "engine", msg);
    }

    let instantiated;
    try {
      instantiated = await WebAssembly.instantiate(wasmBytes, {});
      if (id !== this._initId) return superseded();
    } catch (err) {
      if (id !== this._initId) return superseded();
      const msg = `WebAssembly instantiation failed: ${err && err.message ? err.message : err}`;
      this._lastError = msg;
      return makeBridgeError("init", 1, "WASM_INSTANTIATE_FAILED", "engine", msg);
    }

    const exports = instantiated.instance.exports;
    if (
      typeof exports.ft_abi_version !== "function" ||
      typeof exports.ft_op_info !== "function"
    ) {
      const msg = "Wasm module is missing required FaultTrail ABI exports";
      this._lastError = msg;
      return makeBridgeError("init", 1, "WASM_ABI_MISMATCH", "engine", msg);
    }

    this._instance = instantiated.instance;
    this._exports = exports;
    this._exportNames = Object.keys(exports).sort();
    this._abiVersion = exports.ft_abi_version();
    this._initialized = true;
    this._lastError = null;

    const info = this._callJsonOp("info", () => {
      this._wasmCallCount += 1;
      return this._exports.ft_op_info();
    });
    return {
      ...info,
      engine: this.getStatus(),
    };
  }

  resetBuffers() {
    if (!this._initialized || !this._exports) return;
    this._exports.ft_reset_buffers();
  }

  _requireReady(operation) {
    if (!this._initialized || !this._exports) {
      return makeBridgeError(
        operation,
        1,
        "ENGINE_NOT_INITIALIZED",
        "engine",
        this._lastError || "FaultTrail Wasm engine is not initialized"
      );
    }
    return null;
  }

  _stageSession(bytes) {
    const exp = this._exports;
    const len = bytes.byteLength;
    if (len > STAGE_HARD_CAP) {
      return makeBridgeError(
        "stage_session",
        1,
        "SESSION_TOO_LARGE",
        "validation",
        `session file is ${len} bytes, above the application limit of ${MAX_SESSION_BYTES}`
      );
    }
    if (exp.ft_begin_session(len) !== 1) {
      return makeBridgeError(
        "stage_session",
        1,
        "STAGE_REJECTED",
        "engine",
        `Wasm staging rejected session buffer of ${len} bytes`
      );
    }
    let i = 0;
    const limit4 = len - 3;
    while (i < limit4) {
      const w =
        bytes[i] |
        (bytes[i + 1] << 8) |
        (bytes[i + 2] << 16) |
        (bytes[i + 3] << 24);
      exp.ft_push_session_u32(w);
      i += 4;
    }
    while (i < len) {
      exp.ft_push_session_byte(bytes[i]);
      i += 1;
    }
    return null;
  }

  _stageManifest(bytes) {
    const exp = this._exports;
    const len = bytes.byteLength;
    if (len > STAGE_HARD_CAP) {
      return makeBridgeError(
        "stage_manifest",
        1,
        "MANIFEST_TOO_LARGE",
        "validation",
        `seal manifest is ${len} bytes, above the application limit of ${MAX_MANIFEST_BYTES}`
      );
    }
    if (exp.ft_begin_manifest(len) !== 1) {
      return makeBridgeError(
        "stage_manifest",
        1,
        "STAGE_REJECTED",
        "engine",
        `Wasm staging rejected manifest buffer of ${len} bytes`
      );
    }
    let i = 0;
    const limit4 = len - 3;
    while (i < limit4) {
      const w =
        bytes[i] |
        (bytes[i + 1] << 8) |
        (bytes[i + 2] << 16) |
        (bytes[i + 3] << 24);
      exp.ft_push_manifest_u32(w);
      i += 4;
    }
    while (i < len) {
      exp.ft_push_manifest_byte(bytes[i]);
      i += 1;
    }
    return null;
  }

  _stageExpected(expectedSha256) {
    const exp = this._exports;
    const text = typeof expectedSha256 === "string" ? expectedSha256 : "";
    const bytes = utf8Encoder.encode(text);
    if (bytes.byteLength > 1024) {
      return makeBridgeError(
        "verify",
        2,
        "INVALID_EXPECTED_SHA256",
        "validation",
        "expected SHA-256 exceeds maximum length"
      );
    }
    exp.ft_begin_expected(bytes.byteLength);
    for (let i = 0; i < bytes.byteLength; i++) {
      exp.ft_push_expected_byte(bytes[i]);
    }
    return null;
  }

  _readOutputBytes() {
    const exp = this._exports;
    const len = exp.ft_out_len();
    const out = new Uint8Array(len);
    let i = 0;
    const limit4 = len - 3;
    while (i < limit4) {
      const w = exp.ft_out_u32(i);
      out[i] = w & 0xff;
      out[i + 1] = (w >>> 8) & 0xff;
      out[i + 2] = (w >>> 16) & 0xff;
      out[i + 3] = (w >>> 24) & 0xff;
      i += 4;
    }
    while (i < len) {
      out[i] = exp.ft_out_byte(i) & 0xff;
      i += 1;
    }
    return out;
  }

  _callJsonOp(operation, fn) {
    const notReady = this._requireReady(operation);
    if (notReady) return notReady;
    try {
      fn();
      const rawBytes = this._readOutputBytes();
      const text = utf8Decoder.decode(rawBytes);
      return JSON.parse(text);
    } catch (err) {
      return makeBridgeError(
        operation,
        1,
        "WASM_CALL_ERROR",
        "engine",
        `Wasm call '${operation}' failed: ${err && err.message ? err.message : err}`
      );
    }
  }

  _callRawOp(operation, fn) {
    const notReady = this._requireReady(operation);
    if (notReady) {
      return {
        ok: false,
        exit_code: notReady.exit_code,
        bytes: new Uint8Array(0),
        error: notReady.error,
        envelope: notReady,
      };
    }
    try {
      fn();
      const ok = this._exports.ft_out_ok() === 1;
      const exitCode = this._exports.ft_out_exit_code();
      const rawBytes = this._readOutputBytes();
      if (ok) {
        return {
          ok: true,
          exit_code: exitCode,
          bytes: rawBytes,
          error: null,
          envelope: null,
        };
      }
      const env = JSON.parse(utf8Decoder.decode(rawBytes));
      return {
        ok: false,
        exit_code: exitCode,
        bytes: new Uint8Array(0),
        error: env.error,
        envelope: env,
      };
    } catch (err) {
      const env = makeBridgeError(
        operation,
        1,
        "WASM_CALL_ERROR",
        "engine",
        `Wasm raw call '${operation}' failed: ${err && err.message ? err.message : err}`
      );
      return {
        ok: false,
        exit_code: 1,
        bytes: new Uint8Array(0),
        error: env.error,
        envelope: env,
      };
    }
  }

  inspectSession(sessionInput) {
    const notReady = this._requireReady("inspect");
    if (notReady) return notReady;
    const bytes = toUint8Array(sessionInput);
    const stageErr = this._stageSession(bytes);
    if (stageErr) return { ...stageErr, operation: "inspect" };
    return this._callJsonOp("inspect", () => {
      this._wasmCallCount += 1;
      return this._exports.ft_op_inspect();
    });
  }

  next(sessionInput) {
    const notReady = this._requireReady("next");
    if (notReady) return notReady;
    const bytes = toUint8Array(sessionInput);
    const stageErr = this._stageSession(bytes);
    if (stageErr) return { ...stageErr, operation: "next" };
    return this._callJsonOp("next", () => {
      this._wasmCallCount += 1;
      return this._exports.ft_op_next();
    });
  }

  analyze(sessionInput) {
    const notReady = this._requireReady("analyze");
    if (notReady) return notReady;
    const bytes = toUint8Array(sessionInput);
    const stageErr = this._stageSession(bytes);
    if (stageErr) return { ...stageErr, operation: "analyze" };
    return this._callJsonOp("analyze", () => {
      this._wasmCallCount += 1;
      return this._exports.ft_op_analyze();
    });
  }

  retest(sessionInput) {
    const notReady = this._requireReady("retest");
    if (notReady) return notReady;
    const bytes = toUint8Array(sessionInput);
    const stageErr = this._stageSession(bytes);
    if (stageErr) return { ...stageErr, operation: "retest" };
    return this._callJsonOp("retest", () => {
      this._wasmCallCount += 1;
      return this._exports.ft_op_retest();
    });
  }

  seal(sessionInput) {
    const notReady = this._requireReady("seal");
    if (notReady) return notReady;
    const bytes = toUint8Array(sessionInput);
    const stageErr = this._stageSession(bytes);
    if (stageErr) return { ...stageErr, operation: "seal" };
    return this._callJsonOp("seal", () => {
      this._wasmCallCount += 1;
      return this._exports.ft_op_seal();
    });
  }

  verify(sessionInput, manifestInput, expectedSha256 = "") {
    const notReady = this._requireReady("verify");
    if (notReady) return notReady;
    const sBytes = toUint8Array(sessionInput);
    const mBytes = toUint8Array(manifestInput);
    const expErr = this._stageExpected(expectedSha256);
    if (expErr) return expErr;
    const mErr = this._stageManifest(mBytes);
    if (mErr) return { ...mErr, operation: "verify" };
    const sErr = this._stageSession(sBytes);
    if (sErr) return { ...sErr, operation: "verify" };
    return this._callJsonOp("verify", () => {
      this._wasmCallCount += 1;
      return this._exports.ft_op_verify();
    });
  }

  exportNextJsonRaw(sessionInput) {
    const notReady = this._requireReady("export_next_json");
    if (notReady) return { ok: false, exit_code: 1, bytes: new Uint8Array(0), error: notReady.error, envelope: notReady };
    const stageErr = this._stageSession(toUint8Array(sessionInput));
    if (stageErr) return { ok: false, exit_code: 1, bytes: new Uint8Array(0), error: stageErr.error, envelope: stageErr };
    return this._callRawOp("export_next_json", () => {
      this._wasmCallCount += 1;
      return this._exports.ft_op_export_next_raw();
    });
  }

  exportAnalysisJson(sessionInput) {
    const notReady = this._requireReady("export_analysis_json");
    if (notReady) return { ok: false, exit_code: 1, bytes: new Uint8Array(0), error: notReady.error, envelope: notReady };
    const stageErr = this._stageSession(toUint8Array(sessionInput));
    if (stageErr) return { ok: false, exit_code: 1, bytes: new Uint8Array(0), error: stageErr.error, envelope: stageErr };
    return this._callRawOp("export_analysis_json", () => {
      this._wasmCallCount += 1;
      return this._exports.ft_op_export_analysis_json_raw();
    });
  }

  exportRetestJsonRaw(sessionInput) {
    const notReady = this._requireReady("export_retest_json");
    if (notReady) return { ok: false, exit_code: 1, bytes: new Uint8Array(0), error: notReady.error, envelope: notReady };
    const stageErr = this._stageSession(toUint8Array(sessionInput));
    if (stageErr) return { ok: false, exit_code: 1, bytes: new Uint8Array(0), error: stageErr.error, envelope: stageErr };
    return this._callRawOp("export_retest_json", () => {
      this._wasmCallCount += 1;
      return this._exports.ft_op_export_retest_json_raw();
    });
  }

  exportAnalysisMarkdown(sessionInput) {
    const notReady = this._requireReady("export_analysis_markdown");
    if (notReady) return { ok: false, exit_code: 1, bytes: new Uint8Array(0), error: notReady.error, envelope: notReady };
    const stageErr = this._stageSession(toUint8Array(sessionInput));
    if (stageErr) return { ok: false, exit_code: 1, bytes: new Uint8Array(0), error: stageErr.error, envelope: stageErr };
    return this._callRawOp("export_analysis_markdown", () => {
      this._wasmCallCount += 1;
      return this._exports.ft_op_export_analysis_markdown_raw();
    });
  }

  exportSealManifestRaw(sessionInput) {
    const notReady = this._requireReady("export_seal_manifest");
    if (notReady) return { ok: false, exit_code: 1, bytes: new Uint8Array(0), error: notReady.error, envelope: notReady };
    const stageErr = this._stageSession(toUint8Array(sessionInput));
    if (stageErr) return { ok: false, exit_code: 1, bytes: new Uint8Array(0), error: stageErr.error, envelope: stageErr };
    return this._callRawOp("export_seal_manifest", () => {
      this._wasmCallCount += 1;
      return this._exports.ft_op_export_seal_raw();
    });
  }

  exportVerifyJsonRaw(sessionInput, manifestInput, expectedSha256 = "") {
    const notReady = this._requireReady("export_verify_json");
    if (notReady) return { ok: false, exit_code: 1, bytes: new Uint8Array(0), error: notReady.error, envelope: notReady };
    const expErr = this._stageExpected(expectedSha256);
    if (expErr) return { ok: false, exit_code: expErr.exit_code, bytes: new Uint8Array(0), error: expErr.error, envelope: expErr };
    const mErr = this._stageManifest(toUint8Array(manifestInput));
    if (mErr) return { ok: false, exit_code: 1, bytes: new Uint8Array(0), error: mErr.error, envelope: mErr };
    const sErr = this._stageSession(toUint8Array(sessionInput));
    if (sErr) return { ok: false, exit_code: 1, bytes: new Uint8Array(0), error: sErr.error, envelope: sErr };
    return this._callRawOp("export_verify_json", () => {
      this._wasmCallCount += 1;
      return this._exports.ft_op_export_verify_json_raw();
    });
  }
}

export const defaultBridge = new FaultTrailWasmBridge();
export const initEngine = (opts) => defaultBridge.initEngine(opts);
export const inspectSession = (s) => defaultBridge.inspectSession(s);
export const next = (s) => defaultBridge.next(s);
export const analyze = (s) => defaultBridge.analyze(s);
export const retest = (s) => defaultBridge.retest(s);
export const seal = (s) => defaultBridge.seal(s);
export const verify = (s, m, e) => defaultBridge.verify(s, m, e);
export const exportAnalysisJson = (s) => defaultBridge.exportAnalysisJson(s);
export const exportAnalysisMarkdown = (s) => defaultBridge.exportAnalysisMarkdown(s);
