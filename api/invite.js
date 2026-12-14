// POST /api/invite — invite a user by e-mail into the current company.
//   headers: Authorization: Bearer <the inviter's Supabase access token>, x-org-id
//   body:    { email, role_key, full_name? }
//            or an employee-portal action { action: "portal_activate" | "portal_email", … } (see _portal.js, hr.portal)
// The inviter must be the owner or hold users.manage in that company (and pass
// the company's two-factor policy — see requireMember). A new
// address receives Supabase's invitation e-mail; an existing account is
// simply added. Membership is written through add_member() in the service
// context, so the same rules apply as in the app.
import { serviceClient, send, readJson, requireMember, HttpError } from "./_lib.js";
import { portalAccount, PORTAL_ACTIONS } from "./_portal.js";

const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

export default async function handler(req, res) {
  try {
    if (req.method !== "POST") throw new HttpError(405, "method not allowed");
    const body = await readJson(req);
    if (PORTAL_ACTIONS.includes(body?.action)) return portalAccount(req, res, body);
    // owner or users.manage, and the company's two-factor policy
    const { orgId, admin } = await requireMember(req, "users.manage");
    const { email, role_key, full_name } = body;
    const addr = String(email || "").trim().toLowerCase();
    if (!EMAIL.test(addr)) throw new HttpError(400, "a valid e-mail is required");
    if (!role_key) throw new HttpError(400, "role is required");
    const { data: role } = await admin.from("roles").select("key").eq("org_id", orgId).eq("key", role_key).maybeSingle();
    if (!role) throw new HttpError(400, "unknown role");

    const origin = req.headers.origin || `https://${req.headers.host}`;
    let invited = false;
    const { error: invErr } = await admin.auth.admin.inviteUserByEmail(addr, { data: { full_name: full_name || null }, redirectTo: `${origin}/` });
    if (invErr) {
      // an existing account is fine — it is just added below
      if (!/already|registered|exists/i.test(invErr.message || "")) throw new HttpError(502, invErr.message);
    } else invited = true;

    const { error: addErr } = await serviceClient(orgId).rpc("add_member", { p_email: addr, p_role: role_key, p_full_name: full_name || null });
    if (addErr) throw new HttpError(400, addErr.message);
    send(res, 200, { ok: true, invited });
  } catch (e) {
    send(res, e.status || 500, { error: e.status ? e.message : "server error" });
  }
}
