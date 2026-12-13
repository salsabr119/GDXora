// api/mfa-recover.js with a stubbed service-role client: the order of checks,
// the factor removal and giving the code back when removal fails.
import { describe, it, expect, vi, beforeEach } from "vitest";

const calls = [];
let state;
const admin = {
  auth: {
    getUser: async (token) => (token === "good" ? { data: { user: { id: "u1" } }, error: null } : { data: null, error: { message: "bad jwt" } }),
    admin: { mfa: {
      listFactors: async ({ userId }) => { calls.push(["list", userId]); return { data: { factors: state.factors }, error: null }; },
      deleteFactor: async (p) => { calls.push(["delete", p]); return state.deleteFails ? { data: null, error: { message: "boom" } } : { data: { id: p.id }, error: null }; },
    } },
  },
  rpc: async (fn, args) => { calls.push([fn, args]); return fn === "mfa_recovery_consume" ? { data: [state.consume], error: null } : { data: null, error: null }; },
};
vi.mock("../api/_lib.js", async (orig) => ({ ...(await orig()), serviceClient: () => admin }));
const { default: handler } = await import("../api/mfa-recover.js");

async function post(body, token = "good") {
  const res = { headers: {}, setHeader(k, v) { this.headers[k] = v; }, end(b) { this.body = JSON.parse(b); } };
  await handler({ method: "POST", headers: { authorization: `Bearer ${token}` }, body }, res);
  return res;
}

beforeEach(() => {
  calls.length = 0;
  state = { factors: [{ id: "f1", status: "verified" }, { id: "f2", status: "unverified" }], consume: { status: "ok", code_id: 7 }, deleteFails: false };
});

describe("POST /api/mfa-recover", () => {
  it("needs a valid token", async () => {
    expect((await post({ code: "ABCD-2345" }, "bad")).statusCode).toBe(401);
    expect(calls).toEqual([]);
  });
  it("rejects a malformed code before touching the database", async () => {
    const r = await post({ code: "1234" });
    expect(r.statusCode).toBe(400);
    expect(calls).toEqual([]);
  });
  it("a right code removes every factor and is audited", async () => {
    const r = await post({ code: " abcd 2345 " });
    expect(r.statusCode).toBe(200);
    expect(r.body).toEqual({ ok: true, factors_removed: 2 });
    expect(calls).toContainEqual(["mfa_recovery_consume", { p_user: "u1", p_code: "ABCD2345" }]);
    expect(calls).toContainEqual(["delete", { id: "f1", userId: "u1" }]);
    expect(calls).toContainEqual(["delete", { id: "f2", userId: "u1" }]);
    expect(calls.at(-1)).toEqual(["mfa_recovery_finish", { p_user: "u1", p_code_id: 7, p_ok: true, p_factors_removed: 2 }]);
  });
  it("a wrong code removes nothing", async () => {
    state.consume = { status: "invalid", code_id: null };
    const r = await post({ code: "ABCD-2345" });
    expect(r.statusCode).toBe(400);
    expect(calls.some((c) => c[0] === "delete")).toBe(false);
  });
  it("rate limited → 429", async () => {
    state.consume = { status: "rate_limited", code_id: null };
    expect((await post({ code: "ABCD-2345" })).statusCode).toBe(429);
  });
  it("no authenticator on the account → 400 without using a code", async () => {
    state.factors = [];
    expect((await post({ code: "ABCD-2345" })).statusCode).toBe(400);
    expect(calls.some((c) => c[0] === "mfa_recovery_consume")).toBe(false);
  });
  it("removal fails → the code is given back", async () => {
    state.deleteFails = true;
    const r = await post({ code: "ABCD-2345" });
    expect(r.statusCode).toBe(502);
    expect(calls.at(-1)).toEqual(["mfa_recovery_finish", { p_user: "u1", p_code_id: 7, p_ok: false, p_factors_removed: 0 }]);
  });
  it("only POST", async () => {
    const res = { setHeader() {}, end(b) { this.body = b; } };
    await handler({ method: "GET", headers: {} }, res);
    expect(res.statusCode).toBe(405);
  });
});
