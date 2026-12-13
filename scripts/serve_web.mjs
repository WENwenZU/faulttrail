#!/usr/bin/env node
// Lightweight static HTTP server for FaultTrail web/dist.
// Listens strictly on 127.0.0.1 and supports both root (`/`) and subpath
// (`/faulttrail/`) hosting to prepare for GitHub Pages deployment.
//
// Usage:
//   node scripts/serve_web.mjs [--port 4173] [--base-path /] [--root web/dist]

import fs from "node:fs";
import path from "node:path";
import http from "node:http";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const repoRoot = path.resolve(__dirname, "..");

const MIME_TYPES = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".wasm": "application/wasm",
  ".json": "application/json; charset=utf-8",
  ".md": "text/markdown; charset=utf-8",
  ".session": "text/plain; charset=utf-8",
  ".txt": "text/plain; charset=utf-8",
};

function normalizeBasePath(raw) {
  if (!raw || raw === "/") return "/";
  let b = raw.startsWith("/") ? raw : `/${raw}`;
  if (!b.endsWith("/")) b += "/";
  return b;
}

export function createStaticServer({
  rootDir = path.join(repoRoot, "web", "dist"),
  basePath = "/",
  host = "127.0.0.1",
  port = 0,
  overrideHandler = null,
} = {}) {
  const absRoot = path.resolve(rootDir);
  const normBase = normalizeBasePath(basePath);

  const server = http.createServer((req, res) => {
    try {
      const reqUrl = new URL(req.url || "/", `http://${host}`);
      const pathname = decodeURIComponent(reqUrl.pathname);

      if (overrideHandler) {
        const handled = overrideHandler(req, res, pathname);
        if (handled) return;
      }

      if (normBase !== "/" && pathname === normBase.slice(0, -1)) {
        res.writeHead(302, { Location: normBase });
        res.end();
        return;
      }

      if (!pathname.startsWith(normBase)) {
        res.writeHead(404, { "Content-Type": "text/plain; charset=utf-8" });
        res.end("Not Found");
        return;
      }

      let rel = pathname.slice(normBase.length);
      if (rel === "" || rel.endsWith("/")) {
        rel += "index.html";
      }

      const targetPath = path.resolve(absRoot, rel);
      if (
        targetPath !== absRoot &&
        !targetPath.startsWith(absRoot + path.sep)
      ) {
        res.writeHead(403, { "Content-Type": "text/plain; charset=utf-8" });
        res.end("Forbidden");
        return;
      }

      if (!fs.existsSync(targetPath) || !fs.statSync(targetPath).isFile()) {
        res.writeHead(404, { "Content-Type": "text/plain; charset=utf-8" });
        res.end("Not Found");
        return;
      }

      const ext = path.extname(targetPath).toLowerCase();
      const contentType = MIME_TYPES[ext] || "application/octet-stream";
      const data = fs.readFileSync(targetPath);
      res.writeHead(200, {
        "Content-Type": contentType,
        "Content-Length": String(data.length),
        "Cache-Control": "no-store",
      });
      res.end(data);
    } catch (err) {
      res.writeHead(500, { "Content-Type": "text/plain; charset=utf-8" });
      res.end(`Server error: ${err && err.message ? err.message : err}`);
    }
  });

  return new Promise((resolve, reject) => {
    server.on("error", reject);
    server.listen(port, host, () => {
      const addr = server.address();
      const actualPort = typeof addr === "object" && addr ? addr.port : port;
      resolve({
        server,
        host,
        port: actualPort,
        basePath: normBase,
        url: `http://${host}:${actualPort}${normBase}`,
        close: () =>
          new Promise((done) => {
            server.close(() => done());
          }),
      });
    });
  });
}

// CLI entrypoint when executed directly
if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
  let port = 4173;
  let basePath = "/";
  let rootDir = path.join(repoRoot, "web", "dist");
  const args = process.argv.slice(2);
  for (let i = 0; i < args.length; i++) {
    if (args[i] === "--port" && args[i + 1]) {
      port = Number(args[++i]);
    } else if (args[i] === "--base-path" && args[i + 1]) {
      basePath = args[++i];
    } else if (args[i] === "--root" && args[i + 1]) {
      rootDir = path.resolve(repoRoot, args[++i]);
    }
  }
  if (!fs.existsSync(rootDir)) {
    console.error(`Root directory not found: ${rootDir}. Run 'node scripts/build_web.mjs' first.`);
    process.exit(1);
  }
  const srv = await createStaticServer({ rootDir, basePath, port });
  console.log(`Serving ${rootDir} at ${srv.url} (loopback only)`);
}
