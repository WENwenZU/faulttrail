// Zero-dependency Chromium/Edge CDP helper using Node.js native WebSocket.
// Used exclusively by local verification scripts (`wasm_cli_parity.mjs`,
// `browser_regression.mjs`); never bundled into `web/dist/`.

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawn } from "node:child_process";

function isExecutableFile(file) {
  try {
    if (!fs.statSync(file).isFile()) return false;
    fs.accessSync(file, fs.constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

export function findBrowserExecutable(envPath = process.env.FAULTTRAIL_BROWSER) {
  if (envPath) {
    const file = path.resolve(envPath);
    if (!isExecutableFile(file)) {
      throw new Error("FAULTTRAIL_BROWSER must point to an executable browser file.");
    }
    return file;
  }

  const candidates =
    process.platform === "win32"
      ? [process.env.ProgramFiles, process.env["ProgramFiles(x86)"], process.env.LOCALAPPDATA]
          .filter(Boolean)
          .flatMap((root) => [
            path.join(root, "Google", "Chrome", "Application", "chrome.exe"),
            path.join(root, "Microsoft", "Edge", "Application", "msedge.exe"),
          ])
      : process.platform === "darwin"
      ? [
          "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
          "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
        ]
      : [
          "/usr/bin/google-chrome",
          "/usr/bin/chromium",
          "/usr/bin/chromium-browser",
          "/usr/bin/microsoft-edge",
        ];

  for (const p of candidates) {
    if (isExecutableFile(p)) return p;
  }
  throw new Error(
    "No Chromium/Chrome/Edge executable found. Set FAULTTRAIL_BROWSER to override."
  );
}

export async function launchBrowser() {
  const exe = findBrowserExecutable();
  const userDataDir = fs.mkdtempSync(path.join(os.tmpdir(), "ft-cdp-"));

  const proc = spawn(
    exe,
    [
      "--headless=new",
      "--disable-gpu",
      ...(process.platform === "linux" ? ["--no-sandbox", "--disable-dev-shm-usage"] : []),
      "--no-first-run",
      "--no-default-browser-check",
      "--remote-debugging-port=0",
      `--user-data-dir=${userDataDir}`,
      "about:blank",
    ],
    { stdio: ["ignore", "pipe", "pipe"] }
  );

  const wsUrl = await new Promise((resolve, reject) => {
    let stderrBuf = "";
    const timer = setTimeout(() => {
      reject(new Error(`Timed out waiting for DevTools URL. stderr:\n${stderrBuf}`));
    }, 15000);

    proc.once("error", (err) => {
      clearTimeout(timer);
      reject(new Error(`Browser launch failed (${err.code || "unknown error"}).`));
    });
    proc.stderr.on("data", (chunk) => {
      stderrBuf += chunk.toString("utf8");
      const m = stderrBuf.match(/DevTools listening on (ws:\/\/[^\s]+)/);
      if (m) {
        clearTimeout(timer);
        resolve(m[1]);
      }
    });
    proc.on("exit", (code) => {
      clearTimeout(timer);
      reject(new Error(`Browser exited prematurely (${code}). stderr:\n${stderrBuf}`));
    });
  });

  const httpBase = wsUrl.replace(/^ws:/, "http:").replace(/\/devtools\/browser\/.*$/, "");
  const versionResp = await fetch(`${httpBase}/json/version`);
  const versionInfo = await versionResp.json();

  const targetsResp = await fetch(`${httpBase}/json/list`);
  const targets = await targetsResp.json();
  const pageTarget = targets.find((t) => t.type === "page" && t.webSocketDebuggerUrl);
  if (!pageTarget) {
    throw new Error("No page target found in headless browser");
  }

  const ws = new WebSocket(pageTarget.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    ws.addEventListener("open", () => resolve());
    ws.addEventListener("error", (e) => reject(e));
  });

  let nextId = 1;
  const pending = new Map();
  const eventListeners = new Map();

  ws.addEventListener("message", (evt) => {
    const msg = JSON.parse(String(evt.data));
    if (msg.id !== undefined && pending.has(msg.id)) {
      const { resolve, reject, timer } = pending.get(msg.id);
      clearTimeout(timer);
      pending.delete(msg.id);
      if (msg.error) {
        reject(new Error(`CDP ${msg.error.code}: ${msg.error.message}`));
      } else {
        resolve(msg.result);
      }
    } else if (msg.method) {
      const list = eventListeners.get(msg.method);
      if (list) {
        for (const fn of list) fn(msg.params);
      }
    }
  });

  ws.addEventListener("close", () => {
    for (const { reject, timer } of pending.values()) {
      clearTimeout(timer);
      reject(new Error("Browser disconnected during CDP request"));
    }
    pending.clear();
  });

  function send(method, params = {}) {
    const id = nextId++;
    return new Promise((resolve, reject) => {
      if (ws.readyState !== WebSocket.OPEN) return reject(new Error("CDP connection closed"));
      const timer = setTimeout(() => {
        pending.delete(id);
        reject(new Error("CDP request timed out: " + method));
      }, 60000);
      pending.set(id, { resolve, reject, timer });
      ws.send(JSON.stringify({ id, method, params }));
    });
  }

  function on(method, fn) {
    if (!eventListeners.has(method)) eventListeners.set(method, []);
    eventListeners.get(method).push(fn);
  }

  await send("Page.enable");
  await send("Runtime.enable");
  await send("Network.enable");
  await send("Emulation.setDeviceMetricsOverride", {
    width: 1280,
    height: 980,
    deviceScaleFactor: 1,
    mobile: false,
  });

  async function navigateAndWait(url) {
    let timer;
    let handler;
    const loadPromise = new Promise((resolve, reject) => {
      handler = resolve;
      timer = setTimeout(() => reject(new Error("Page load timed out")), 30000);
      on("Page.loadEventFired", handler);
    });
    try {
      await Promise.all([send("Page.navigate", { url }), loadPromise]);
    } finally {
      clearTimeout(timer);
      const listeners = eventListeners.get("Page.loadEventFired");
      eventListeners.set("Page.loadEventFired", listeners.filter(fn => fn !== handler));
    }
  }

  async function evaluate(expression) {
    const res = await send("Runtime.evaluate", {
      expression,
      awaitPromise: true,
      returnByValue: true,
    });
    if (res.exceptionDetails) {
      const desc =
        res.exceptionDetails.exception?.description ||
        res.exceptionDetails.text ||
        "Runtime.evaluate exception";
      throw new Error(desc);
    }
    return res.result ? res.result.value : undefined;
  }

  async function waitForCondition(expression, timeoutMs = 10000) {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      const ok = await evaluate(expression);
      if (ok) return true;
      await new Promise((r) => setTimeout(r, 50));
    }
    throw new Error(`Timed out waiting for condition: ${expression}`);
  }

  async function screenshot(filePath) {
    const metrics = await send("Page.getLayoutMetrics");
    const content = metrics.cssContentSize || metrics.contentSize || { width: 1440, height: 1000 };
    const width = Math.ceil(content.width);
    const height = Math.ceil(content.height);
    const { data } = await send("Page.captureScreenshot", {
      format: "png",
      fromSurface: true,
      captureBeyondViewport: true,
      clip: { x: 0, y: 0, width, height, scale: 1 },
    });
    fs.mkdirSync(path.dirname(filePath), { recursive: true });
    fs.writeFileSync(filePath, Buffer.from(data, "base64"));
  }

  async function close() {
    try {
      ws.close();
    } catch (_) {}
    try {
      proc.kill();
    } catch (_) {}
    await new Promise((r) => setTimeout(r, 250));
    try {
      fs.rmSync(userDataDir, { recursive: true, force: true });
    } catch (_) {}
  }

  return {
    browserVersion: versionInfo.Browser || "unknown",
    userAgent: versionInfo["User-Agent"] || "unknown",
    send,
    on,
    navigateAndWait,
    evaluate,
    waitForCondition,
    screenshot,
    close,
  };
}
