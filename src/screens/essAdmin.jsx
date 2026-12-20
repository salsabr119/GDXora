// HR side of the employee portal: «طلبات الموظفين» (inbox of every portal request and leave),
// «بوابة الموظف» (accounts: activate / suspend / bulk, announcements, settings, letter texts, issued letters)
// and the portal box on the employee record. Rules: 0048_employee_portal.sql; activation: api/_portal.js (via /api/invite).
import { useMemo, useState } from "react";
import { supabase, rpc, run, api } from "../supabase.js";
import { Resource } from "../crud.jsx";
import { useApp, useData, useAction, useIssues, Issues, PageHead, Panel, Table, Badge, Modal, Field, Tabs, Select, confirmDialog, Money } from "../ui.jsx";
import { useBranches } from "../branches.jsx";
import { fmtDate, fmtDateTime, today } from "../lib/format.js";
import {
  ACCOUNT_STATUS, DATA_FIELDS, LETTER_TYPES, LEAVE_TYPES, REQUEST_KINDS, DEFAULT_LETTER_TEMPLATES, LETTER_PLACEHOLDERS,
  requestTitle, requestStatus, unknownPlaceholders, fillLetter, letterValues,
  ATTEST_STATUS, attestBadge, attestActions, daysSince, checkSealFile, checkAttestedFile,
  portalActivationBlock, attestNextStep, SERVICE_LABELS, SERVICE_OFF_EFFECT, pendingForTurnedOff, servicesTurnedOff,
  missingLetterFields, missingLabels,
} from "../lib/ess.js";
import { fileToSeal, fileToDataUrl } from "../lib/letterhead.js";
import { LetterView, LetterPreview } from "./essDocuments.jsx";
import { PortalPreviewModal } from "./portalPreview.jsx";

const tabFromHash = (def) => (/[?&]tab=([a-z_]+)/.exec(window.location.hash)?.[1] || def);

export function AccountBadge({ status }) {
  const { t } = useApp();
  const s = ACCOUNT_STATUS[status || "inactive"] || ACCOUNT_STATUS.inactive;
  return <Badge kind={s[0]}>{t(s[1], s[2])}</Badge>;
}

/** activate a list of employees through the server; reports per-employee problems */
async function activate(ids, t) {
  const r = await api("/api/invite", { action: "portal_activate", employee_ids: ids });
  const bad = (r.results || []).filter((x) => !x.ok);
  const ok = (r.results || []).length - bad.length;
  const why = (e) => (e === "no_email" ? t("لا يوجد بريد إلكتروني في بطاقة الموظف", "no e-mail on the employee record") : e);
  return { ok, bad: bad.map((b) => ({ id: b.id, msg: why(b.error) })) };
}

/* ── the portal box on the employee record ────────────────────────────── */
export function PortalAccountBox({ employee }) {
  const { t, can, notify } = useApp();
  const [act, busy] = useAction();
  const a = useData(() => run(supabase.from("employee_portal_accounts").select("*").eq("employee_id", employee.id).maybeSingle()), [employee.id]);
  const [mail, setMail] = useState(null);
  const [preview, setPreview] = useState(false);
  if (!a.data) return null;
  const acc = a.data;
  const manage = can("hr.portal");
  async function onActivate() {
    if (!employee.email) { notify(t("أضف بريداً إلكترونياً (عمل أو شخصي) للموظف واحفظ البطاقة أولاً\nالبريد هو اسم دخول الموظف للبوابة.", "Add an e-mail (work or personal) to the employee and save first — it is the portal login."), "bad"); return; }
    if (!await confirmDialog(t(`تفعيل حساب البوابة؟\nسيُرسل النظام رسالة دعوة بالبريد الإلكتروني إلى ${employee.email} فيها رابط لتعيين كلمة المرور والدخول.`,
                               `Activate the portal account?\nAn invitation e-mail is sent to ${employee.email} with a link to set a password and sign in.`))) return;
    await act(async () => {
      const r = await activate([employee.id], t);
      if (r.bad.length) throw new Error(r.bad[0].msg);
      a.reload(); return true;
    }, t("فُعّل الحساب وأُرسلت الدعوة", "Activated — invitation sent"));
  }
  async function setStatus(st) {
    const msg = st === "suspended" ? t("إيقاف حساب البوابة؟ لن يستطيع الموظف الدخول حتى يُعاد تفعيله.", "Suspend the portal account?") : t("إعادة تفعيل حساب البوابة؟", "Reactivate the portal account?");
    if (!await confirmDialog({ message: msg, danger: st === "suspended" })) return;
    if (await act(async () => { await rpc("portal_set_account_status", { p_employee: employee.id, p_status: st, p_reason: null }); return true; }, t("تم", "Done"))) a.reload();
  }
  return (
    <Panel title={<span className="row" style={{ gap: 8 }}>{t("حساب بوابة الموظف", "Employee portal account")} <AccountBadge status={acc.status} /></span>}
      actions={<span className="row" style={{ gap: 6 }}>
        <button className="btn sm" onClick={() => setPreview(true)} title={t("عرض للقراءة فقط لما سيراه الموظف في البوابة — يعمل قبل التفعيل", "A read-only view of what the employee sees in the portal — works before activation")}>{t("معاينة كموظف", "Preview as employee")}</button>
        {manage && <>
        {acc.status === "inactive" && <button className="btn sm primary" disabled={busy || !employee.email} onClick={onActivate}
          title={employee.email ? t("يرسل دعوة بالبريد الإلكتروني", "E-mails an invitation") : t("لا يمكن التفعيل: لا يوجد بريد إلكتروني", "Cannot activate: no e-mail")}>{t("تفعيل وإرسال دعوة", "Activate & send invitation")}</button>}
        {acc.status === "inactive" && !employee.email && <span className="neg" style={{ fontSize: 12 }}>{t("أضف بريداً إلكترونياً للموظف أولاً — هو اسم الدخول ويستقبل الدعوة", "Add an e-mail first — it is the login and receives the invitation")}</span>}
        {acc.status === "active" && <button className="btn sm danger" disabled={busy} onClick={() => setStatus("suspended")}>{t("إيقاف الحساب", "Suspend")}</button>}
        {acc.status === "suspended" && <button className="btn sm" disabled={busy} onClick={() => setStatus("active")}>{t("إعادة التفعيل", "Reactivate")}</button>}
        {acc.user_id && acc.status !== "inactive" && <button className="btn sm" disabled={busy} onClick={() => setMail(employee.email || "")}>{t("تغيير البريد", "Change e-mail")}</button>}
        </>}
      </span>}>
      <div className="muted" style={{ fontSize: 13 }}>
        {acc.status === "inactive" && t("لم يُفعّل بعد — بعد التفعيل يدخل الموظف بالبريد المسجل ويرى بياناته فقط.", "Not activated — once active the employee signs in with the e-mail on record and sees only their own data.")}
        {acc.status === "active" && <>{t("مفعّل منذ", "Active since")} {fmtDateTime(acc.activated_at)}{acc.last_seen_at && <> · {t("آخر دخول للبوابة", "Last visit")} {fmtDateTime(acc.last_seen_at)}</>}</>}
        {acc.status === "suspended" && <>{t("موقوف منذ", "Suspended since")} {fmtDateTime(acc.deactivated_at)}{acc.deactivation_reason === "terminated" ? ` — ${t("انتهاء الخدمة", "service ended")}` : acc.deactivation_reason ? ` — ${acc.deactivation_reason}` : ""}</>}
      </div>
      {mail !== null && <ChangeEmail employeeId={employee.id} value={mail} onClose={() => setMail(null)} onDone={() => { setMail(null); a.reload(); }} />}
      {preview && <PortalPreviewModal employeeId={employee.id} onClose={() => setPreview(false)} />}
    </Panel>
  );
}

function ChangeEmail({ employeeId, value, onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [v, setV] = useState(value);
  async function submit(e) {
    e.preventDefault();
    if (!iss.check([!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(v.trim()) && { key: "email", msg: t("أدخل بريداً صحيحاً", "Enter a valid e-mail") }])) return;
    if (await act(async () => { await api("/api/invite", { action: "portal_email", employee_id: employeeId, email: v.trim() }); return true; }, t("تغيّر بريد الدخول", "Login e-mail changed"))) onDone();
  }
  return (
    <Modal title={t("تغيير بريد الدخول للبوابة", "Change the portal login e-mail")} onClose={onClose}
      footer={<><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="chm" disabled={busy}>{t("حفظ", "Save")}</button></>}>
      <form id="chm" onSubmit={submit} noValidate><Issues issues={iss.issues} />
        <p className="muted">{t("البريد هو اسم دخول الموظف؛ يتغير في الدخول وفي بطاقة الموظف معاً.", "The e-mail is the employee's login; it changes in the login and on the employee record together.")}</p>
        <Field label={t("البريد الجديد", "New e-mail")} invalid={iss.has("email")}><input value={v} onChange={(e) => setV(e.target.value)} dir="ltr" type="email" /></Field></form>
    </Modal>
  );
}

/* ── inbox ────────────────────────────────────────────────────────────── */
export function EssInbox() {
  const { t, lang, can } = useApp();
  const br = useBranches();
  const [status, setStatus] = useState(() => (/[?&]status=([a-z]+)/.exec(window.location.hash)?.[1]) || "pending");
  const [kind, setKind] = useState("");
  const [branch, setBranch] = useState(null);
  const l = useData(() => rpc("ess_inbox", { p_status: status || null, p_kind: kind || null, p_branch: branch || null }), [status, kind, branch]);
  const openId = /[?&](open|leave)=([0-9a-f-]{36})/.exec(window.location.hash)?.[2];
  const [open, setOpen] = useState(null);
  const shown = open || (openId && (l.data || []).find((r) => r.id === openId)) || null;
  return (
    <>
      <PageHead title={t("طلبات الموظفين", "Employee requests")}
        sub={t("كل طلبات بوابة الموظف: الإجازات والخطابات وتحديث البيانات والسلف والطلبات الأخرى. القرار عبر مسار الاعتماد.", "Every portal request: leave, letters, data updates, advances and others. Decisions go through the approval workflow.")} />
      <div className="row" style={{ gap: 8, marginBottom: 10 }}>
        <Select value={status} onChange={(x) => setStatus(x || "")} placeholder={t("كل الحالات", "All statuses")}
          options={[["pending", t("قيد المعالجة", "Pending")], ["approved", t("معتمد", "Approved")], ["rejected", t("مرفوض", "Rejected")], ["cancelled", t("مسحوب", "Withdrawn")]].map(([id, label]) => ({ id, label }))} />
        <Select value={kind} onChange={(x) => setKind(x || "")} placeholder={t("كل الأنواع", "All types")}
          options={Object.entries(REQUEST_KINDS).map(([id, label]) => ({ id, label: t(...label) }))} />
        {br.multi && <Select value={branch} onChange={setBranch} placeholder={t("كل الفروع", "All branches")} options={br.list.map((b) => ({ id: b.id, label: br.name(b.id) }))} />}
      </div>
      <Panel pad={false}>
        <Table rows={l.data} loading={l.loading} onRow={(r) => setOpen(r)} exportName="employee-requests"
          empty={{ title: t("لا طلبات", "No requests"), hint: t("تظهر هنا طلبات الموظفين من البوابة.", "Requests from the portal appear here.") }}
          columns={[
            { key: "employee_name", label: t("الموظف", "Employee"), primary: true, render: (r) => <>{r.employee_name}<div className="muted mono" style={{ fontSize: 12 }}>{r.employee_code}</div></> },
            { key: "kind", label: t("الطلب", "Request"), secondary: true, render: (r) => requestTitle(r, lang) },
            { key: "detail", label: t("التفاصيل", "Details"), render: (r) => r.start_date ? <span className="ltr">{fmtDate(r.start_date)} → {fmtDate(r.end_date)} ({r.days})</span>
                : r.kind === "advance" ? <><Money v={r.payload?.amount} /> / {r.payload?.months}</> : r.kind === "letter" ? (r.payload?.lang === "en" ? "English" : "عربي") + (r.payload?.include_salary ? t(" · بالراتب", " · with salary") : "") : (r.payload?.text || "").slice(0, 60) },
            { key: "created_at", label: t("التاريخ", "Date"), render: (r) => fmtDateTime(r.created_at) },
            ...(br.multi ? [{ key: "branch_id", label: t("الفرع", "Branch"), render: (r) => br.name(r.branch_id) }] : []),
            { key: "status", label: t("الحالة", "Status"), badge: true, render: (r) => { const s = requestStatus(r); return <span className="row" style={{ gap: 4 }}><Badge kind={s.tone}>{t(s.ar, s.en)}</Badge>{r.my_step_id && <Badge kind="info">{t("بانتظارك", "For you")}</Badge>}</span>; } },
          ]} />
      </Panel>
      {shown && <RequestModal r={shown} onClose={() => setOpen(null)} onDone={() => { setOpen(null); l.reload(); window.dispatchEvent(new Event("gdx-approvals")); }} canPay={can("payroll.manage")} />}
    </>
  );
}

function RequestModal({ r, onClose, onDone, canPay }) {
  const { t, lang } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [note, setNote] = useState("");
  const [letter, setLetter] = useState(null);
  const [pay, setPay] = useState(null);
  const [draft, setDraft] = useState(null);           // the letter this approval issues (0053)
  const fields = Object.entries(r.payload || {}).filter(([k]) => k !== "installment" || r.kind === "advance");
  async function previewLetter() {
    const x = await act(() => rpc("ess_request_letter_preview", { p_request: r.id }));
    if (x) setDraft(x);
  }
  async function decide(approve) {
    if (!iss.check([!approve && !note.trim() && { key: "note", msg: t("اكتب سبب الرفض — يظهر للموظف", "Give the reason — the employee sees it") }])) return;
    if (await act(async () => { await rpc("decide_approval_step", { p_step: r.my_step_id, p_approve: approve, p_note: note || null }); return true; },
      approve ? t("تم الاعتماد", "Approved") : t("تم الرفض", "Rejected"))) onDone();
  }
  async function openLetter() { const x = await act(() => rpc("letter_document", { p_letter: r.result_id })); if (x) setLetter(x); }
  async function revoke() {
    const reason = window.prompt(t("سبب إلغاء الخطاب:", "Reason for revoking:"));
    if (!reason) return;
    if (await act(async () => { await rpc("revoke_letter", { p_letter: r.result_id, p_reason: reason }); return true; }, t("أُلغي الخطاب — صفحة التحقق تُظهره ملغى", "Letter revoked"))) onDone();
  }
  async function recordPay(e) {
    e.preventDefault();
    if (await act(async () => { await rpc("record_advance", { p_advance: r.result_id, p_paid_on: pay.paid_on, p_start_period: pay.start_period || null }); return true; },
      t("سُجّل صرف السلفة\nتُخصم الأقساط بزر «خصم أقساط السلف» في مسيّر الرواتب.", "Advance payment recorded"))) onDone();
  }
  const valueOf = (k, v) => (k === "leave_type" ? t(...(LEAVE_TYPES[v] || [v, v])) : k === "include_salary" ? (v ? t("نعم", "Yes") : t("لا", "No")) : k === "lang" ? (v === "en" ? "English" : "العربية") : String(v ?? "—"));
  const s = requestStatus(r);
  if (letter) return <Modal wide title={letter.number} onClose={() => setLetter(null)}><LetterView letter={letter} audience="admin" /></Modal>;
  const missing = draft ? missingLetterFields(draft) : [];
  const blocked = missing.length > 0;
  const blockedTip = t(`لا يمكن الإصدار — بيانات ناقصة: ${missingLabels(missing, "ar")}`, `Cannot issue — missing: ${missingLabels(missing, "en")}`);
  if (draft) return (
    <Modal wide title={`${t("معاينة الخطاب قبل الإصدار", "Letter preview before issuing")} — ${r.employee_name}`} onClose={() => setDraft(null)}
      footer={<><button className="btn" onClick={() => setDraft(null)}>{t("رجوع", "Back")}</button><span style={{ flex: 1 }} />
        <button className="btn primary" disabled={busy || (draft.final_step && blocked)} title={draft.final_step && blocked ? blockedTip : undefined}
          onClick={() => decide(true)}>{draft.final_step ? t("اعتماد وإصدار", "Approve & issue") : t("اعتماد", "Approve")}</button></>}>
      <p className="muted" style={{ marginTop: 0 }}>{draft.final_step
        ? t("هذه آخر خطوة اعتماد: عند «اعتماد وإصدار» يصدر الخطاب كما يظهر هنا، برقم ورمز تحقق جديدين.", "This is the last approval step: «Approve & issue» issues the letter exactly as shown, with a new number and verification code.")
        : t("بعد اعتمادك ينتقل الطلب للخطوة التالية، ويصدر الخطاب بهذه البيانات عند آخر اعتماد.", "After your approval the request moves on; the letter is issued with these details at the last approval.")}
        {blocked && (draft.final_step
          ? <> {t("لن يُعتمد الطلب حتى تُكمل الموارد البشرية البيانات الناقصة.", "The request cannot be approved until HR completes the missing data.")}</>
          : <> {t("يمكنك الاعتماد، لكن آخر اعتماد لن يتم قبل إكمال البيانات الناقصة.", "You may approve; the last approval cannot go through until the missing data is completed.")}</>)}</p>
      <LetterPreview letter={draft} />
    </Modal>);
  return (
    <Modal wide title={`${requestTitle(r, lang)} — ${r.employee_name}`} onClose={onClose}
      footer={<>
        {r.kind === "letter" && r.status === "approved" && r.result_id && <><button className="btn" disabled={busy} onClick={openLetter}>{t("عرض الخطاب", "Open letter")}</button>
          <button className="btn danger" disabled={busy} onClick={revoke}>{t("إلغاء الخطاب", "Revoke")}</button></>}
        {r.kind === "advance" && r.status === "approved" && r.result_id && canPay && <button className="btn" onClick={() => setPay({ paid_on: today(), start_period: "" })}>{t("تسجيل صرف السلفة", "Record payment")}</button>}
        <span style={{ flex: 1 }} />
        {r.my_step_id && <><button className="btn danger" disabled={busy} onClick={() => decide(false)}>{t("رفض", "Reject")}</button>
          {r.kind === "letter" ? <button className="btn primary" disabled={busy} onClick={previewLetter}>{t("معاينة الخطاب ثم الاعتماد", "Preview the letter, then approve")}</button>
            : <button className="btn primary" disabled={busy} onClick={() => decide(true)}>{t("اعتماد", "Approve")}</button>}</>}
      </>}>
      <p className="row" style={{ gap: 8 }}><Badge kind={s.tone}>{t(s.ar, s.en)}</Badge><span className="muted">{fmtDateTime(r.created_at)}</span></p>
      <Issues issues={iss.issues} />
      <dl className="me-kv">
        <div><dt>{t("الموظف", "Employee")}</dt><dd>{r.employee_name} <span className="mono muted">{r.employee_code}</span></dd></div>
        {r.start_date && <div><dt>{t("الفترة", "Period")}</dt><dd className="ltr">{fmtDate(r.start_date)} → {fmtDate(r.end_date)} ({r.days})</dd></div>}
        {fields.map(([k, v]) => <div key={k}><dt>{DATA_FIELDS[k] ? t(...DATA_FIELDS[k]) : k}</dt><dd className={k === "iban" ? "ltr" : ""}>{valueOf(k, v)}</dd></div>)}
        {r.note && <div><dt>{t("ملاحظة", "Note")}</dt><dd>{r.note}</dd></div>}
        {r.decision_note && <div><dt>{t("سبب القرار", "Decision note")}</dt><dd>{r.decision_note}</dd></div>}
      </dl>
      {r.my_step_id && <Field label={t("ملاحظة / سبب الرفض", "Note / reason")} invalid={iss.has("note")}><textarea rows={2} value={note} onChange={(e) => setNote(e.target.value)} /></Field>}
      {r.status === "pending" && !r.my_step_id && <p className="muted">{t("الطلب بانتظار:", "Waiting for:")} {r.step_name_ar || "—"}</p>}
      {pay && <form onSubmit={recordPay} className="row" style={{ gap: 8, marginTop: 10 }}>
        <Field label={t("تاريخ الصرف", "Paid on")}><input type="date" value={pay.paid_on} onChange={(e) => setPay({ ...pay, paid_on: e.target.value })} /></Field>
        <Field label={t("أول شهر خصم", "First deduction month")} hint={t("فارغ = الشهر التالي للصرف", "Empty = the month after payment")}><input type="month" value={pay.start_period} onChange={(e) => setPay({ ...pay, start_period: e.target.value })} /></Field>
        <button className="btn primary" disabled={busy}>{t("تسجيل", "Record")}</button></form>}
    </Modal>
  );
}

/* ── portal administration ────────────────────────────────────────────── */
export function EssPortal() {
  const { t, can } = useApp();
  const [tab, setTab] = useState(() => tabFromHash("accounts"));
  return (
    <>
      <PageHead title={t("بوابة الموظف", "Employee portal")}
        sub={t("حسابات الموظفين على البوابة، الإعلانات، الخدمات المتاحة، ونصوص الخطابات.", "Employee portal accounts, announcements, available services and letter texts.")} />
      <Tabs value={tab} onChange={setTab} tabs={[
        ["accounts", t("الحسابات", "Accounts")], ["announcements", t("الإعلانات", "Announcements")], ["letters", t("الخطابات الصادرة", "Issued letters")],
        ...(can("hr.manage") ? [["seal", t("التوقيع والختم", "Signature & stamp")], ["settings", t("الإعدادات", "Settings")], ["templates", t("نصوص الخطابات", "Letter texts")]] : []),
      ]} />
      <div style={{ marginTop: 12 }}>
        {tab === "accounts" && <Accounts />}
        {tab === "announcements" && <AnnouncementsAdmin />}
        {tab === "letters" && <IssuedLetters />}
        {tab === "seal" && <SignatureStamp />}
        {tab === "settings" && <Settings />}
        {tab === "templates" && <Templates />}
      </div>
    </>
  );
}

function Accounts() {
  const { t, can } = useApp();
  const [act, busy] = useAction();
  const br = useBranches();
  const l = useData(() => run(supabase.from("employees").select("id, code, first_name_ar, last_name_ar, email, status, branch_id, employee_portal_accounts(status, activated_at, last_seen_at)").order("code")), []);
  const [sel, setSel] = useState(new Set());
  const [f, setF] = useState("all");
  const [result, setResult] = useState(null);
  const [preview, setPreview] = useState(null);
  const acc = (r) => (Array.isArray(r.employee_portal_accounts) ? r.employee_portal_accounts[0] : r.employee_portal_accounts) || {};
  const rows = useMemo(() => (l.data || []).filter((r) => f === "all" || (acc(r).status || "inactive") === f), [l.data, f]);
  const counts = useMemo(() => Object.fromEntries(["inactive", "active", "suspended"].map((k) => [k, (l.data || []).filter((r) => (acc(r).status || "inactive") === k).length])), [l.data]);
  // only inactive accounts of current employees WITH an e-mail can be selected (the invitation goes to it)
  const block = (r) => portalActivationBlock(r, acc(r).status);
  const eligible = rows.filter((r) => !block(r));
  const toggle = (id) => { const s = new Set(sel); s.has(id) ? s.delete(id) : s.add(id); setSel(s); };
  async function bulk() {
    const ids = [...sel].filter((id) => eligible.some((r) => r.id === id));
    if (!ids.length) return;
    if (!await confirmDialog(t(`تفعيل ${ids.length} حساب بوابة؟\nسيُرسل النظام رسالة دعوة بالبريد الإلكتروني إلى كل موظف على بريده المسجل، فيها رابط لتعيين كلمة المرور والدخول.`,
                               `Activate ${ids.length} portal accounts?\nAn invitation e-mail is sent to each employee's e-mail on record, with a link to set a password and sign in.`))) return;
    const r = await act(() => activate(ids, t));
    if (r) { setResult(r); setSel(new Set()); l.reload(); }
  }
  const manage = can("hr.portal");
  return (
    <>
      <div className="row" style={{ gap: 8, marginBottom: 10 }}>
        <div className="me-chips">{[["all", t("الكل", "All")], ["inactive", t("غير مفعّل", "Not activated")], ["active", t("مفعّل", "Active")], ["suspended", t("موقوف", "Suspended")]].map(([k, label]) =>
          <button key={k} className={f === k ? "on" : ""} onClick={() => setF(k)}>{label}{k !== "all" ? ` (${counts[k] || 0})` : ""}</button>)}</div>
        <span className="grow" />
        {manage && <button className="btn" onClick={() => setSel(new Set(eligible.map((r) => r.id)))}>{t("تحديد غير المفعّلين", "Select not activated")}</button>}
        {manage && <button className="btn primary" disabled={busy || !sel.size} onClick={bulk} title={t("يرسل دعوة بالبريد الإلكتروني لكل موظف محدد", "E-mails an invitation to each selected employee")}>{t(`تفعيل وإرسال الدعوات (${sel.size})`, `Activate & send invitations (${sel.size})`)}</button>}
      </div>
      {result && <div className={`alert ${result.bad.length ? "warn" : ""}`} style={{ marginBottom: 10 }}>
        {t(`فُعّل ${result.ok} حساب.`, `${result.ok} activated.`)}{result.bad.length > 0 && <ul style={{ margin: "6px 0 0" }}>{result.bad.map((b) => {
          const e = (l.data || []).find((x) => x.id === b.id); return <li key={b.id}>{e ? `${e.code} ${e.first_name_ar} ${e.last_name_ar}` : b.id}: {b.msg}</li>; })}</ul>}</div>}
      <Panel pad={false}>
        <Table rows={rows} loading={l.loading} exportName="portal-accounts" columns={[
          ...(manage ? [{ key: "sel", label: "", render: (r) => (acc(r).status || "inactive") === "inactive" && r.status !== "terminated" &&
            <input type="checkbox" style={{ width: "auto" }} checked={sel.has(r.id)} disabled={!!block(r)} onChange={() => toggle(r.id)} onClick={(e) => e.stopPropagation()}
                   aria-label={t("تحديد", "Select")} title={block(r) === "no_email" ? t("لا يمكن التفعيل: لا يوجد بريد إلكتروني", "Cannot activate: no e-mail") : undefined} /> }] : []),
          { key: "code", label: t("الرقم", "No."), caption: true, render: (r) => <span className="mono">{r.code}</span> },
          { key: "name", label: t("الموظف", "Employee"), primary: true, render: (r) => <>{`${r.first_name_ar} ${r.last_name_ar}`}
            {block(r) === "no_email" && <div className="muted" style={{ fontSize: 12 }}>{t("لا يمكن التفعيل — أضف بريداً إلكترونياً في بطاقة الموظف (هو اسم الدخول ويستقبل الدعوة)", "Cannot activate — add an e-mail on the employee record (it is the login and receives the invitation)")}</div>}</>,
            exportValue: (r) => `${r.first_name_ar} ${r.last_name_ar}` },
          { key: "email", label: t("البريد (اسم الدخول)", "E-mail (login)"), render: (r) => r.email ? <span className="ltr">{r.email}</span> : <span className="neg">{t("لا يوجد بريد", "No e-mail")}</span> },
          ...(br.multi ? [{ key: "branch_id", label: t("الفرع", "Branch"), render: (r) => br.name(r.branch_id) }] : []),
          { key: "last", label: t("آخر دخول", "Last visit"), render: (r) => (acc(r).last_seen_at ? fmtDateTime(acc(r).last_seen_at) : "—") },
          { key: "status", label: t("البوابة", "Portal"), badge: true, render: (r) => <AccountBadge status={acc(r).status} /> },
          { key: "preview", label: "", exportValue: () => "", render: (r) => <button className="btn sm" onClick={(e) => { e.stopPropagation(); setPreview(r.id); }}
            title={t("ما سيراه الموظف في البوابة — للقراءة فقط", "What the employee sees in the portal — read only")}>{t("معاينة كموظف", "Preview as employee")}</button> },
        ]} />
      </Panel>
      {preview && <PortalPreviewModal employeeId={preview} onClose={() => setPreview(null)} />}
      <p className="muted" style={{ fontSize: 12 }}>{t("لكل موظف حساب بوابة يُنشأ تلقائياً غير مفعّل. التفعيل يرسل دعوة إلى بريده ويجعله يرى بياناته فقط. الإيقاف والتفعيل الفردي من بطاقة الموظف.", "Every employee gets an inactive portal account automatically. Activation invites their e-mail; they see only their own data. Suspend / reactivate from the employee record.")}</p>
    </>
  );
}

function AnnouncementsAdmin() {
  const { t } = useApp();
  const br = useBranches();
  return <Resource cfg={{
    table: "announcements", title: t("الإعلانات", "Announcements"), order: "publish_on.desc", managePerm: "hr.manage", canDelete: true, importable: false,
    loadLookups: async () => ({ units: await run(supabase.from("departments").select("id, name_ar").order("name_ar")).then((r) => r.map((x) => ({ id: x.id, label: x.name_ar }))).catch(() => []) }),
    defaults: { audience: "all", publish_on: today(), pinned: false },
    validate: (r) => [
      r.audience === "branch" && !r.branch_id && { key: "branch_id", msg: t("اختر الفرع", "Choose the branch") },
      r.audience === "all" && r.branch_id && { key: "branch_id", msg: t("إعلان «كل الموظفين» بلا فرع — اختر «فرع» أو أفرغ الفرع", "“Everyone” has no branch") },
      r.audience === "unit" && !r.unit_id && { key: "unit_id", msg: t("اختر الوحدة", "Choose the unit") },
      r.audience !== "unit" && r.unit_id && { key: "unit_id", msg: t("الوحدة لجمهور «وحدة تنظيمية» فقط", "A unit only for the unit audience") },
    ].filter(Boolean),
    toForm: (r) => ({ ...r }),
    columns: [
      { key: "title", label: t("العنوان", "Title"), primary: true },
      { key: "audience", label: t("الجمهور", "Audience"), render: (r) => (r.audience === "all" ? t("الجميع", "Everyone") : r.audience === "branch" ? `${t("فرع", "Branch")}: ${br.name(r.branch_id)}` : t("وحدة تنظيمية", "Unit")) },
      { key: "publish_on", label: t("النشر", "Publish"), type: "date" }, { key: "expire_on", label: t("الانتهاء", "Expires"), type: "date" },
      { key: "pinned", label: t("مثبّت", "Pinned"), render: (r) => (r.pinned ? "✓" : "") },
    ],
    fields: [
      { key: "title", label: t("العنوان", "Title"), required: true, wide: true },
      { key: "body", label: t("النص", "Text"), type: "textarea", wide: true },
      { key: "audience", label: t("الجمهور", "Audience"), type: "select", required: true, options: [{ id: "all", label: t("كل الموظفين", "Everyone") }, { id: "branch", label: t("فرع", "A branch") }, { id: "unit", label: t("وحدة تنظيمية (وما تحتها)", "A unit (and below)") }] },
      { key: "branch_id", label: t("الفرع", "Branch"), type: "select", options: br.list.map((b) => ({ id: b.id, label: br.name(b.id) })) },
      { key: "unit_id", label: t("الوحدة", "Unit"), type: "select", options: (lk) => lk.units || [] },
      { key: "publish_on", label: t("تاريخ النشر", "Publish on"), type: "date", required: true },
      { key: "expire_on", label: t("تاريخ الانتهاء", "Expires on"), type: "date" },
      { key: "pinned", label: t("تثبيت في الأعلى", "Pin to the top"), type: "checkbox" },
    ],
  }} />;
}

const ATTEST_FILTERS = [["", "كل الخطابات", "All letters"], ["any", "المصدّقة", "Attested type"], ["awaiting", "بانتظار الإرسال", "To send"],
  ["sent", "لدى الغرفة التجارية", "At the chamber"], ["attested", "تم التصديق", "Attested"]];

function IssuedLetters() {
  const { t, lang, can } = useApp();
  const [act, busy] = useAction();
  const [att, setAtt] = useState(() => (/[?&]attest=([a-z]+)/.exec(window.location.hash)?.[1]) || "");
  const l = useData(() => {
    let q = supabase.from("ess_letters").select("id, number, letter_type, lang, include_salary, issue_date, status, employee, revoke_reason, attestation, attest_status, attest_status_at, attest_expected_on");
    if (att === "any") q = q.eq("attestation", "chamber");
    else if (att) q = q.eq("attest_status", att).eq("status", "valid");
    return run(q.order("issued_at", { ascending: false }).limit(500));
  }, [att]);
  const [open, setOpen] = useState(null);
  const [issue, setIssue] = useState(null);
  const [step, setStep] = useState(null);       // { letter, status }
  async function show(r) { const x = await act(() => rpc("letter_document", { p_letter: r.id })); if (x) setOpen(x); }
  const actions = open && can("hr.manage") && attestActions(open).map((st) => (
    <button key={st} className={`btn sm ${st === "attested" ? "primary" : ""}`} disabled={busy} onClick={() => setStep({ letter: open, status: st })}>
      {st === "awaiting" ? t("إرسال للتصديق من الغرفة", "Send for chamber attestation")
        : st === "sent" ? t("أُرسل للغرفة التجارية", "Mark sent to the chamber")
        : open.attest_status === "attested" ? t("استبدال النسخة المصدّقة", "Replace the attested copy") : t("تم التصديق (رفع النسخة)", "Mark attested (upload)")}
    </button>));
  return (
    <>
      <div className="row" style={{ gap: 8, marginBottom: 8, flexWrap: "wrap" }}>
        <div className="me-chips">{ATTEST_FILTERS.map(([k, ar, en]) => <button key={k || "all"} className={att === k ? "on" : ""} onClick={() => setAtt(k)}>{t(ar, en)}</button>)}</div>
        <span className="grow" />
        {can("hr.manage") && <button className="btn primary" onClick={() => setIssue({ type: "employment", lang: "ar", salary: false })}>{t("+ إصدار خطاب مباشرة", "+ Issue a letter")}</button>}
      </div>
      <Panel pad={false}>
        <Table rows={l.data} loading={l.loading} onRow={show} exportName="hr-letters" columns={[
          { key: "number", label: t("الرقم", "No."), caption: true, render: (r) => <span className="mono">{r.number}</span> },
          { key: "emp", label: t("الموظف", "Employee"), primary: true, render: (r) => r.employee?.name_ar },
          { key: "letter_type", label: t("النوع", "Type"), render: (r) => LETTER_TYPES[r.letter_type]?.[lang === "en" ? 1 : 0] },
          { key: "issue_date", label: t("التاريخ", "Date"), type: "date" },
          { key: "attest", label: t("التصديق", "Attestation"), render: (r) => {
            const b = attestBadge(r);
            if (!b) return <span className="muted">{t("عادي", "Normal")}</span>;
            const days = r.attest_status === "sent" ? daysSince(r.attest_status_at) : null;
            const nx = attestNextStep(r);
            return <span><span className="row" style={{ gap: 4 }}><Badge kind={b.tone}>{lang === "en" ? b.en : b.ar}</Badge>
              {days != null && <small className="muted">{t(`منذ ${days} يوم`, `${days} d`)}</small>}</span>
              {nx && <small className="muted" style={{ display: "block" }}>{nx.done ? "" : t("التالي: ", "Next: ")}{lang === "en" ? nx.en : nx.ar} ({lang === "en" ? nx.who_en : nx.who_ar})</small>}</span>;
          } },
          { key: "status", label: t("الحالة", "Status"), badge: true, render: (r) => <Badge kind={r.status === "valid" ? "ok" : "bad"}>{r.status === "valid" ? t("ساري", "Valid") : t("ملغى", "Revoked")}</Badge> },
        ]} />
      </Panel>
      {open && <Modal wide title={open.number} onClose={() => setOpen(null)}
        footer={open.status === "valid" && can("hr.manage") && <button className="btn danger" disabled={busy} onClick={async () => {
          const reason = window.prompt(t("سبب إلغاء الخطاب:", "Reason for revoking:"));
          if (reason && await act(async () => { await rpc("revoke_letter", { p_letter: open.id, p_reason: reason }); return true; }, t("أُلغي الخطاب", "Revoked"))) { setOpen(null); l.reload(); }
        }}>{t("إلغاء الخطاب", "Revoke letter")}</button>}>
        {!open.attest_status && actions?.length > 0 && <div className="row no-print" style={{ justifyContent: "flex-start", marginBottom: 8 }}>{actions}</div>}
        <LetterView letter={open} audience="admin" attestActions={open.attest_status ? actions : null} /></Modal>}
      {step && <AttestStep v={step} onClose={() => setStep(null)} onDone={async () => {
        setStep(null); l.reload();
        const x = await act(() => rpc("letter_document", { p_letter: step.letter.id })); if (x) setOpen(x);
      }} />}
      {issue && <IssueLetter v={issue} setV={setIssue} onDone={() => { setIssue(null); l.reload(); }} />}
    </>
  );
}

/** one attestation step: a note, and for «تم التصديق» the attested PDF / scan */
function AttestStep({ v, onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [note, setNote] = useState("");
  const [file, setFile] = useState(null);
  const needFile = v.status === "attested";
  const label = ATTEST_STATUS[v.status];
  async function submit(e) {
    e.preventDefault();
    const bad = needFile && checkAttestedFile(file);
    if (!iss.check([bad && { key: "file", msg: bad === "size" ? t("الملف أكبر من 5 ميجابايت", "The file is over 5 MB") : t("ارفع ملف PDF أو صورة PNG/JPG", "Upload a PDF or a PNG/JPG image") }])) return;
    if (await act(async () => {
      const p_file = needFile ? { name: file.name, data: await fileToDataUrl(file) } : null;
      await rpc("set_letter_attestation", { p_letter: v.letter.id, p_status: v.status, p_note: note || null, p_file });
      return true;
    }, t("تم التحديث وأُشعر الموظف", "Updated — the employee is notified"))) onDone();
  }
  return (
    <Modal title={`${v.letter.number} — ${t(label[1], label[2])}`} onClose={onClose}
      footer={<><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="atst" disabled={busy}>{t("حفظ", "Save")}</button></>}>
      <form id="atst" onSubmit={submit} noValidate className="grid" style={{ gap: 10 }}>
        <Issues issues={iss.issues} />
        {needFile && <Field label={t("النسخة المصدّقة (PDF أو صورة، حتى 5 ميجابايت)", "Attested copy (PDF or image, up to 5 MB)")} invalid={iss.has("file")}>
          <input type="file" accept="application/pdf,image/png,image/jpeg" onChange={(e) => setFile(e.target.files?.[0] || null)} /></Field>}
        <Field label={t("ملاحظة (تظهر للموظف)", "Note (shown to the employee)")}><input value={note} onChange={(e) => setNote(e.target.value)} /></Field>
        <p className="muted" style={{ fontSize: 12 }}>{t("التصديق نفسه يتم خارج النظام عبر الخدمة الإلكترونية للغرفة التجارية. يصل الموظف بريد بكل تغيير (حسب إعدادات الإشعارات).", "The attestation itself is done outside the system (the chamber's e-service). The employee is e-mailed on each change (per the notification settings).")}</p>
      </form>
    </Modal>
  );
}

function IssueLetter({ v, setV, onDone }) {
  const { t, can } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const emps = useData(() => rpc("lookup_employees"), []);
  const [draft, setDraft] = useState(null);           // 0053: the letter as it will be issued
  const args = { p_employee: v.employee, p_type: v.type, p_lang: v.lang, p_include_salary: !!v.salary, p_addressee: v.addressee || null };
  async function submit(e) {
    e.preventDefault();
    if (!iss.check([!v.employee && { key: "employee", msg: t("اختر الموظف", "Choose the employee") }])) return;
    const x = await act(() => rpc("hr_letter_preview", args));
    if (x) setDraft(x);
  }
  async function issue() {
    if (await act(async () => { await rpc("hr_issue_letter", args); return true; }, t("صدر الخطاب", "Letter issued"))) onDone();
  }
  const missing = draft ? missingLetterFields(draft) : [];
  const blocked = missing.length > 0;
  const blockedTip = t(`لا يمكن الإصدار — بيانات ناقصة: ${missingLabels(missing, "ar")}`, `Cannot issue — missing: ${missingLabels(missing, "en")}`);
  if (draft) return (
    <Modal wide title={t("معاينة الخطاب قبل الإصدار", "Letter preview before issuing")} onClose={() => setV(null)}
      footer={<><button className="btn" onClick={() => setDraft(null)}>{t("رجوع للتعديل", "Back to edit")}</button><span style={{ flex: 1 }} />
        <button className="btn primary" disabled={busy || blocked} title={blocked ? blockedTip : undefined} onClick={issue}>{t("إصدار", "Issue")}</button></>}>
      <p className="muted" style={{ marginTop: 0 }}>{t("هذا هو الخطاب كما سيصدر. يأخذ رقماً ورمز تحقق عند «إصدار».", "This is the letter as it will be issued. It gets a number and a verification code on «Issue».")}</p>
      <LetterPreview letter={draft} />
    </Modal>);
  return (
    <Modal title={t("إصدار خطاب", "Issue a letter")} onClose={() => setV(null)}
      footer={<><button className="btn" onClick={() => setV(null)}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="isl" disabled={busy}>{t("معاينة قبل الإصدار", "Preview before issuing")}</button></>}>
      <form id="isl" onSubmit={submit} noValidate className="grid" style={{ gap: 10 }}>
        <Issues issues={iss.issues} />
        <Field label={t("الموظف", "Employee")} invalid={iss.has("employee")}><Select value={v.employee} onChange={(x) => setV({ ...v, employee: x })}
          options={(emps.data || []).map((e) => ({ id: e.id, label: `${e.code} — ${e.first_name_ar} ${e.last_name_ar}` }))} /></Field>
        <Field label={t("النوع", "Type")}><Select value={v.type} onChange={(x) => setV({ ...v, type: x || "employment" })} options={Object.entries(LETTER_TYPES).map(([id, l]) => ({ id, label: t(...l) }))} /></Field>
        <Field label={t("اللغة", "Language")}><Select value={v.lang} onChange={(x) => setV({ ...v, lang: x || "ar" })} options={[{ id: "ar", label: "العربية" }, { id: "en", label: "English" }]} /></Field>
        {["salary", "to_whom"].includes(v.type) && can("hr.salaries") && <label className="row"><input type="checkbox" style={{ width: "auto" }} checked={!!v.salary} onChange={(e) => setV({ ...v, salary: e.target.checked })} />{t("يتضمن الراتب", "State the salary")}</label>}
        <Field label={t("موجّه إلى", "Addressed to")}><input value={v.addressee || ""} onChange={(e) => setV({ ...v, addressee: e.target.value })} /></Field>
      </form>
    </Modal>
  );
}

/** a short explanation under a settings field: what the default means and what a change affects */
const Hint = ({ children }) => <div className="setting-hint">{children}</div>;

function Settings() {
  const { t } = useApp();
  const br = useBranches();
  const [act, busy] = useAction();
  const s = useData(() => run(supabase.from("ess_settings").select("*").maybeSingle()), []);
  const [v, setV] = useState(null);
  const cur = v || s.data || { enabled: true, services: {}, max_pending_letters: 5, advance_max_months: 12, advance_max_salaries: 3, attest_enabled: true, attest_remind_days: 7 };
  const set = (patch) => setV({ ...cur, ...patch });
  async function save() {
    const { letter_templates: _l, org_id: _o, updated_at: _u, updated_by: _b, ...p } = cur;
    // 0053: switching a service off while requests of that kind are pending → say how many, and what happens to them
    const before = s.data?.services || {};
    const turningOff = (s.data?.enabled !== false) && cur.enabled === false;
    const offNow = servicesTurnedOff(before, cur.services).length > 0;
    if (offNow || turningOff) {
      const pending = await act(() => rpc("ess_inbox", { p_status: "pending", p_kind: null, p_branch: null }));
      if (pending === undefined) return;
      const hits = turningOff ? [{ service: "all", count: (pending || []).length }].filter((x) => x.count > 0) : pendingForTurnedOff(before, cur.services, pending || []);
      if (hits.length) {
        const name = (k) => { const l = SERVICE_LABELS.find((x) => x[0] === k); return l ? t(l[1], l[2]) : k; };
        const lines = hits.map((h) => (h.service === "all" ? t(`البوابة كاملة: ${h.count} طلب معلّق`, `The whole portal: ${h.count} pending request(s)`) : `${name(h.service)}: ${t(`${h.count} طلب معلّق`, `${h.count} pending request(s)`)}`));
        const ok = await confirmDialog({
          title: t("إيقاف خدمة عليها طلبات معلّقة", "Switching off a service with pending requests"),
          message: `${lines.join("\n")}\n\n${t("الطلبات المعلّقة لا تُلغى: تبقى في «طلبات الموظفين» ومسار الاعتماد ويُبتّ فيها كالمعتاد. الإيقاف يمنع الطلبات الجديدة ويخفي الصفحة عن الموظف." + (br.restricted ? " (العدد من فروعك فقط.)" : ""),
            "Pending requests are not cancelled: they stay in «Employee requests» and the approval workflow and are decided as usual. Switching off blocks new requests and hides the page from the employee." + (br.restricted ? " (Counted in your branches only.)" : ""))}\n\n${t("حفظ الإعدادات؟", "Save the settings?")}`,
        });
        if (!ok) return;
      }
    }
    if (await act(async () => { await rpc("save_ess_settings", { p }); return true; }, t("تم الحفظ", "Saved"))) { setV(null); s.reload(); }
  }
  if (s.loading) return null;
  return (
    <Panel title={t("إعدادات البوابة", "Portal settings")} actions={<button className="btn primary sm" disabled={busy} onClick={save}>{t("حفظ", "Save")}</button>}>
      <div className="alert note" style={{ fontSize: 13 }}>{t(
        "هذه الإعدادات على مستوى الشركة: تسري على كل الفروع وكل الموظفين فيها، ولا يوجد إعداد مختلف لفرع. التغيير يسري فوراً بعد الحفظ.",
        "These settings are per company: they apply to every branch and every employee in it — there is no per-branch setting. A change applies as soon as it is saved.")}</div>
      <div className="grid" style={{ gap: 12 }}>
        <div><label className="row"><input type="checkbox" style={{ width: "auto" }} checked={cur.enabled !== false} onChange={(e) => set({ enabled: e.target.checked })} /><b>{t("البوابة مفعّلة لهذه الشركة", "The portal is on for this company")}</b></label>
          <Hint>{t("الافتراضي: مفعّلة. الإيقاف يُظهر لكل موظف «بوابة الموظف متوقفة» ويمنع أي طلب جديد. الطلبات المعلّقة والحسابات تبقى كما هي، ويعود كل شيء عند التشغيل.",
            "Default: on. Off shows every employee «the portal is turned off» and blocks new requests. Pending requests and accounts stay as they are and come back when switched on.")}</Hint></div>
        <div><b>{t("الخدمات المتاحة", "Services")}</b>
          <Hint>{t("الافتراضي: كل الخدمات مفعّلة. الإيقاف لا يحذف شيئاً ولا يلغي الطلبات المعلّقة — أثر كل خدمة مكتوب تحتها.", "Default: every service on. Switching off deletes nothing and cancels no pending request — the effect is written under each one.")}</Hint>
          <div style={{ marginTop: 6 }}>{SERVICE_LABELS.map(([k, ar, en]) => <div key={k} className="svc-row"><label className="row"><input type="checkbox" style={{ width: "auto" }}
            checked={cur.services?.[k] !== false} onChange={(e) => set({ services: { ...cur.services, [k]: e.target.checked } })} />{t(ar, en)}</label>
            <div className="pv-note">{t("عند الإيقاف:", "When off:")} {t(...SERVICE_OFF_EFFECT[k])}</div></div>)}</div></div>
        <div className="grid c2">
          <Field label={t("يوم صرف الراتب من الشهر", "Payday (day of month)")}><input type="number" min="1" max="31" value={cur.payday || ""} onChange={(e) => set({ payday: e.target.value })} />
            <Hint>{t("فارغ (الافتراضي) = آخر يوم في الشهر، ويظهر للموظف «تقديري». للعرض فقط في بطاقة «موعد الراتب القادم»؛ لا يغيّر تاريخ المسيّر أو الصرف. يوم أكبر من أيام الشهر = آخر يوم فيه.",
              "Empty (default) = the last day of the month, shown as «estimated». Display only, on the «next payday» card; it does not change the payroll run or payment date. A day past the month's end = its last day.")}</Hint></Field>
          <Field label={t("حد طلبات الخطابات المعلّقة للموظف", "Max pending letter requests")}><input type="number" min="1" max="50" value={cur.max_pending_letters} onChange={(e) => set({ max_pending_letters: e.target.value })} />
            <Hint>{t("الافتراضي 5. يُفحص عند إرسال طلب خطاب جديد فقط؛ لا يؤثر على الطلبات المعلّقة الآن.", "Default 5. Checked only when a new letter request is sent; pending requests are not affected.")}</Hint></Field>
          <Field label={t("أقصى مدة سداد السلفة (أشهر)", "Max advance months")}><input type="number" min="1" max="60" value={cur.advance_max_months} onChange={(e) => set({ advance_max_months: e.target.value })} />
            <Hint>{t("الافتراضي 12 شهراً. يُفحص عند طلب السلفة فقط؛ الطلبات المعلّقة والسلف القائمة لا تتغير.", "Default 12 months. Checked when an advance is requested; pending requests and existing advances are unchanged.")}</Hint></Field>
          <Field label={t("أقصى مبلغ سلفة (عدد رواتب)", "Max advance (× monthly salary)")}><input type="number" min="0.5" step="0.5" value={cur.advance_max_salaries} onChange={(e) => set({ advance_max_salaries: e.target.value })} />
            <Hint>{t("الافتراضي 3 = ثلاثة أضعاف الراتب الشهري الإجمالي (الأساسي والبدلات). يُفحص عند الطلب فقط.", "Default 3 = three times the total monthly pay (basic + allowances). Checked when requested only.")}</Hint></Field>
        </div>
        <div className="grid" style={{ gap: 8 }}>
          <b>{t("الخطاب المصدّق من الغرفة التجارية", "Chamber-attested letters")}</b>
          <div><label className="row"><input type="checkbox" style={{ width: "auto" }} checked={cur.attest_enabled !== false} onChange={(e) => set({ attest_enabled: e.target.checked })} />
            {t("السماح للموظف بطلب خطاب مصدّق من الغرفة التجارية (تعريف بالراتب، شهادة عمل، إلى من يهمه الأمر)", "Let employees ask for a chamber-attested letter (salary, employment, to whom)")}</label>
            <Hint>{t("الافتراضي: مسموح. الإيقاف يخفي الخيار في الطلبات الجديدة فقط؛ الخطابات قيد التصديق تكمل مراحلها، والطلبات المعلّقة التي طلبت التصديق تصدر مصدّقة عند اعتمادها.",
              "Default: allowed. Off hides the option on new requests only; letters being attested continue, and pending requests that asked for it are issued as attested when approved.")}</Hint></div>
          <div className="grid c2">
            <Field label={t("تعليمات تظهر للموظف (اختياري)", "Instructions shown to the employee (optional)")}>
              <textarea rows={3} value={cur.attest_instructions || ""} onChange={(e) => set({ attest_instructions: e.target.value })} />
              <Hint>{t("مثل: الرسوم، طريقة الاستلام. تظهر في نموذج الطلب عند اختيار «مصدّق».", "e.g. fees, pickup. Shown on the request form when «attested» is chosen.")}</Hint></Field>
            <Field label="Instructions (English)"><textarea rows={3} dir="ltr" value={cur.attest_instructions_en || ""} onChange={(e) => set({ attest_instructions_en: e.target.value })} />
              <Hint>{t("فارغ = يظهر النص العربي للواجهة الإنجليزية.", "Empty = the Arabic text is shown in English too.")}</Hint></Field>
            <Field label={t("المدة المتوقعة للتصديق (أيام، اختياري)", "Expected attestation days (optional)")}><input type="number" min="1" max="90" value={cur.attest_expected_days || ""} onChange={(e) => set({ attest_expected_days: e.target.value })} />
              <Hint>{t("فارغ (الافتراضي) = لا يُعرض موعد. يُحسب «الموعد المتوقع» للخطابات التي تصدر بعد الحفظ فقط.", "Empty (default) = no date shown. The expected date is set on letters issued after saving only.")}</Hint></Field>
            <Field label={t("تنبيه «يحتاج انتباهك» إذا بقي لدى الغرفة أكثر من (أيام)", "Attention when at the chamber longer than (days)")}><input type="number" min="1" max="90" value={cur.attest_remind_days ?? 7} onChange={(e) => set({ attest_remind_days: e.target.value })} />
              <Hint>{t("الافتراضي 7 أيام. يسري فوراً على كل الخطابات المرسلة للغرفة.", "Default 7 days. Applies at once to every letter at the chamber.")}</Hint></Field>
          </div>
        </div>
        <p className="muted" style={{ fontSize: 12 }}>{t("الإشعارات بالبريد (طلب جديد للمعتمدين، وقرار للموظف) تتبع إعدادات «الإشعارات والتذكيرات» — طلبات الاعتماد.", "E-mails (new request to approvers, decision to the employee) follow Settings → Notifications → approval requests.")}</p>
      </div>
    </Panel>
  );
}

/* ── signature and stamp (0051): stored like the letterhead, branch override, versioned ── */
function SignatureStamp() {
  const { t, notify } = useApp();
  const br = useBranches();
  const [act, busy] = useAction();
  const s = useData(() => run(supabase.from("ess_settings").select("signer_name, signer_title, signer_name_en, signer_title_en, show_seal").maybeSingle()), []);
  const [v, setV] = useState(null);
  const [branch, setBranch] = useState(null);         // null: the company
  const seals = useData(() => run(supabase.from("ess_letter_seals").select("id, branch_id, kind, image_data, width, height, created_at").is("retired_at", null)), []);
  const cur = v || s.data || { show_seal: true };
  const set = (patch) => setV({ ...cur, ...patch });
  const pick = (kind, b) => (seals.data || []).find((x) => x.kind === kind && (x.branch_id || null) === (b || null));
  async function save() {
    const p = { show_seal: cur.show_seal !== false, signer_name: cur.signer_name || "", signer_title: cur.signer_title || "",
                signer_name_en: cur.signer_name_en || "", signer_title_en: cur.signer_title_en || "" };
    if (await act(async () => { await rpc("save_ess_settings", { p }); return true; }, t("تم الحفظ", "Saved"))) { setV(null); s.reload(); }
  }
  async function upload(kind, file) {
    const bad = checkSealFile(file);
    if (bad) { notify(bad === "size" ? t("الصورة أكبر من 5 ميجابايت", "The image is over 5 MB") : t("اختر صورة PNG أو JPG (يُفضّل PNG بخلفية شفافة)", "Choose a PNG or JPG image (a transparent PNG is best)"), "bad"); return; }
    if (await act(async () => {
      const img = await fileToSeal(file);
      await rpc("ess_seal_upload", { p_kind: kind, p_image: img.data, p_branch: branch, p_width: img.width, p_height: img.height });
      return true;
    }, t("حُفظت الصورة — تظهر في الخطابات الجديدة فقط", "Saved — used on new letters only"))) seals.reload();
  }
  async function remove(kind) {
    if (!await confirmDialog({ message: t("إزالة الصورة؟ الخطابات الصادرة تبقى كما صدرت.", "Remove the image? Issued letters stay as issued."), danger: true })) return;
    if (await act(async () => { await rpc("ess_seal_remove", { p_kind: kind, p_branch: branch }); return true; }, t("أُزيلت", "Removed"))) seals.reload();
  }
  if (s.loading) return null;
  const card = (kind, title, hint) => {
    const own = pick(kind, branch), inherited = branch && !own ? pick(kind, null) : null, shown = own || inherited;
    return (
      <div className="seal-card" key={kind}>
        <b>{title}</b>
        <div className="seal-preview">{shown ? <img src={shown.image_data} alt={title} /> : <span className="muted">{t("لا توجد صورة", "No image")}</span>}</div>
        <div className="muted" style={{ fontSize: 12 }}>{own ? t(`مرفوعة ${fmtDate(own.created_at)}`, `Uploaded ${fmtDate(own.created_at)}`)
          : inherited ? t("تُستخدم صورة الشركة لهذا الفرع", "This branch uses the company image") : hint}</div>
        <div className="row" style={{ gap: 6 }}>
          <label className={`btn sm ${own ? "" : "primary"}`} style={{ cursor: busy ? "default" : "pointer" }}>
            {own ? t("استبدال", "Replace") : t("رفع صورة", "Upload")}
            <input type="file" accept="image/png,image/jpeg" hidden disabled={busy} onChange={(e) => { const f = e.target.files?.[0]; e.target.value = ""; if (f) upload(kind, f); }} />
          </label>
          {own && <button className="btn sm danger" disabled={busy} onClick={() => remove(kind)}>{t("إزالة", "Remove")}</button>}
        </div>
      </div>
    );
  };
  return (
    <div className="grid" style={{ gap: 12 }}>
      <Panel title={t("الموقّع", "Signatory")} actions={<button className="btn primary sm" disabled={busy} onClick={save}>{t("حفظ", "Save")}</button>}>
        <div className="grid" style={{ gap: 12 }}>
          <label className="row"><input type="checkbox" style={{ width: "auto" }} checked={cur.show_seal !== false} onChange={(e) => set({ show_seal: e.target.checked })} />
            <b>{t("إظهار التوقيع والختم في الخطابات", "Show the signature and stamp on letters")}</b></label>
          <div className="grid c2">
            <Field label={t("اسم موقّع الخطابات", "Letter signer")}><input value={cur.signer_name || ""} onChange={(e) => set({ signer_name: e.target.value })} /></Field>
            <Field label={t("صفة الموقّع", "Signer title")}><input value={cur.signer_title || ""} onChange={(e) => set({ signer_title: e.target.value })} /></Field>
            <Field label="Signer (English)"><input dir="ltr" value={cur.signer_name_en || ""} onChange={(e) => set({ signer_name_en: e.target.value })} /></Field>
            <Field label="Signer title (English)"><input dir="ltr" value={cur.signer_title_en || ""} onChange={(e) => set({ signer_title_en: e.target.value })} /></Field>
          </div>
        </div>
      </Panel>
      <Panel title={t("صورة التوقيع وختم الشركة", "Signature and company stamp images")}
        actions={br.multi && <Select value={branch} onChange={setBranch} placeholder={t("الشركة (كل الفروع)", "Company (all branches)")}
          options={br.list.map((b) => ({ id: b.id, label: br.name(b.id) }))} />}>
        <div className="seal-grid">
          {card("signature", t("صورة التوقيع", "Signature"), t("PNG بخلفية شفافة يُفضّل، حتى 5 ميجابايت (تُصغَّر تلقائياً)", "Transparent PNG recommended, up to 5 MB (resized automatically)"))}
          {card("stamp", t("ختم الشركة", "Company stamp"), t("PNG بخلفية شفافة يُفضّل، حتى 5 ميجابايت (تُصغَّر تلقائياً)", "Transparent PNG recommended, up to 5 MB (resized automatically)"))}
        </div>
        <p className="muted" style={{ fontSize: 12, marginTop: 10 }}>{t(
          "كل خطاب يحفظ نسخة التوقيع والختم التي صدر بها: الاستبدال أو الإزالة أو الإيقاف يسري على الخطابات الجديدة فقط. صورة الفرع (إن وُجدت) تُستخدم لموظفيه بدل صورة الشركة. لا تظهر الصور في صفحة التحقق العامة.",
          "Each letter keeps the signature and stamp version it was issued with: replacing, removing or switching off affects new letters only. A branch image (if any) is used for its employees instead of the company's. The public verification page never shows the images.")}</p>
      </Panel>
    </div>
  );
}

function Templates() {
  const { t, org } = useApp();
  const [act, busy] = useAction();
  const s = useData(() => run(supabase.from("ess_settings").select("letter_templates").maybeSingle()), []);
  const [key, setKey] = useState("salary_ar");
  const [tpl, setTpl] = useState(null);
  const stored = s.data?.letter_templates || {};
  const all = tpl || stored;
  const text = all[key] ?? DEFAULT_LETTER_TEMPLATES[key];
  const unknown = unknownPlaceholders(text);
  const [type, lang] = key.split(/_(?=ar$|en$)/);
  const sample = { letter_type: type, lang, include_salary: true, addressee: null, number: "LTR-00001", issue_date: today(),
    employee: { code: "EMP-00001", name_ar: "موظف تجريبي", name_en: "Sample Employee", nationality: "SA", national_id: "1000000000", job_title: "محاسب", hire_date: "2022-01-01", termination_date: "2026-01-01", gender: "male" },
    salary: { total: 10000, basic: 7000, housing: 2000, transport: 1000, other: 0 } };
  async function save() {
    if (await act(async () => { await rpc("save_ess_settings", { p: { letter_templates: all } }); return true; }, t("تم الحفظ", "Saved"))) { setTpl(null); s.reload(); }
  }
  return (
    <div className="grid c2">
      <Panel title={t("نص الخطاب", "Letter text")} actions={<button className="btn primary sm" disabled={busy} onClick={save}>{t("حفظ", "Save")}</button>}>
        <div className="grid" style={{ gap: 8 }}>
          <Select value={key} onChange={(x) => x && setKey(x)} options={Object.keys(DEFAULT_LETTER_TEMPLATES).map((k) => { const [ty, lg] = k.split(/_(?=ar$|en$)/); return { id: k, label: `${t(...LETTER_TYPES[ty])} — ${lg === "en" ? "English" : "عربي"}` }; })} />
          <textarea rows={12} dir={lang === "en" ? "ltr" : "rtl"} value={text} onChange={(e) => setTpl({ ...all, [key]: e.target.value })} />
          {unknown.length > 0 && <div className="alert warn">{t("متغيرات غير معروفة:", "Unknown placeholders:")} {unknown.map((u) => `{${u}}`).join("، ")}</div>}
          <div className="row" style={{ gap: 6 }}>{all[key] != null && <button className="btn sm" onClick={() => { const x = { ...all }; delete x[key]; setTpl(x); }}>{t("استعادة النص الافتراضي", "Restore the default")}</button>}</div>
          <div className="muted" style={{ fontSize: 12 }}>{t("المتغيرات:", "Placeholders:")} <span className="ltr">{LETTER_PLACEHOLDERS.map((p) => `{${p}}`).join(" ")}</span><br />
            {t("[salary]…[/salary] يظهر فقط عندما يتضمن الخطاب الراتب.", "[salary]…[/salary] appears only when the letter states the salary.")}</div>
        </div>
      </Panel>
      <Panel title={t("معاينة", "Preview")}>
        <div dir={lang === "en" ? "ltr" : "rtl"} style={{ whiteSpace: "pre-wrap", lineHeight: 1.9 }}>{fillLetter(text, letterValues(sample, org), { includeSalary: true })}</div>
      </Panel>
    </div>
  );
}
