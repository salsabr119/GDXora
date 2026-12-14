// Shared helpers for serverless functions (files starting with "_" are not routes on Vercel).
import { createClient } from "@supabase/supabase-js";
import { userFromAccessToken } from "./_jwt.js";

const URL_ = process.env.SUPABASE_URL || process.env.NEXT_PUBLIC_SUPABASE_URL || process.env.VITE_SUPABASE_URL;
const SERVICE = process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SUPABASE_SECRET_KEY;

/** service-role client; with orgId the DB treats x-org-id as the trusted org (migration 0009) */
export function serviceClient(orgId) {
  if (!URL_ || !SERVICE) throw Object.assign(new Error("server is not configured (SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY)"), { status: 500 });
  return createClient(URL_, SERVICE, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: orgId ? { "x-org-id": orgId } : {} },
  });
}

export function send(res, status, body) {
  res.statusCode = status;
  res.setHeader("Content-Type", "application/json; charset=utf-8");
  res.setHeader("Cache-Control", "no-store");
  res.end(JSON.stringify(body));
}

export async function readJson(req) {
  if (req.body && typeof req.body === "object") return req.body;
  const chunks = [];
  for await (const c of req) chunks.push(c);
  const raw = Buffer.concat(chunks).toString("utf8");
  if (!raw) return {};
  try { return JSON.parse(raw); } catch { throw Object.assign(new Error("invalid JSON body"), { status: 400 }); }
}

export class HttpError extends Error {
  constructor(status, message) { super(message); this.status = status; }
}

/**
 * The user behind an access token. With SUPABASE_JWT_SECRET set (self-hosted / Cloud Run) the token
 * is verified locally (HS256, signature + expiry, see _jwt.js) — no round trip to the auth server;
 * a signed-out session stays valid until the token expires (JWT expiry, default 1 h).
 * Without it the auth server is asked (admin.auth.getUser), which also rejects revoked sessions.
 * @returns {Promise<object|null>} the user ({ id, email, … }) or null
 */
export async function userFromToken(admin, token) {
  const secret = process.env.SUPABASE_JWT_SECRET;
  if (secret && tokenAlg(token) === "HS256") {
    try { return userFromAccessToken(token, secret); } catch { return null; }
  }
  // No secret, or the project signs sessions with asymmetric keys (ES256 / RS256 — Supabase's
  // JWT signing keys): the legacy HS256 secret cannot verify those, so ask the auth server.
  const { data: who, error } = await admin.auth.getUser(token);
  return error || !who?.user ? null : who.user;
}

/** the "alg" in a JWT header, or "" when unreadable */
export function tokenAlg(token) {
  try {
    const part = String(token).split(".")[0].replace(/-/g, "+").replace(/_/g, "/");
    return String(JSON.parse(Buffer.from(part, "base64").toString("utf8")).alg || "");
  } catch { return ""; }
}

/** assurance level ("aal1" | "aal2") of an access token already verified by userFromToken() */
export function tokenAal(token) {
  try {
    const part = String(token).split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    return JSON.parse(Buffer.from(part, "base64").toString("utf8")).aal || "aal1";
  } catch { return "aal1"; }
}

/**
 * The signed-in user behind a request and their standing in the company named
 * by x-org-id. Throws 401/403. perm: required permission (owner passes).
 * The service-role client bypasses RLS, so the company's two-factor policy
 * (migration 0032) is checked here too: a member it applies to needs an aal2 token.
 * @returns {{ user, orgId, admin }} admin = service-role client (bypasses RLS)
 */
export async function requireMember(req, perm) {
  const token = String(req.headers.authorization || "").replace(/^Bearer\s+/i, "");
  const orgId = String(req.headers["x-org-id"] || "");
  if (!token || !/^[0-9a-f-]{36}$/i.test(orgId)) throw new HttpError(401, "sign in required");
  const admin = serviceClient();
  const user = await userFromToken(admin, token);
  if (!user) throw new HttpError(401, "sign in required");
  const { data: m } = await admin.from("org_members").select("is_owner, role_key, active")
    .eq("org_id", orgId).eq("user_id", user.id).maybeSingle();
  if (!m?.active) throw new HttpError(403, "not a member of this company");
  if (tokenAal(token) !== "aal2") {
    const { data: need, error: mfaErr } = await admin.rpc("mfa_required_for", { p_org: orgId, p_user: user.id });
    if (mfaErr) throw new HttpError(500, "could not check the two-factor policy");
    if (need) throw new HttpError(403, "two-factor authentication required");
  }
  if (perm && !m.is_owner) {
    const { data: rp } = await admin.from("role_permissions").select("perm_key")
      .eq("org_id", orgId).eq("role_key", m.role_key).eq("perm_key", perm).maybeSingle();
    if (!rp) throw new HttpError(403, `permission denied: ${perm}`);
  }
  return { user, orgId, admin };
}
