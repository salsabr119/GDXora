// Local verification of Supabase/GoTrue access tokens (HS256 with the project's JWT secret).
// Used by requireMember() when SUPABASE_JWT_SECRET is set, so the API does not need a network
// round trip to the auth server per request (self-hosted / Cloud Run). Without the secret the
// API keeps asking the auth server (admin.auth.getUser). Tokens signed with asymmetric keys
// (Supabase JWT signing keys, ES256/RS256) are always checked with the auth server too.
// Only node:crypto, no dependency. Files starting with "_" are not routes.
import crypto from "node:crypto";

const b64url = (buf) => Buffer.from(buf).toString("base64").replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
const fromB64url = (s) => Buffer.from(String(s).replace(/-/g, "+").replace(/_/g, "/"), "base64");

export class JwtError extends Error {}

/**
 * Verify an HS256 JWT and return its claims. Throws JwtError when the token is malformed,
 * not HS256 (alg "none", RS256, ES256 … are rejected), wrongly signed, expired or not yet valid.
 * exp is required. leeway: allowed clock skew in seconds.
 */
export function verifyJwt(token, secret, { now = Date.now() / 1000, leeway = 0 } = {}) {
  if (!secret) throw new JwtError("no secret");
  const parts = String(token || "").split(".");
  if (parts.length !== 3 || parts.some((p) => !/^[A-Za-z0-9_-]*$/.test(p))) throw new JwtError("malformed token");
  let header, claims;
  try { header = JSON.parse(fromB64url(parts[0]).toString("utf8")); claims = JSON.parse(fromB64url(parts[1]).toString("utf8")); }
  catch { throw new JwtError("malformed token"); }
  if (!header || header.alg !== "HS256") throw new JwtError("unsupported algorithm");
  const expected = crypto.createHmac("sha256", secret).update(`${parts[0]}.${parts[1]}`).digest();
  const given = fromB64url(parts[2]);
  if (given.length !== expected.length || !crypto.timingSafeEqual(given, expected)) throw new JwtError("bad signature");
  if (!claims || typeof claims !== "object") throw new JwtError("malformed token");
  if (typeof claims.exp !== "number") throw new JwtError("no expiry");
  if (now > claims.exp + leeway) throw new JwtError("expired");
  if (typeof claims.nbf === "number" && now + leeway < claims.nbf) throw new JwtError("not yet valid");
  return claims;
}

/** sign claims with HS256 (key generation for self-hosting, and tests) */
export function signJwt(claims, secret) {
  const head = b64url(JSON.stringify({ alg: "HS256", typ: "JWT" }));
  const body = b64url(JSON.stringify(claims));
  return `${head}.${body}.${b64url(crypto.createHmac("sha256", secret).update(`${head}.${body}`).digest())}`;
}

/**
 * The signed-in user of a GoTrue access token, verified locally. Only user sessions pass
 * (role "authenticated" with a subject) — the anon and service-role keys do not.
 * @returns {{ id, email, phone, role, aal, app_metadata, user_metadata, session_id }}
 */
export function userFromAccessToken(token, secret, opts) {
  const c = verifyJwt(token, secret, { leeway: 30, ...opts });
  if (c.role !== "authenticated" || typeof c.sub !== "string" || !/^[0-9a-f-]{36}$/i.test(c.sub)) throw new JwtError("not a user session");
  return { id: c.sub, email: c.email ?? null, phone: c.phone ?? null, role: c.role, aal: c.aal || "aal1",
           app_metadata: c.app_metadata || {}, user_metadata: c.user_metadata || {}, session_id: c.session_id ?? null };
}
