import { describe, it, expect, beforeAll, afterAll } from "vitest";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import http from "node:http";
import { buildRoutes, matchRoute, maxDurationFor, globToRegExp } from "../server/router.js";
import { createApp, parseBody, runtimeConfigScript } from "../server/index.js";

const API = path.resolve(__dirname, "../api");
const rel = (m) => m && path.relative(path.resolve(__dirname, ".."), m.route.file).split(path.sep).join("/");

describe("api file routing (as on Vercel)", () => {
  const routes = buildRoutes(API);

  it("maps every public handler file and nothing private", () => {
    const files = routes.map((r) => path.relative(API, r.file).split(path.sep).join("/")).sort();
    expect(files).toEqual(["cron/notifications.js", "cron/webhooks.js", "invite.js", "mfa-recover.js",
                           "v1/[...path].js", "v1/index.js", "zatca/onboard.js", "zatca/submit.js"]);
  });

  it("resolves paths to handler files", () => {
    expect(rel(matchRoute(routes, "/api/invite"))).toBe("api/invite.js");
    expect(rel(matchRoute(routes, "/api/mfa-recover"))).toBe("api/mfa-recover.js");
    expect(rel(matchRoute(routes, "/api/zatca/submit"))).toBe("api/zatca/submit.js");
    expect(rel(matchRoute(routes, "/api/cron/webhooks"))).toBe("api/cron/webhooks.js");
    expect(rel(matchRoute(routes, "/api/zatca/submit/"))).toBe("api/zatca/submit.js");
  });

  it("catch-all collects one or more segments, decoded", () => {
    const m = matchRoute(routes, "/api/v1/invoices/abc/xml");
    expect(rel(m)).toBe("api/v1/[...path].js");
    expect(m.params).toEqual({ path: ["invoices", "abc", "xml"] });
    expect(matchRoute(routes, "/api/v1/customers%20x").params.path).toEqual(["customers x"]);
    expect(matchRoute(routes, "/api/v1").route.file).toMatch(/v1[\\/]index\.js$/); // bare /api/v1 → index.js (re-exports the catch-all)
  });

  it("never routes _-prefixed helpers, unknown paths or traversal", () => {
    for (const p of ["/api/_lib", "/api/_lib.js", "/api/_zatca", "/api/v1/_router", "/api/v1/x/_openapi",
                     "/api/nope", "/api/zatca", "/api/zatca/submit/extra", "/api/../server/index", "/assets/x.js", "/api/%E0%A4%A"])
      expect(matchRoute(routes, p), p).toBeNull();
  });

  it("prefers static over dynamic over catch-all; optional catch-all matches zero segments", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "gdx-routes-"));
    const touch = (f) => { fs.mkdirSync(path.dirname(path.join(dir, f)), { recursive: true }); fs.writeFileSync(path.join(dir, f), "export default () => {}"); };
    ["a/[...rest].js", "a/[id].js", "a/new.js", "b/[[...all]].js", "c/index.js", "_private/x.js", "a/_h.js", ".hidden.js", "a/x.test.js", "notes.md"].forEach(touch);
    const r = buildRoutes(dir);
    const f = (p) => { const m = matchRoute(r, p); return m && [path.relative(dir, m.route.file), m.params]; };
    expect(f("/api/a/new")).toEqual(["a/new.js", {}]);
    expect(f("/api/a/42")).toEqual(["a/[id].js", { id: "42" }]);
    expect(f("/api/a/42/x")).toEqual(["a/[...rest].js", { rest: ["42", "x"] }]);
    expect(f("/api/b")).toEqual(["b/[[...all]].js", { all: [] }]);
    expect(f("/api/b/1/2")).toEqual(["b/[[...all]].js", { all: ["1", "2"] }]);
    expect(f("/api/c")).toEqual(["c/index.js", {}]);
    expect(r.map((x) => x.path).sort()).toEqual(["/api/a/[...rest]", "/api/a/[id]", "/api/a/new", "/api/b/[[...all]]", "/api/c"]);
    fs.rmSync(dir, { recursive: true, force: true });
  });

  it("per-route time limits come from vercel.json functions", () => {
    const fns = JSON.parse(fs.readFileSync(path.resolve(__dirname, "../vercel.json"), "utf8")).functions;
    expect(maxDurationFor("api/zatca/onboard.js", fns, 30)).toBe(60);
    expect(maxDurationFor("api/cron/webhooks.js", fns, 30)).toBe(60);
    expect(maxDurationFor("api/invite.js", fns, 30)).toBe(30);
    expect(globToRegExp("api/**/*.js").test("api/v1/[...path].js")).toBe(true);
    expect(globToRegExp("api/*.js").test("api/v1/x.js")).toBe(false);
  });
});

describe("request body like Vercel's req.body", () => {
  it("parses by content type", () => {
    expect(parseBody(Buffer.from('{"a":1}'), "application/json; charset=utf-8")).toEqual({ a: 1 });
    expect(parseBody(Buffer.from("a=1&b=x"), "application/x-www-form-urlencoded")).toEqual({ a: "1", b: "x" });
    expect(parseBody(Buffer.from("hi"), "text/plain")).toBe("hi");
    expect(parseBody(Buffer.alloc(0), "application/json")).toBeUndefined();
    expect(parseBody(Buffer.from('{"a":1}'), "")).toBeUndefined();         // handlers read the stream (readJson)
    expect(() => parseBody(Buffer.from("{oops"), "application/json")).toThrow(/invalid JSON/);
  });
  it("hands the browser only the public URL/key, script-safe", () => {
    expect(runtimeConfigScript({})).toBe("");
    const s = runtimeConfigScript({ PUBLIC_SUPABASE_ANON_KEY: "k</script>", SUPABASE_SERVICE_ROLE_KEY: "secret" });
    expect(s).toContain("\\u003c/script>");
    expect(s).not.toContain("secret");
  });
});

describe("server", () => {
  let server, base, root;
  beforeAll(async () => {
    root = fs.mkdtempSync(path.join(__dirname, ".tmp-app-"));        // inside the project: vitest only loads modules from here
    const w = (f, s) => { fs.mkdirSync(path.dirname(path.join(root, f)), { recursive: true }); fs.writeFileSync(path.join(root, f), s); };
    w("dist/index.html", "<html><head></head><body>app</body></html>");
    w("dist/assets/main-abc123.js", "console.log(1)");
    w("dist/logo.png", "png");
    w("api/echo/[...p].js", "export default async (req, res) => { let raw=''; if (!req.body) for await (const c of req) raw += c; res.setHeader('content-type','application/json'); res.end(JSON.stringify({ q: req.query, body: req.body ?? null, raw, method: req.method })); }");
    w("api/slow.js", "export default (req, res) => new Promise(() => {})");
    w("api/boom.js", "export default () => { throw new Error('secret detail') }");
    w("api/_hidden.js", "export default (req, res) => res.end('no')");
    w("vercel.json", JSON.stringify({ functions: { "api/slow.js": { maxDuration: 1 } } }));
    const app = createApp({ root, env: { PUBLIC_SUPABASE_ANON_KEY: "anon" }, log: {} });
    server = http.createServer(app.handle);
    await new Promise((r) => server.listen(0, "127.0.0.1", r));
    base = `http://127.0.0.1:${server.address().port}`;
  });
  afterAll(() => { server?.close(); fs.rmSync(root, { recursive: true, force: true }); });

  it("serves the SPA with the right caching", async () => {
    let r = await fetch(`${base}/`);
    expect(r.headers.get("cache-control")).toBe("no-cache");
    expect(await r.text()).toContain('window.__GDX_CONFIG__={"supabaseAnonKey":"anon"}</script></head>');
    r = await fetch(`${base}/assets/main-abc123.js`);
    expect(r.headers.get("cache-control")).toBe("public, max-age=31536000, immutable");
    expect(r.headers.get("content-type")).toMatch(/javascript/);
    r = await fetch(`${base}/projects/42`);                                 // SPA fallback
    expect(r.status).toBe(200); expect(r.headers.get("cache-control")).toBe("no-cache");
    expect((await fetch(`${base}/nope.png`)).status).toBe(404);
    expect((await fetch(`${base}/..%2fvercel.json`)).status).toBe(404);
    expect(await (await fetch(`${base}/healthz`)).json()).toEqual({ ok: true });
  });

  it("routes /api with query, catch-all params and body", async () => {
    let r = await fetch(`${base}/api/echo/a/b?x=1&x=2&y=z`);
    expect(await r.json()).toMatchObject({ q: { x: ["1", "2"], y: "z", p: ["a", "b"] }, method: "GET" });
    r = await fetch(`${base}/api/echo/j`, { method: "POST", headers: { "content-type": "application/json" }, body: '{"n":5}' });
    expect((await r.json()).body).toEqual({ n: 5 });
    r = await fetch(`${base}/api/echo/raw`, { method: "POST", body: Buffer.from('{"n":6}') });
    expect((await r.json()).raw).toBe('{"n":6}');                          // stream still readable
    expect((await fetch(`${base}/api/_hidden`)).status).toBe(404);
  });

  it("enforces maxDuration and hides internal errors", async () => {
    let r = await fetch(`${base}/api/slow`);
    expect(r.status).toBe(504);
    r = await fetch(`${base}/api/boom`);
    expect(r.status).toBe(500);
    expect(await r.text()).not.toContain("secret detail");
  });
});
