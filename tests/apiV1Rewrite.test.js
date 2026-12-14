import { describe, it, expect, vi } from "vitest";

vi.mock("../api/v1/_router.js", () => ({ route: vi.fn(async (req, res, segments) => { res.seen = { url: req.url, segments }; }) }));

const call = async (handler, url, method = "GET") => {
  const res = { headers: {}, setHeader(k, v) { this.headers[k] = v; }, end() {} };
  await handler({ url, method, headers: {} }, res);
  return res;
};

describe("api/v1 catch-all behind the vercel.json rewrite", () => {
  it("restores the original path and query from __p", async () => {
    const { default: handler } = await import("../api/v1/index.js");
    const r = await call(handler, "/api/v1?__p=mobile%2Fattendance%2Fdevice&x=1");
    expect(r.seen.segments).toEqual(["mobile", "attendance", "device"]);
    expect(r.seen.url).toBe("/api/v1/mobile/attendance/device?x=1");
    const r2 = await call(handler, "/api/v1?__p=mobile/attendance/punch");
    expect(r2.seen.segments).toEqual(["mobile", "attendance", "punch"]);
  });
  it("works unchanged without the rewrite (Node server, single segment)", async () => {
    const { default: handler } = await import("../api/v1/[...path].js");
    expect((await call(handler, "/api/v1/invoices/abc?limit=5")).seen).toEqual({ url: "/api/v1/invoices/abc?limit=5", segments: ["invoices", "abc"] });
    expect((await call(handler, "/api/v1/openapi.json")).seen.segments).toEqual(["openapi.json"]);
  });
});
