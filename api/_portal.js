// Employee portal accounts (بوابة الموظف), from the management side — served by POST /api/invite
// (the existing invitation endpoint; this file starts with "_" so it is not a route of its own).
//   headers: Authorization: Bearer <the HR user's Supabase access token>, x-org-id
//   body:    { action: "portal_activate", employee_ids: [uuid, …] }  → { results: [{ id, ok, error?, kept_role? }] }
//            { action: "portal_email", employee_id, email }          → { ok: true }
// The caller must hold hr.portal (owner passes) and pass the company's two-factor policy (requireMember),
// and may act only on employees of their own branches (0043 branch scope, checked here because the
// service-role client bypasses RLS).
//  • activate: the employee's e-mail receives Supabase's invitation (an existing login — e.g. a management
//    user who is also an employee — is linked, by the owner only), then portal_activate_account() (service role, 0048)
//    creates the membership with the `employee` role scoped to the employee's branch, links employees.user_id
//    and marks the account active. Linking a login that is already a management user of the company needs the owner;
//    a login new to every company is recorded as portal-originated (it may not create a company).
//    Suspend / reactivate need no server: portal_set_account_status().
//  • email: changes the login e-mail of a linked account, then portal_change_email() updates the employee
//    record and the membership (the database refuses that change from anywhere else).
import { serviceClient, send, requireMember, HttpError } from "./_lib.js";

const EMAIL = /^[^\s@<>,;:"()[\]\\]+@[^\s@<>,;:"()[\]\\]+\.[^\s@<>,;:"()[\]\\]+$/;
const UUID = /^[0-9a-f-]{36}$/i;
const MAX = 200;

/** the caller's allowed branches (null = every branch), as branch_scope() in 0043 */
export async function callerBranches(admin, orgId, userId) {
  const { data: m } = await admin.from("org_members").select("is_owner, role_key, branch_ids").eq("org_id", orgId).eq("user_id", userId).maybeSingle();
  if (!m || m.is_owner || !m.branch_ids) return null;
  const { data: all } = await admin.from("role_permissions").select("perm_key").eq("org_id", orgId).eq("role_key", m.role_key).eq("perm_key", "branches.all").maybeSingle();
  return all ? null : m.branch_ids;
}

/** an employee is in scope when its account branch is one of the caller's branches */
export const inScope = (scope, branchId) => !scope || scope.includes(branchId);

export const PORTAL_ACTIONS = ["portal_activate", "portal_email"];

/** body.action is one of PORTAL_ACTIONS (already read by api/invite.js) */
export async function portalAccount(req, res, body) {
  try {
    const { user, orgId, admin } = await requireMember(req, "hr.portal");
    const db = serviceClient(orgId);
    const scope = await callerBranches(admin, orgId, user.id);

    if (body.action === "portal_activate") {
      const ids = [...new Set((Array.isArray(body.employee_ids) ? body.employee_ids : []).filter((x) => UUID.test(String(x))))];
      if (!ids.length) throw new HttpError(400, "employee_ids is required");
      if (ids.length > MAX) throw new HttpError(400, `at most ${MAX} employees per request`);
      const { data: emps, error } = await admin.from("employees")
        .select("id, email, first_name_ar, last_name_ar, status, employee_portal_accounts(status, branch_id)")
        .eq("org_id", orgId).in("id", ids);
      if (error) throw new HttpError(500, "could not read the employees");
      const origin = req.headers.origin || `https://${req.headers.host}`;
      const results = [];
      for (const id of ids) {
        const e = (emps || []).find((x) => x.id === id);
        const acc = Array.isArray(e?.employee_portal_accounts) ? e.employee_portal_accounts[0] : e?.employee_portal_accounts;
        if (!e || !inScope(scope, acc?.branch_id)) { results.push({ id, ok: false, error: "employee not found" }); continue; }
        if (acc?.status === "active") { results.push({ id, ok: true, already: true }); continue; }
        const addr = String(e.email || "").trim().toLowerCase();
        if (!EMAIL.test(addr)) { results.push({ id, ok: false, error: "no_email" }); continue; }
        const { error: invErr } = await admin.auth.admin.inviteUserByEmail(addr, {
          data: { full_name: `${e.first_name_ar} ${e.last_name_ar}` }, redirectTo: `${origin}/` });
        // an existing login is fine — it is linked below
        if (invErr && !/already|registered|exists/i.test(invErr.message || "")) { results.push({ id, ok: false, error: invErr.message }); continue; }
        const { data, error: actErr } = await db.rpc("portal_activate_account", { p_employee: id, p_actor: user.id });
        if (actErr) results.push({ id, ok: false, error: actErr.message });
        else results.push({ id, ok: true, invited: !invErr, kept_role: !!data?.kept_role });
      }
      return send(res, 200, { results });
    }

    if (body.action === "portal_email") {
      const id = String(body.employee_id || "");
      const addr = String(body.email || "").trim().toLowerCase();
      if (!UUID.test(id)) throw new HttpError(400, "employee_id is required");
      if (!EMAIL.test(addr)) throw new HttpError(400, "a valid e-mail is required");
      const { data: acc } = await admin.from("employee_portal_accounts").select("user_id, branch_id, org_id").eq("employee_id", id).maybeSingle();
      if (!acc || acc.org_id !== orgId || !inScope(scope, acc.branch_id)) throw new HttpError(404, "employee not found");
      if (!acc.user_id) throw new HttpError(400, "the portal account is not linked — edit the e-mail on the employee record");
      const { error: upErr } = await admin.auth.admin.updateUserById(acc.user_id, { email: addr, email_confirm: true });
      if (upErr) throw new HttpError(400, upErr.message);
      const { error } = await db.rpc("portal_change_email", { p_employee: id, p_email: addr, p_actor: user.id });
      if (error) throw new HttpError(400, error.message);
      return send(res, 200, { ok: true });
    }

    throw new HttpError(400, "unknown action");
  } catch (e) {
    send(res, e.status || 500, { error: e.status ? e.message : "server error" });
  }
}
