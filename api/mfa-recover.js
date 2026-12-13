// POST /api/mfa-recover — sign in with a recovery code when the authenticator is lost.
//   headers: Authorization: Bearer <the user's access token after the password (aal1 is enough)>
//   body:    { code: "ABCD-2345" }
// The code is checked and used up in the database (mfa_recovery_consume,
// migration 0034: bcrypt hashes, one-time, max 5 wrong codes per user per
// hour). On success the user's authenticator factors are deleted with the
// admin API — Supabase then ends all of the user's sessions — and the
// recovery is written to the audit log of each of their companies. The user
// signs in again with the password and enrols a new authenticator (a company
// that requires two-step verification sends them straight to enrolment).
import { serviceClient, send, readJson, HttpError } from "./_lib.js";
import { isRecoveryCode, normaliseRecoveryCode } from "../src/lib/recoveryCodes.js";

export default async function handler(req, res) {
  try {
    if (req.method !== "POST") throw new HttpError(405, "method not allowed");
    const token = String(req.headers.authorization || "").replace(/^Bearer\s+/i, "");
    if (!token) throw new HttpError(401, "sign in required");
    const admin = serviceClient();
    // GoTrue verifies the token (signature, expiry, revoked session); any assurance level
    const { data: who, error } = await admin.auth.getUser(token);
    if (error || !who?.user) throw new HttpError(401, "sign in required");
    const userId = who.user.id;

    const { code } = await readJson(req);
    if (!isRecoveryCode(code)) throw new HttpError(400, "enter a recovery code like ABCD-2345");

    const { data: fl, error: lfErr } = await admin.auth.admin.mfa.listFactors({ userId });
    if (lfErr) throw new HttpError(502, "could not read the account's two-step verification");
    const factors = fl?.factors || [];
    if (!factors.some((f) => f.status === "verified")) throw new HttpError(400, "two-step verification is not on for this account");

    const { data: rows, error: cErr } = await admin.rpc("mfa_recovery_consume", { p_user: userId, p_code: normaliseRecoveryCode(code) });
    if (cErr) throw new HttpError(500, "could not check the recovery code");
    const r = (Array.isArray(rows) ? rows[0] : rows) || {};
    if (r.status === "rate_limited") throw new HttpError(429, "too many wrong recovery codes — try again in an hour");
    if (r.status !== "ok") throw new HttpError(400, "invalid or already used recovery code");

    let removed = 0;
    try {
      for (const f of factors) {
        const { error: dErr } = await admin.auth.admin.mfa.deleteFactor({ id: f.id, userId });
        if (dErr) throw dErr;
        removed += 1;
      }
    } catch {
      // give the code back: the user can try again
      await admin.rpc("mfa_recovery_finish", { p_user: userId, p_code_id: r.code_id, p_ok: false, p_factors_removed: removed });
      throw new HttpError(502, "could not remove the authenticator — the code was not used, please try again");
    }
    await admin.rpc("mfa_recovery_finish", { p_user: userId, p_code_id: r.code_id, p_ok: true, p_factors_removed: removed });
    send(res, 200, { ok: true, factors_removed: removed });
  } catch (e) {
    send(res, e.status || 500, { error: e.status ? e.message : "server error" });
  }
}
