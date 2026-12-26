import { Fragment, useState } from "react";
import { supabase, rpc, run, getOrg, api } from "../supabase.js";
import { RecordForm, validateRecord } from "../crud.jsx";
import { useApp, useData, useAction, Issues, useIssues, PageHead, Panel, Table, Badge, Modal, Tabs, Field, DateText, Loading, confirmDialog, counted } from "../ui.jsx";
import { isVatNumber, isSaIban, today, fmtDateTime } from "../lib/format.js";
import { imageFileToDataUrl } from "../lib/pdf.js";
import { ApprovalSettings } from "./approvals.jsx";
import { MfaPolicyPanel } from "./security.jsx";
import { docLangOptions } from "../docLang.jsx";
import { memberScope, scopeToSave, branchLabel, usesBranches } from "../lib/branches.js";
import { addDays } from "../lib/attendance.js";
import { actionLabel, entityLabel, entryLink, entryNumber, idsToResolve, detailRows, auditMatches, ENTITY_PAGES } from "../lib/audit.js";

/* ── company ─────────────────────────────────────────────────────────── */
export function Company() {
  const { t, org, refreshOrg } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [f, setF] = useState({ ...org });
  const zs = useData(() => run(supabase.from("zatca_state").select("*").maybeSingle()), []);
  const fields = [
    { section: t("الهوية", "Identity") },
    { key: "name_ar", label: t("الاسم التجاري (عربي)", "Trade name (Arabic)"), required: true },
    { key: "name_en", label: t("الاسم التجاري (إنجليزي)", "Trade name (English)"), ltr: true },
    { key: "legal_name", label: t("الاسم القانوني (يظهر على الفاتورة)", "Legal name (printed on invoices)"), wide: true },
    { key: "vat_number", label: t("الرقم الضريبي", "VAT number"), ltr: true, hint: f.vat_number && !isVatNumber(f.vat_number) ? t("15 رقماً يبدأ وينتهي بـ 3", "15 digits, starts & ends with 3") : null },
    { key: "cr_number", label: t("السجل التجاري", "Commercial registration"), ltr: true },
    { section: t("العنوان الوطني (إلزامي للفوترة الإلكترونية)", "National address (required for e-invoicing)") },
    { key: "street", label: t("الشارع", "Street") }, { key: "building_no", label: t("رقم المبنى", "Building no."), ltr: true },
    { key: "district", label: t("الحي", "District") }, { key: "city", label: t("المدينة", "City") },
    { key: "postal_code", label: t("الرمز البريدي", "Postal code"), ltr: true },
    { section: t("التواصل والبنك (تظهر على الفواتير)", "Contact & bank (printed on invoices)") },
    { key: "phone", label: t("الهاتف", "Phone"), ltr: true }, { key: "email", label: t("البريد الإلكتروني", "E-mail"), type: "email", ltr: true },
    { key: "website", label: t("الموقع الإلكتروني", "Website"), ltr: true },
    { key: "bank_name", label: t("البنك", "Bank") },
    { key: "iban", label: t("الآيبان", "IBAN"), ltr: true, transform: (v) => (v || "").replace(/\s/g, "").toUpperCase() || null,
      hint: f.iban && !isSaIban(f.iban) ? t("SA متبوعاً بـ 22 رقماً", "SA followed by 22 digits") : null },
    { key: "invoice_footer", label: t("عبارة أسفل الفاتورة", "Invoice footer note"), wide: true, placeholder: t("مثال: شكراً لتعاملكم معنا", "e.g. Thank you for your business") },
    { section: t("المستندات المطبوعة", "Printed documents") },
    { key: "doc_language", type: "select", label: t("لغة المستندات", "Document language"), options: docLangOptions(t), transform: (v) => v || "bi",
      hint: t("لعروض الأسعار والفواتير والمستخلصات ومطالبات المحتجزات، ويمكن تغييرها لكل مستند. الفاتورة الضريبية بالإنجليزية تبقى بنصوصها العربية الإلزامية.",
              "For quotations, invoices, progress billings and retention claims; each document can override it. An English tax invoice keeps its mandatory Arabic.") },
  ];
  async function onLogo(e) {
    const file = e.target.files?.[0];
    e.target.value = "";
    if (!file) return;
    const data = await act(() => imageFileToDataUrl(file, 512));
    if (data) setF((x) => ({ ...x, logo_data: data }));
  }
  async function save(e) {
    e.preventDefault();
    const out = validateRecord(fields, f, t);
    if (f.vat_number && !isVatNumber(f.vat_number)) out.push({ key: "vat_number", msg: t("الرقم الضريبي غير صحيح — 15 رقماً يبدأ وينتهي بـ 3", "Invalid VAT number — 15 digits starting and ending with 3") });
    if (f.iban && !isSaIban(f.iban)) out.push({ key: "iban", msg: t("الآيبان غير صحيح — SA متبوعاً بـ 22 رقماً", "Invalid IBAN — SA followed by 22 digits") });
    if (f.postal_code && !/^\d{5}$/.test(f.postal_code)) out.push({ key: "postal_code", msg: t("الرمز البريدي 5 أرقام", "Postal code is 5 digits") });
    if (f.building_no && !/^\d{4}$/.test(f.building_no)) out.push({ key: "building_no", msg: t("رقم المبنى في العنوان الوطني 4 أرقام", "National-address building number is 4 digits") });
    if (!iss.check(out)) return;
    const rec = { logo_data: f.logo_data ?? null }; for (const x of fields) if (x.key) rec[x.key] = f[x.key] ?? null;
    if (await act(async () => { await run(supabase.from("organizations").update(rec).eq("id", org.id)); return true; }, t("تم الحفظ", "Saved"))) refreshOrg();
  }
  return (
    <>
      <PageHead title={t("بيانات الشركة", "Company")}><button className="btn primary" form="org" disabled={busy}>{t("حفظ", "Save")}</button></PageHead>
      <Panel title={t("شعار الشركة", "Company logo")}>
        <div className="row" style={{ gap: 16 }}>
          <div style={{ width: 96, height: 96, border: "1px dashed var(--line)", borderRadius: 10, display: "grid", placeItems: "center", background: "#fff" }}>
            {f.logo_data ? <img src={f.logo_data} alt="" style={{ maxWidth: 88, maxHeight: 88, objectFit: "contain" }} /> : <span className="muted" style={{ fontSize: 12 }}>{t("بدون شعار", "No logo")}</span>}
          </div>
          <div className="grid" style={{ gap: 8 }}>
            <label className="btn">{t("اختيار صورة…", "Choose image…")}<input type="file" accept="image/png,image/jpeg,image/webp" hidden onChange={onLogo} /></label>
            {f.logo_data && <button type="button" className="btn ghost sm" onClick={() => setF({ ...f, logo_data: null })}>{t("إزالة الشعار", "Remove logo")}</button>}
            <span className="muted" style={{ fontSize: 12 }}>{t("يظهر على الفواتير وملفات PDF. يُفضّل PNG بخلفية شفافة. اضغط «حفظ» بعد الاختيار.", "Shown on invoices and PDFs. A transparent PNG works best. Press Save afterwards.")}</span>
          </div>
        </div>
      </Panel>
      <LetterheadPanel />
      <ApprovalSettings />
      <MfaPolicyPanel />
      <Issues issues={iss.issues} />
      <Panel><form id="org" onSubmit={save} noValidate><RecordForm fields={fields} value={f} onChange={setF} invalid={iss.has} /></form></Panel>
      <Panel title={t("الفوترة الإلكترونية (ZATCA)", "E-invoicing (ZATCA)")}>
        <div className="grid" style={{ gap: 6 }}>
          <div>{t("البيئة", "Environment")}: <Badge kind="info">{zs.data?.environment || "sandbox"}</Badge></div>
          <div>{t("آخر عداد فواتير (ICV)", "Last invoice counter (ICV)")}: <span className="mono">{zs.data?.last_icv ?? 0}</span></div>
          <div>{t("المرحلة الأولى (الإصدار): مفعّلة — XML + بصمة + QR لكل فاتورة.", "Phase 1 (generation): active — XML + hash + QR per invoice.")}</div>
          <div className="muted">{t("المرحلة الثانية (الربط والتكامل): تتطلب تسجيل الجهاز لدى بوابة فاتورة والحصول على شهادة CSID — راجع docs/ZATCA.md.",
            "Phase 2 (integration): requires onboarding with the Fatoora portal to obtain a CSID — see docs/ZATCA.md.")}</div>
        </div>
      </Panel>
    </>
  );
}

/* ── letterhead: the blank A4 every document is printed on ───────────── */
function LetterheadPanel() {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const d = useData(() => run(supabase.from("org_letterhead").select("*").maybeSingle()), []);
  const [lh, setLh] = useState(null);      // edited copy; null until loaded or chosen
  const cur = lh || d.data;
  const set = (patch) => setLh({ ...(cur || { top_mm: 40, bottom_mm: 25, side_mm: 15 }), ...patch });

  async function onFile(e) {
    const file = e.target.files?.[0];
    e.target.value = "";
    if (!file) return;
    if (file.size > 15e6) { iss.check([t("الملف كبير — الحد 15 ميجابايت", "The file is too large — 15 MB at most")]); return; }
    const { fileToLetterhead } = await import("../lib/letterhead.js");
    const data = await act(() => fileToLetterhead(file));
    if (data) { iss.clear(); set({ image_data: data }); }
  }
  async function save() {
    const out = [];
    if (!cur?.image_data) out.push(t("اختر ملف الورق الرسمي (PDF أو صورة) أولاً", "Choose the letterhead file (PDF or image) first"));
    const range = (k, lo, hi, label) => { const v = Number(cur?.[k]); if (!(v >= lo && v <= hi)) out.push({ key: k, msg: t(`${label} بين ${lo} و ${hi} ملم`, `${label} must be ${lo}–${hi} mm`) }); };
    if (cur) { range("top_mm", 0, 120, t("الهامش العلوي", "Top margin")); range("bottom_mm", 0, 120, t("الهامش السفلي", "Bottom margin")); range("side_mm", 5, 50, t("الهامش الجانبي", "Side margin")); }
    if (!iss.check(out)) return;
    const row = { image_data: cur.image_data, top_mm: Number(cur.top_mm), bottom_mm: Number(cur.bottom_mm), side_mm: Number(cur.side_mm) };
    const ok = await act(async () => {
      await run(d.data ? supabase.from("org_letterhead").update(row).eq("org_id", getOrg()) : supabase.from("org_letterhead").insert(row));
      return true;
    }, t("تم حفظ الورق الرسمي\nيظهر الآن في الفواتير والقوائم المالية وكل المستندات المطبوعة.", "Letterhead saved"));
    if (ok) { (await import("../lib/letterhead.js")).forgetLetterhead(); setLh(null); d.reload(); }
  }
  async function remove() {
    if (!await confirmDialog(t("إزالة الورق الرسمي؟\nترجع المستندات للتصميم الافتراضي بشعار الشركة.", "Remove the letterhead? Documents go back to the default design."))) return;
    const ok = await act(async () => { await run(supabase.from("org_letterhead").delete().eq("org_id", getOrg())); return true; }, t("أُزيل الورق الرسمي", "Letterhead removed"));
    if (ok) { (await import("../lib/letterhead.js")).forgetLetterhead(); setLh(null); d.reload(); }
  }
  const scale = 0.32;   // preview size of the A4 page
  const mm = (794 / 210) * scale;
  return (
    <Panel title={t("الورق الرسمي للمستندات", "Document letterhead")}>
      <Issues issues={iss.issues} />
      <div className="row" style={{ gap: 20, alignItems: "flex-start", flexWrap: "wrap" }}>
        <div style={{ width: 794 * scale, height: 1123 * scale, position: "relative", border: "1px solid var(--line)", background: "#fff", flex: "none",
                      backgroundImage: cur?.image_data ? `url(${cur.image_data})` : undefined, backgroundSize: "100% 100%" }}>
          {!cur?.image_data && <div className="muted" style={{ position: "absolute", inset: 0, display: "grid", placeItems: "center", fontSize: 12, textAlign: "center", padding: 8 }}>
            {t("بدون ورق رسمي — المستندات بالتصميم الافتراضي", "No letterhead — documents use the default design")}</div>}
          {cur?.image_data && <div title={t("مساحة المحتوى", "Content area")} style={{ position: "absolute", border: "1.5px dashed #2563eb", background: "rgba(37,99,235,.06)",
            top: Number(cur.top_mm) * mm, bottom: Number(cur.bottom_mm) * mm, left: Number(cur.side_mm) * mm, right: Number(cur.side_mm) * mm }} />}
        </div>
        <div className="grid" style={{ gap: 10, flex: 1, minWidth: 240 }}>
          <div className="muted" style={{ fontSize: 13, lineHeight: 1.7 }}>{t(
            "ارفع صفحة A4 فارغة بتصميم شركتكم (الهيدر والفوتر والشعار) بصيغة PDF أو صورة. تُطبع عليها الفواتير والقوائم المالية وعروض الأسعار وكل المستندات، ويكتب النظام المحتوى داخل المربع الأزرق. عدّل الهوامش حتى لا يغطي المحتوى الهيدر أو الفوتر.",
            "Upload a blank A4 page in your company design (header, footer, logo) as a PDF or image. Invoices, statements, quotations and every document are printed on it, with the content inside the blue box. Adjust the margins so the content stays clear of the header and footer.")}</div>
          <label className="btn">{t("اختيار ملف (PDF أو صورة)…", "Choose file (PDF or image)…")}
            <input type="file" accept="application/pdf,image/png,image/jpeg,image/webp" hidden onChange={onFile} disabled={busy} /></label>
          {cur?.image_data && <>
            <div className="form">
              <Field label={t("الهامش العلوي (ملم)", "Top margin (mm)")} invalid={iss.has("top_mm")}><input className="num" type="number" step="1" value={cur.top_mm ?? ""} onChange={(e) => set({ top_mm: e.target.value })} /></Field>
              <Field label={t("الهامش السفلي (ملم)", "Bottom margin (mm)")} invalid={iss.has("bottom_mm")}><input className="num" type="number" step="1" value={cur.bottom_mm ?? ""} onChange={(e) => set({ bottom_mm: e.target.value })} /></Field>
              <Field label={t("الهامش الجانبي (ملم)", "Side margin (mm)")} invalid={iss.has("side_mm")}><input className="num" type="number" step="1" value={cur.side_mm ?? ""} onChange={(e) => set({ side_mm: e.target.value })} /></Field>
            </div>
            <div className="row" style={{ gap: 8 }}>
              <button className="btn primary" onClick={save} disabled={busy}>{t("حفظ الورق الرسمي", "Save letterhead")}</button>
              {d.data && <button className="btn danger" onClick={remove} disabled={busy}>{t("إزالة", "Remove")}</button>}
              {lh && <button className="btn" onClick={() => { setLh(null); iss.clear(); }} disabled={busy}>{t("تراجع", "Undo")}</button>}
            </div>
          </>}
        </div>
      </div>
    </Panel>
  );
}

/* ── users & roles ───────────────────────────────────────────────────── */
export function Users() {
  const { t, lang, notify, branches } = useApp();
  const [scopeEdit, setScopeEdit] = useState(null);     // «الفروع المسموحة» of one member: { m, all, ids }
  const [tab, setTab] = useState("members");
  const [act, busy] = useAction();
  const iss = useIssues();
  const [add, setAdd] = useState(null);
  const [newRole, setNewRole] = useState(null);
  const [role, setRole] = useState("accountant");
  const d = useData(async () => ({
    // only the active company: RLS also lets a user read their own memberships of other companies (for the
    // company switcher), which listed the owner once per company (QA 2026-12-26)
    members: await run(supabase.from("org_members").select("*").eq("org_id", getOrg()).order("created_at")),
    roles: await run(supabase.from("roles").select("*").order("key")),
    perms: await run(supabase.from("permissions").select("*").order("module").order("key")),
    rp: await run(supabase.from("role_permissions").select("role_key, perm_key")),
  }), []);
  if (!d.data) return <Loading />;
  const { members, roles, perms, rp } = d.data;
  const roleOpts = roles.map((r) => ({ id: r.key, label: lang === "en" ? r.name_en : r.name_ar }));
  const has = new Set(rp.filter((x) => x.role_key === role).map((x) => x.perm_key));
  const memFields = [
            { key: "email", label: t("البريد الإلكتروني", "E-mail"), type: "email", required: true, ltr: true },
            { key: "full_name", label: t("الاسم", "Name") },
            { key: "role_key", label: t("الدور", "Role"), type: "select", required: true, options: roleOpts }];

  async function toggle(perm) {
    await act(async () => {
      if (has.has(perm)) await run(supabase.from("role_permissions").delete().eq("role_key", role).eq("perm_key", perm));
      else await run(supabase.from("role_permissions").insert({ role_key: role, perm_key: perm, org_id: getOrg() }));
    });
    d.reload();
  }
  async function updateMember(m, patch) {
    const who = m.full_name || m.email;
    const msg = "active" in patch
      ? (patch.active ? t(`إعادة تفعيل ${who}؟ سيتمكن من الدخول مجدداً.`, `Re-enable ${who}?`) : t(`إيقاف ${who}؟ لن يتمكن من الدخول لهذه الشركة.`, `Disable ${who}? They won't be able to sign in to this company.`))
      : t(`تغيير دور ${who} إلى «${roleOpts.find((r) => r.id === patch.role_key)?.label}»؟ تتغير صلاحياته فوراً.`, `Change ${who}'s role?`);
    if (!await confirmDialog(msg)) { d.reload(); return; }
    if (await act(async () => { await run(supabase.from("org_members").update(patch).eq("org_id", m.org_id).eq("user_id", m.user_id)); return true; }, t("تم التحديث", "Updated"))) d.reload();
  }
  // an existing GDXora account is added directly; a new address gets an invitation e-mail
  async function addMember(e) {
    e.preventDefault();
    if (!iss.check(validateRecord(memFields, add, t))) return;
    const r = await act(() => api("/api/invite", { email: add.email, role_key: add.role_key, full_name: add.full_name || null }));
    if (r) {
      notify(r.invited ? t(`أُرسلت دعوة إلى ${add.email} — يفتح الرابط في بريده ويختار كلمة المرور`, `Invitation sent to ${add.email}`)
                       : t("تمت إضافة المستخدم", "User added"), "ok");
      setAdd(null); d.reload();
    }
  }
  // «الفروع المسموحة» (0043): the owner and roles holding «branches.all» always see every branch
  const roleHasAll = (m) => rp.some((x) => x.role_key === m.role_key && x.perm_key === "branches.all");
  const scopeText = (m) => {
    if (m.is_owner) return t("كل الفروع (المالك)", "All branches (owner)");
    if (roleHasAll(m)) return t("كل الفروع (صلاحية الدور)", "All branches (role permission)");
    const sc = memberScope(m, { branches });
    return sc.all ? t("كل الفروع", "All branches")
      : sc.ids.map((id) => branchLabel((branches || []).find((b) => b.id === id), lang)).join("، ");
  };
  async function saveScope(e) {
    e.preventDefault();
    const out = scopeToSave(scopeEdit.all, scopeEdit.ids, branches);
    if (!iss.check([out.issue && { key: "branches", msg: t("اختر فرعاً واحداً على الأقل، أو «كل الفروع»", "Choose at least one branch, or «All branches»") }])) return;
    if (await act(async () => { await rpc("set_member_branches", { p_user: scopeEdit.m.user_id, p_branches: out.value }); return true; }, t("تم الحفظ", "Saved"))) {
      setScopeEdit(null); d.reload();
    }
  }
  const BUILTIN = ["admin", "accountant", "finance_manager", "sales", "project_manager", "hr", "viewer"];
  async function createRole(e) {
    e.preventDefault();
    if (!iss.check([!String(newRole.name_ar || "").trim() && { key: "name_ar", msg: t("اكتب اسم الدور", "Enter the role name") }])) return;
    const key = `custom_${Date.now().toString(36)}`;
    const ok = await act(async () => {
      await run(supabase.from("roles").insert({ org_id: getOrg(), key, name_ar: newRole.name_ar.trim(), name_en: newRole.name_en || newRole.name_ar.trim() }));
      const copy = newRole.copy_from ? rp.filter((x) => x.role_key === newRole.copy_from).map((x) => ({ org_id: getOrg(), role_key: key, perm_key: x.perm_key })) : [];
      if (copy.length) await run(supabase.from("role_permissions").insert(copy));
      return true;
    }, t("تم إنشاء الدور — حدّد صلاحياته", "Role created — choose its permissions"));
    if (ok) { setNewRole(null); setRole(key); d.reload(); }
  }
  async function deleteRole() {
    const used = members.filter((m) => m.role_key === role && !m.is_owner).length;
    if (used) { iss.check([t(`لا يمكن حذف الدور: ${used} مستخدم مرتبط به — غيّر دورهم أولاً`, `Cannot delete: ${used} user(s) have this role — change their role first`)]); return; }
    if (!await confirmDialog(t("حذف هذا الدور؟", "Delete this role?"))) return;
    const ok = await act(async () => {
      await run(supabase.from("role_permissions").delete().eq("role_key", role));
      await run(supabase.from("roles").delete().eq("key", role));
      return true;
    }, t("تم حذف الدور", "Role deleted"));
    if (ok) { setRole("accountant"); d.reload(); }
  }
  const MODULES = { core: t("النظام والمستخدمون", "System & users"), accounting: t("المحاسبة", "Accounting"), sales: t("المبيعات والفوترة", "Sales & invoicing"),
                    finance: t("المالية", "Finance"), projects: t("المشاريع", "Projects"), hr: t("الموارد البشرية", "HR"),
                    payroll: t("الرواتب", "Payroll"), integrations: t("الربط والتكامل", "Integrations"),
                    commissions: t("عمولات الوسطاء", "Referral commissions"), attendance: t("الحضور وجداول الساعات", "Attendance & timesheets"),
                    purchasing: t("المشتريات", "Purchasing"), assets: t("الأصول الثابتة", "Fixed assets"),
                    approvals: t("الاعتمادات", "Approvals"), ess: t("بوابة الموظف", "Employee portal") };
  // every module in the catalogue is listed: one the screen has no title for yet still shows (under its key)
  const modules = [...Object.keys(MODULES), ...[...new Set(perms.map((p) => p.module))].filter((m) => !MODULES[m]).sort()];

  return (
    <>
      <PageHead title={t("المستخدمون والصلاحيات", "Users & roles")}
                sub={t("كل مستخدم يرى أقسام دوره فقط — المالك ومدير النظام يرون كل شيء", "Each user sees only their role's modules — the owner and administrators see everything")}>
        {tab === "members" && <button className="btn primary" onClick={() => { iss.clear(); setAdd({ role_key: "accountant" }); }}>{t("+ إضافة / دعوة مستخدم", "+ Add / invite user")}</button>}
        {tab === "roles" && <button className="btn primary" onClick={() => { iss.clear(); setNewRole({}); }}>{t("+ دور جديد", "+ New role")}</button>}
      </PageHead>
      <Tabs value={tab} onChange={setTab} tabs={[["members", counted(t("المستخدمون", "Users"), members.length)], ["roles", counted(t("صلاحيات الأدوار", "Role permissions"), roles.length)]]} />
      {tab === "members" && <Panel pad={false}>
        <Table rows={members} columns={[
          { key: "full_name", label: t("الاسم", "Name"), render: (m) => <>{m.full_name || "—"} {m.is_owner && <Badge kind="info">{t("المالك", "Owner")}</Badge>}</> },
          { key: "email", label: t("البريد", "E-mail"), render: (m) => <span className="mono">{m.email || "—"}</span> },
          { key: "role_key", label: t("الدور", "Role"), exportValue: (m) => (m.is_owner ? t("المالك", "Owner") : roleOpts.find((r) => r.id === m.role_key)?.label), render: (m) => m.is_owner ? t("كل الصلاحيات", "All permissions")
              : <select value={m.role_key} style={{ width: 180 }} disabled={busy} onChange={(e) => updateMember(m, { role_key: e.target.value })}>
                  {roleOpts.map((r) => <option key={r.id} value={r.id}>{r.label}</option>)}</select> },
          ...(usesBranches(branches) ? [{ key: "branch_ids", label: t("الفروع المسموحة", "Allowed branches"), exportValue: scopeText,
              render: (m) => m.is_owner || roleHasAll(m) ? <span className="muted">{scopeText(m)}</span>
                : <button className="btn sm" disabled={busy} title={t("تعديل الفروع المسموحة", "Edit allowed branches")}
                    onClick={() => { iss.clear(); const sc = memberScope(m, { branches }); setScopeEdit({ m, all: sc.all, ids: sc.ids }); }}>{scopeText(m)}</button> }] : []),
          { key: "active", label: t("الحالة", "Status"), exportValue: (m) => (m.active ? t("نشط", "Active") : t("موقوف", "Disabled")), render: (m) => m.is_owner ? <Badge kind="ok">{t("نشط", "Active")}</Badge>
              : <button className={`btn sm ${m.active ? "" : "danger"}`} disabled={busy} onClick={() => updateMember(m, { active: !m.active })}>{m.active ? t("نشط — إيقاف", "Active — disable") : t("موقوف — تفعيل", "Disabled — enable")}</button> },
        ]} />
      </Panel>}
      {tab === "roles" && <>
        {role === "admin" && <div className="alert">{t("مدير النظام يملك كل الصلاحيات، ويُنصح بإبقائه كذلك.", "Administrators hold every permission; keep it that way.")}</div>}
        <Issues issues={!add && !newRole && !scopeEdit ? iss.issues : []} />
        <Panel title={<select value={role} style={{ width: 240 }} onChange={(e) => setRole(e.target.value)}>{roleOpts.map((r) => <option key={r.id} value={r.id}>{r.label}</option>)}</select>} pad={false}
               actions={!BUILTIN.includes(role) && <button className="btn sm danger" disabled={busy} onClick={deleteRole}>{t("حذف الدور", "Delete role")}</button>}>
          <table className="tbl"><tbody>{modules.filter((mod) => perms.some((p) => p.module === mod)).map((mod) => (
            <Fragment key={mod}>
              <tr><td colSpan={3} style={{ fontWeight: 700, color: "var(--brand)", background: "var(--soft)" }}>{MODULES[mod] || mod}</td></tr>
              {perms.filter((p) => p.module === mod).map((p) => (
                <tr key={p.key}><td style={{ width: 40 }}><input type="checkbox" checked={has.has(p.key)} disabled={busy} onChange={() => toggle(p.key)} /></td>
                  <td>{lang === "en" ? p.name_en : p.name_ar}</td><td className="muted mono">{p.key}</td></tr>))}
            </Fragment>))}</tbody></table>
        </Panel>
      </>}
      {newRole && <Modal title={t("دور جديد", "New role")} onClose={() => { setNewRole(null); iss.clear(); }}
        footer={<><button className="btn" onClick={() => setNewRole(null)}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="nr" disabled={busy}>{t("إنشاء", "Create")}</button></>}>
        <form id="nr" onSubmit={createRole} noValidate>
          <Issues issues={iss.issues} />
          <RecordForm value={newRole} onChange={setNewRole} invalid={iss.has} fields={[
            { key: "name_ar", label: t("اسم الدور", "Role name"), required: true, hint: t("مثال: محاسب مشاريع، مدير موارد بشرية", "e.g. Project accountant, HR manager") },
            { key: "name_en", label: t("الاسم بالإنجليزي", "English name"), ltr: true },
            { key: "copy_from", label: t("انسخ الصلاحيات من دور (اختياري)", "Copy permissions from (optional)"), type: "select", options: roleOpts }]} />
        </form>
      </Modal>}
      {scopeEdit && <Modal title={t(`الفروع المسموحة — ${scopeEdit.m.full_name || scopeEdit.m.email}`, `Allowed branches — ${scopeEdit.m.full_name || scopeEdit.m.email}`)}
        onClose={() => { setScopeEdit(null); iss.clear(); }}
        footer={<><button className="btn" onClick={() => setScopeEdit(null)}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="msc" disabled={busy}>{t("حفظ", "Save")}</button></>}>
        <form id="msc" onSubmit={saveScope} noValidate>
          <div className="alert">{t("المستخدم المقيّد يرى مستندات وقيود وتقارير فروعه فقط، ولا ينشئ أو يعدّل شيئاً في غيرها. المالك ومن يملك صلاحية «الوصول إلى كل الفروع» يرون كل الفروع دائماً.",
                                     "A restricted user sees only their branches' documents, entries and reports, and cannot create or change anything elsewhere. The owner and holders of «Access every branch» always see every branch.")}</div>
          <Issues issues={iss.issues} />
          <label className="row" style={{ gap: 8 }}><input type="radio" checked={scopeEdit.all} onChange={() => setScopeEdit((x) => ({ ...x, all: true }))} />{t("كل الفروع", "All branches")}</label>
          <label className="row" style={{ gap: 8 }}><input type="radio" checked={!scopeEdit.all} onChange={() => setScopeEdit((x) => ({ ...x, all: false }))} />{t("فروع محددة", "Specific branches")}</label>
          {!scopeEdit.all && <Field label={t("الفروع", "Branches")} invalid={iss.has("branches")}>
            <div style={{ display: "grid", gap: 6 }}>{(branches || []).map((b) => (
              <label key={b.id} className="row" style={{ gap: 8 }}>
                <input type="checkbox" checked={scopeEdit.ids.includes(b.id)}
                  onChange={(e) => setScopeEdit((x) => ({ ...x, ids: e.target.checked ? [...x.ids, b.id] : x.ids.filter((y) => y !== b.id) }))} />
                {branchLabel(b, lang)}{!b.active && <span className="muted"> — {t("موقوف", "inactive")}</span>}
              </label>))}</div>
          </Field>}
          {!scopeEdit.all && <p className="muted" style={{ fontSize: 12 }}>{t("إن لم يكن فرعه الافتراضي ضمنها يصبح أول فرع مختار.", "If their default branch is not among them, it becomes the first chosen branch.")}</p>}
        </form>
      </Modal>}
      {add && <Modal title={t("إضافة مستخدم", "Add user")} onClose={() => { setAdd(null); iss.clear(); }}
        footer={<><button className="btn" onClick={() => setAdd(null)}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="mem" disabled={busy}>{t("إضافة", "Add")}</button></>}>
        <form id="mem" onSubmit={addMember} noValidate>
          <div className="alert">{t("إذا كان لدى الشخص حساب في GDXora يُضاف مباشرة، وإلا تصله دعوة على بريده ليختار كلمة المرور.", "An existing GDXora account is added directly; otherwise an invitation e-mail is sent.")}</div>
          <Issues issues={iss.issues} />
          <RecordForm value={add} onChange={setAdd} fields={memFields} invalid={iss.has} />
        </form>
      </Modal>}
    </>
  );
}

/* ── integrations: API keys + webhooks ───────────────────────────────── */
const SCOPES = ["customers:read", "customers:write", "invoices:read", "invoices:write", "accounts:read", "reports:read",
                "projects:read", "vendors:read", "employees:read", "attendance:read", "attendance:write"];
const EVENTS = ["*", "invoice.*", "invoice.issued", "bill.posted", "payment.*", "payment.received", "payment.made", "payroll.posted", "organization.created"];

export function Integrations() {
  const { t } = useApp();
  const [tab, setTab] = useState("keys");
  const [act, busy] = useAction();
  const iss = useIssues();
  const [newKey, setNewKey] = useState(null);
  const [plain, setPlain] = useState(null);
  const [hook, setHook] = useState(null);
  const keys = useData(() => run(supabase.from("api_keys").select("id, name, prefix, scopes, created_at, last_used_at, expires_at, revoked_at").order("created_at", { ascending: false })), []);
  const hooks = useData(() => run(supabase.from("webhooks").select("*").order("created_at", { ascending: false })), []);
  const deliveries = useData(() => run(supabase.from("webhook_deliveries").select("*, outbox(event_type, entity)").order("id", { ascending: false }).limit(100)), []);
  const failed = (deliveries.data || []).filter((x) => x.status === "failed").length;   // the log tab counts failures (red) when there are any

  async function createKey(e) {
    e.preventDefault();
    const out = [];
    if (!String(newKey.name || "").trim()) out.push({ key: "name", msg: t("أدخل اسماً للمفتاح (مثال: Power BI)", "Enter a name for the key") });
    if (!newKey.scopes.length) out.push({ key: "scopes", msg: t("اختر صلاحية واحدة على الأقل", "Choose at least one scope") });
    if (newKey.expires_at && newKey.expires_at <= today()) out.push({ key: "expires", msg: t("تاريخ الانتهاء يجب أن يكون في المستقبل", "Expiry must be in the future") });
    if (!iss.check(out)) return;
    const k = await act(() => rpc("create_api_key", { p_name: newKey.name, p_scopes: newKey.scopes, p_expires_at: newKey.expires_at || null }));
    if (k) { setNewKey(null); setPlain(k); keys.reload(); }
  }
  async function saveHook(e) {
    e.preventDefault();
    const out = [];
    if (!/^https:\/\/[^\s/]+\.[^\s]+$/.test(hook.url || "")) out.push({ key: "url", msg: t("أدخل رابطاً صحيحاً يبدأ بـ https://", "Enter a valid https:// URL") });
    if (!hook.events.length) out.push({ key: "events", msg: t("اختر حدثاً واحداً على الأقل", "Choose at least one event") });
    if (!iss.check(out)) return;
    const rec = { url: hook.url, events: hook.events, description: hook.description || null, active: hook.active ?? true };
    const ok = await act(async () => {
      if (hook.id) await run(supabase.from("webhooks").update(rec).eq("id", hook.id)); else await run(supabase.from("webhooks").insert(rec));
      return true;
    }, t("تم الحفظ", "Saved"));
    if (ok) { setHook(null); hooks.reload(); }
  }
  const Check = ({ list, value, onChange }) => (
    <div className="row" style={{ gap: 12 }}>{list.map((s) => (
      <label key={s} className="row mono" style={{ gap: 4 }}><input type="checkbox" checked={value.includes(s)}
        onChange={(e) => onChange(e.target.checked ? [...value, s] : value.filter((x) => x !== s))} />{s}</label>))}</div>
  );
  const base = `${window.location.origin}/api/v1`;

  return (
    <>
      <PageHead title={t("الربط والتكامل", "Integrations")} sub={t("اربط GDXora بأنظمتك: واجهة REST بمفاتيح API، وإشعارات فورية (Webhooks) عند كل حدث", "Connect GDXora to other systems: REST API with keys, and real-time webhooks on every event")}>
        {tab === "keys" && <button className="btn primary" onClick={() => setNewKey({ name: "", scopes: ["invoices:read"] })}>{t("+ مفتاح API", "+ API key")}</button>}
        {tab === "hooks" && <button className="btn primary" onClick={() => setHook({ url: "https://", events: ["invoice.*"], active: true })}>{t("+ Webhook", "+ Webhook")}</button>}
      </PageHead>
      <Tabs value={tab} onChange={setTab} tabs={[["keys", counted(t("مفاتيح API", "API keys"), (keys.data || []).filter((k) => !k.revoked_at).length)],
        ["hooks", counted("Webhooks", hooks.data?.length)],
        ["log", counted(t("سجل الإرسال", "Delivery log"), failed || deliveries.data?.length, failed > 0)], ["docs", t("دليل المطوّر", "Developer guide")]]} />
      {tab === "keys" && <Panel pad={false}><Table rows={keys.data} loading={keys.loading} columns={[
        { key: "name", label: t("الاسم", "Name") }, { key: "prefix", label: t("المعرّف", "Prefix"), render: (k) => <span className="mono">gdx_{k.prefix}_…</span> },
        { key: "scopes", label: t("الصلاحيات", "Scopes"), render: (k) => <span className="mono" style={{ fontSize: 11 }}>{k.scopes.join(", ")}</span> },
        { key: "last_used_at", label: t("آخر استخدام", "Last used"), render: (k) => k.last_used_at ? <DateText v={k.last_used_at} /> : "—" },
        { key: "s", label: "", render: (k) => k.revoked_at ? <Badge kind="bad">{t("ملغى", "Revoked")}</Badge>
            : <button className="btn sm danger" disabled={busy} onClick={async () => { if (await confirmDialog(t("إلغاء المفتاح نهائياً؟", "Revoke this key?")) && await act(() => rpc("revoke_api_key", { p_id: k.id }))) keys.reload(); else keys.reload(); }}>{t("إلغاء", "Revoke")}</button> }]} /></Panel>}
      {tab === "hooks" && <Panel pad={false}><Table rows={hooks.data} loading={hooks.loading} onRow={(h) => setHook({ ...h })} columns={[
        { key: "url", label: "URL", render: (h) => <span className="mono">{h.url}</span> },
        { key: "events", label: t("الأحداث", "Events"), render: (h) => <span className="mono" style={{ fontSize: 11 }}>{h.events.join(", ")}</span> },
        { key: "active", label: "", render: (h) => h.active ? <Badge kind="ok">{t("مفعّل", "Active")}</Badge> : <Badge>{t("موقوف", "Paused")}</Badge> }]} /></Panel>}
      {tab === "log" && <Panel pad={false}><Table rows={deliveries.data} loading={deliveries.loading} columns={[
        { key: "id", label: "#" }, { key: "e", label: t("الحدث", "Event"), render: (x) => <span className="mono">{x.outbox?.event_type}</span> },
        { key: "status", label: t("الحالة", "Status"), render: (x) => <Badge kind={x.status === "success" ? "ok" : x.status === "failed" ? "bad" : "warn"}>{x.status}</Badge> },
        { key: "attempts", label: t("المحاولات", "Attempts"), type: "num" }, { key: "response_status", label: "HTTP" },
        { key: "last_error", label: t("الخطأ", "Error"), render: (x) => <span className="muted" style={{ fontSize: 12 }}>{x.last_error || ""}</span> }]} /></Panel>}
      {tab === "docs" && <Panel>
        <div className="grid" style={{ gap: 10, lineHeight: 1.8 }}>
          <div>{t("العنوان الأساسي", "Base URL")}: <span className="mono">{base}</span></div>
          <div>{t("المصادقة", "Auth")}: <span className="mono">Authorization: Bearer gdx_xxxxxxxxxxxx_…</span></div>
          <pre className="mono" style={{ background: "var(--soft)", padding: 12, borderRadius: 8, overflowX: "auto", direction: "ltr", textAlign: "left" }}>{`GET  ${base}/invoices?from=2026-01-01&status=issued
GET  ${base}/invoices/{id}
POST ${base}/invoices            {"invoice_kind":"simplified","lines":[{"description":"...","quantity":1,"unit_price":100}]}
POST ${base}/invoices/{id}/issue
GET  ${base}/customers           POST ${base}/customers
GET  ${base}/accounts            GET  ${base}/reports/trial-balance?from=&to=
GET  ${base}/projects            GET  ${base}/vendors      GET ${base}/employees

Webhook headers:
  X-GDXora-Event: invoice.issued
  X-GDXora-Signature: t=<unix>,v1=<hex HMAC-SHA256(secret, "<t>.<body>")>`}</pre>
          <div className="muted">{t("المواصفات الكاملة (OpenAPI):", "Full spec (OpenAPI):")} <a href="/api/v1/openapi.json" target="_blank" rel="noreferrer" className="mono">/api/v1/openapi.json</a></div>
        </div>
      </Panel>}

      {newKey && <Modal title={t("مفتاح API جديد", "New API key")} onClose={() => { setNewKey(null); iss.clear(); }}
        footer={<><button className="btn" onClick={() => setNewKey(null)}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="key" disabled={busy}>{t("إنشاء", "Create")}</button></>}>
        <form id="key" onSubmit={createKey} className="grid" style={{ gap: 12 }} noValidate>
          <Issues issues={iss.issues} />
          <Field label={t("الاسم (مثال: Power BI)", "Name (e.g. Power BI)")} required invalid={iss.has("name")}><input value={newKey.name} onChange={(e) => setNewKey({ ...newKey, name: e.target.value })} /></Field>
          <Field label={t("الصلاحيات", "Scopes")} required invalid={iss.has("scopes")}><Check list={SCOPES} value={newKey.scopes} onChange={(v) => setNewKey({ ...newKey, scopes: v })} /></Field>
          <Field label={t("تاريخ الانتهاء (اختياري)", "Expires (optional)")} invalid={iss.has("expires")}><input type="date" value={newKey.expires_at || ""} onChange={(e) => setNewKey({ ...newKey, expires_at: e.target.value })} /></Field>
        </form>
      </Modal>}
      {plain && <Modal title={t("انسخ المفتاح الآن", "Copy your key now")} onClose={() => setPlain(null)}
        footer={<button className="btn primary" onClick={() => { navigator.clipboard?.writeText(plain); setPlain(null); }}>{t("نسخ وإغلاق", "Copy & close")}</button>}>
        <div className="alert warn">{t("لن يظهر هذا المفتاح مرة أخرى. احفظه في مكان آمن.", "This key will not be shown again. Store it securely.")}</div>
        <div className="mono" style={{ wordBreak: "break-all", background: "var(--soft)", padding: 12, borderRadius: 8 }}>{plain}</div>
      </Modal>}
      {hook && <Modal title="Webhook" onClose={() => { setHook(null); iss.clear(); }}
        footer={<>
          {hook.id && <button className="btn danger" disabled={busy} onClick={async () => { if (await act(async () => { await run(supabase.from("webhooks").delete().eq("id", hook.id)); return true; })) { setHook(null); hooks.reload(); } }}>{t("حذف", "Delete")}</button>}
          <span style={{ flex: 1 }} /><button className="btn" onClick={() => setHook(null)}>{t("إلغاء", "Cancel")}</button>
          <button className="btn primary" form="hook" disabled={busy}>{t("حفظ", "Save")}</button></>}>
        <form id="hook" onSubmit={saveHook} className="grid" style={{ gap: 12 }} noValidate>
          <Issues issues={iss.issues} />
          <Field label="URL (https)" required invalid={iss.has("url")}><input dir="ltr" value={hook.url} onChange={(e) => setHook({ ...hook, url: e.target.value })} /></Field>
          <Field label={t("الأحداث", "Events")} required invalid={iss.has("events")}><Check list={EVENTS} value={hook.events} onChange={(v) => setHook({ ...hook, events: v })} /></Field>
          <Field label={t("وصف", "Description")}><input value={hook.description || ""} onChange={(e) => setHook({ ...hook, description: e.target.value })} /></Field>
          <label className="row"><input type="checkbox" checked={hook.active ?? true} onChange={(e) => setHook({ ...hook, active: e.target.checked })} />{t("مفعّل", "Active")}</label>
          {hook.secret && <Field label={t("مفتاح التوقيع (للتحقق من X-GDXora-Signature)", "Signing secret (verify X-GDXora-Signature)")}><div className="mono" style={{ wordBreak: "break-all" }}>{hook.secret}</div></Field>}
        </form>
      </Modal>}
    </>
  );
}

/* ── audit log ───────────────────────────────────────────────────────── */
// gated by «audit.view» (the route in nav.js and the audit_log RLS policy) — no new permission
export function Audit() {
  const { t, lang } = useApp();
  const [f, setF] = useState({ from: "", to: "", actor: "", entity: "", q: "" });
  const [open, setOpen] = useState(null);       // the entry whose details are shown
  const [raw, setRaw] = useState(false);
  const list = useData(async () => {
    let q = supabase.from("audit_log").select("*").eq("org_id", getOrg()).order("at", { ascending: false }).limit(1000);
    // the user's own days (local midnight), not UTC ones
    if (f.from) q = q.gte("at", new Date(`${f.from}T00:00:00`).toISOString());
    if (f.to) q = q.lt("at", new Date(`${addDays(f.to, 1)}T00:00:00`).toISOString());
    if (f.actor === "system") q = q.is("actor_id", null); else if (f.actor) q = q.eq("actor_id", f.actor);
    if (f.entity) q = q.eq("entity", f.entity);
    const rows = await run(q);
    // the numbers of the documents the entries point at (those the user may read)
    const looked = {};
    await Promise.all(Object.entries(idsToResolve(rows)).map(async ([entity, ids]) => {
      const pg = ENTITY_PAGES[entity], col = pg.numberCol || "number";
      const found = await run(supabase.from(pg.table).select(`id, ${col}`).in("id", ids.slice(0, 200))).catch(() => []);
      for (const x of found || []) if (x[col]) looked[`${entity}:${x.id}`] = x[col];
    }));
    return { rows, looked };
  }, [f.from, f.to, f.actor, f.entity]);
  const users = useData(() => run(supabase.from("org_members").select("user_id, full_name, email").eq("org_id", getOrg()).order("full_name")), []);
  const rows = (list.data?.rows || []).filter((r) => auditMatches(r, f.q, lang, list.data?.looked));
  const entities = [...new Set([...(list.data?.rows || []).map((r) => r.entity), f.entity].filter(Boolean))]
    .map((e) => ({ id: e, label: entityLabel(e, lang) })).sort((a, b) => a.label.localeCompare(b.label));
  const number = (r) => entryNumber(r, list.data?.looked);
  const set = (k) => (e) => setF({ ...f, [k]: e.target.value });
  return (
    <>
      <PageHead title={t("سجل التدقيق", "Audit log")} sub={t("كل عملية حساسة تُسجّل: من، متى، ماذا", "Every sensitive action is logged: who, when, what")} />
      <Panel><div className="row" style={{ gap: 10, flexWrap: "wrap", alignItems: "flex-end" }}>
        <label className="grid" style={{ gap: 2 }}><span className="muted" style={{ fontSize: 12 }}>{t("من تاريخ", "From")}</span><input type="date" value={f.from} onChange={set("from")} /></label>
        <label className="grid" style={{ gap: 2 }}><span className="muted" style={{ fontSize: 12 }}>{t("إلى تاريخ", "To")}</span><input type="date" value={f.to} onChange={set("to")} /></label>
        <label className="grid" style={{ gap: 2 }}><span className="muted" style={{ fontSize: 12 }}>{t("المستخدم", "User")}</span>
          <select value={f.actor} onChange={set("actor")} style={{ width: 200 }}><option value="">{t("كل المستخدمين", "All users")}</option>
            <option value="system">{t("النظام / API", "System / API")}</option>
            {(users.data || []).map((u) => <option key={u.user_id} value={u.user_id}>{u.full_name || u.email}</option>)}</select></label>
        <label className="grid" style={{ gap: 2 }}><span className="muted" style={{ fontSize: 12 }}>{t("نوع السجل", "Record type")}</span>
          <select value={f.entity} onChange={set("entity")} style={{ width: 200 }}><option value="">{t("كل الأنواع", "All types")}</option>
            {entities.map((e) => <option key={e.id} value={e.id}>{e.label}</option>)}</select></label>
        <label className="grid" style={{ gap: 2, flex: 1, minWidth: 200 }}><span className="muted" style={{ fontSize: 12 }}>{t("بحث", "Search")}</span>
          <input value={f.q} onChange={set("q")} placeholder={t("رقم مستند، عملية، مستخدم، تفاصيل…", "Document number, action, user, details…")} /></label>
        {(f.from || f.to || f.actor || f.entity || f.q) && <button className="btn sm" onClick={() => setF({ from: "", to: "", actor: "", entity: "", q: "" })}>{t("مسح التصفية", "Clear filters")}</button>}
      </div></Panel>
      <Panel pad={false}><Table rows={list.data ? rows : null} loading={list.loading} onRow={(r) => { setRaw(false); setOpen(r); }}
        exportName={t("سجل التدقيق", "Audit log")} columns={[
        { key: "at", label: t("الوقت", "Time"), render: (r) => <span className="mono">{fmtDateTime(r.at)}</span>, exportValue: (r) => fmtDateTime(r.at) },
        { key: "actor_name", label: t("المستخدم", "User"), render: (r) => r.actor_name || t("النظام / API", "System / API") },
        { key: "action", label: t("العملية", "Action"), primary: true, exportValue: (r) => actionLabel(r.action, r.entity, lang),
          render: (r) => <span title={r.action}>{actionLabel(r.action, r.entity, lang)}</span> },
        { key: "entity", label: t("السجل", "Record"), exportValue: (r) => `${entityLabel(r.entity, lang)} ${number(r) || ""}`.trim(),
          render: (r) => { const link = entryLink(r), n = number(r);
            return <span>{entityLabel(r.entity, lang)}{n && <> {link ? <a className="mono" href={`#${link}`} onClick={(e) => e.stopPropagation()}>{n}</a> : <span className="mono">{n}</span>}</>}</span>; } },
        { key: "details", label: t("التفاصيل", "Details"), exportValue: (r) => (r.details ? JSON.stringify(r.details) : ""),
          render: (r) => { const d = detailRows(r.details); return d.length ? <span className="muted" style={{ fontSize: 12 }}>{d.slice(0, 2).map((x) => (x.before !== null ? t(`${x.field}: من ${x.before} إلى ${x.after}`, `${x.field}: ${x.before} → ${x.after}`) : `${x.field}: ${x.after}`)).join(" · ")}{d.length > 2 ? " …" : ""}</span> : ""; } },
      ]} /></Panel>
      {open && <Modal wide title={`${actionLabel(open.action, open.entity, lang)}${number(open) ? ` — ${number(open)}` : ""}`} onClose={() => setOpen(null)}
        footer={<><label className="row" style={{ gap: 6 }}><input type="checkbox" checked={raw} onChange={(e) => setRaw(e.target.checked)} />{t("عرض البيانات الخام (JSON)", "Show raw data (JSON)")}</label>
          <span style={{ flex: 1 }} />{entryLink(open) && <a className="btn" href={`#${entryLink(open)}`} onClick={() => setOpen(null)}>{t("فتح السجل", "Open the record")}</a>}
          <button className="btn" onClick={() => setOpen(null)}>{t("إغلاق", "Close")}</button></>}>
        <div className="muted" style={{ marginBottom: 8 }}>{fmtDateTime(open.at)} · {open.actor_name || t("النظام / API", "System / API")} · <span className="mono">{open.action}</span></div>
        {raw ? <pre className="mono" dir="ltr" style={{ fontSize: 12, whiteSpace: "pre-wrap", wordBreak: "break-all" }}>{JSON.stringify(open.details, null, 2)}</pre>
          : <AuditChanges rows={detailRows(open.details)} />}
      </Modal>}
    </>
  );
}

/** the before → after of an audit entry (fields without a «before» show only their value) */
function AuditChanges({ rows }) {
  const { t } = useApp();
  if (!rows.length) return <div className="muted">{t("لا توجد تفاصيل لهذه العملية", "No details for this action")}</div>;
  const diff = rows.some((r) => r.before !== null);
  return (
    <table className="tbl"><thead><tr><th>{t("الحقل", "Field")}</th>{diff && <th>{t("قبل", "Before")}</th>}<th>{diff ? t("بعد", "After") : t("القيمة", "Value")}</th></tr></thead>
      <tbody>{rows.map((r, i) => <tr key={i}><td className="mono">{r.field || "—"}</td>
        {diff && <td style={{ color: r.before !== null ? "var(--bad)" : undefined }}>{r.before ?? ""}</td>}
        <td style={{ color: r.before !== null ? "var(--ok)" : undefined, wordBreak: "break-word" }}>{r.after}</td></tr>)}</tbody></table>
  );
}
