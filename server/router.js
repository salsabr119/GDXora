// File-based routing for api/** — the same rules Vercel applies to Node functions,
// so the handler files run unchanged on Vercel and in this server:
//   api/invite.js              → /api/invite
//   api/foo/index.js           → /api/foo
//   api/zatca/[id].js          → /api/zatca/:id                 (one segment, req.query.id)
//   api/v1/[...path].js        → /api/v1/a/b/c                  (one or more, req.query.path = ["a","b","c"])
//   api/v1/[[...path]].js      → /api/v1 and /api/v1/a/b        (zero or more)
// Files and folders starting with "_" or "." are private helpers, never routes.
// Static segments win over dynamic ones, dynamic over catch-alls (most specific first).
import fs from "node:fs";
import path from "node:path";

const EXT = /\.(m?js)$/;

/** every routable handler file under apiDir → [{ file, pattern: [...segments], ... }] sorted by specificity */
export function buildRoutes(apiDir, { mount = "api" } = {}) {
  const routes = [];
  const walk = (dir, segs) => {
    for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
      if (ent.name.startsWith("_") || ent.name.startsWith(".") || ent.name === "node_modules") continue;
      const full = path.join(dir, ent.name);
      if (ent.isDirectory()) { walk(full, [...segs, ent.name]); continue; }
      if (!EXT.test(ent.name) || /\.(test|spec)\.m?js$/.test(ent.name) || ent.name.endsWith(".d.ts")) continue;
      const base = ent.name.replace(EXT, "");
      routes.push(makeRoute(full, base === "index" ? segs : [...segs, base], mount));
    }
  };
  walk(apiDir, []);
  return sortRoutes(routes);
}

/** a route from its path segments (exported for tests) */
export function makeRoute(file, segs, mount = "api") {
  const parts = segs.map((s) => {
    let m;
    if ((m = /^\[\[\.\.\.([^\]]+)\]\]$/.exec(s))) return { kind: "optional-catchall", name: m[1] };
    if ((m = /^\[\.\.\.([^\]]+)\]$/.exec(s))) return { kind: "catchall", name: m[1] };
    if ((m = /^\[([^\]]+)\]$/.exec(s))) return { kind: "param", name: m[1] };
    return { kind: "static", value: s };
  });
  return { file, parts, path: `/${[mount, ...segs].join("/")}` };
}

const RANK = { static: 0, param: 1, catchall: 2, "optional-catchall": 3 };
export function sortRoutes(routes) {
  const key = (r) => r.parts.map((p) => RANK[p.kind]);
  return routes.sort((a, b) => {
    const ka = key(a), kb = key(b);
    for (let i = 0; i < Math.max(ka.length, kb.length); i++) {
      if (ka[i] === undefined) return -1;          // shorter (exact) first
      if (kb[i] === undefined) return 1;
      if (ka[i] !== kb[i]) return ka[i] - kb[i];
    }
    return a.path.localeCompare(b.path);
  });
}

/**
 * Find the handler for a URL path ("/api/v1/invoices/1").
 * @returns {{ route, params } | null}  params: one string per [x], an array for [...x]
 */
export function matchRoute(routes, pathname, { mount = "api" } = {}) {
  let segs;
  try { segs = pathname.split("/").filter(Boolean).map(decodeURIComponent); } catch { return null; }
  if (segs[0] !== mount) return null;
  segs = segs.slice(1);
  if (segs.some((s) => s === "." || s === ".." || s.startsWith("_"))) return null;
  for (const route of routes) {
    const params = {};
    let i = 0, ok = true;
    for (const p of route.parts) {
      if (p.kind === "static") { if (segs[i] !== p.value) { ok = false; break; } i++; }
      else if (p.kind === "param") { if (segs[i] === undefined) { ok = false; break; } params[p.name] = segs[i++]; }
      else if (p.kind === "catchall") { if (i >= segs.length) { ok = false; break; } params[p.name] = segs.slice(i); i = segs.length; }
      else { params[p.name] = segs.slice(i); i = segs.length; }
    }
    if (ok && i === segs.length) return { route, params };
  }
  return null;
}

/** vercel.json "functions" globs ("api/zatca/*.js") → seconds for a handler file relative to the project root */
export function maxDurationFor(relFile, functions = {}, fallback = 30) {
  const rel = relFile.split(path.sep).join("/");
  for (const [glob, cfg] of Object.entries(functions || {})) {
    if (cfg && Number.isFinite(cfg.maxDuration) && globToRegExp(glob).test(rel)) return cfg.maxDuration;
  }
  return fallback;
}

export function globToRegExp(glob) {
  let re = "";
  for (let i = 0; i < glob.length; i++) {
    const c = glob[i];
    if (c === "*" && glob[i + 1] === "*") { re += ".*"; i++; if (glob[i + 1] === "/") i++; }
    else if (c === "*") re += "[^/]*";
    else if (c === "?") re += "[^/]";
    else re += c.replace(/[.+^${}()|[\]\\]/g, "\\$&");
  }
  return new RegExp(`^${re}$`);
}
