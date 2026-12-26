// Approval workflow (إعداد ← مراجعة ← اعتماد ← ترحيل): the inbox of steps waiting for
// the signed-in user, the approval box shown on a document (billing / payroll run),
// status badges for lists, and the per-company on/off settings.
// Rules live in 0028_approvals.sql (branch scope: 0054_approvals_branch_scope.sql) — this file only shows state and calls the functions.
import { useState } from "react";
import { supabase, rpc, run } from "../supabase.js";
import { useApp, useData, useAction, Issues, useIssues, PageHead, Panel, Table, Money, Badge, Modal, Field, confirmDialog } from "../ui.jsx";
import { useListFilter } from "../filters.jsx";
import { fmtDateTime } from "../lib/format.js";
import { DATA_FIELDS } from "../lib/ess.js";
import { approvalBranchBadge, usesBranches } from "../lib/branches.js";

export const DOC_TYPES = (t) => ({
  progress_billing: t("مستخلص", "Progress billing"),
  payroll_run: t("مسيّر رواتب", "Payroll run"),
  purchase_request: t("طلب شراء", "Purchase request"),
  purchase_order: t("أمر شراء", "Purchase order"),
  timesheet: t("جدول ساعات", "Timesheet"),
  leave_request: t("طلب إجازة (بوابة الموظف)", "Leave request (portal)"),
  ess_request: t("طلب موظف (بوابة الموظف)", "Employee request (portal)"),
});

const REQ_STATUS = (t) => ({
  pending: ["warn", t("بانتظار الاعتماد", "Awaiting approval")],
  approved: ["info", t("معتمد", "Approved")],
  rejected: ["bad", t("مرفوض", "Rejected")],
  cancelled: ["", t("مسحوب", "Withdrawn")],
});
const STEP_STATUS = (t) => ({
  pending: ["warn", t("بانتظار", "Waiting")], approved: ["ok", t("اعتمد", "Approved")],
  rejected: ["bad", t("رفض", "Rejected")], skipped: ["", t("لم يُنظر", "Not reached")],
});
/** what happens when a document type has no workflow (0057: say so, and who can approve) */
export const NO_WORKFLOW = (t) => ({
  progress_billing: t("لا يوجد مسار اعتماد للمستخلصات: يُنشئ مدير المشروع (صلاحية إدارة المشاريع) الفاتورة من المستخلص مباشرةً.", "No approval workflow for progress billings: a project manager (manage projects) creates the invoice from the billing directly."),
  payroll_run: t("لا يوجد مسار اعتماد للرواتب: «اعتماد» المسيّر يتم مباشرةً بصلاحية «اعتماد الرواتب».", "No approval workflow for payroll: the run is approved directly by holders of “Approve payroll”."),
  purchase_request: t("لا يوجد مسار اعتماد لطلبات الشراء: «رفع» الطلب يعتمده فوراً، ويحتاج صلاحية «اعتماد طلبات وأوامر الشراء». من لا يملكها يطلب تفعيل المسار من الإعدادات ← مسار الاعتماد.",
    "No approval workflow for purchase requests: submitting approves the request at once and needs “Approve purchase requests and orders”. Others ask for the workflow to be turned on (Settings → Approval workflow)."),
  purchase_order: t("لا يوجد مسار اعتماد لأوامر الشراء: «رفع» الأمر يعتمده فوراً، ويحتاج صلاحية «اعتماد طلبات وأوامر الشراء».",
    "No approval workflow for purchase orders: submitting approves the order at once and needs “Approve purchase requests and orders”."),
  timesheet: t("لا يوجد مسار اعتماد لجداول الساعات: «حفظ ورفع» يعتمد الجدول فوراً باسم من رفعه (مسؤول الحضور أو مدير المشروع)، ويُسجَّل في سجل التدقيق «workflow: false».",
    "No approval workflow for timesheets: “Save & submit” approves the timesheet at once in the submitter's name (attendance officer or project manager); the audit log records “workflow: false”."),
});

const ACTIONS = (t) => ({ submit: t("رفع للاعتماد", "Submitted"), approve: t("اعتماد", "Approved"), reject: t("رفض", "Rejected"), cancel: t("سحب الطلب", "Withdrawn") });
const when = (v) => (v ? fmtDateTime(v) : "");

/** badge for a request status (pending / approved / rejected / withdrawn) */
export function ApprovalBadge({ status }) {
  const { t } = useApp();
  if (!status) return null;
  const [k, label] = REQ_STATUS(t)[status] || ["", status];
  return <Badge kind={k}>{label}</Badge>;
}

/** latest approval request per document id — for list badges */
export async function latestApprovals(docType, ids) {
  if (!ids.length) return {};
  const rows = await run(supabase.from("approval_requests").select("doc_id, status, submitted_at").eq("doc_type", docType).in("doc_id", ids)).catch(() => []);
  const out = {};
  for (const r of rows || []) if (!out[r.doc_id] || out[r.doc_id].submitted_at < r.submitted_at) out[r.doc_id] = r;
  return out;
}

/** everything a document screen needs: is the workflow on, the latest / live request, its steps, history, my steps */
export function useApproval(docType, docId) {
  const d = useData(async () => {
    const [setting, reqs, mine, policy] = await Promise.all([
      run(supabase.from("approval_settings").select("enabled").eq("doc_type", docType).maybeSingle()).catch(() => null),
      run(supabase.from("approval_requests").select("*").eq("doc_type", docType).eq("doc_id", docId).order("submitted_at", { ascending: false })).catch(() => []),
      rpc("my_approvals").catch(() => []),
      run(supabase.from("approval_policies").select("block_self_approval").maybeSingle()).catch(() => null),   // 0057
    ]);
    const ids = (reqs || []).map((r) => r.id);
    const [steps, events] = ids.length ? await Promise.all([
      run(supabase.from("approval_steps").select("*").in("request_id", ids).order("step_no").order("name_ar")).catch(() => []),
      run(supabase.from("approval_events").select("*").in("request_id", ids).order("at")).catch(() => []),
    ]) : [[], []];
    const latest = reqs?.[0] || null;
    const live = latest && ["pending", "approved"].includes(latest.status) ? latest : null;
    return {
      enabled: Boolean(setting?.enabled), blockSelf: Boolean(policy?.block_self_approval), requests: reqs || [], latest, live,
      steps: (steps || []).filter((s) => s.request_id === latest?.id), events: events || [],
      mine: (mine || []).filter((m) => m.request_id === latest?.id),
    };
  }, [docType, docId]);
  return { ...d, docType, docId };
}

/** the decision dialog: approve (note optional) or reject (reason required) */
function DecideModal({ deciding, onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [note, setNote] = useState("");
  const { approve, title, stepId, requestId } = deciding;
  async function submit(e) {
    e.preventDefault();
    if (!iss.check([!approve && !note.trim() && { key: "note", msg: t("اكتب سبب الرفض — يظهر لمن أعدّ المستند ليصحّحه", "Give the reason for the rejection — the preparer sees it") }])) return;
    const ok = await act(async () => {
      if (stepId) await rpc("decide_approval_step", { p_step: stepId, p_approve: approve, p_note: note || null });
      else await rpc("decide_approval", { p_request: requestId, p_approve: approve, p_note: note || null });
      return true;
    }, approve ? t("تم الاعتماد", "Approved") : t("تم الرفض وأُعيد المستند لمن أعدّه", "Rejected — sent back to the preparer"));
    if (ok) onDone();
  }
  return (
    <Modal title={approve ? t("اعتماد", "Approve") : t("رفض", "Reject")} onClose={onClose}
      footer={<><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button>
        <button className={`btn ${approve ? "primary" : "danger"}`} form="apdec" disabled={busy}>{approve ? t("اعتماد", "Approve") : t("رفض", "Reject")}</button></>}>
      <form id="apdec" onSubmit={submit} noValidate>
        {title && <p>{title}</p>}
        <Issues issues={iss.issues} />
        <Field label={approve ? t("ملاحظة (اختياري)", "Note (optional)") : t("سبب الرفض", "Reason for rejecting")} required={!approve} wide invalid={iss.has("note")}>
          <textarea rows={3} value={note} onChange={(e) => setNote(e.target.value)} /></Field>
      </form>
    </Modal>
  );
}

/**
 * The approval panel on a document screen.
 *   ap: result of useApproval(); draft: the document is still a draft;
 *   canSubmit: the user prepares this document (module manage permission); onChange: reload the document;
 *   validate(): check the draft before submitting (shows its own issues, returns false to stop);
 *   prepare(): async work before the request (e.g. save unsaved edits)
 */
export function ApprovalBox({ ap, draft, canSubmit, onChange, validate, prepare }) {
  const { t, session, org, orgs } = useApp();
  const [act, busy] = useAction();
  const [deciding, setDeciding] = useState(null);
  const [showHistory, setShowHistory] = useState(false);
  if (!ap.data) return null;
  const { enabled, blockSelf, latest, live, steps, events, mine, requests } = ap.data;
  if (!enabled && !latest) {
    const note = NO_WORKFLOW(t)[ap.docType];
    return note ? <div className="alert info" style={{ fontSize: 13 }}>{note}</div> : null;
  }
  const reload = () => { ap.reload(); onChange?.(); };
  const docType = ap.docType;

  async function submit() {
    if (validate && !validate()) return;
    if (!await confirmDialog(t("رفع المستند للاعتماد؟\nلا يمكن تعديله حتى يُعتمد أو يُرفض أو تسحب الطلب.", "Submit for approval? It is locked until approved, rejected or withdrawn."))) return;
    if (await act(async () => { await prepare?.(); return rpc("submit_for_approval", { p_doc_type: ap.docType, p_doc_id: ap.docId }); }, t("أُرسل للاعتماد\nيظهر الآن في قائمة «الاعتمادات المطلوبة مني» للمعتمدين.", "Submitted for approval"))) reload();
  }
  async function withdraw() {
    if (!await confirmDialog(t("سحب طلب الاعتماد؟\nيرجع المستند مسودة قابلة للتعديل، ويلزم رفعه للاعتماد من جديد.", "Withdraw the approval request? The draft becomes editable and must be submitted again."))) return;
    if (await act(async () => { await rpc("cancel_approval", { p_request: live.id, p_note: null }); return true; }, t("سُحب طلب الاعتماد", "Request withdrawn"))) reload();
  }
  const behalf = mine.length > 0 && mine.every((m) => m.on_behalf);
  // nobody approves their own submission (the server refuses it) — except the owner, whose approval is flagged
  const isOwner = Boolean((orgs || []).find((o) => o.org_id === org?.id)?.is_owner);
  const ownRequest = live?.status === "pending" && live.submitted_by === session?.user?.id;
  const personSteps = steps.some((s) => !s.approver_perm);

  return (
    <Panel pad={false} title={<span className="row" style={{ gap: 8 }}>{t("الاعتماد", "Approval")} <ApprovalBadge status={latest?.status} /></span>}
      actions={<span className="row" style={{ gap: 6 }}>
        {draft && canSubmit && enabled && !live && <button className="btn sm primary" onClick={submit} disabled={busy}>{latest ? t("إعادة الرفع للاعتماد", "Resubmit for approval") : t("رفع للاعتماد", "Submit for approval")}</button>}
        {draft && live && canSubmit && <button className="btn sm" onClick={withdraw} disabled={busy}>{t("سحب الطلب", "Withdraw")}</button>}
        {live?.status === "pending" && mine.length > 0 && <>
          <button className="btn sm primary" disabled={busy} onClick={() => setDeciding({ approve: true, requestId: live.id,
            title: mine.length > 1 ? t(`اعتماد ${mine.length} أقسام${behalf ? " نيابةً عن مديريها" : ""}`, `Approve ${mine.length} steps`) : null })}>
            {behalf ? t("اعتماد نيابةً عن المدير", "Approve on behalf") : t("اعتماد", "Approve")}{mine.length > 1 ? ` (${mine.length})` : ""}</button>
          <button className="btn sm danger" disabled={busy} onClick={() => setDeciding({ approve: false, requestId: live.id })}>{t("رفض", "Reject")}</button></>}
        {requests.length > 0 && <button className="btn sm ghost" onClick={() => setShowHistory(!showHistory)}>{showHistory ? t("إخفاء السجل", "Hide history") : t("سجل الاعتماد", "History")}</button>}
      </span>}>
      {!latest && <div className="panel-body muted">{t("الاعتماد مفعّل لهذا النوع من المستندات: بعد إعداده ارفعه للاعتماد، ولا يُفوتر أو يُعتمد نهائياً قبل ذلك.",
        "Approval is on for this document type: submit it once prepared; it cannot be carried out before approval.")}</div>}
      {latest?.status === "rejected" && <div className="alert bad" style={{ margin: 12 }}><b>{t("رُفض:", "Rejected:")}</b> {latest.decision_note}
        {draft && canSubmit && <div className="muted" style={{ fontSize: 12 }}>{t("صحّح المستند ثم أعد رفعه للاعتماد.", "Correct the document and submit it again.")}</div>}</div>}
      {latest?.status === "cancelled" && <div className="panel-body muted">{t("سُحب آخر طلب اعتماد", "The last request was withdrawn")}{latest.decision_note ? `: ${latest.decision_note}` : ""}</div>}
      {latest && steps.length > 0 && <div className="tbl-wrap"><table className="tbl">
        <thead><tr><th>{docType === "payroll_run" ? t("القسم", "Department") : t("المرحلة", "Step")}</th><th>{t("المعتمد", "Approver")}</th>
          {docType === "payroll_run" && <th className="n">{t("الصافي", "Net")}</th>}<th>{t("الحالة", "Status")}</th><th>{t("القرار", "Decision")}</th></tr></thead>
        <tbody>{steps.map((s) => {
          const [k, label] = STEP_STATUS(t)[s.status] || ["", s.status];
          return <tr key={s.id}>
            <td>{s.name_ar}</td>
            <td>{s.approver_name || (s.approver_perm ? "—" : <span className="muted">{t("لا يوجد مدير — يعتمده المالك", "No manager — the owner approves")}</span>)}</td>
            {docType === "payroll_run" && <td className="n"><Money v={s.amount} currency={null} /></td>}
            <td><Badge kind={k}>{label}</Badge></td>
            <td>{s.decided_name && <>{s.decided_name}{s.on_behalf && <span className="muted"> {t("(نيابةً)", "(on behalf)")}</span>}{s.self_approval && <Badge kind="warn">{t("اعتماد ذاتي", "Self-approval")}</Badge>} <span className="muted" style={{ fontSize: 12 }}>{when(s.decided_at)}</span></>}
              {s.note && <div className="muted" style={{ fontSize: 12 }}>{s.note}</div>}</td>
          </tr>;
        })}</tbody>
      </table></div>}
      {ownRequest && <div className="panel-body muted" style={{ fontSize: 12 }}>{isOwner && !blockSelf
        ? t("رفعت هذا الطلب بنفسك: بصفتك المالك يمكنك اعتماده، ويُسجَّل «اعتماداً ذاتياً» في السجل.", "You submitted this request: as the owner you may approve it; it is recorded as a self-approval.")
        : t(`رفعت هذا الطلب بنفسك، فلا يمكنك اعتماده — يعتمده معتمد آخر${isOwner ? " (سياسة «منع اعتماد المنشئ لمستنده» مفعّلة)" : ""}. لتعديله اسحب الطلب.`,
            `You submitted this request, so you cannot approve it — another approver decides${isOwner ? " (the “no self-approval” policy is on)" : ""}. Withdraw it to make changes.`)}</div>}
      {personSteps && live?.status === "pending" && <div className="panel-body muted" style={{ fontSize: 12 }}>
        {t("يعتمد كل مدير أسطر قسمه من قائمة «الاعتمادات المطلوبة مني». المالك (أو من لديه صلاحية الاعتماد نيابةً) يعتمد عن أي قسم.",
          "Each manager approves their department from “Waiting for my approval”. The owner can approve for any department.")}</div>}
      {showHistory && <div className="tbl-wrap"><table className="tbl">
        <thead><tr><th>{t("التاريخ", "When")}</th><th>{t("الإجراء", "Action")}</th><th>{t("بواسطة", "By")}</th><th>{t("الملاحظة", "Note")}</th></tr></thead>
        <tbody>{events.map((e) => <tr key={e.id}>
          <td className="mono">{when(e.at)}</td>
          <td>{ACTIONS(t)[e.action] || e.action}{e.step_id && <span className="muted"> — {steps.find((s) => s.id === e.step_id)?.name_ar || ""}</span>}</td>
          <td>{e.actor_name || "—"}{e.on_behalf && <span className="muted"> {t("(نيابةً)", "(on behalf)")}</span>}{e.self_approval && <span className="muted"> {t("(اعتماد ذاتي — المالك)", "(owner self-approval)")}</span>}</td><td>{e.note || ""}</td></tr>)}</tbody>
      </table></div>}
      {deciding && <DecideModal deciding={deciding} onClose={() => setDeciding(null)} onDone={() => { setDeciding(null); reload(); }} />}
    </Panel>
  );
}

/* ── inbox: الاعتمادات المطلوبة مني ───────────────────────────────────── */
export function Approvals() {
  const { t, lang, branches } = useApp();
  const multi = usesBranches(branches);           // every branch of the company (0054: one badge per approval)
  const branchBadge = (r) => { const b = approvalBranchBadge(r, { multi, lang }); return b && <> <Badge kind={b.companyWide ? "info" : ""}>{b.label}</Badge></>; };
  const list = useData(() => rpc("my_approvals"), []);
  const [open, setOpen] = useState(null);        // a row of my_approvals()
  const [deciding, setDeciding] = useState(null);
  const details = useData(() => (open ? rpc("approval_step_details", { p_step: open.step_id }) : Promise.resolve(null)), [open?.step_id]);
  const types = DOC_TYPES(t);
  const f = useListFilter(list.data, Object.entries(types).map(([k, label]) => ({ key: k, label, test: (r) => r.doc_type === k })), { param: "type" });
  const done = () => { setDeciding(null); setOpen(null); list.reload(); window.dispatchEvent(new Event("gdx-approvals")); };

  return (
    <>
      <PageHead title={t("الاعتمادات المطلوبة مني", "Waiting for my approval")}
        sub={t("المستخلصات ومسيّرات الرواتب وطلبات وأوامر الشراء التي تنتظر قرارك. الرفض يحتاج سبباً يظهر لمن أعدّ المستند.", "Billings, payroll runs and purchase requests / orders waiting for your decision. A rejection needs a reason the preparer sees.")} />
      <Panel pad={false}>
        <Table rows={f.rows} loading={list.loading} toolbar={f.bar} onRow={(r) => setOpen(r)} exportable={false}
          empty={f.empty({ title: t("لا شيء بانتظار اعتمادك", "Nothing is waiting for your approval"),
            hint: t("تظهر هنا المستخلصات ومسيّرات الرواتب عندما تُرفع لاعتمادك.", "Billings and payroll runs show up here when they are submitted to you.") })} columns={[
            { key: "doc_type", label: t("النوع", "Type"), caption: true, render: (r) => types[r.doc_type] || r.doc_type },
            { key: "doc_label", label: t("المستند", "Document"), primary: true, render: (r) => <>{r.doc_label}{branchBadge(r)}</> },
            { key: "step", label: t("القسم / المرحلة", "Department / step"), secondary: true, render: (r) => <>{r.step_name_ar}{r.on_behalf && <div className="muted" style={{ fontSize: 12 }}>{r.approver_name ? t(`نيابةً عن ${r.approver_name}`, `On behalf of ${r.approver_name}`) : t("لا يوجد مدير — نيابةً", "No manager — on behalf")}</div>}</> },
            { key: "amount", label: t("المبلغ", "Amount"), type: "money", render: (r) => (r.doc_type === "timesheet" ? `${Number(r.amount)} ${t("ساعة", "h")}` : r.amount == null ? "—" : <Money v={r.amount} currency={null} />) },
            { key: "submitted_name", label: t("رفعه", "Submitted by"), render: (r) => <>{r.submitted_name || "—"}<div className="muted" style={{ fontSize: 12 }}>{when(r.submitted_at)}</div></> },
          ]} />
      </Panel>
      {open && !deciding && <Modal wide title={`${types[open.doc_type] || ""} — ${open.doc_label || ""}`} onClose={() => setOpen(null)}
        footer={<>
          <a className="btn ghost" href={`#${open.link}`} onClick={() => setOpen(null)}>{t("فتح المستند", "Open document")}</a>
          <span style={{ flex: 1 }} />
          <button className="btn danger" onClick={() => setDeciding({ approve: false, stepId: open.step_id })}>{t("رفض", "Reject")}</button>
          <button className="btn primary" onClick={() => setDeciding({ approve: true, stepId: open.step_id })}>{open.on_behalf ? t("اعتماد نيابةً", "Approve on behalf") : t("اعتماد", "Approve")}</button></>}>
        <p><b>{open.step_name_ar}</b>{branchBadge(open)} · {open.doc_type === "timesheet" ? <>{t("الساعات", "Hours")}: {Number(open.amount)}</> : open.amount == null ? null : <>{t("المبلغ", "Amount")}: <Money v={open.amount} /></>}{open.submit_note && <><br /><span className="muted">{t("ملاحظة الرافع:", "Note:")} {open.submit_note}</span></>}</p>
        {!details.data ? <div className="muted">{t("جارِ التحميل…", "Loading…")}</div> : ["purchase_request", "purchase_order"].includes(open.doc_type)
          ? <Table rows={details.data} exportable={false} columns={[
              { key: "item_no", label: "#" }, { key: "description", label: t("الوصف", "Description") }, { key: "unit", label: t("الوحدة", "Unit") },
              { key: "quantity", label: t("الكمية", "Qty"), type: "num" },
              { key: "unit_price", label: open.doc_type === "purchase_request" ? t("السعر التقديري", "Est. price") : t("السعر", "Price"), type: "money" },
              { key: "amount", label: t("المبلغ", "Amount"), type: "money" }]} />
          : ["leave_request", "ess_request"].includes(open.doc_type)
          ? <dl className="me-kv">{details.data.filter((x) => x.value != null && x.value !== "").map((x, i) => (
              <div key={i}><dt>{x.key && DATA_FIELDS[x.key] ? t(...DATA_FIELDS[x.key]) : t(x.label_ar, x.label_en)}</dt><dd>{String(x.value)}</dd></div>))}</dl>
          : open.doc_type === "timesheet"
          ? <Table rows={details.data} exportable={false} columns={[
              { key: "work_date", label: t("اليوم", "Day"), type: "date" }, { key: "project", label: t("المشروع", "Project") },
              { key: "boq_item", label: t("البند", "Item") }, { key: "cost_code", label: t("رمز التكلفة", "Cost code") },
              { key: "hours", label: t("الساعات", "Hours"), type: "num" }]} />
          : open.doc_type === "payroll_run"
          ? <Table rows={details.data} exportable={false} columns={[
              { key: "code", label: t("الرقم", "No.") }, { key: "name", label: t("الموظف", "Employee") }, { key: "job_title", label: t("الوظيفة", "Job") },
              { key: "gross", label: t("الإجمالي", "Gross"), type: "money" }, { key: "deductions", label: t("الخصومات", "Deductions"), type: "money" },
              { key: "net", label: t("الصافي", "Net"), type: "money" }]} />
          : <Table rows={details.data} exportable={false} columns={[
              { key: "item_no", label: t("البند", "Item") }, { key: "description", label: t("الوصف", "Description") },
              { key: "contract_qty", label: t("كمية العقد", "Contract"), type: "num" }, { key: "previous_qty", label: t("السابق", "Previous"), type: "num" },
              { key: "cumulative_qty", label: t("التراكمي", "Cumulative"), type: "num" }, { key: "amount", label: t("قيمة الفترة", "Amount"), type: "money" }]} />}
      </Modal>}
      {deciding && <DecideModal deciding={{ ...deciding, title: open ? `${open.doc_label} — ${open.step_name_ar}` : null }} onClose={() => setDeciding(null)} onDone={done} />}
    </>
  );
}

/* ── settings: on / off per document type ─────────────────────────────── */
export function ApprovalSettings() {
  const { t } = useApp();
  const [act, busy] = useAction();
  const d = useData(() => run(supabase.from("approval_settings").select("*")), []);
  const pol = useData(() => run(supabase.from("approval_policies").select("*").maybeSingle()).catch(() => null), []);   // 0057
  const on = (k) => Boolean((d.data || []).find((r) => r.doc_type === k)?.enabled);
  async function toggle(k) {
    if (await act(async () => { await rpc("set_approval_workflow", { p_doc_type: k, p_enabled: !on(k) }); return true; }, t("تم الحفظ", "Saved"))) d.reload();
  }
  const blockSelf = Boolean(pol.data?.block_self_approval);
  async function togglePolicy() {
    const msg = blockSelf
      ? t("إيقاف «منع اعتماد المنشئ لمستنده»؟ يعود المالك قادراً على اعتماد ما رفعه بنفسه (يُسجَّل «اعتماداً ذاتياً»).", "Turn the policy off? The owner may approve their own submissions again (recorded as self-approvals).")
      : t("تفعيل «منع اعتماد المنشئ لمستنده»؟ لن يعتمد أحد — ولا المالك، ولا نيابةً — أي مرحلة في طلب رفعه بنفسه. تأكد أن لكل نوع مستند معتمداً آخر.",
          "Turn the policy on? Nobody — not even the owner, nor on behalf — will decide any step of a request they submitted. Make sure each document type has another approver.");
    if (!await confirmDialog(msg)) return;
    if (await act(async () => { await rpc("set_approval_policy", { p_block_self: !blockSelf }); return true; }, t("تم الحفظ", "Saved"))) pol.reload();
  }
  const rows = [
    ["progress_billing", t("المستخلصات: يعدّها مدير المشروع ويرفعها، وتعتمدها المالية (صلاحية «اعتماد المستخلصات») قبل إنشاء الفاتورة.",
      "Progress billings: the project manager submits, finance approves before the invoice is created.")],
    ["payroll_run", t("مسيّرات الرواتب: يعتمد مدير كل قسم أسطر موظفيه (رئيس الوحدة في الهيكل التنظيمي)، والمالك يعتمد عن أي قسم، ثم «اعتماد» المسيّر وترحيله كالمعتاد.",
      "Payroll runs: each unit head approves their people's lines, the owner can approve for any department, then the run is approved and posted as usual.")],
    ["purchase_request", t("طلبات الشراء: يرفعها مدير المشروع أو المشتريات، ويعتمدها صاحب صلاحية «اعتماد طلبات وأوامر الشراء» قبل طلب العروض أو إصدار الأمر.",
      "Purchase requests: submitted by the project manager or purchasing, approved by a holder of “Approve purchase requests and orders” before quotes or orders.")],
    ["purchase_order", t("أوامر الشراء: تُعتمد قبل إرسالها للمورد وتُرقّم عند الاعتماد؛ الأوامر الأقل من حد الاعتماد (إعدادات المشتريات) تُعتمد مباشرة.",
      "Purchase orders: approved before they go to the vendor and numbered on approval; orders below the threshold (purchasing settings) are approved directly.")],
    ["timesheet", t("جداول الساعات: يعتمد مدير كل مشروع ساعات مشروعه (وإلا رئيس وحدة الموظف، وإلا صاحب صلاحية «اعتماد جداول الساعات»)، ولا يعتمد أحد ما رفعه بنفسه. بدون المسار تُعتمد عند الرفع.",
      "Timesheets: each project's manager approves its hours (else the employee's unit head, else holders of “Approve timesheets”); nobody approves their own submission. Off: approved when submitted.")],
  ];
  return (
    <Panel title={t("مسار الاعتماد", "Approval workflow")}>
      <div className="grid" style={{ gap: 10 }}>
        {rows.map(([k, desc]) => <label key={k} className="row" style={{ gap: 10, alignItems: "flex-start" }}>
          <input type="checkbox" style={{ width: "auto", marginTop: 4 }} checked={on(k)} disabled={busy || !d.data} onChange={() => toggle(k)} />
          <span><b>{DOC_TYPES(t)[k]}</b> — <span className="muted">{desc}</span></span></label>)}
        <div className="muted" style={{ fontSize: 12 }}>{t("يُعرف حساب مدير القسم من البريد الإلكتروني في بطاقته كموظف: يجب أن يطابق بريد دخوله ويكون مستخدماً في الشركة.",
          "A department head is matched to their login by the e-mail on their employee record — it must be the e-mail they sign in with.")}</div>
        <div className="muted" style={{ fontSize: 12 }}>{t("النوع غير المفعّل يُعتمد مباشرةً: «رفع» طلب الشراء أو أمر الشراء يعتمده بصلاحية «اعتماد طلبات وأوامر الشراء»، و«حفظ ورفع» جدول الساعات يعتمده باسم من رفعه.",
          "A type that is off is approved directly: submitting a purchase request or order approves it (needs “Approve purchase requests and orders”); submitting a timesheet approves it in the submitter's name.")}</div>
        <div className="section-title">{t("سياسة الاعتماد", "Approval policy")}</div>
        <label className="row" style={{ gap: 10, alignItems: "flex-start" }} data-testid="block-self-approval">
          <input type="checkbox" style={{ width: "auto", marginTop: 4 }} checked={blockSelf} disabled={busy || pol.loading} onChange={togglePolicy} />
          <span><b>{t("منع اعتماد المنشئ لمستنده", "Prevent self-approval")}</b> — <span className="muted">{t(
            "عند التفعيل لا يعتمد من رفع الطلب أي مرحلة فيه — ولا المالك، ولا الاعتماد نيابةً؛ يعتمده معتمد آخر أو يسحبه. عند الإيقاف (الافتراضي) لا يعتمد أحد طلبه إلا المالك، ويُسجَّل «اعتماداً ذاتياً». تنطبق على المستندات التي فُعّل لها المسار أعلاه.",
            "On: whoever submitted a request cannot decide any of its steps — not the owner, not on behalf; another approver decides or they withdraw it. Off (default): nobody approves their own request except the owner, recorded as a self-approval. Applies to the document types whose workflow is on above.")}</span></span></label>
      </div>
    </Panel>
  );
}
