import { describe, it, expect } from "vitest";
import {
  parseAuthArrival, tokenUserId, needsPasswordSetup, readPending, rememberPending, clearPending,
  captureAuthArrival, usesPassword, PASSWORD_SETUP_SINCE, PENDING_KEY,
} from "../src/lib/passwordSetup.js";

const b64url = (o) => Buffer.from(JSON.stringify(o)).toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
const jwt = (sub) => `${b64url({ alg: "HS256" })}.${b64url({ sub, role: "authenticated" })}.sig`;
const UID = "11111111-2222-3333-4444-555555555555";
const store = () => { const m = new Map(); return { getItem: (k) => (m.has(k) ? m.get(k) : null), setItem: (k, v) => m.set(k, String(v)), removeItem: (k) => m.delete(k), m }; };
const user = (over = {}) => ({ id: UID, email: "e@example.com", app_metadata: { provider: "email", providers: ["email"] }, user_metadata: {}, ...over });

describe("parseAuthArrival", () => {
  it("reads an implicit-flow invite callback and the user id from the token", () => {
    const a = parseAuthArrival(`https://app.example.com/#access_token=${jwt(UID)}&expires_in=3600&refresh_token=r&token_type=bearer&type=invite`);
    expect(a).toEqual({ type: "invite", userId: UID, error: null });
  });
  it("reads a recovery callback", () => {
    expect(parseAuthArrival(`https://x.test/#access_token=${jwt(UID)}&type=recovery`).type).toBe("recovery");
  });
  it("reads token-hash and PKCE style links from the query", () => {
    expect(parseAuthArrival("https://x.test/?token_hash=abc&type=invite").type).toBe("invite");
    expect(parseAuthArrival("https://x.test/?code=abc")).toEqual({ type: null, userId: null, error: null });
  });
  it("ignores ordinary hash routes and a stray ?type", () => {
    expect(parseAuthArrival("https://x.test/#/me").type).toBeNull();
    expect(parseAuthArrival("https://x.test/#/me?type=invite").type).toBeNull();
    expect(parseAuthArrival("https://x.test/?type=invite").type).toBeNull();
  });
  it("reports an expired link", () => {
    const a = parseAuthArrival("https://x.test/#error=access_denied&error_code=otp_expired&error_description=Email+link+is+invalid+or+has+expired");
    expect(a.type).toBeNull();
    expect(a.error).toEqual({ code: "otp_expired", description: "Email link is invalid or has expired" });
  });
  it("survives junk", () => {
    expect(parseAuthArrival("not a url").type).toBeNull();
    expect(tokenUserId("garbage")).toBeNull();
    expect(tokenUserId(undefined)).toBeNull();
  });
});

describe("pending arrival storage", () => {
  it("remembers invite/recovery only, and clears", () => {
    const s = store();
    expect(rememberPending(s, { type: "signup" })).toBeNull();
    expect(readPending(s)).toBeNull();
    rememberPending(s, { type: "invite", userId: UID }, new Date("2026-12-14T10:00:00Z"));
    expect(readPending(s)).toEqual({ type: "invite", uid: UID, at: "2026-12-14T10:00:00.000Z" });
    clearPending(s);
    expect(readPending(s)).toBeNull();
  });
  it("tolerates blocked or corrupt storage", () => {
    const bad = { getItem: () => { throw new Error("blocked"); }, setItem: () => { throw new Error("blocked"); }, removeItem: () => { throw new Error("blocked"); } };
    expect(readPending(bad)).toBeNull();
    expect(rememberPending(bad, { type: "invite" })).toEqual(expect.objectContaining({ type: "invite" }));
    expect(() => clearPending(bad)).not.toThrow();
    const s = store(); s.setItem(PENDING_KEY, "{oops");
    expect(readPending(s)).toBeNull();
    expect(readPending(null)).toBeNull();
  });
  it("captureAuthArrival stores an invite arrival from window.location", () => {
    const s = store();
    const a = captureAuthArrival({ location: { href: `https://x.test/#access_token=${jwt(UID)}&type=invite` }, localStorage: s });
    expect(a.type).toBe("invite");
    expect(readPending(s)).toEqual(expect.objectContaining({ type: "invite", uid: UID }));
    const s2 = store();
    captureAuthArrival({ location: { href: "https://x.test/#/me" }, localStorage: s2 });
    expect(readPending(s2)).toBeNull();
  });
});

describe("needsPasswordSetup", () => {
  it("no user → no gate", () => {
    expect(needsPasswordSetup({ user: null, pending: { type: "invite" } })).toBeNull();
  });
  it("an invite / recovery arrival for this user forces the gate (also after a reload)", () => {
    expect(needsPasswordSetup({ user: user(), pending: { type: "invite", uid: UID } })).toEqual({ reason: "invite" });
    expect(needsPasswordSetup({ user: user(), pending: { type: "recovery", uid: null } })).toEqual({ reason: "recovery" });
    // even when the account already had a password: recovery means "choose a new one"
    expect(needsPasswordSetup({ user: user({ user_metadata: { password_set: true } }), pending: { type: "recovery", uid: UID } })).toEqual({ reason: "recovery" });
  });
  it("an arrival remembered for another account on the device is ignored", () => {
    expect(needsPasswordSetup({ user: user(), pending: { type: "invite", uid: "someone-else" } })).toBeNull();
  });
  it("the PASSWORD_RECOVERY event forces the gate", () => {
    expect(needsPasswordSetup({ user: user(), recovery: true })).toEqual({ reason: "recovery" });
  });
  it("server fallback: invited on/after the cutoff without password_set", () => {
    const after = new Date(Date.parse(PASSWORD_SETUP_SINCE) + 1000).toISOString();
    expect(needsPasswordSetup({ user: user({ invited_at: after }) })).toEqual({ reason: "invite" });
    expect(needsPasswordSetup({ user: user({ invited_at: after, user_metadata: { password_set: true } }) })).toBeNull();
  });
  it("existing users are not forced: invited before the cutoff, or never invited", () => {
    expect(needsPasswordSetup({ user: user({ invited_at: "2026-01-05T08:00:00Z" }) })).toBeNull();
    expect(needsPasswordSetup({ user: user() })).toBeNull();
    expect(needsPasswordSetup({ user: user({ invited_at: "garbage" }) })).toBeNull();
  });
  it("accounts that do not sign in with a password (SSO) are never asked", () => {
    const sso = user({ app_metadata: { provider: "azure", providers: ["azure"] }, invited_at: "2027-01-01T00:00:00Z" });
    expect(usesPassword(sso)).toBe(false);
    expect(needsPasswordSetup({ user: sso, pending: { type: "invite", uid: UID } })).toBeNull();
    expect(usesPassword(user({ app_metadata: {} }))).toBe(true);
    expect(usesPassword(user({ app_metadata: { provider: "azure", providers: ["azure", "email"] } }))).toBe(true);
  });
});
