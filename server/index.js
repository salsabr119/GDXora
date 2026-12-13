// GDXora app server — runs the same build anywhere (container, VM, Cloud Run) without Vercel:
//   • serves dist/ (the Vite build): hashed /assets/* cached for a year, index.html never cached,
//     unknown extension-less paths fall back to index.html (SPA);
//   • routes /api/** to the handler files in api/ exactly like Vercel (see server/router.js),
//     with Vercel-compatible req.query / req.body and per-route time limits (vercel.json maxDuration);
//   • optional in-process scheduler for the cron jobs in vercel.json (CRON_ENABLED=1, see server/cron.js);
//   • GET /healthz for container health checks.
// Plain node:http, no framework. Start: `npm start` (after `npm run build`).
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath, pathToFileURL } from "node:url";
import { buildRoutes, matchRoute, maxDurationFor } from "./router.js";
import { cronJobs, startScheduler, nextRun } from "./cron.js";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");

const MIME = {
  ".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".mjs": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8", ".json": "application/json; charset=utf-8", ".map": "application/json; charset=utf-8",
  ".svg": "image/svg+xml", ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".gif": "image/gif",
  ".webp": "image/webp", ".ico": "image/x-icon", ".woff": "font/woff", ".woff2": "font/woff2", ".ttf": "font/ttf",
  ".txt": "text/plain; charset=utf-8", ".xml": "application/xml; charset=utf-8", ".pdf": "application/pdf",
  ".xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", ".webmanifest": "application/manifest+json",
  ".wasm": "application/wasm", ".mp4": "video/mp4",
};
const COMPRESSIBLE = /^(text\/|application\/(json|javascript|xml|manifest\+json)|image\/svg)/;
const SECURITY_HEADERS = { "X-Content-Type-Options": "nosniff", "Referrer-Policy": "strict-origin-when-cross-origin" };

const intEnv = (v, d) => { const n = Number.parseInt(v, 10); return Number.isFinite(n) && n > 0 ? n : d; };

function readVercelConfig(root) {
  try { return JSON.parse(fs.readFileSync(path.join(root, "vercel.json"), "utf8")); } catch { return {}; }
}

/** <script> that hands the browser its Supabase URL/key at run time (same bundle for every install) */
export function runtimeConfigScript(env = process.env) {
  const cfg = {};
  const url = env.PUBLIC_SUPABASE_URL, key = env.PUBLIC_SUPABASE_ANON_KEY;
  if (url) cfg.supabaseUrl = url;
  if (key) cfg.supabaseAnonKey = key;
  if (!Object.keys(cfg).length) return "";
  const json = JSON.stringify(cfg).replace(/</g, "\\u003c").replace(/[\u2028\u2029]/g, "");
  return `<script>window.__GDX_CONFIG__=${json}</script>`;
}

// ── request/response compatibility with Vercel's Node runtime ───────────────────────────────
class BodyError extends Error { constructor(status, msg) { super(msg); this.status = status; } }

async function readRaw(req, limit) {
  const chunks = []; let size = 0;
  for await (const c of req) {
    size += c.length;
    if (size > limit) throw new BodyError(413, "request body too large");
    chunks.push(c);
  }
  return Buffer.concat(chunks);
}

/** Vercel's req.body: parsed by content-type on first access; invalid JSON → 400 */
export function parseBody(raw, contentType = "") {
  if (!raw || !raw.length) return undefined;
  const type = String(contentType).split(";")[0].trim().toLowerCase();
  if (type === "application/json" || type.endsWith("+json")) {
    try { return JSON.parse(raw.toString("utf8")); } catch { throw new BodyError(400, "invalid JSON body"); }
  }
  if (type === "application/x-www-form-urlencoded") return Object.fromEntries(new URLSearchParams(raw.toString("utf8")));
  if (type.startsWith("text/")) return raw.toString("utf8");
  if (type === "application/octet-stream") return raw;
  return undefined;                                   // no/unknown type: handlers read the raw stream (readJson)
}

/** decorate node's req/res like Vercel does (req.query, req.body, req.cookies, res.status/json/send) */
export function decorate(req, res, { url, params, raw }) {
  const query = {};
  for (const [k, v] of url.searchParams) query[k] = k in query ? [].concat(query[k], v) : v;
  Object.assign(query, params);
  req.query = query;
  let parsed, done = false;
  Object.defineProperty(req, "body", {
    configurable: true, enumerable: true,
    get() { if (!done) { parsed = parseBody(raw, req.headers["content-type"]); done = true; } return parsed; },
    set(v) { parsed = v; done = true; },
  });
  // the stream is already consumed: handlers that read it again (readJson) get the buffered bytes
  req[Symbol.asyncIterator] = async function* () { if (raw?.length) yield raw; };
  Object.defineProperty(req, "cookies", { configurable: true, enumerable: true, get() {
    return Object.fromEntries(String(req.headers.cookie || "").split(";").map((c) => c.trim().split("="))
      .filter(([k]) => k).map(([k, ...v]) => [k, decodeURIComponent(v.join("="))]));
  } });
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => {
    if (!res.getHeader("Content-Type")) res.setHeader("Content-Type", "application/json; charset=utf-8");
    res.end(JSON.stringify(body)); return res;
  };
  res.send = (body) => {
    if (body === undefined || body === null) { res.end(); return res; }
    if (Buffer.isBuffer(body)) { if (!res.getHeader("Content-Type")) res.setHeader("Content-Type", "application/octet-stream"); res.end(body); return res; }
    if (typeof body === "object") return res.json(body);
    if (!res.getHeader("Content-Type")) res.setHeader("Content-Type", "text/html; charset=utf-8");
    res.end(String(body)); return res;
  };
  res.redirect = (a, b) => { const [code, loc] = typeof a === "number" ? [a, b] : [307, a]; res.statusCode = code; res.setHeader("Location", loc); res.end(); return res; };
  return req;
}

function sendJson(res, status, body) {
  if (res.headersSent) { res.end(); return; }
  res.statusCode = status;
  res.setHeader("Content-Type", "application/json; charset=utf-8");
  res.setHeader("Cache-Control", "no-store");
  res.end(JSON.stringify(body));
}

// ── server ───────────────────────────────────────────────────────────────────────────────────
export function createApp({ root = ROOT, env = process.env, log = console } = {}) {
  const dist = path.join(root, "dist");
  const apiDir = path.join(root, "api");
  const vercel = readVercelConfig(root);
  const routes = fs.existsSync(apiDir) ? buildRoutes(apiDir) : [];
  const defaultTimeout = intEnv(env.API_TIMEOUT_SECONDS, 30);
  const bodyLimit = intEnv(env.API_BODY_LIMIT_BYTES, 4.5 * 1024 * 1024);
  const modules = new Map();
  const load = (file) => {
    if (!modules.has(file)) modules.set(file, import(pathToFileURL(file).href).catch((e) => { modules.delete(file); throw e; }));
    return modules.get(file);
  };

  // index.html with the run-time config, read once
  let indexHtml = null;
  const indexFile = path.join(dist, "index.html");
  if (fs.existsSync(indexFile)) {
    const script = runtimeConfigScript(env);
    const html = fs.readFileSync(indexFile, "utf8");
    indexHtml = Buffer.from(script ? html.replace("</head>", `${script}</head>`) : html);
  }
  const zcache = new Map();
  function compressed(key, buf, enc) {
    const k = `${enc}:${key}`;
    if (!zcache.has(k)) {
      const out = enc === "br"
        ? zlib.brotliCompressSync(buf, { params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 9 } })
        : zlib.gzipSync(buf, { level: 9 });
      if (zcache.size > 500) zcache.clear();
      zcache.set(k, out);
    }
    return zcache.get(k);
  }

  function sendStatic(req, res, key, buf, type, cache) {
    res.statusCode = 200;
    res.setHeader("Content-Type", type);
    res.setHeader("Cache-Control", cache);
    for (const [k, v] of Object.entries(SECURITY_HEADERS)) res.setHeader(k, v);
    let body = buf;
    if (COMPRESSIBLE.test(type) && buf.length > 1024 && buf.length < 8 * 1024 * 1024) {
      res.setHeader("Vary", "Accept-Encoding");
      const ae = String(req.headers["accept-encoding"] || "");
      const enc = /\bbr\b/.test(ae) ? "br" : /\bgzip\b/.test(ae) ? "gzip" : null;
      if (enc) { body = compressed(key, buf, enc); res.setHeader("Content-Encoding", enc); }
    }
    res.setHeader("Content-Length", body.length);
    res.end(req.method === "HEAD" ? undefined : body);
  }

  function serveIndex(req, res) {
    if (!indexHtml) return sendJson(res, 503, { error: "the app is not built (run npm run build)" });
    sendStatic(req, res, "/index.html", indexHtml, MIME[".html"], "no-cache");
  }

  async function serveFile(req, res, pathname) {
    if (req.method !== "GET" && req.method !== "HEAD") { res.setHeader("Allow", "GET, HEAD"); return sendJson(res, 405, { error: "method not allowed" }); }
    let rel;
    try { rel = decodeURIComponent(pathname); } catch { return sendJson(res, 400, { error: "bad path" }); }
    if (rel === "/" || rel === "/index.html") return serveIndex(req, res);
    const file = path.join(dist, path.normalize(rel));
    if (!file.startsWith(dist + path.sep) || rel.includes("\0")) return sendJson(res, 404, { error: "not found" });
    let st = null;
    try { st = await fs.promises.stat(file); } catch { /* not a file */ }
    if (!st?.isFile()) {
      // SPA fallback for app routes; a missing file with an extension is a real 404
      if (!path.extname(rel)) return serveIndex(req, res);
      res.setHeader("Cache-Control", "no-cache");
      return sendJson(res, 404, { error: "not found" });
    }
    const type = MIME[path.extname(file).toLowerCase()] || "application/octet-stream";
    const immutable = rel.startsWith("/assets/");          // Vite content-hashed file names
    const buf = await fs.promises.readFile(file);
    sendStatic(req, res, rel, buf, type, immutable ? "public, max-age=31536000, immutable" : "public, max-age=3600");
  }

  async function serveApi(req, res, url) {
    const started = Date.now();
    const m = matchRoute(routes, url.pathname);
    if (!m) return sendJson(res, 404, { error: "not found" });
    const rel = path.relative(root, m.route.file);
    const seconds = maxDurationFor(rel, vercel.functions, defaultTimeout);
    let timer;
    res.on("finish", () => log.log?.(`${req.method} ${url.pathname} ${res.statusCode} ${Date.now() - started}ms`));
    try {
      const raw = ["GET", "HEAD", "OPTIONS"].includes(req.method) ? Buffer.alloc(0) : await readRaw(req, bodyLimit);
      decorate(req, res, { url, params: m.params, raw });
      const mod = await load(m.route.file);
      const handler = mod.default;
      if (typeof handler !== "function") throw new Error(`${rel} has no default export`);
      await Promise.race([
        Promise.resolve(handler(req, res)),
        new Promise((_, reject) => { timer = setTimeout(() => reject(new BodyError(504, `function timed out after ${seconds}s`)), seconds * 1000); }),
      ]);
      // a handler that returned without ending the response (streaming handlers end it themselves later)
    } catch (e) {
      const status = e instanceof BodyError ? e.status : e?.status && e.status >= 400 && e.status < 600 ? e.status : 500;
      if (status >= 500) log.error?.(`${req.method} ${url.pathname}:`, e?.stack || e);
      if (!res.writableEnded) sendJson(res, status, { error: status >= 500 && status !== 504 ? "internal error" : e.message });
    } finally {
      clearTimeout(timer);
    }
  }

  const handle = async (req, res) => {
    let url;
    try { url = new URL(req.url, "http://localhost"); } catch { return sendJson(res, 400, { error: "bad request" }); }
    try {
      if (url.pathname === "/healthz") return sendJson(res, 200, { ok: true });
      if (url.pathname === "/api" || url.pathname.startsWith("/api/")) return await serveApi(req, res, url);
      return await serveFile(req, res, url.pathname);
    } catch (e) {
      log.error?.(e);
      if (!res.writableEnded) sendJson(res, 500, { error: "internal error" });
    }
  };
  return { handle, routes, vercel };
}

export function start({ env = process.env, log = console } = {}) {
  const port = intEnv(env.PORT, 3000);
  const host = env.HOST || "0.0.0.0";
  const app = createApp({ env, log });
  const server = http.createServer(app.handle);
  server.keepAliveTimeout = 65000;                       // longer than typical proxy idle timeouts
  server.headersTimeout = 66000;
  server.requestTimeout = 0;                             // per-route limits apply instead

  let scheduler = null;
  server.listen(port, host, () => {
    log.log(`GDXora listening on http://${host}:${port} · ${app.routes.length} API routes`);
    if (/^(1|true|yes)$/i.test(env.CRON_ENABLED || "")) {
      const jobs = cronJobs(app.vercel);
      if (!env.CRON_SECRET) log.warn("CRON_ENABLED is set but CRON_SECRET is not — scheduler not started");
      else if (jobs.length) {
        const call = async (p) => {
          const r = await fetch(`http://127.0.0.1:${port}${p}`, { headers: { authorization: `Bearer ${env.CRON_SECRET}` } });
          await r.arrayBuffer();
          return r;
        };
        scheduler = startScheduler(jobs, call, { log });
        for (const j of jobs) log.log(`cron ${j.path} "${j.schedule}" (UTC) next ${nextRun(j.cron)?.toISOString()}`);
      }
    }
  });
  const shutdown = (sig) => {
    log.log(`${sig}: shutting down`);
    scheduler?.stop();
    server.close(() => process.exit(0));
    setTimeout(() => process.exit(0), 10000).unref();
  };
  process.on("SIGTERM", () => shutdown("SIGTERM"));
  process.on("SIGINT", () => shutdown("SIGINT"));
  return server;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) start();
