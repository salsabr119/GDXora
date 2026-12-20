// بوابة الموظف — the employee self-service portal (#/me/…). Mobile first, Arabic RTL first.
// The same screens become the mobile app (Capacitor): the only difference is check-in / check-out
// («تسجيل الحضور»), shown only inside the native shell (isNativeApp()). On the web the employee only
// views their attendance («حضوري»). Every call is a self-only RPC of 0048_employee_portal.sql.
import { useEffect, useMemo, useState } from "react";
import { rpc, apiRequest } from "../supabase.js";
import * as auth from "../lib/auth.js";
import { useApp, useData, useAction, useIssues, Issues, Field, Modal, Badge, Loading, go, match, confirmDialog, Select } from "../ui.jsx";
import { Icon } from "../sidenav.jsx";
import { fmtDate, today } from "../lib/format.js";
import {
  LEAVE_TYPES, LETTER_TYPES, DATA_FIELDS, PORTAL_TABS, activePortalTab, requestTitle, requestStatus, periodLabel,
  isNativeApp, isMissingFunction, attendanceRows, hhmm, ATTEST_TYPES, ATTESTATION_KINDS, attestBadge, employeeAttestNote,
  missingLabels,
} from "../lib/ess.js";
import { PayslipView, LetterView, downloadAttested } from "./essDocuments.jsx";
import { createPunchClient, nativePunchBridge, punchErrorText } from "../lib/punchClient.js";
import { Account } from "./security.jsx";

const money = (v, lang) => `${Number(v || 0).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 })} ${lang === "en" ? "SAR" : "ر.س"}`;
const d = (v) => fmtDate(v);
const svcOn = (services, k) => !services || services[k] !== false;

function StatusPill({ item }) {
  const { lang } = useApp();
  const s = requestStatus(item);
  return <Badge kind={s.tone}>{lang === "en" ? s.en : s.ar}</Badge>;
}

function Card({ title, action, children, className = "" }) {
  return (
    <section className={`me-card ${className}`}>
      {(title || action) && <div className="me-card-h"><h2>{title}</h2>{action}</div>}
      {children}
    </section>
  );
}

function Back({ to }) {
  const { t } = useApp();
  return <a className="me-back" href={`#${to}`}>{t("‹ رجوع", "‹ Back")}</a>;
}

/* ── shell ────────────────────────────────────────────────────────────── */
export function PortalShell({ path, status, portalOnly }) {
  const { t, lang, setLang, org, session } = useApp();
  const services = status?.services;
  const native = isNativeApp();
  const [home, setHome] = useState(null);           // is_manager for «فريقي»
  useEffect(() => { rpc("my_portal_home").then(setHome).catch(() => setHome(null)); }, [org?.id]);
  const tabs = PORTAL_TABS.filter((x) => !x.service || svcOn(services, x.service));
  const active = activePortalTab(path);
  const desktopLinks = [
    ["/me", t("الرئيسية", "Home")], ["/me/requests", t("طلباتي", "Requests")],
    ...(svcOn(services, "payslips") ? [["/me/payslips", t("رواتبي", "Payslips")]] : []),
    ...(svcOn(services, "leave") ? [["/me/leave", t("إجازاتي", "Leave")]] : []),
    ["/me/profile", t("ملفي", "Profile")],
    ...(home?.is_manager ? [["/me/team", t("فريقي", "My team")]] : []),
    ["/me/more", t("المزيد", "More")],
  ];
  if (!status?.linked) {
    return <div className="me-shell"><div className="me-main"><div className="empty">{t("حسابك غير مربوط ببطاقة موظف نشطة أو موقوف — راجع الموارد البشرية.", "Your login is not linked to an active employee account — contact HR.")}</div>
      <div className="row" style={{ justifyContent: "center" }}><button className="btn" onClick={() => auth.signOut()}>{t("خروج", "Sign out")}</button></div></div></div>;
  }
  if (!status?.enabled) {
    return <div className="me-shell"><div className="me-main"><div className="empty">{t("بوابة الموظف متوقفة في هذه الشركة — راجع الموارد البشرية.", "The employee portal is turned off for this company — contact HR.")}</div>
      <div className="row" style={{ justifyContent: "center" }}><button className="btn" onClick={() => auth.signOut()}>{t("خروج", "Sign out")}</button></div></div></div>;
  }
  const page = route(path, { services, native, home });
  return (
    <div className="me-shell">
      <header className="me-top">
        <a href="#/me" className="me-brand">
          <img src={org?.logo_data || "/logo.png"} alt="" />
          <span><b>{lang === "en" ? org?.name_en || org?.name_ar : org?.name_ar}</b><small>{t("بوابة الموظف", "Employee portal")}</small></span>
        </a>
        <nav className="me-links" aria-label={t("أقسام البوابة", "Portal sections")}>
          {desktopLinks.map(([p, label]) => <a key={p} href={`#${p}`} className={(p === "/me" ? path === "/me" : path.startsWith(p)) ? "on" : ""}>{label}</a>)}
        </nav>
        <span className="grow" />
        {!portalOnly && <a className="btn sm" href="#/">{t("لوحة الإدارة", "Management")}</a>}
        <button className="btn ghost sm" onClick={() => setLang(lang === "ar" ? "en" : "ar")}>{lang === "ar" ? "EN" : "ع"}</button>
        <button className="btn sm me-out" onClick={() => auth.signOut()} title={session?.user?.email}>{t("خروج", "Sign out")}</button>
      </header>
      <main className="me-main">{page}</main>
      <nav className="me-tabs" aria-label={t("التنقل", "Navigation")}>
        {tabs.map((b) => (
          <a key={b.path} href={`#${b.path}`} className={active === b.path ? "on" : ""} aria-current={active === b.path ? "page" : undefined}>
            <Icon name={b.icon} size={22} /><span>{t(...b.label)}</span>
          </a>
        ))}
      </nav>
    </div>
  );
}

function route(path, ctx) {
  const p = path.split("?")[0];
  const m = (pat) => match(pat, p);
  let x;
  if (p === "/me" || p === "/me/") return <Home {...ctx} />;
  if (m("/me/profile")) return <Profile />;
  if (m("/me/payslips")) return <Payslips />;
  if ((x = m("/me/payslips/:id"))) return <Payslip id={x.id} />;
  if (m("/me/leave")) return <Leave />;
  if (m("/me/requests")) return <Requests />;
  if ((x = m("/me/requests/new/:kind"))) return <NewRequest kind={x.kind} />;
  if (m("/me/letters")) return <Letters />;
  if ((x = m("/me/letters/:id"))) return <Letter id={x.id} />;
  if (m("/me/advances")) return <Advances />;
  if (m("/me/announcements")) return <Announcements />;
  if (m("/me/attendance")) return <Attendance />;
  if (m("/me/checkin")) return ctx.native ? <CheckIn /> : <Home {...ctx} />;
  if (m("/me/team")) return <Team />;
  if (m("/me/more")) return <More {...ctx} />;
  if (m("/me/account")) return <Account />;
  return <Home {...ctx} />;
}

/* ── home ─────────────────────────────────────────────────────────────── */
function greeting(t) {
  const h = Number(new Date().toLocaleString("en-US", { hour: "numeric", hour12: false, timeZone: "Asia/Riyadh" }));
  return h < 12 ? t("صباح الخير", "Good morning") : t("مساء الخير", "Good evening");
}

function Home({ services, native }) {
  const { t, lang } = useApp();
  const h = useData(() => rpc("my_portal_home"), []);
  if (!h.data) return <Loading />;
  const x = h.data, e = x.employee || {};
  const first = lang === "en" ? e.first_name_en || e.first_name_ar : e.first_name_ar;
  const quick = [
    native && ["/me/checkin", "clock", t("تسجيل الحضور", "Check in / out")],
    svcOn(services, "leave") && ["/me/leave?new=1", "page", t("طلب إجازة", "Request leave")],
    svcOn(services, "letters") && ["/me/requests/new/letter", "quote", t("خطاب تعريف", "Salary letter")],
    svcOn(services, "payslips") && ["/me/payslips", "payroll", t("كشف الراتب", "Payslip")],
    svcOn(services, "advances") && ["/me/requests/new/advance", "wallet", t("طلب سلفة", "Advance")],
    svcOn(services, "attendance") && ["/me/attendance", "clock", t("حضوري", "My attendance")],
    x.is_manager && ["/me/team", "people", t("فريقي", "My team")],
  ].filter(Boolean);
  const bal = x.leave ? Math.max(0, Math.floor(Number(x.leave.balance) - Number(x.leave.pending || 0))) : null;
  return (
    <div className="me-stack">
      <div className="me-hello">
        <div className="me-hello-t">{greeting(t)}، {first} 👋</div>
        <div className="muted">{e.job_title || ""}</div>
      </div>
      <div className="me-kpis">
        {svcOn(services, "payslips") && <a className="me-kpi" href={x.last_payslip ? `#/me/payslips/${x.last_payslip.line_id}` : "#/me/payslips"}>
          <span className="l">{t("موعد الراتب القادم", "Next payday")}</span>
          <span className="v ltr">{d(x.next_payday)}</span>
          <span className="s">{x.payday_set ? "" : t("تقديري — آخر يوم في الشهر", "Estimated — month end")}</span>
        </a>}
        {x.last_payslip && <a className="me-kpi" href={`#/me/payslips/${x.last_payslip.line_id}`}>
          <span className="l">{t("آخر راتب", "Last net pay")} · {periodLabel(x.last_payslip.period, lang)}</span>
          <span className="v">{money(x.last_payslip.net, lang)}</span>
        </a>}
        {x.leave && <a className="me-kpi" href="#/me/leave">
          <span className="l">{t("رصيد الإجازة السنوية", "Annual leave balance")}</span>
          <span className="v">{bal} <small>{t("يوم", "days")}</small></span>
          {Number(x.leave.pending) > 0 && <span className="s">{t(`${x.leave.pending} يوم بانتظار الاعتماد`, `${x.leave.pending} days pending`)}</span>}
        </a>}
        {x.is_manager && <a className="me-kpi" href="#/me/team">
          <span className="l">{t("طلبات فريقي بانتظاري", "Team requests for me")}</span>
          <span className="v">{x.team_pending}</span>
        </a>}
      </div>
      <div className="me-quick">
        {quick.map(([href, icon, label]) => <a key={href} href={`#${href}`}><Icon name={icon} size={22} /><span>{label}</span></a>)}
      </div>
      <Card title={t("طلباتي الأخيرة", "My recent requests")} action={<a href="#/me/requests">{t("الكل", "All")}</a>}>
        {(x.pending || []).length === 0 ? <p className="muted">{t("لا طلبات قيد المعالجة.", "Nothing in progress.")}</p> :
          <ul className="me-list">{x.pending.map((r) => <li key={r.id}>
            <div><b>{requestTitle(r, lang)}</b>{r.start_date && <div className="muted ltr" style={{ fontSize: 12 }}>{d(r.start_date)} → {d(r.end_date)}</div>}</div>
            <StatusPill item={r} /></li>)}</ul>}
      </Card>
      {x.announcements && <Card title={t("الإعلانات", "Announcements")} action={<a href="#/me/announcements">{t("الكل", "All")}</a>}>
        {x.announcements.length === 0 ? <p className="muted">{t("لا إعلانات حالياً.", "No announcements.")}</p> :
          x.announcements.map((a) => <article key={a.id} className="me-ann">{a.pinned && <Badge kind="info">{t("مثبّت", "Pinned")}</Badge>} <b>{a.title}</b>
            <div className="muted" style={{ fontSize: 12 }}>{d(a.publish_on)}</div>{a.body && <p>{a.body}</p>}</article>)}
      </Card>}
    </div>
  );
}

/* ── profile + data change ────────────────────────────────────────────── */
const DOC_NAMES = { id: ["الهوية / الإقامة", "ID / Iqama"], passport: ["جواز السفر", "Passport"], contract: ["عقد العمل", "Employment contract"] };

function Profile() {
  const { t, lang } = useApp();
  const p = useData(() => rpc("my_profile"), []);
  const [edit, setEdit] = useState(false);
  if (!p.data) return <Loading />;
  const e = p.data;
  const kv = (rows) => <dl className="me-kv">{rows.filter(Boolean).map(([k, v, ltr]) => <div key={k}><dt>{k}</dt><dd className={ltr ? "ltr" : ""}>{v || "—"}</dd></div>)}</dl>;
  return (
    <div className="me-stack">
      <div className="me-page-h"><h1>{t("ملفي", "My profile")}</h1>
        {e.pending_change ? <Badge kind="warn">{t("طلب تحديث بانتظار الموارد البشرية", "Update request pending")}</Badge>
          : <button className="btn primary" onClick={() => setEdit(true)}>{t("طلب تحديث بيانات", "Request a data update")}</button>}</div>
      <Card title={t("البيانات الشخصية", "Personal")}>{kv([
        [t("الاسم", "Name"), lang === "en" && e.first_name_en ? `${e.first_name_en} ${e.last_name_en || ""}` : `${e.first_name_ar} ${e.last_name_ar}`],
        [t("الرقم الوظيفي", "Employee no."), e.code, true], [t("الجوال", "Mobile"), e.phone, true], [t("البريد", "E-mail"), e.email, true],
        [t("العنوان", "Address"), e.address], [t("تاريخ الميلاد", "Birth date"), d(e.birth_date), true],
        [t("جهة الطوارئ", "Emergency contact"), [e.emergency_contact_name, e.emergency_contact_relation, e.emergency_contact_phone].filter(Boolean).join(" · ")]])}</Card>
      <Card title={t("الوظيفة", "Job")}>{kv([
        [t("المسمى", "Job title"), e.job_title], [t("الإدارة", "Department"), lang === "en" ? e.department_en : e.department_ar],
        [t("المدير المباشر", "Manager"), e.manager_name], [t("الفرع", "Branch"), lang === "en" ? e.branch_name_en || e.branch_name_ar : e.branch_name_ar],
        [t("تاريخ المباشرة", "Hire date"), d(e.hire_date), true],
        [t("نوع العقد", "Contract"), e.contract_type === "limited" ? t("محدد المدة", "Fixed term") : t("غير محدد المدة", "Unlimited")]])}</Card>
      <Card title={t("الوثائق", "Documents")}>
        <ul className="me-list">{(e.documents || []).filter((x) => x.expiry || x.number).map((x) => (
          <li key={x.doc}><div><b>{t(...DOC_NAMES[x.doc])}</b>{x.number && <div className="muted ltr">{x.number}</div>}</div>
            {x.expiry ? <Badge kind={x.days_left < 0 ? "bad" : x.days_left <= 30 ? "warn" : "ok"}>
              {x.days_left < 0 ? t("منتهية", "Expired") : t("تنتهي", "Expires")} <span className="ltr">{d(x.expiry)}</span></Badge> : <span className="muted">—</span>}</li>))}</ul>
      </Card>
      <Card title={t("الحساب البنكي", "Bank account")}>{kv([[t("البنك", "Bank"), e.bank_name], [t("الآيبان", "IBAN"), e.iban_masked, true]])}
        <p className="muted" style={{ fontSize: 12 }}>{t("يظهر الآيبان مخفياً لحمايتك. تغييره يحتاج اعتماد الموارد البشرية.", "The IBAN is masked for your protection. Changing it needs HR approval.")}</p></Card>
      {edit && <DataChangeModal current={e} onClose={() => setEdit(false)} onDone={() => { setEdit(false); p.reload(); }} />}
    </div>
  );
}

function DataChangeModal({ current, onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [v, setV] = useState({ phone: current.phone || "", address: current.address || "", emergency_contact_name: current.emergency_contact_name || "",
    emergency_contact_phone: current.emergency_contact_phone || "", emergency_contact_relation: current.emergency_contact_relation || "", bank_name: "", iban: "", note: "" });
  const set = (k) => (e) => setV({ ...v, [k]: e.target.value });
  async function submit(e) {
    e.preventDefault();
    const changes = {};
    for (const k of ["phone", "address", "emergency_contact_name", "emergency_contact_phone", "emergency_contact_relation"]) {
      if ((v[k] || "").trim() !== (current[k] || "")) changes[k] = v[k].trim();
    }
    if (v.bank_name.trim()) changes.bank_name = v.bank_name.trim();
    if (v.iban.trim()) changes.iban = v.iban.replace(/\s/g, "").toUpperCase();
    const out = [];
    if (!Object.keys(changes).length) out.push({ key: "phone", msg: t("لم تغيّر أي بيانات", "Nothing was changed") });
    if (changes.iban && !/^SA\d{22}$/.test(changes.iban)) out.push({ key: "iban", msg: t("الآيبان غير صحيح — SA متبوعاً بـ 22 رقماً", "Invalid IBAN — SA followed by 22 digits") });
    if (changes.phone && !/^\+?[0-9 ()-]{7,20}$/.test(changes.phone)) out.push({ key: "phone", msg: t("رقم الجوال غير صحيح", "Invalid mobile number") });
    if (!iss.check(out)) return;
    if (await act(async () => { await rpc("my_request_create", { p_kind: "data_change", p_subtype: null, p_payload: changes, p_note: v.note || null }); return true; },
      t("أُرسل الطلب إلى الموارد البشرية", "Sent to HR"))) onDone();
  }
  return (
    <Modal title={t("طلب تحديث بيانات", "Data update request")} onClose={onClose}
      footer={<><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="dc" disabled={busy}>{t("إرسال", "Send")}</button></>}>
      <form id="dc" onSubmit={submit} noValidate className="grid" style={{ gap: 10 }}>
        <Issues issues={iss.issues} />
        {["phone", "address", "emergency_contact_name", "emergency_contact_phone", "emergency_contact_relation"].map((k) => (
          <Field key={k} label={t(...DATA_FIELDS[k])} invalid={iss.has(k)}><input value={v[k]} onChange={set(k)} dir={/phone/.test(k) ? "ltr" : undefined} inputMode={/phone/.test(k) ? "tel" : undefined} /></Field>))}
        <Field label={t("البنك الجديد (اختياري)", "New bank (optional)")}><input value={v.bank_name} onChange={set("bank_name")} /></Field>
        <Field label={t("الآيبان الجديد (اختياري)", "New IBAN (optional)")} invalid={iss.has("iban")} hint={t("تغيير الآيبان يعتمده مسؤول الرواتب ويُسجَّل في سجل التدقيق", "An IBAN change is approved by payroll HR and audited")}>
          <input value={v.iban} onChange={set("iban")} dir="ltr" placeholder="SA…" /></Field>
        <Field label={t("ملاحظة", "Note")}><textarea rows={2} value={v.note} onChange={set("note")} /></Field>
      </form>
    </Modal>
  );
}

/* ── payslips ─────────────────────────────────────────────────────────── */
function Payslips() {
  const { t, lang } = useApp();
  const l = useData(() => rpc("my_payslips"), []);
  return (
    <div className="me-stack">
      <div className="me-page-h"><h1>{t("رواتبي", "My payslips")}</h1></div>
      {!l.data ? <Loading /> : l.data.length === 0 ? <div className="empty">{t("لا توجد قسائم بعد — تظهر بعد ترحيل مسيّر الرواتب.", "No payslips yet — they appear once payroll is posted.")}</div> :
        <ul className="me-list me-cards">{l.data.map((r) => (
          <li key={r.line_id}><a href={`#/me/payslips/${r.line_id}`}>
            <div><b>{periodLabel(r.period, lang)}</b>{r.run_type !== "regular" && <Badge kind="info">{r.title || t("مسيّر إضافي", "Extra run")}</Badge>}
              <div className="muted" style={{ fontSize: 12 }}>{t("الإجمالي", "Gross")} {money(r.gross, lang)} · {t("الاستقطاعات", "Deductions")} {money(r.deductions, lang)}</div></div>
            <div className="me-amt">{money(r.net, lang)}</div></a></li>))}</ul>}
    </div>
  );
}

function Payslip({ id }) {
  const { t, lang } = useApp();
  const p = useData(() => rpc("payslip_document", { p_line: id }), [id]);
  return (
    <div className="me-stack">
      <Back to="/me/payslips" />
      {!p.data ? <Loading /> : <><div className="me-page-h"><h1>{t("قسيمة راتب", "Payslip")} — {periodLabel(p.data.run?.period, lang)}</h1></div>
        <PayslipView doc={p.data} lang={lang === "en" ? "en" : "bi"} /></>}
    </div>
  );
}

/* ── leave ────────────────────────────────────────────────────────────── */
function Leave() {
  const { t, lang } = useApp();
  const o = useData(() => rpc("my_leave_overview"), []);
  const [act, busy] = useAction();
  const [form, setForm] = useState(() => (/[?&]new=1/.test(window.location.hash) ? { leave_type: "annual", start_date: today(), end_date: today(), note: "" } : null));
  if (!o.data) return <Loading />;
  const a = o.data.annual || {};
  async function cancel(r) {
    if (!await confirmDialog(t("سحب طلب الإجازة؟", "Withdraw this leave request?"))) return;
    if (await act(async () => { await rpc("my_leave_cancel", { p_leave: r.id }); return true; }, t("سُحب الطلب", "Withdrawn"))) o.reload();
  }
  const taken = Object.entries(o.data.taken_this_year || {});
  return (
    <div className="me-stack">
      <div className="me-page-h"><h1>{t("إجازاتي", "My leave")}</h1>
        <button className="btn primary" onClick={() => setForm({ leave_type: "annual", start_date: today(), end_date: today(), note: "" })}>{t("+ طلب إجازة", "+ Request leave")}</button></div>
      <div className="me-kpis">
        <div className="me-kpi"><span className="l">{t("المتاح من السنوية", "Annual available")}</span><span className="v">{Math.max(0, Math.floor(Number(a.available || 0)))} <small>{t("يوم", "days")}</small></span>
          <span className="s">{t(`المستحق ${a.accrued} · المأخوذ ${a.taken}`, `Accrued ${a.accrued} · taken ${a.taken}`)}</span></div>
        <div className="me-kpi"><span className="l">{t("بانتظار الاعتماد", "Pending")}</span><span className="v">{a.pending || 0} <small>{t("يوم", "days")}</small></span></div>
        {taken.map(([k, n]) => <div key={k} className="me-kpi"><span className="l">{t(`${LEAVE_TYPES[k]?.[0]} — هذا العام`, `${LEAVE_TYPES[k]?.[1]} — this year`)}</span><span className="v">{n} <small>{t("يوم", "days")}</small></span></div>)}
      </div>
      <Card title={t("السجل", "History")}>
        {(o.data.history || []).length === 0 ? <p className="muted">{t("لا إجازات بعد.", "No leave yet.")}</p> :
          <ul className="me-list">{o.data.history.map((r) => (
            <li key={r.id}><div><b>{t(...(LEAVE_TYPES[r.leave_type] || ["", ""]))}</b> · {r.days} {t("يوم", "days")}
              <div className="muted ltr" style={{ fontSize: 12 }}>{d(r.start_date)} → {d(r.end_date)}</div>
              {r.decision_note && r.status === "rejected" && <div className="neg" style={{ fontSize: 12 }}>{r.decision_note}</div>}</div>
              <div className="row" style={{ gap: 6 }}><StatusPill item={{ ...r, kind: "leave" }} />
                {r.status === "pending" && r.portal && <button className="btn sm" disabled={busy} onClick={() => cancel(r)}>{t("سحب", "Withdraw")}</button>}</div></li>))}</ul>}
      </Card>
      {form && <LeaveModal v={form} setV={setForm} available={a.available} onDone={() => { setForm(null); o.reload(); }} />}
    </div>
  );
}

function LeaveModal({ v, setV, available, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const days = v.start_date && v.end_date && v.end_date >= v.start_date ? Math.round((new Date(v.end_date) - new Date(v.start_date)) / 86400000) + 1 : 0;
  async function submit(e) {
    e.preventDefault();
    const out = [];
    if (!v.start_date) out.push({ key: "start_date", msg: t("حدد تاريخ البداية", "Choose the start date") });
    if (!v.end_date) out.push({ key: "end_date", msg: t("حدد تاريخ النهاية", "Choose the end date") });
    if (v.start_date && v.end_date && v.end_date < v.start_date) out.push({ key: "end_date", msg: t("تاريخ النهاية قبل تاريخ البداية", "The end date is before the start date") });
    if (v.leave_type === "annual" && days > Number(available || 0)) out.push({ key: "end_date", msg: t(`الرصيد المتاح ${Math.max(0, Math.floor(available || 0))} يوم فقط`, `Only ${Math.max(0, Math.floor(available || 0))} days available`) });
    if (!iss.check(out)) return;
    if (await act(async () => { await rpc("my_leave_request", { p_type: v.leave_type, p_start: v.start_date, p_end: v.end_date, p_note: v.note || null }); return true; },
      t("أُرسل الطلب\nيعتمده مديرك المباشر ثم الموارد البشرية.", "Request sent — your manager, then HR, approve it."))) onDone();
  }
  return (
    <Modal title={t("طلب إجازة", "Leave request")} onClose={() => setV(null)}
      footer={<><button className="btn" onClick={() => setV(null)}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="lv" disabled={busy}>{t("إرسال الطلب", "Send request")}</button></>}>
      <form id="lv" onSubmit={submit} noValidate className="grid" style={{ gap: 10 }}>
        <Issues issues={iss.issues} />
        <Field label={t("نوع الإجازة", "Leave type")}>
          <Select value={v.leave_type} onChange={(x) => setV({ ...v, leave_type: x })} options={Object.entries(LEAVE_TYPES).map(([id, l]) => ({ id, label: t(...l) }))} /></Field>
        <div className="me-2col">
          <Field label={t("من", "From")} invalid={iss.has("start_date")}><input type="date" value={v.start_date} onChange={(e) => setV({ ...v, start_date: e.target.value })} /></Field>
          <Field label={t("إلى", "To")} invalid={iss.has("end_date")}><input type="date" value={v.end_date} onChange={(e) => setV({ ...v, end_date: e.target.value })} /></Field>
        </div>
        <div className="me-hint">{days > 0 ? t(`المدة: ${days} يوم`, `Duration: ${days} days`) : ""}{v.leave_type === "annual" && available != null ? t(` · المتاح ${Math.max(0, Math.floor(available))} يوم`, ` · ${Math.max(0, Math.floor(available))} available`) : ""}</div>
        <Field label={t("ملاحظة", "Note")}><textarea rows={2} value={v.note} onChange={(e) => setV({ ...v, note: e.target.value })} /></Field>
      </form>
    </Modal>
  );
}

/* ── requests & letters ───────────────────────────────────────────────── */
function Requests() {
  const { t, lang } = useApp();
  const l = useData(() => rpc("my_requests"), []);
  const letters = useData(() => rpc("my_letters").catch(() => []), []);
  const byRequest = useMemo(() => Object.fromEntries((letters.data || []).filter((x) => x.request_id).map((x) => [x.request_id, x])), [letters.data]);
  const [act, busy] = useAction();
  const [f, setF] = useState("all");
  const rows = useMemo(() => (l.data || []).filter((r) => f === "all" || (f === "pending" ? r.status === "pending" : r.kind === f)), [l.data, f]);
  async function cancel(r) {
    if (!await confirmDialog(t("سحب هذا الطلب؟", "Withdraw this request?"))) return;
    const ok = await act(async () => { await rpc(r.source === "leave" ? "my_leave_cancel" : "my_request_cancel", r.source === "leave" ? { p_leave: r.id } : { p_id: r.id }); return true; }, t("سُحب الطلب", "Withdrawn"));
    if (ok) l.reload();
  }
  const chips = [["all", t("الكل", "All")], ["pending", t("قيد المعالجة", "In progress")], ["leave", t("إجازات", "Leave")], ["letter", t("خطابات", "Letters")],
    ["advance", t("سلف", "Advances")], ["data_change", t("تحديث بيانات", "Data")], ["other", t("أخرى", "Other")]];
  return (
    <div className="me-stack">
      <div className="me-page-h"><h1>{t("الطلبات والخطابات", "Requests & letters")}</h1></div>
      <div className="me-quick sm">
        <a href="#/me/requests/new/letter"><Icon name="quote" /><span>{t("خطاب / شهادة", "Letter")}</span></a>
        <a href="#/me/leave?new=1"><Icon name="page" /><span>{t("إجازة", "Leave")}</span></a>
        <a href="#/me/requests/new/advance"><Icon name="wallet" /><span>{t("سلفة", "Advance")}</span></a>
        <a href="#/me/requests/new/other"><Icon name="more" /><span>{t("طلب آخر", "Other")}</span></a>
      </div>
      <div className="me-chips">{chips.map(([k, label]) => <button key={k} className={f === k ? "on" : ""} onClick={() => setF(k)}>{label}</button>)}</div>
      {!l.data ? <Loading /> : rows.length === 0 ? <div className="empty">{t("لا طلبات.", "No requests.")}</div> :
        <ul className="me-list me-cards">{rows.map((r) => (
          <li key={`${r.source}-${r.id}`}>
            <div style={{ minWidth: 0 }}><b>{requestTitle(r, lang)}</b>
              <div className="muted" style={{ fontSize: 12 }}>{r.start_date ? <span className="ltr">{d(r.start_date)} → {d(r.end_date)}</span> : <span className="ltr">{d(r.created_at)}</span>}
                {r.kind === "advance" && r.payload?.amount ? ` · ${money(r.payload.amount, lang)} / ${r.payload.months} ${t("شهر", "months")}` : ""}</div>
              {r.status === "rejected" && r.decision_note && <div className="neg" style={{ fontSize: 12 }}>{r.decision_note}</div>}</div>
            <div className="row" style={{ gap: 6, justifyContent: "flex-end" }}><StatusPill item={r} />
              {r.kind === "letter" && r.payload?.attestation === "chamber" && (() => {
                const ab = attestBadge(byRequest[r.id]);
                return ab ? <Badge kind={ab.tone}>{lang === "en" ? ab.en : ab.ar}</Badge> : <Badge>{t("مصدّق", "Attested")}</Badge>;
              })()}
              {r.kind === "letter" && r.status === "approved" && r.result_id && <a className="btn sm primary" href={`#/me/letters/${r.result_id}`}>{t("عرض الخطاب", "Open letter")}</a>}
              {r.status === "pending" && <button className="btn sm" disabled={busy} onClick={() => cancel(r)}>{t("سحب", "Withdraw")}</button>}</div>
          </li>))}</ul>}
      <p className="muted" style={{ fontSize: 12 }}><a href="#/me/letters">{t("خطاباتي الصادرة ←", "My issued letters →")}</a></p>
    </div>
  );
}

function NewRequest({ kind }) {
  const { t, lang } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [v, setV] = useState({ subtype: kind === "letter" ? "salary" : "", lang: "ar", include_salary: true, addressee: "", attestation: "normal", amount: "", months: "3", reason: "", text: "", note: "" });
  const opts = useData(() => (kind === "letter" ? rpc("my_letter_options").catch(() => null) : Promise.resolve(null)), [kind]);
  const attestOn = Boolean(opts.data?.attest_enabled) && ATTEST_TYPES.includes(v.subtype);
  // 0055: the fields of my file this letter needs that are empty — a warning only, HR completes them before issuing
  const incl = ["salary", "to_whom"].includes(v.subtype) && v.include_salary;
  const gaps = useData(() => (kind === "letter" ? rpc("my_letter_missing", { p_type: v.subtype, p_lang: v.lang, p_include_salary: incl }).catch(() => null) : Promise.resolve(null)),
    [kind, v.subtype, v.lang, incl]);
  const set = (k) => (e) => setV({ ...v, [k]: e.target.type === "checkbox" ? e.target.checked : e.target.value });
  const titles = { letter: t("طلب خطاب أو شهادة", "Letter request"), advance: t("طلب سلفة", "Advance request"), other: t("طلب آخر", "Other request") };
  async function submit(e) {
    e.preventDefault();
    const out = [];
    let payload = {}, subtype = null;
    if (kind === "letter") { subtype = v.subtype; payload = { lang: v.lang, include_salary: ["salary", "to_whom"].includes(v.subtype) && v.include_salary, addressee: v.addressee || null,
      attestation: attestOn ? v.attestation : "normal" }; }
    else if (kind === "advance") {
      if (!(Number(v.amount) > 0)) out.push({ key: "amount", msg: t("أدخل مبلغ السلفة", "Enter the amount") });
      if (!(Number(v.months) >= 1)) out.push({ key: "months", msg: t("أدخل عدد أشهر السداد", "Enter the months") });
      payload = { amount: Number(v.amount), months: Number(v.months), reason: v.reason || null };
    } else {
      if (!v.subtype.trim()) out.push({ key: "subtype", msg: t("اختر التصنيف", "Choose a category") });
      if (!v.text.trim()) out.push({ key: "text", msg: t("اكتب تفاصيل الطلب", "Describe what you need") });
      subtype = v.subtype; payload = { text: v.text };
    }
    if (!iss.check(out)) return;
    if (await act(async () => { await rpc("my_request_create", { p_kind: kind, p_subtype: subtype, p_payload: payload, p_note: v.note || null }); return true; },
      t("أُرسل الطلب", "Request sent"))) go("/me/requests");
  }
  const inst = Number(v.amount) > 0 && Number(v.months) > 0 ? Number(v.amount) / Number(v.months) : 0;
  return (
    <div className="me-stack">
      <Back to="/me/requests" />
      <div className="me-page-h"><h1>{titles[kind] || titles.other}</h1></div>
      <Card>
        <form onSubmit={submit} noValidate className="grid" style={{ gap: 12 }}>
          <Issues issues={iss.issues} />
          {kind === "letter" && <>
            <Field label={t("نوع الخطاب", "Letter type")}><div className="me-choice">{Object.entries(LETTER_TYPES).map(([k, l]) => (
              <label key={k} className={v.subtype === k ? "on" : ""}><input type="radio" name="lt" checked={v.subtype === k} onChange={() => setV({ ...v, subtype: k })} />{t(...l)}
                {k === "experience" && <small className="muted">{t("لمن انتهت خدمته", "after leaving")}</small>}</label>))}</div></Field>
            {["salary", "to_whom"].includes(v.subtype) && <label className="row"><input type="checkbox" style={{ width: "auto" }} checked={v.include_salary} onChange={set("include_salary")} />{t("يتضمن مبلغ الراتب", "State the salary amount")}</label>}
            {attestOn && <Field label={t("نوع الخطاب من حيث التصديق", "Attestation")}><div className="me-choice">{Object.entries(ATTESTATION_KINDS).map(([k, l]) => (
              <label key={k} className={v.attestation === k ? "on" : ""}><input type="radio" name="att" checked={v.attestation === k} onChange={() => setV({ ...v, attestation: k })} />
                <span>{t(...l)}<small className="muted" style={{ display: "block", fontWeight: 400 }}>{k === "normal"
                  ? t("يصدر بالتوقيع والختم الإلكتروني وتنزّله فوراً بعد الاعتماد.", "Issued with the e-signature and stamp; download it right after approval.")
                  : t("بعد الاعتماد ترسله الموارد البشرية للغرفة التجارية، وتتابع حالته هنا وتنزّل النسخة المصدّقة.", "After approval HR sends it to the chamber; follow it here and download the attested copy.")}</small></span></label>))}</div></Field>}
            {attestOn && v.attestation === "chamber" && (opts.data.attest_instructions || opts.data.attest_expected_days) && <div className="me-hint">
              {(lang === "en" ? opts.data.attest_instructions_en || opts.data.attest_instructions : opts.data.attest_instructions) && <div style={{ whiteSpace: "pre-wrap" }}>{lang === "en" ? opts.data.attest_instructions_en || opts.data.attest_instructions : opts.data.attest_instructions}</div>}
              {opts.data.attest_expected_days && <div>{t(`المدة المتوقعة للتصديق: نحو ${opts.data.attest_expected_days} يوم.`, `Attestation usually takes about ${opts.data.attest_expected_days} days.`)}</div>}</div>}
            <Field label={t("لغة الخطاب", "Language")}><Select value={v.lang} onChange={(x) => setV({ ...v, lang: x })} options={[{ id: "ar", label: "العربية" }, { id: "en", label: "English" }]} /></Field>
            {Array.isArray(gaps.data) && gaps.data.length > 0 && <div className="alert warn" role="status">
              {t(`بعض بياناتك ناقصة (${missingLabels(gaps.data, "ar")}) — الموارد البشرية ستكملها قبل إصدار الخطاب.`,
                 `Some of your details are missing (${missingLabels(gaps.data, "en")}) — HR will complete them before the letter is issued.`)}</div>}
            <Field label={t("الجهة الموجّه إليها (اختياري)", "Addressed to (optional)")} hint={t("مثال: سفارة …، بنك …", "e.g. Embassy of …, … Bank")}><input value={v.addressee} onChange={set("addressee")} /></Field>
          </>}
          {kind === "advance" && <>
            <div className="me-2col">
              <Field label={t("المبلغ (ر.س)", "Amount (SAR)")} invalid={iss.has("amount")}><input type="number" inputMode="decimal" min="0" value={v.amount} onChange={set("amount")} dir="ltr" /></Field>
              <Field label={t("السداد على (أشهر)", "Repay over (months)")} invalid={iss.has("months")}><input type="number" inputMode="numeric" min="1" value={v.months} onChange={set("months")} dir="ltr" /></Field>
            </div>
            {inst > 0 && <div className="me-hint">{t("القسط الشهري التقريبي:", "Approx. monthly installment:")} <b className="ltr">{inst.toFixed(2)}</b></div>}
            <Field label={t("السبب", "Reason")}><textarea rows={2} value={v.reason} onChange={set("reason")} /></Field>
            <p className="muted" style={{ fontSize: 12 }}>{t("يعتمدها مديرك المباشر ثم المالية، وتُخصم الأقساط من الراتب بعد صرفها.", "Your manager then finance approve it; installments are deducted from payroll after payment.")}</p>
          </>}
          {kind === "other" && <>
            <Field label={t("التصنيف", "Category")} invalid={iss.has("subtype")}>
              <Select value={v.subtype} onChange={(x) => setV({ ...v, subtype: x })} placeholder={t("اختر…", "Choose…")}
                options={[["شؤون الموظفين", "HR"], ["تقنية", "IT"], ["خدمات إدارية", "Admin services"], ["سكن ونقل", "Housing & transport"], ["أخرى", "Other"]].map(([ar, en]) => ({ id: ar, label: t(ar, en) }))} /></Field>
            <Field label={t("التفاصيل", "Details")} invalid={iss.has("text")}><textarea rows={4} value={v.text} onChange={set("text")} /></Field>
          </>}
          <Field label={t("ملاحظة", "Note")}><input value={v.note} onChange={set("note")} /></Field>
          <div className="row" style={{ justifyContent: "flex-end" }}><button className="btn primary" disabled={busy}>{t("إرسال الطلب", "Send request")}</button></div>
        </form>
      </Card>
    </div>
  );
}

function Letters() {
  const { t, lang } = useApp();
  const l = useData(() => rpc("my_letters"), []);
  const [act, busy] = useAction();
  return (
    <div className="me-stack">
      <Back to="/me/requests" />
      <div className="me-page-h"><h1>{t("خطاباتي", "My letters")}</h1><a className="btn primary" href="#/me/requests/new/letter">{t("+ طلب خطاب", "+ Request a letter")}</a></div>
      {!l.data ? <Loading /> : l.data.length === 0 ? <div className="empty">{t("لا خطابات صادرة بعد.", "No letters yet.")}</div> :
        <ul className="me-list me-cards">{l.data.map((r) => (
          <li key={r.id}><a href={`#/me/letters/${r.id}`}><div><b>{LETTER_TYPES[r.letter_type]?.[lang === "en" ? 1 : 0]}</b>
            <div className="muted ltr" style={{ fontSize: 12 }}>{r.number} · {d(r.issue_date)}</div>
            {(() => { const n = r.status === "valid" && employeeAttestNote(r); return n && <div className="muted" style={{ fontSize: 12 }}>{lang === "en" ? n.en : n.ar}</div>; })()}</div>
            <div className="row" style={{ gap: 6, justifyContent: "flex-end", flexWrap: "wrap" }}>
              {(() => { const ab = r.status === "valid" && attestBadge(r); return ab && <Badge kind={ab.tone}>{lang === "en" ? ab.en : ab.ar}</Badge>; })()}
              <Badge kind={r.status === "valid" ? "ok" : "bad"}>{r.status === "valid" ? t("ساري", "Valid") : t("ملغى", "Revoked")}</Badge>
              {r.has_attested_file && <button className="btn sm primary" disabled={busy} onClick={(e) => { e.preventDefault(); act(() => downloadAttested(r.id)); }}>{t("النسخة المصدّقة", "Attested copy")}</button>}
            </div></a></li>))}</ul>}
    </div>
  );
}

function Letter({ id }) {
  const l = useData(() => rpc("letter_document", { p_letter: id }), [id]);
  return <div className="me-stack"><Back to="/me/letters" />{!l.data ? <Loading /> : <LetterView letter={l.data} />}</div>;
}

/* ── advances ─────────────────────────────────────────────────────────── */
const ADV_STATUS = { approved: ["info", "معتمدة — بانتظار الصرف", "Approved — awaiting payment"], active: ["warn", "قيد السداد", "Being repaid"],
  settled: ["ok", "مسددة", "Settled"], cancelled: ["", "ملغاة", "Cancelled"] };
function Advances() {
  const { t, lang } = useApp();
  const l = useData(() => rpc("my_advances"), []);
  return (
    <div className="me-stack">
      <div className="me-page-h"><h1>{t("السلف", "Advances")}</h1><a className="btn primary" href="#/me/requests/new/advance">{t("+ طلب سلفة", "+ Request an advance")}</a></div>
      {!l.data ? <Loading /> : l.data.length === 0 ? <div className="empty">{t("لا سلف.", "No advances.")}</div> :
        <ul className="me-list me-cards">{l.data.map((a) => {
          const s = ADV_STATUS[a.status] || ["", a.status, a.status];
          const pct = Number(a.amount) > 0 ? Math.min(100, Math.round((Number(a.recovered) / Number(a.amount)) * 100)) : 0;
          return <li key={a.id} className="col"><div className="row" style={{ justifyContent: "space-between", width: "100%" }}>
            <b>{money(a.amount, lang)}</b><Badge kind={s[0]}>{lang === "en" ? s[2] : s[1]}</Badge></div>
            <div className="muted" style={{ fontSize: 12 }}>{t(`${a.months} أقساط × ${Number(a.installment).toFixed(2)}`, `${a.months} × ${Number(a.installment).toFixed(2)}`)}{a.start_period ? ` · ${t("من", "from")} ${periodLabel(a.start_period, lang)}` : ""}</div>
            <div className="me-bar"><span style={{ width: `${pct}%` }} /></div>
            <div className="muted" style={{ fontSize: 12 }}>{t(`المسدد ${money(a.recovered, lang)} · المتبقي ${money(a.remaining, lang)}`, `Repaid ${money(a.recovered, lang)} · left ${money(a.remaining, lang)}`)}</div></li>;
        })}</ul>}
    </div>
  );
}

function Announcements() {
  const { t } = useApp();
  const l = useData(() => rpc("my_announcements"), []);
  return (
    <div className="me-stack">
      <div className="me-page-h"><h1>{t("الإعلانات", "Announcements")}</h1></div>
      {!l.data ? <Loading /> : l.data.length === 0 ? <div className="empty">{t("لا إعلانات.", "No announcements.")}</div> :
        l.data.map((a) => <Card key={a.id} title={a.title} action={a.pinned && <Badge kind="info">{t("مثبّت", "Pinned")}</Badge>}>
          <div className="muted ltr" style={{ fontSize: 12 }}>{d(a.publish_on)}</div>{a.body && <p style={{ whiteSpace: "pre-wrap" }}>{a.body}</p>}</Card>)}
    </div>
  );
}

/* ── attendance (view only on the web; 0046 RPCs, feature-detected) ──── */
const ATT_STATUS = { present: ["ok", "حاضر", "Present"], late: ["warn", "متأخر", "Late"], absent: ["bad", "غائب", "Absent"], early_leave: ["warn", "خروج مبكر", "Left early"],
  incomplete: ["warn", "بصمة ناقصة", "Incomplete"], on_leave: ["info", "إجازة", "On leave"], holiday: ["", "عطلة", "Holiday"], weekend: ["", "راحة", "Day off"],
  excused: ["info", "معذور", "Excused"], not_started: ["", "—", "—"] };
function monthRange(m) { const [y, mo] = m.split("-").map(Number); const last = new Date(Date.UTC(y, mo, 0)).getUTCDate(); return [`${m}-01`, `${m}-${String(last).padStart(2, "0")}`]; }
function Attendance() {
  const { t, lang } = useApp();
  const [month, setMonth] = useState(today().slice(0, 7));
  const data = useData(async () => {
    const [from, to0] = monthRange(month);
    const to = to0 > today() ? today() : to0;
    try {
      const [rows, sum] = await Promise.all([to >= from ? rpc("my_attendance", { p_from: from, p_to: to }) : [], rpc("my_attendance_summary", { p_month: month })]);
      return { available: true, rows: attendanceRows(rows).reverse(), summary: (sum || [])[0] || null };
    } catch (e) {
      if (isMissingFunction(e)) return { available: false };
      throw e;
    }
  }, [month]);
  const x = data.data;
  const min = (n) => (n == null ? "—" : `${Math.floor(n / 60)}:${String(n % 60).padStart(2, "0")}`);
  return (
    <div className="me-stack">
      <div className="me-page-h"><h1>{t("حضوري", "My attendance")}</h1><input type="month" value={month} max={today().slice(0, 7)} onChange={(e) => setMonth(e.target.value || month)} style={{ width: "auto" }} /></div>
      {!isNativeApp() && <p className="muted" style={{ fontSize: 12 }}>{t("للاطلاع فقط — تسجيل الحضور والانصراف من تطبيق الجوال.", "View only — check in and out from the mobile app.")}</p>}
      {!x ? <Loading /> : !x.available ? <div className="empty">{t("الحضور غير مفعّل في هذه الشركة بعد.", "Attendance is not set up for this company yet.")}</div> : <>
        {x.summary && <div className="me-kpis">
          <div className="me-kpi"><span className="l">{t("أيام الحضور", "Present")}</span><span className="v">{x.summary.present_days}<small> / {x.summary.workdays}</small></span></div>
          <div className="me-kpi"><span className="l">{t("الغياب", "Absent")}</span><span className="v">{x.summary.absent_days}</span></div>
          <div className="me-kpi"><span className="l">{t("دقائق التأخير", "Late minutes")}</span><span className="v">{x.summary.late_minutes}</span><span className="s">{t(`${x.summary.late_days} يوم`, `${x.summary.late_days} days`)}</span></div>
          <div className="me-kpi"><span className="l">{t("العمل الإضافي", "Overtime")}</span><span className="v ltr">{min(x.summary.overtime_minutes)}</span></div>
        </div>}
        <ul className="me-list me-cards">{x.rows.map((r) => { const s = ATT_STATUS[r.status] || ["", r.status || "—", r.status || "—"]; return (
          <li key={r.date}><div><b className="ltr">{d(r.date)}</b>
            <div className="muted ltr" style={{ fontSize: 12 }}>{hhmm(r.first_in)} → {hhmm(r.last_out)}{r.late_minutes ? ` · ${t("تأخير", "late")} ${r.late_minutes}′` : ""}{r.overtime_minutes ? ` · ${t("إضافي", "OT")} ${r.overtime_minutes}′` : ""}</div></div>
            <div className="row" style={{ gap: 6 }}>{r.flagged && <Badge kind="warn">!</Badge>}<Badge kind={s[0]}>{lang === "en" ? s[2] : s[1]}</Badge></div></li>); })}</ul>
      </>}
    </div>
  );
}

/* ── check-in / out — native app only (see docs/EMPLOYEE_PORTAL.md) ───── */
function CheckIn() {
  const { t, lang } = useApp();
  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState(null);       // { ok, text, needsSettings }
  const [dev, setDev] = useState(null);             // device / binding status
  const bridge = nativePunchBridge();
  const client = useMemo(() => createPunchClient({ bridge, request: apiRequest }), [bridge]);
  useEffect(() => { client.status().then(setDev).catch(() => setDev(null)); }, [client]);
  async function punch(type) {
    setBusy(true); setResult(null);
    try {
      const r = await client.punch({ type });
      const at = r?.punched_at ? new Date(r.punched_at).toLocaleTimeString(lang === "en" ? "en-GB" : "ar-SA", { hour: "2-digit", minute: "2-digit", timeZone: "Asia/Riyadh" }) : "";
      const review = r?.status === "flagged" ? t(" — بانتظار مراجعة الموارد البشرية", " — waiting for HR review") : "";
      setResult({ ok: true, text: `${type === "in" ? t("سُجّل الحضور", "Checked in") : t("سُجّل الانصراف", "Checked out")} ${at}${r?.site ? ` · ${r.site}` : ""}${review}` });
      client.status().then(setDev).catch(() => {});
    } catch (e) {
      setResult({ ok: false, text: punchErrorText(e, lang), needsSettings: ["location_denied", "location_precise_denied"].includes(e?.code) });
    } finally { setBusy(false); }
  }
  const boundElsewhere = dev?.bound && !dev.sameDevice;
  return (
    <div className="me-stack">
      <div className="me-page-h"><h1>{t("تسجيل الحضور", "Check in / out")}</h1></div>
      <Card>
        <p className="muted">{t("يُسجَّل الحضور من هذا الجهاز المربوط بحسابك وبموقعك الحالي. يُقرأ الموقع مرة واحدة عند الضغط فقط، ولا يُتتبَّع في الخلفية.",
          "Punches are recorded from this linked device and your current location. The location is read once when you tap — never in the background.")}</p>
        {boundElsewhere && <div className="me-note bad">{punchErrorText({ code: "bound_elsewhere" }, lang)}</div>}
        {dev?.server?.status === "pending" && <div className="me-note">{punchErrorText({ code: "pending_approval" }, lang)}</div>}
        <div className="me-punch">
          <button className="btn primary" disabled={busy} onClick={() => punch("in")}>{busy ? t("جارٍ التسجيل…", "Recording…") : t("تسجيل الحضور", "Check in")}</button>
          <button className="btn" disabled={busy} onClick={() => punch("out")}>{t("تسجيل الانصراف", "Check out")}</button>
        </div>
        {result && <div className={`me-note ${result.ok ? "ok" : "bad"}`} role="status">{result.text}
          {result.needsSettings && bridge?.openSettings && <div><button className="btn sm" onClick={() => bridge.openSettings()}>{t("فتح الإعدادات", "Open Settings")}</button></div>}</div>}
        {dev && <p className="muted" style={{ fontSize: 12, marginTop: 10 }}>
          {dev.bound && dev.sameDevice ? t("هذا الجهاز مربوط بحسابك", "This device is bound to your account") : !dev.bound ? t("سيُربط هذا الجهاز بحسابك عند أول بصمة", "This device will be bound to your account on the first punch") : ""}
          {dev.hardwareBacked ? t(" · مفتاح محمي في عتاد الجهاز", " · hardware-protected key") : ""}</p>}
      </Card>
      <a className="btn" href="#/me/attendance">{t("سجل حضوري", "My attendance history")}</a>
    </div>
  );
}

/* ── my team (managers) ───────────────────────────────────────────────── */
function Team() {
  const { t, lang } = useApp();
  const team = useData(() => rpc("my_team"), []);
  const reqs = useData(() => rpc("my_team_requests"), []);
  const [deciding, setDeciding] = useState(null);
  const pending = (reqs.data || []).filter((r) => r.my_step_id);
  const rest = (reqs.data || []).filter((r) => !r.my_step_id);
  const line = (r) => <div style={{ minWidth: 0 }}><b>{r.employee_name}</b> — {requestTitle(r, lang)}
    <div className="muted" style={{ fontSize: 12 }}>{r.start_date ? <span className="ltr">{d(r.start_date)} → {d(r.end_date)} ({r.days})</span> : <span className="ltr">{d(r.created_at)}</span>}
      {r.kind === "advance" && r.payload?.amount ? ` · ${money(r.payload.amount, lang)} / ${r.payload.months}` : ""}{r.note ? ` · ${r.note}` : ""}</div></div>;
  return (
    <div className="me-stack">
      <div className="me-page-h"><h1>{t("فريقي", "My team")}</h1></div>
      <Card title={t("بانتظار قراري", "Waiting for my decision")}>
        {!reqs.data ? <Loading /> : pending.length === 0 ? <p className="muted">{t("لا شيء بانتظارك.", "Nothing waiting for you.")}</p> :
          <ul className="me-list">{pending.map((r) => <li key={r.id}>{line(r)}<div className="row" style={{ gap: 6 }}>
            <button className="btn sm danger" onClick={() => setDeciding({ r, approve: false })}>{t("رفض", "Reject")}</button>
            <button className="btn sm primary" onClick={() => setDeciding({ r, approve: true })}>{t("موافقة", "Approve")}</button></div></li>)}</ul>}
      </Card>
      <Card title={t("أعضاء الفريق", "Team members")}>
        {!team.data ? <Loading /> : <ul className="me-list">{team.data.map((m) => <li key={m.employee_id}><div><b>{lang === "en" ? m.name_en || m.name_ar : m.name_ar}</b><div className="muted" style={{ fontSize: 12 }}>{m.job_title || ""}</div></div>
          {m.on_leave_today ? <Badge kind="info">{t("في إجازة اليوم", "On leave today")}</Badge> : <span className="muted ltr">{m.code}</span>}</li>)}</ul>}
      </Card>
      {rest.length > 0 && <Card title={t("طلبات الفريق الأخيرة", "Recent team requests")}><ul className="me-list">{rest.map((r) => <li key={r.id}>{line(r)}<StatusPill item={r} /></li>)}</ul></Card>}
      {deciding && <DecideTeam d={deciding} onClose={() => setDeciding(null)} onDone={() => { setDeciding(null); reqs.reload(); }} />}
    </div>
  );
}

function DecideTeam({ d: dc, onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [note, setNote] = useState("");
  async function submit(e) {
    e.preventDefault();
    if (!iss.check([!dc.approve && !note.trim() && { key: "note", msg: t("اكتب سبب الرفض — يظهر للموظف", "Give the reason — the employee sees it") }])) return;
    if (await act(async () => { await rpc("decide_approval_step", { p_step: dc.r.my_step_id, p_approve: dc.approve, p_note: note || null }); return true; },
      dc.approve ? t("تمت الموافقة", "Approved") : t("تم الرفض", "Rejected"))) onDone();
  }
  return (
    <Modal title={dc.approve ? t("موافقة", "Approve") : t("رفض", "Reject")} onClose={onClose}
      footer={<><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button><button className={`btn ${dc.approve ? "primary" : "danger"}`} form="td" disabled={busy}>{dc.approve ? t("موافقة", "Approve") : t("رفض", "Reject")}</button></>}>
      <form id="td" onSubmit={submit} noValidate><Issues issues={iss.issues} /><p><b>{dc.r.employee_name}</b> — {requestTitle(dc.r)}</p>
        <Field label={dc.approve ? t("ملاحظة (اختياري)", "Note (optional)") : t("سبب الرفض", "Reason")} required={!dc.approve} invalid={iss.has("note")}><textarea rows={3} value={note} onChange={(e) => setNote(e.target.value)} /></Field></form>
    </Modal>
  );
}

/* ── more ─────────────────────────────────────────────────────────────── */
function More({ services, native, home }) {
  const { t } = useApp();
  const items = [
    ["/me/profile", "people", t("ملفي", "My profile"), true],
    ["/me/leave", "page", t("إجازاتي", "My leave"), svcOn(services, "leave")],
    ["/me/payslips", "payroll", t("رواتبي", "My payslips"), svcOn(services, "payslips")],
    ["/me/requests", "quote", t("الطلبات والخطابات", "Requests & letters"), true],
    ["/me/letters", "invoice", t("خطاباتي", "My letters"), svcOn(services, "letters")],
    ["/me/advances", "wallet", t("السلف", "Advances"), svcOn(services, "advances")],
    ["/me/announcements", "chart", t("الإعلانات", "Announcements"), svcOn(services, "announcements")],
    ["/me/attendance", "clock", t("حضوري", "My attendance"), svcOn(services, "attendance")],
    ["/me/checkin", "clock", t("تسجيل الحضور", "Check in / out"), native && svcOn(services, "attendance")],
    ["/me/team", "people", t("فريقي", "My team"), Boolean(home?.is_manager)],
    ["/me/account", "gear", t("حسابي والأمان", "Account & security"), true],
  ].filter((x) => x[3]);
  return (
    <div className="me-stack">
      <div className="me-page-h"><h1>{t("المزيد", "More")}</h1></div>
      <ul className="me-list me-menu">{items.map(([p, icon, label]) => <li key={p}><a href={`#${p}`}><Icon name={icon} /><span>{label}</span><span className="grow" />‹</a></li>)}</ul>
    </div>
  );
}
