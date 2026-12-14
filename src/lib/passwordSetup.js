// «حدد كلمة المرور» — when must the signed-in user choose a password before using the app?
//
// An invite e-mail (api/invite.js, api/_portal.js → inviteUserByEmail) or a reset-password e-mail
// signs the user in through a link: GoTrue verifies it and redirects to `<origin>/#access_token=…&type=invite`
// (or `type=recovery`). Without a gate the invited user lands in the app with no password at all.
//
// Rule (pure, see needsPasswordSetup):
//   1. never for an account that does not sign in with a password (SSO / external provider: future
//      per-company sign-in method — such users have no "email" provider and are never asked);
//   2. an arrival from an invite or recovery link, remembered in localStorage (beside the session
//      itself) until a password is saved or the user signs out — so closing the tab and coming back
//      on the still-valid session still shows the gate; the remembered arrival is bound to the
//      user id taken from the link's token, so another account on the same device is not affected;
//   3. the PASSWORD_RECOVERY event of supabase-js (PKCE links carry no `type` in the URL);
//   4. server-side fallback: an invited account (GoTrue `invited_at`) invited on/after
//      PASSWORD_SETUP_SINCE whose user_metadata has no `password_set: true`. The cutoff keeps users
//      invited before this feature (who may have set a password from «الأمان» without the flag)
//      from being forced. Every password save in the app writes `password_set: true`.
// user_metadata is editable by the user, so this is a usability gate, not a security boundary: the
// link itself already proved control of the mailbox.
//
// No imports: src/supabase.js calls captureAuthArrival() before createClient() strips the URL.

export const PASSWORD_SETUP_SINCE = "2026-12-14T00:00:00Z";
export const SETUP_TYPES = ["invite", "recovery"];
export const PENDING_KEY = "gdx_pw_setup";

/** the `sub` (user id) of a JWT access token, or null — no signature check (display/binding only) */
export function tokenUserId(token) {
  try {
    const part = String(token || "").split(".")[1];
    if (!part) return null;
    const b64 = part.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(part.length / 4) * 4, "=");
    const json = typeof atob === "function" ? atob(b64) : Buffer.from(b64, "base64").toString("binary");
    const sub = JSON.parse(json).sub;
    return typeof sub === "string" && sub ? sub : null;
  } catch { return null; }
}

/**
 * What an auth e-mail link brought on arrival, from the full URL (before supabase-js clears it).
 * → { type: "invite"|"recovery"|"signup"|… |null, userId, error: { code, description } | null }
 * Implicit flow: `#access_token=…&type=invite`; PKCE: `?code=…` (no type); token-hash templates:
 * `?token_hash=…&type=invite`. A hash route (`#/me`) is not an auth callback.
 */
export function parseAuthArrival(href) {
  const out = { type: null, userId: null, error: null };
  let url;
  try { url = new URL(String(href || "")); } catch { return out; }
  const raw = url.hash.replace(/^#/, "");
  const hash = raw.startsWith("/") ? new URLSearchParams() : new URLSearchParams(raw);
  const get = (k) => hash.get(k) || url.searchParams.get(k);
  const errCode = get("error_code") || get("error");
  if (errCode && (get("error_description") || get("error_code"))) {
    out.error = { code: errCode, description: get("error_description") || "" };
    return out;
  }
  const token = hash.get("access_token");
  const isCallback = Boolean(token || url.searchParams.get("code") || get("token_hash"));
  if (!isCallback) return out;
  const type = get("type");
  out.type = type ? String(type).toLowerCase() : null;
  out.userId = tokenUserId(token);
  return out;
}

const readStore = (storage) => {
  try {
    const v = JSON.parse(storage?.getItem(PENDING_KEY) || "null");
    return v && SETUP_TYPES.includes(v.type) ? v : null;
  } catch { return null; }
};

/** the remembered "must set a password" arrival, or null */
export const readPending = (storage) => readStore(storage);

/** remember an invite/recovery arrival (other types are ignored); returns what was stored or null */
export function rememberPending(storage, { type, userId = null } = {}, now = new Date()) {
  if (!SETUP_TYPES.includes(type)) return null;
  const v = { type, uid: userId || null, at: now.toISOString() };
  try { storage?.setItem(PENDING_KEY, JSON.stringify(v)); } catch { /* storage blocked: rule 3/4 still apply */ }
  return v;
}

export function clearPending(storage) {
  try { storage?.removeItem(PENDING_KEY); } catch { /* ignore */ }
}

/** does this account sign in with a password (the "email" provider)? */
export function usesPassword(user) {
  const am = user?.app_metadata || {};
  const list = Array.isArray(am.providers) && am.providers.length ? am.providers : [am.provider || "email"];
  return list.includes("email");
}

/**
 * → null (no gate) or { reason: "invite" | "recovery" }
 * @param user      the session's user (supabase-js shape)
 * @param pending   readPending() result
 * @param recovery  the PASSWORD_RECOVERY event was seen in this page load
 */
export function needsPasswordSetup({ user, pending = null, recovery = false, since = PASSWORD_SETUP_SINCE } = {}) {
  if (!user || !usesPassword(user)) return null;
  if (pending && (!pending.uid || pending.uid === user.id)) return { reason: pending.type };
  if (recovery) return { reason: "recovery" };
  const invitedAt = user.invited_at ? Date.parse(user.invited_at) : NaN;
  if (!Number.isNaN(invitedAt) && invitedAt >= Date.parse(since) && user.user_metadata?.password_set !== true) {
    return { reason: "invite" };
  }
  return null;
}

/** read the arrival URL once at start-up and remember an invite/recovery arrival */
export function captureAuthArrival(win = typeof window !== "undefined" ? window : undefined) {
  if (!win) return { type: null, userId: null, error: null };
  const a = parseAuthArrival(win.location?.href);
  let storage = null;
  try { storage = win.localStorage; } catch { /* blocked */ }
  if (a.type) rememberPending(storage, a);
  return a;
}
