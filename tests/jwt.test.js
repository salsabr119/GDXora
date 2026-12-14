import { describe, it, expect } from "vitest";
import crypto from "node:crypto";
import { verifyJwt, signJwt, userFromAccessToken, JwtError } from "../api/_jwt.js";

const SECRET = "test-secret-with-at-least-32-characters!!";
const now = Math.floor(Date.now() / 1000);
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
const USER = "8a5c3f9e-1b2d-4c3e-9f00-112233445566";
const session = (extra = {}) => ({ sub: USER, role: "authenticated", aud: "authenticated", email: "a@example.com", aal: "aal1", iat: now, exp: now + 3600, session_id: "s1", ...extra });

describe("local JWT verification (HS256)", () => {
  it("accepts a valid token and returns its claims", () => {
    const c = verifyJwt(signJwt(session(), SECRET), SECRET);
    expect(c.sub).toBe(USER);
    expect(userFromAccessToken(signJwt(session({ aal: "aal2" }), SECRET), SECRET)).toMatchObject({ id: USER, email: "a@example.com", aal: "aal2" });
  });

  it("rejects an expired token (and honours leeway)", () => {
    const t = signJwt(session({ exp: now - 120 }), SECRET);
    expect(() => verifyJwt(t, SECRET)).toThrow(/expired/);
    expect(verifyJwt(signJwt(session({ exp: now - 10 }), SECRET), SECRET, { leeway: 30 }).sub).toBe(USER);
    expect(() => verifyJwt(signJwt({ sub: USER }, SECRET), SECRET)).toThrow(/expiry/);
    expect(() => verifyJwt(signJwt(session({ nbf: now + 600 }), SECRET), SECRET)).toThrow(/not yet/);
  });

  it("rejects a wrong signature or a tampered payload", () => {
    expect(() => verifyJwt(signJwt(session(), "another-secret-another-secret-123"), SECRET)).toThrow(/signature/);
    const [h, , s] = signJwt(session(), SECRET).split(".");
    expect(() => verifyJwt(`${h}.${b64(session({ sub: "00000000-0000-0000-0000-000000000000" }))}.${s}`, SECRET)).toThrow(/signature/);
    expect(() => verifyJwt(`${h}.${b64(session())}.`, SECRET)).toThrow(JwtError);
  });

  it("rejects any algorithm but HS256 (none, RS256, HS512)", () => {
    const body = b64(session());
    expect(() => verifyJwt(`${b64({ alg: "none", typ: "JWT" })}.${body}.`, SECRET)).toThrow(/algorithm/);
    const hs512 = `${b64({ alg: "HS512" })}.${body}`;
    expect(() => verifyJwt(`${hs512}.${crypto.createHmac("sha512", SECRET).update(hs512).digest("base64url")}`, SECRET)).toThrow(/algorithm/);
    // RS256 token "signed" with the secret as an HMAC key (alg confusion) must not pass either
    const rs = `${b64({ alg: "RS256" })}.${body}`;
    expect(() => verifyJwt(`${rs}.${crypto.createHmac("sha256", SECRET).update(rs).digest("base64url")}`, SECRET)).toThrow(/algorithm/);
  });

  it("rejects malformed input and non-user tokens", () => {
    for (const t of ["", "a.b", "a.b.c.d", "###.###.###", null]) expect(() => verifyJwt(t, SECRET)).toThrow(JwtError);
    expect(() => verifyJwt(signJwt(session(), SECRET), "")).toThrow(/secret/);
    expect(() => userFromAccessToken(signJwt({ role: "anon", iss: "supabase", exp: now + 60 }, SECRET), SECRET)).toThrow(/user session/);
    expect(() => userFromAccessToken(signJwt({ role: "service_role", exp: now + 60 }, SECRET), SECRET)).toThrow(/user session/);
  });
});

describe("userFromToken (api/_lib.js)", () => {
  it("verifies HS256 locally and sends asymmetric tokens to the auth server", async () => {
    const { userFromToken, tokenAlg } = await import("../api/_lib.js");
    const SECRET2 = "test-secret-for-userFromToken-0123456789";
    const prev = process.env.SUPABASE_JWT_SECRET;
    process.env.SUPABASE_JWT_SECRET = SECRET2;
    try {
      const now = Math.floor(Date.now() / 1000);
      const uid = "11111111-2222-4333-8444-555555555555";
      const hs = signJwt({ sub: uid, role: "authenticated", exp: now + 60 }, SECRET2);
      let asked = 0;
      const admin = { auth: { getUser: async () => { asked++; return { data: { user: { id: uid, email: "x@example.com" } }, error: null }; } } };
      expect(tokenAlg(hs)).toBe("HS256");
      expect((await userFromToken(admin, hs)).id).toBe(uid);
      expect(asked).toBe(0);
      // a wrongly signed HS256 token is refused without asking the server
      expect(await userFromToken(admin, signJwt({ sub: uid, role: "authenticated", exp: now + 60 }, "other-secret"))).toBeNull();
      expect(asked).toBe(0);
      // ES256 (Supabase JWT signing keys): the auth server decides
      const b = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
      const es = `${b({ alg: "ES256", typ: "JWT", kid: "k1" })}.${b({ sub: uid, role: "authenticated", exp: now + 60 })}.sig`;
      expect(tokenAlg(es)).toBe("ES256");
      expect((await userFromToken(admin, es)).id).toBe(uid);
      expect(asked).toBe(1);
      const refuse = { auth: { getUser: async () => ({ data: null, error: new Error("invalid") }) } };
      expect(await userFromToken(refuse, es)).toBeNull();
    } finally {
      if (prev === undefined) delete process.env.SUPABASE_JWT_SECRET; else process.env.SUPABASE_JWT_SECRET = prev;
    }
  });
});
