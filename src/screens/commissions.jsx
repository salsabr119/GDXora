// «عمولات الوسطاء» — referral commissions: agreements, accrued entries (approve → pay), agent statement,
// and the «العمولات» tab of a project. Accrual, validity, ledger and payout rules live in Postgres (0042).
import { useEffect, useMemo, useState } from "react";
import { rpc } from "../supabase.js";
import { useApp, useData, useAction, Issues, useIssues, PageHead, Panel, Table, Money, DateText, StatusBadge, Field, Modal, Tabs, Select,
         go, goBack, replacePath, Loading, NoPermission, useDirtyGuard, confirmDialog, counted } from "../ui.jsx";
import { SaveContext } from "../branches.jsx";
import { editorMode } from "../lib/editorMode.js";
import { useListFilter } from "../filters.jsx";
import * as L from "../lookups.js";
import { today } from "../lib/format.js";
import { withParam } from "../lib/filters.js";
import { TRIGGERS, MILESTONE_ON, basisFor, splitCommission, partyRates, milestoneTotal, agreementState, daysLeft,
         agreementProblems, summarize, payoutSelection, coversProject } from "../lib/commissions.js";

const triggerLabel = (k, t) => ({
  on_award: t("عند الترسية (من قيمة العقد)", "On award (of the contract value)"),
  on_advance: t("عند استلام الدفعة المقدمة (من قيمة العقد)", "On the advance payment (of the contract value)"),
  milestones: t("على دفعات (من قيمة العقد)", "In milestones (of the contract value)"),
  per_invoice: t("مع كل فاتورة / مستخلص (من المفوتر)", "With each invoice / billing (of the invoiced)"),
  per_collection: t("مع كل تحصيل (من المحصّل)", "With each collection (of the collected)"),
})[k] || k;
const triggerShort = (k, t) => ({ on_award: t("الترسية", "Award"), on_advance: t("الدفعة المقدمة", "Advance"), milestones: t("دفعات", "Milestones"),
  per_invoice: t("كل فاتورة", "Per invoice"), per_collection: t("كل تحصيل", "Per collection") })[k] || k;
const milestoneOnLabel = (k, t) => ({ award: t("الترسية", "Award"), advance: t("الدفعة المقدمة", "Advance"), completion: t("إنجاز المشروع", "Completion"),
  manual: t("يُسجّل يدوياً", "Recorded by hand") })[k] || k;
const sourceLabel = (k, t) => ({ award: t("ترسية", "Award"), advance: t("دفعة مقدمة", "Advance"), milestone: t("دفعة", "Milestone"),
  invoice: t("فاتورة", "Invoice"), debit_note: t("إشعار مدين", "Debit note"), credit_note: t("إشعار دائن", "Credit note"), collection: t("تحصيل", "Collection") })[k] || k;
const pct = (v) => `${Number(v || 0).toLocaleString("en", { maximumFractionDigits: 4 })}%`;

/* ── entries: list with selection, approve, payout, cancel ─────────────── */
function PayoutModal({ entries, onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [f, setF] = useState({ mode: "voucher", date: today(), method: "bank_transfer", account_id: null, tax_code_id: null, vendor_ref: "", reference: "" });
  const lk = useData(async () => ({ cash: await L.accounts({ cash: true }).catch(() => []), tax: await L.taxCodes().catch(() => []) }), []);
  const sel = payoutSelection(entries, t);
  async function submit() {
    const out = [...sel.problems];
    if (f.mode === "voucher" && !f.account_id) out.push({ key: "account", msg: t("اختر الصندوق أو البنك", "Choose the cash or bank account") });
    if (!f.date) out.push({ key: "date", msg: t("أدخل التاريخ", "Enter the date") });
    if (!iss.check(out)) return;
    const ids = entries.map((e) => e.id);
    if (f.mode === "voucher") {
      const id = await act(() => rpc("commission_payout_voucher", { p_entries: ids, p_account: f.account_id, p_date: f.date, p_method: f.method, p_reference: f.reference || null }),
        t("أُنشئ سند صرف (مسودة)\nرحّله من «سندات القبض والصرف» لتصبح العمولات مدفوعة.", "Draft payment voucher created — post it to mark the commissions paid"));
      if (id) { onDone(); go("/finance/payments"); }
    } else {
      const id = await act(() => rpc("commission_payout_bill", { p_entries: ids, p_vendor_ref: f.vendor_ref || null, p_date: f.date, p_tax_code: f.tax_code_id || null }),
        t("أُنشئت فاتورة مورد (مسودة) من الوسيط\nراجعها ثم «ترحيل».", "Draft vendor bill created — review and post it"));
      if (id) { onDone(); go(`/finance/bills/${id}`); }
    }
  }
  return (
    <Modal title={t("صرف العمولات", "Pay commissions")} onClose={onClose}
      footer={<><span style={{ flex: 1 }} /><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button>
        <button className="btn primary" onClick={submit} disabled={busy}>{t("إنشاء المستند", "Create document")}</button></>}>
      <Issues issues={iss.issues} />
      <div className="alert note">{t("العمولات المختارة", "Selected commissions")}: {entries.length} — {t("الصافي", "Net")} <b><Money v={sel.total} /></b>
        {entries[0]?.payee_name && <> — {entries[0].payee_name}</>}</div>
      <div className="form">
        <Field label={t("طريقة الصرف", "Pay through")} wide>
          <Select value={f.mode} onChange={(v) => setF({ ...f, mode: v || "voucher" })} options={[
            { id: "voucher", label: t("سند صرف على حساب العمولات المستحقة", "Payment voucher against commissions payable") },
            { id: "bill", label: t("فاتورة من الوسيط (مع ضريبة إن وُجدت)", "The agent's bill (with VAT if any)") }]} /></Field>
        <Field label={t("التاريخ", "Date")} required invalid={iss.has("date")}><input type="date" value={f.date || ""} onChange={(e) => setF({ ...f, date: e.target.value })} /></Field>
        {f.mode === "voucher" ? <>
          <Field label={t("من الصندوق / البنك", "From cash / bank")} required invalid={iss.has("account")}>
            <Select value={f.account_id} onChange={(v) => setF({ ...f, account_id: v })} options={lk.data?.cash || []} /></Field>
          <Field label={t("طريقة الدفع", "Method")}><Select value={f.method} onChange={(v) => setF({ ...f, method: v || "bank_transfer" })} options={[
            { id: "bank_transfer", label: t("تحويل بنكي", "Bank transfer") }, { id: "cheque", label: t("شيك", "Cheque") }, { id: "cash", label: t("نقداً", "Cash") }]} /></Field>
          <Field label={t("المرجع", "Reference")}><input value={f.reference} onChange={(e) => setF({ ...f, reference: e.target.value })} dir="ltr" /></Field>
        </> : <>
          <Field label={t("رقم فاتورة الوسيط", "Agent's invoice no.")}><input value={f.vendor_ref} onChange={(e) => setF({ ...f, vendor_ref: e.target.value })} dir="ltr" /></Field>
          <Field label={t("الضريبة", "VAT")} hint={t("اتركها فارغة إن لم يكن الوسيط مسجلاً في الضريبة", "Leave empty when the agent is not VAT-registered")}>
            <Select value={f.tax_code_id} onChange={(v) => setF({ ...f, tax_code_id: v })} options={lk.data?.tax || []} /></Field>
        </>}
      </div>
    </Modal>
  );
}

function CancelModal({ entry, onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [reason, setReason] = useState("");
  async function submit() {
    if (!iss.check(reason.trim() ? [] : [{ key: "reason", msg: t("أدخل سبب الإلغاء", "Enter the reason") }])) return;
    if (await act(async () => { await rpc("cancel_commission_entry", { p_entry: entry.id, p_reason: reason }); return true; },
      t("أُلغيت العمولة وعُكس قيدها", "Commission cancelled and its journal reversed"))) onDone();
  }
  return (
    <Modal title={t("إلغاء عمولة", "Cancel a commission")} onClose={onClose}
      footer={<><span style={{ flex: 1 }} /><button className="btn" onClick={onClose}>{t("تراجع", "Back")}</button>
        <button className="btn danger" onClick={submit} disabled={busy}>{t("إلغاء العمولة", "Cancel commission")}</button></>}>
      <Issues issues={iss.issues} />
      <p>{entry.payee_name} — <Money v={entry.amount} /> ({sourceLabel(entry.source_type, t)} {entry.label})</p>
      <p className="muted">{t("لا تُحتسب عمولة لهذا المصدر مرة أخرى بعد الإلغاء.", "This source will not accrue a commission again.")}</p>
      <Field label={t("السبب", "Reason")} required invalid={iss.has("reason")} wide><input value={reason} onChange={(e) => setReason(e.target.value)} /></Field>
    </Modal>
  );
}

/** the entries table: chips by status, tick rows to approve / pay; rows = commission_entries_list() */
export function EntriesPanel({ rows, loading, onChange, showProject = true, showAgreement = true, param = "status" }) {
  const { t, can } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [picked, setPicked] = useState(() => new Set());
  const [payout, setPayout] = useState(null);
  const [cancel, setCancel] = useState(null);
  const f = useListFilter(rows, [
    { key: "accrued", label: t("مستحقة — بانتظار الاعتماد", "Accrued — awaiting approval"), test: (e) => e.status === "accrued" },
    { key: "approved", label: t("معتمدة — لم تُصرف", "Approved — unpaid"), kind: "bad", test: (e) => e.status === "approved" },
    { key: "paid", label: t("مدفوعة", "Paid"), test: (e) => e.status === "paid" },
    { key: "cancelled", label: t("ملغاة", "Cancelled"), test: (e) => e.status === "cancelled" }], { param });
  useEffect(() => { setPicked(new Set()); }, [rows]);
  const chosen = (rows || []).filter((e) => picked.has(e.id));
  const toggle = (id) => setPicked((s) => { const n = new Set(s); if (n.has(id)) n.delete(id); else n.add(id); return n; });
  const sum = summarize(f.rows);
  const canApprove = can("commissions.approve"), canPay = can("commissions.manage") && can("finance.manage");

  async function approve() {
    const bad = chosen.filter((e) => e.status !== "accrued");
    if (!iss.check([...(chosen.length ? [] : [t("اختر العمولات المراد اعتمادها", "Choose the commissions to approve")]),
                    ...(bad.length ? [t("تُعتمد العمولات المستحقة فقط (غير المعتمدة بعد)", "Only accrued commissions can be approved")] : [])])) return;
    if (!await confirmDialog(t(`اعتماد ${chosen.length} عمولة للصرف؟`, `Approve ${chosen.length} commissions for payment?`))) return;
    if (await act(() => rpc("approve_commission_entries", { p_entries: chosen.map((e) => e.id) }), t("تم الاعتماد", "Approved")) !== undefined) onChange?.();
  }
  function pay() {
    const s = payoutSelection(chosen, t);
    if (!iss.check(s.problems)) return;
    iss.clear(); setPayout(chosen);
  }
  const doc = (e) => (e.payment_number || e.bill_number
    ? <a className="mono" href={e.payment_id ? "#/finance/payments" : `#/finance/bills/${e.bill_id}`} onClick={(ev) => ev.stopPropagation()}>
        {e.payment_number || e.bill_number}</a>
    : e.payment_id || e.bill_id ? <span className="muted">{t("مسودة صرف", "Draft payout")}</span> : "—");
  return (
    <>
      <Issues issues={iss.issues} />
      <div className="grid k4" style={{ marginBottom: 12 }}>
        <div className="panel kpi"><div className="l">{t("مستحقة بانتظار الاعتماد", "Accrued, to approve")}</div><div className="v"><Money v={sum.accrued} /></div></div>
        <div className="panel kpi"><div className="l">{t("معتمدة لم تُصرف", "Approved, unpaid")}</div><div className="v"><Money v={sum.approved} /></div></div>
        <div className="panel kpi"><div className="l">{t("مدفوعة", "Paid")}</div><div className="v"><Money v={sum.paid} /></div></div>
        <div className="panel kpi"><div className="l">{t("الرصيد المستحق للوسطاء", "Balance owed")}</div><div className="v"><Money v={sum.balance} /></div></div>
      </div>
      <Panel pad={false} actions={(canApprove || canPay) && <span className="row">
        {canApprove && <button className="btn sm" onClick={approve} disabled={busy}>{t("اعتماد المحدد", "Approve selected")}{chosen.length ? ` (${chosen.length})` : ""}</button>}
        {canPay && <button className="btn sm primary" onClick={pay} disabled={busy}>{t("صرف المحدد", "Pay selected")}</button>}</span>}
        title={t("العمولات المستحقة", "Commission entries")}>
        <Table rows={f.rows} loading={loading} toolbar={f.bar} exportName={t("العمولات", "Commissions")}
          empty={f.empty({ title: t("لا توجد عمولات بعد", "No commissions yet"),
            hint: t("تُحتسب العمولات تلقائياً من الفواتير والتحصيلات والترسية حسب الاتفاقيات النشطة.", "Commissions accrue automatically from invoices, collections and awards under active agreements.") })}
          columns={[
            ...((canApprove || canPay) ? [{ key: "pick", label: "", exportValue: () => "", render: (e) => (e.status === "accrued" || e.status === "approved") && !e.payment_id && !e.bill_id
              ? <input type="checkbox" aria-label={t("اختيار", "Select")} checked={picked.has(e.id)} onClick={(ev) => ev.stopPropagation()} onChange={() => toggle(e.id)} /> : null }] : []),
            { key: "entry_date", label: t("التاريخ", "Date"), type: "date" },
            { key: "payee_name", label: t("المستفيد", "Payee"), primary: true, render: (e) => <>{e.payee_name}{e.party_role === "second" && <span className="muted"> · {t("طرف ثانٍ", "2nd party")}</span>}</> },
            ...(showAgreement ? [{ key: "agreement_number", label: t("الاتفاقية", "Agreement"), render: (e) => <a className="mono" href={`#/finance/commissions/${e.agreement_id}`} onClick={(ev) => ev.stopPropagation()}>{e.agreement_number}</a> }] : []),
            ...(showProject ? [{ key: "project_code", label: t("المشروع", "Project"), secondary: true, render: (e) => e.project_name || "—" }] : []),
            { key: "src", label: t("المصدر", "Source"), exportValue: (e) => `${sourceLabel(e.source_type, t)} ${e.label || ""}`, render: (e) => <>{sourceLabel(e.source_type, t)} <span className="mono">{e.label}</span></> },
            { key: "base_amount", label: t("الأساس", "Base"), type: "money", hideOnMobile: true },
            { key: "rate", label: t("النسبة", "Rate"), n: true, render: (e) => pct(e.rate) },
            { key: "amount", label: t("العمولة", "Commission"), type: "money" },
            { key: "due_date", label: t("الاستحقاق", "Due"), type: "date", hideOnMobile: true },
            { key: "status", label: t("الحالة", "Status"), badge: true, render: (e) => <StatusBadge status={e.status} /> },
            { key: "doc", label: t("مستند الصرف", "Payout"), exportValue: (e) => e.payment_number || e.bill_number || "", render: doc },
            ...(canApprove ? [{ key: "x", label: "", exportValue: () => "", render: (e) => (e.status === "accrued" || e.status === "approved") && !e.payment_id && !e.bill_id
              ? <button className="btn sm ghost" onClick={(ev) => { ev.stopPropagation(); setCancel(e); }}>{t("إلغاء", "Cancel")}</button> : null }] : []),
          ]} />
      </Panel>
      {payout && <PayoutModal entries={payout} onClose={() => setPayout(null)} onDone={() => { setPayout(null); onChange?.(); }} />}
      {cancel && <CancelModal entry={cancel} onClose={() => setCancel(null)} onDone={() => { setCancel(null); onChange?.(); }} />}
    </>
  );
}

/* ── the commissions page ─────────────────────────────────────────────── */
export function Commissions() {
  const { t, can } = useApp();
  const q = new URLSearchParams(window.location.hash.split("?")[1] || "");
  const [tab, setTabState] = useState(["agreements", "entries", "statement"].includes(q.get("tab")) ? q.get("tab") : "agreements");
  const setTab = (k) => { setTabState(k); replacePath(withParam(window.location.hash, "tab", k)); };
  const day = today();
  const ag = useData(() => rpc("commission_agreements_list"), []);
  const en = useData(() => rpc("commission_entries_list", {}), []);
  const st = useData(() => rpc("commission_statement"), []);
  const reload = () => { ag.reload(); en.reload(); st.reload(); };
  const rows = useMemo(() => (ag.data || []).map((a) => ({ ...a, state: agreementState(a, day) })), [ag.data, day]);
  const fa = useListFilter(rows, [
    { key: "active", label: t("نشطة", "Active"), test: (a) => a.state === "active" },
    { key: "expiring", label: t("تنتهي خلال 30 يوماً", "Ending within 30 days"), kind: "bad", test: (a) => a.state === "active" && daysLeft(a, day) !== null && daysLeft(a, day) <= 30 },
    { key: "draft", label: t("مسودة", "Draft"), test: (a) => a.state === "draft" },
    { key: "expired", label: t("منتهية الصلاحية", "Expired"), test: (a) => a.state === "expired" },
    { key: "terminated", label: t("منتهية بالإنهاء", "Terminated"), test: (a) => a.state === "terminated" }], { param: "state" });
  const owed = (st.data || []).reduce((n, s) => n + Number(s.balance || 0), 0);
  return (
    <>
      <PageHead title={t("عمولات الوسطاء", "Referral commissions")}
        sub={t("اتفاقيات الوسطاء والشركاء، وعمولاتهم المستحقة تلقائياً من العقود والفواتير والتحصيل", "Broker and partner agreements, with commissions accrued automatically from contracts, invoices and collections")}>
        {can("commissions.manage") && <button className="btn primary fab" onClick={() => go("/finance/commissions/new")}>{t("+ اتفاقية عمولة", "+ Agreement")}</button>}
      </PageHead>
      <Tabs value={tab} onChange={setTab} tabs={[["agreements", counted(t("الاتفاقيات", "Agreements"), rows.length)],
        ["entries", counted(t("العمولات", "Commissions"), (en.data || []).filter((e) => e.status === "approved").length, true)],
        ["statement", t("كشف حساب الوسطاء", "Agent statement")]]} />

      {tab === "agreements" && <Panel pad={false}>
        <Table rows={fa.rows} loading={ag.loading} toolbar={fa.bar} onRow={(a) => go(`/finance/commissions/${a.id}`)} exportName={t("اتفاقيات العمولات", "Commission agreements")}
          empty={fa.empty({ title: t("لا توجد اتفاقيات عمولة بعد", "No commission agreements yet"),
            hint: t("سجّل اتفاقية الوسيط: النسبة، متى تستحق، ومدة الصلاحية — والنظام يحتسب العمولة مع كل مستند.", "Record the broker's agreement — rate, when it is due, validity — and the system accrues it with every document."),
            action: can("commissions.manage") && { label: t("أضف أول اتفاقية", "Add the first agreement"), onClick: () => go("/finance/commissions/new") } })}
          columns={[
            { key: "number", label: t("الرقم", "No."), caption: true, render: (a) => <span className="mono">{a.number}</span> },
            { key: "title", label: t("الاتفاقية", "Agreement"), primary: true },
            { key: "agent_name", label: t("الوسيط", "Agent"), secondary: true, render: (a) => <>{a.agent_name}{a.second_name && <span className="muted"> + {a.second_name} ({pct(a.second_party_share)})</span>}</> },
            { key: "trigger_type", label: t("الاستحقاق", "Due"), render: (a) => triggerShort(a.trigger_type, t) },
            { key: "rate", label: t("النسبة", "Rate"), n: true, render: (a) => pct(a.rate) },
            { key: "valid_to", label: t("الصلاحية حتى", "Valid to"), render: (a) => (a.valid_to ? <DateText v={a.valid_to} /> : t("مفتوحة", "Open")) },
            { key: "accrued", label: t("المستحق", "Accrued"), type: "money" },
            { key: "balance", label: t("غير المدفوع", "Unpaid"), type: "money" },
            { key: "state", label: t("الحالة", "Status"), badge: true, render: (a) => <StatusBadge status={a.state} /> }]} />
      </Panel>}

      {tab === "entries" && <EntriesPanel rows={en.data} loading={en.loading} onChange={reload} />}

      {tab === "statement" && <Panel pad={false} title={t("كشف حساب الوسطاء", "Agent statement")}>
        <Table rows={st.data} loading={st.loading} exportName={t("كشف حساب الوسطاء", "Agent statement")}
          empty={{ title: t("لا توجد عمولات بعد", "No commissions yet") }}
          footer={<><td colSpan={5}>{t("إجمالي المستحق للوسطاء", "Total owed")}</td><td className="n"><Money v={owed} /></td><td colSpan={2} /></>}
          columns={[
            { key: "payee_code", label: t("الرمز", "Code"), caption: true, render: (s) => <span className="mono">{s.payee_code}</span> },
            { key: "payee_name", label: t("الوسيط", "Agent"), primary: true },
            { key: "accrued", label: t("مستحقة", "Accrued"), type: "money" },
            { key: "approved", label: t("معتمدة", "Approved"), type: "money" },
            { key: "paid", label: t("مدفوعة", "Paid"), type: "money" },
            { key: "balance", label: t("الرصيد", "Balance"), type: "money" },
            { key: "in_payout", label: t("على مستند صرف", "On a payout"), type: "money", hideOnMobile: true },
            { key: "entries", label: t("عدد القيود", "Entries"), n: true }]} />
      </Panel>}
    </>
  );
}

/* ── one agreement ────────────────────────────────────────────────────── */
function AgentModal({ onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [f, setF] = useState({ name_ar: "", name_en: "", vat_number: "", phone: "", iban: "" });
  async function submit() {
    const out = [];
    if (!f.name_ar.trim()) out.push({ key: "name_ar", msg: t("أدخل اسم الوسيط", "Enter the agent's name") });
    if (f.vat_number && !/^3\d{13}3$/.test(f.vat_number)) out.push({ key: "vat_number", msg: t("الرقم الضريبي 15 رقماً يبدأ وينتهي بـ 3", "VAT number: 15 digits starting and ending with 3") });
    if (!iss.check(out)) return;
    const id = await act(() => rpc("create_commission_agent", { p: f }), t("أُضيف الوسيط", "Agent added"));
    if (id) onDone(id);
  }
  const set = (k) => (e) => setF({ ...f, [k]: e.target.value });
  return (
    <Modal title={t("وسيط جديد", "New agent")} onClose={onClose}
      footer={<><span style={{ flex: 1 }} /><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button><button className="btn primary" onClick={submit} disabled={busy}>{t("حفظ", "Save")}</button></>}>
      <Issues issues={iss.issues} />
      <p className="muted">{t("يُضاف الوسيط إلى الموردين بعلامة «وسيط» ليُصرف له بسند أو فاتورة مورد.", "The agent is added to vendors flagged «broker», to be paid by voucher or bill.")}</p>
      <div className="form">
        <Field label={t("الاسم (عربي)", "Name (Arabic)")} required invalid={iss.has("name_ar")}><input value={f.name_ar} onChange={set("name_ar")} /></Field>
        <Field label={t("الاسم (إنجليزي)", "Name (English)")}><input value={f.name_en} onChange={set("name_en")} dir="ltr" /></Field>
        <Field label={t("الرقم الضريبي", "VAT number")} invalid={iss.has("vat_number")}><input value={f.vat_number} onChange={set("vat_number")} dir="ltr" /></Field>
        <Field label={t("الجوال", "Phone")}><input value={f.phone} onChange={set("phone")} dir="ltr" /></Field>
        <Field label={t("الآيبان", "IBAN")}><input value={f.iban} onChange={set("iban")} dir="ltr" /></Field>
      </div>
    </Modal>
  );
}

const blankAgreement = () => ({ title: "", agent_id: null, second_party_id: null, second_party_share: 50, trigger_type: "per_invoice", rate: null,
  milestones: [], customer_id: null, project_ids: [], valid_from: today(), valid_to: null, payment_days: 30, contract_ref: "", notes: "", status: "draft" });

export function CommissionAgreement({ params }) {
  const { t, can } = useApp();
  const isNew = params.id === "new";
  const [act, busy] = useAction();
  const iss = useIssues();
  const [form, setForm] = useState(null);
  const [agentFor, setAgentFor] = useState(null);
  const [term, setTerm] = useState(null);
  const [manual, setManual] = useState(null);
  const lk = useData(() => rpc("commission_lookups"), []);
  const d = useData(async () => {
    if (isNew) return null;
    const [list, entries] = await Promise.all([rpc("commission_agreements_list"), rpc("commission_entries_list", { p_agreement: params.id })]);
    return { a: (list || []).find((x) => x.id === params.id), entries };
  }, [params.id]);
  useEffect(() => {
    if (isNew && !form) setForm(blankAgreement());
    if (!isNew && d.data?.a) setForm({ ...d.data.a, second_party_share: d.data.a.second_party_id ? Number(d.data.a.second_party_share) : 50,
                                       milestones: d.data.a.milestones || [], project_ids: d.data.a.project_ids || [] });
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [d.data, isNew]);
  useDirtyGuard(can("commissions.manage") ? form : null, d.data);
  if (isNew && !can("commissions.manage")) return <NoPermission back="/finance/commissions" />;
  if (!lk.data || !form || (!isNew && !d.data)) return <Loading />;
  if (!isNew && !d.data.a) return <Panel>{t("الاتفاقية غير موجودة", "Agreement not found")}</Panel>;

  const manage = can("commissions.manage");
  const state = agreementState(form, today());
  const draft = form.status === "draft" && manage;
  const live = (form.status === "active" || form.status === "expired") && manage;
  const agents = (lk.data.agents || []).map((v) => ({ id: v.id, label: `${v.code ? `${v.code} — ` : ""}${v.name_ar}${v.is_broker ? "" : ` (${t("مورد", "vendor")})`}` }));
  const customers = (lk.data.customers || []).map((c) => ({ id: c.id, label: c.name_ar }));
  const projects = (lk.data.projects || []).filter((p) => !form.customer_id || p.customer_id === form.customer_id);
  const set = (k, v) => setForm({ ...form, [k]: v });
  const rates = partyRates(form.rate, form.second_party_id ? form.second_party_share : 0);
  const example = splitCommission(100000, form.rate, form.second_party_id ? form.second_party_share : 0);
  const ms = form.milestones || [];
  const setMs = (i, patch) => set("milestones", ms.map((m, j) => (j === i ? { ...m, ...patch } : m)));

  async function save(andActivate) {
    if (!iss.check(draft ? agreementProblems(form, t) : [])) return;
    if (andActivate && !await confirmDialog(t("تفعيل الاتفاقية؟\nتُحتسب فوراً عمولات المستندات الواقعة ضمن مدة الصلاحية، ثم تلقائياً مع كل مستند جديد. لا تُعدّل شروطها بعد التفعيل.",
      "Activate the agreement? Documents already inside its validity accrue now, then every new one automatically. Its terms are locked afterwards."))) return;
    const payload = { ...form, id: isNew ? null : params.id, second_party_id: form.second_party_id || null,
                      second_party_share: form.second_party_id ? Number(form.second_party_share) : 0, rate: Number(form.rate),
                      payment_days: Number(form.payment_days || 0), milestones: form.trigger_type === "milestones" ? ms.map((m) => ({ ...m, pct: Number(m.pct) })) : [] };
    const id = await act(async () => {
      const id = await rpc("save_commission_agreement", { p: payload });
      if (andActivate) {
        const r = await rpc("set_commission_agreement_status", { p_id: id, p_status: "active" });
        if (r?.accrued) return { id, accrued: r.accrued };
      }
      return { id };
    }, andActivate ? t("فُعّلت الاتفاقية", "Agreement activated") : t("تم الحفظ", "Saved"));
    if (!id) return;
    if (isNew) go(`/finance/commissions/${id.id}`); else d.reload();
  }
  async function remove() {
    if (!await confirmDialog(t("حذف مسودة الاتفاقية؟", "Delete the draft agreement?"))) return;
    if (await act(async () => { await rpc("delete_commission_agreement", { p_id: params.id }); return true; })) go("/finance/commissions");
  }
  async function terminate() {
    if (!term?.date) { iss.check([t("أدخل تاريخ الإنهاء", "Enter the termination date")]); return; }
    if (await act(async () => { await rpc("set_commission_agreement_status", { p_id: params.id, p_status: "terminated", p_date: term.date }); return true; },
      t("أُنهيت الاتفاقية — لا تُحتسب عمولة لمستند بعد تاريخ الإنهاء", "Agreement terminated"))) { setTerm(null); d.reload(); }
  }
  async function recordManual() {
    if (!manual?.project_id || !manual?.no) { iss.check([t("اختر المشروع والدفعة", "Choose the project and the milestone")]); return; }
    const n = await act(() => rpc("record_commission_milestone", { p_agreement: params.id, p_project: manual.project_id, p_milestone: Number(manual.no), p_date: manual.date || today() }));
    if (n !== undefined) { setManual(null); d.reload(); }
  }
  const ro = !draft;
  return (
    <>
      <PageHead stickyActions title={isNew ? t("اتفاقية عمولة جديدة", "New commission agreement") : `${form.number} — ${form.title}`}
        record={form.number || t("اتفاقية عمولة", "Agreement")} sub={!isNew && <StatusBadge status={state} />}>
        <button className="btn" onClick={() => goBack("/finance/commissions")}>{t("رجوع", "Back")}</button>
        {!isNew && draft && <button className="btn danger" onClick={remove} disabled={busy}>{t("حذف", "Delete")}</button>}
        {(draft || live) && <SaveContext companyWide />}
        {(draft || live) && <button className="btn" onClick={() => save(false)} disabled={busy}>{t("حفظ", "Save")}</button>}
        {draft && <button className="btn primary" onClick={() => save(true)} disabled={busy}>{t("حفظ وتفعيل", "Save & activate")}</button>}
        {live && <button className="btn danger" onClick={() => setTerm({ date: today() })} disabled={busy}>{t("إنهاء الاتفاقية", "Terminate")}</button>}
        {live && form.trigger_type === "milestones" && ms.some((m) => m.on === "manual") &&
          <button className="btn" onClick={() => setManual({ date: today() })}>{t("تسجيل دفعة يدوية", "Record a milestone")}</button>}
      </PageHead>
      <Issues issues={iss.issues} />
      {live && <div className="alert note">{t("الاتفاقية مفعّلة: شروطها ثابتة. يمكن تعديل العنوان وتاريخ الانتهاء ومدة السداد والمرجع والملاحظات.", "The agreement is active: its terms are locked. Title, end date, payment days, reference and notes can change.")}</div>}
      <Panel title={t("الأطراف والشروط", "Parties & terms")}>
        <div className="form">
          <Field label={t("عنوان الاتفاقية", "Title")} required invalid={iss.has("title")} wide>
            <input value={form.title || ""} disabled={!(draft || live)} onChange={(e) => set("title", e.target.value)} /></Field>
          <Field label={t("الوسيط", "Agent")} required invalid={iss.has("agent_id")}
            hint={draft && <button type="button" className="btn sm ghost" onClick={() => setAgentFor("agent_id")}>{t("+ وسيط جديد", "+ New agent")}</button>}>
            <Select value={form.agent_id} disabled={ro} onChange={(v) => set("agent_id", v)} options={agents} /></Field>
          <Field label={t("طرف ثانٍ يقتسم العمولة (اختياري)", "Second party sharing it (optional)")} invalid={iss.has("second_party_id")}
            hint={draft && <button type="button" className="btn sm ghost" onClick={() => setAgentFor("second_party_id")}>{t("+ وسيط جديد", "+ New agent")}</button>}>
            <Select value={form.second_party_id} disabled={ro} onChange={(v) => set("second_party_id", v)} options={agents.filter((a) => a.id !== form.agent_id)} /></Field>
          {form.second_party_id && <Field label={t("حصة الطرف الثاني من العمولة %", "Second party's share of the commission %")} invalid={iss.has("second_party_share")}>
            <input className="num" type="number" step="any" disabled={ro} value={form.second_party_share ?? ""} onChange={(e) => set("second_party_share", e.target.value)} /></Field>}
          <Field label={t("متى تستحق العمولة", "When it is due")} required invalid={iss.has("trigger_type")} wide>
            <Select value={form.trigger_type} disabled={ro} onChange={(v) => set("trigger_type", v)} options={TRIGGERS.map((k) => ({ id: k, label: triggerLabel(k, t) }))} /></Field>
          <Field label={t("نسبة العمولة %", "Commission rate %")} required invalid={iss.has("rate")}
            hint={Number(form.rate) > 0 && (form.second_party_id
              ? t(`الوسيط ${pct(rates.agent)} + الطرف الثاني ${pct(rates.second)} — مثال: 100,000 → ${example.agent} + ${example.second}`, `Agent ${pct(rates.agent)} + second ${pct(rates.second)} — e.g. 100,000 → ${example.agent} + ${example.second}`)
              : t(`مثال: 100,000 → ${example.total}`, `e.g. 100,000 → ${example.total}`))}>
            <input className="num" type="number" step="any" disabled={ro} value={form.rate ?? ""} onChange={(e) => set("rate", e.target.value)} /></Field>
          <Field label={t("الأساس", "Basis")}>
            <input disabled value={{ contract_value: t("قيمة العقد", "Contract value"), invoiced: t("المفوتر (بدون ضريبة)", "Invoiced (excl. VAT)"), collected: t("المحصّل (بدون ضريبة)", "Collected (excl. VAT)") }[basisFor(form.trigger_type)]} /></Field>
          <Field label={t("مدة السداد للوسيط (يوم)", "Pay the agent within (days)")} invalid={iss.has("payment_days")}>
            <input className="num" type="number" disabled={!(draft || live)} value={form.payment_days ?? ""} onChange={(e) => set("payment_days", e.target.value)} /></Field>
        </div>
        {form.trigger_type === "milestones" && <>
          <div className="section-title">{t("دفعات العمولة", "Milestones")} — {milestoneTotal(ms)}%</div>
          {iss.has("milestones") && <div className="alert bad">{t("مجموع النسب يجب أن يكون 100%", "Must add up to 100%")}</div>}
          <div className="tbl-wrap"><table className="tbl edit">
            <thead><tr><th>{t("الدفعة", "Milestone")}</th><th className="n">%</th><th>{t("تستحق عند", "Due on")}</th><th /></tr></thead>
            <tbody>{ms.map((m, i) => <tr key={i} className={iss.has(`ms${i}`) ? "invalid" : ""}>
              <td><input value={m.label || ""} disabled={ro} onChange={(e) => setMs(i, { label: e.target.value })} /></td>
              <td className="n"><input className="num" type="number" step="any" style={{ width: 90 }} disabled={ro} value={m.pct ?? ""} onChange={(e) => setMs(i, { pct: e.target.value })} /></td>
              <td><Select value={m.on} disabled={ro} onChange={(v) => setMs(i, { on: v })} options={MILESTONE_ON.map((k) => ({ id: k, label: milestoneOnLabel(k, t) }))} /></td>
              <td>{!ro && <button className="btn sm ghost" onClick={() => set("milestones", ms.filter((_, j) => j !== i))}>✕</button>}</td></tr>)}</tbody>
          </table></div>
          {!ro && <button className="btn sm" style={{ margin: 8 }} onClick={() => set("milestones", [...ms, { label: "", pct: Math.max(0, 100 - milestoneTotal(ms)), on: ms.length ? "completion" : "award" }])}>
            {t("+ دفعة", "+ Milestone")}</button>}
        </>}
      </Panel>
      <Panel title={t("النطاق والصلاحية", "Scope & validity")}>
        <div className="form">
          <Field label={t("العميل", "Customer")} invalid={iss.has("scope")} hint={t("بلا مشاريع محددة: تشمل كل مشاريع هذا العميل", "With no projects chosen: every project of this customer")}>
            <Select value={form.customer_id} disabled={ro} onChange={(v) => setForm({ ...form, customer_id: v, project_ids: [] })} options={customers} /></Field>
          <Field label={t("تبدأ من", "Valid from")} required invalid={iss.has("valid_from")}>
            <input type="date" disabled={ro} value={form.valid_from || ""} onChange={(e) => set("valid_from", e.target.value || null)} /></Field>
          <Field label={t("تنتهي في (فارغ = مفتوحة)", "Valid to (empty = open)")} invalid={iss.has("valid_to")}>
            <input type="date" disabled={!(draft || live)} value={form.valid_to || ""} onChange={(e) => set("valid_to", e.target.value || null)} /></Field>
          <Field label={t("مرجع العقد الموقّع", "Signed agreement ref.")}>
            <input value={form.contract_ref || ""} disabled={!(draft || live)} onChange={(e) => set("contract_ref", e.target.value)} /></Field>
          <Field label={t("المشاريع (اختياري)", "Projects (optional)")} wide invalid={iss.has("scope")}>
            <div className="chips" role="group">{projects.length ? projects.map((p) => {
              const on = form.project_ids.includes(p.id);
              return <button key={p.id} type="button" className={`chip ${on ? "on" : ""}`} aria-pressed={on} disabled={ro}
                onClick={() => set("project_ids", on ? form.project_ids.filter((x) => x !== p.id) : [...form.project_ids, p.id])}>{p.code} — {p.name_ar}</button>;
            }) : <span className="muted">{t("لا توجد مشاريع", "No projects")}</span>}</div></Field>
          <Field label={t("ملاحظات", "Notes")} wide><textarea rows={2} value={form.notes || ""} disabled={!manage} onChange={(e) => set("notes", e.target.value)} /></Field>
        </div>
        {form.status === "terminated" && <div className="alert warn">{t("أُنهيت في", "Terminated on")} <DateText v={form.terminated_on} /></div>}
      </Panel>
      {!isNew && <EntriesPanel rows={d.data.entries} onChange={d.reload} showAgreement={false} />}

      {agentFor && <AgentModal onClose={() => setAgentFor(null)} onDone={(id) => { set(agentFor, id); setAgentFor(null); lk.reload(); }} />}
      {term && <Modal title={t("إنهاء الاتفاقية", "Terminate the agreement")} onClose={() => setTerm(null)}
        footer={<><span style={{ flex: 1 }} /><button className="btn" onClick={() => setTerm(null)}>{t("تراجع", "Back")}</button>
          <button className="btn danger" onClick={terminate} disabled={busy}>{t("إنهاء", "Terminate")}</button></>}>
        <p>{t("المستندات المؤرخة بعد تاريخ الإنهاء لا تُحتسب لها عمولة. العمولات المحتسبة تبقى.", "Documents dated after the termination accrue nothing; accrued commissions stay.")}</p>
        <Field label={t("تاريخ الإنهاء", "Termination date")}><input type="date" value={term.date || ""} onChange={(e) => setTerm({ date: e.target.value })} /></Field>
      </Modal>}
      {manual && <Modal title={t("تسجيل دفعة عمولة يدوية", "Record a milestone")} onClose={() => setManual(null)}
        footer={<><span style={{ flex: 1 }} /><button className="btn" onClick={() => setManual(null)}>{t("إلغاء", "Cancel")}</button>
          <button className="btn primary" onClick={recordManual} disabled={busy}>{t("تسجيل", "Record")}</button></>}>
        <div className="form">
          <Field label={t("المشروع", "Project")}><Select value={manual.project_id} onChange={(v) => setManual({ ...manual, project_id: v })}
            options={(lk.data.projects || []).filter((p) => coversProject(form, p)).map((p) => ({ id: p.id, label: `${p.code} — ${p.name_ar}` }))} /></Field>
          <Field label={t("الدفعة", "Milestone")}><Select value={manual.no} onChange={(v) => setManual({ ...manual, no: v })}
            options={ms.map((m, i) => ({ m, i })).filter(({ m }) => m.on === "manual").map(({ m, i }) => ({ id: String(i + 1), label: `${m.label} (${m.pct}%)` }))} /></Field>
          <Field label={t("التاريخ", "Date")}><input type="date" value={manual.date || ""} onChange={(e) => setManual({ ...manual, date: e.target.value })} /></Field>
        </div>
      </Modal>}
    </>
  );
}

/* ── «العمولات» tab of a project ──────────────────────────────────────── */
export function ProjectCommissions({ project }) {
  const { t, can } = useApp();
  const d = useData(async () => {
    const [entries, list] = await Promise.all([rpc("commission_entries_list", { p_project: project.id }), rpc("commission_agreements_list")]);
    return { entries, agreements: (list || []).filter((a) => coversProject(a, project)) };
  }, [project.id]);
  if (!d.data) return <Loading />;
  const day = today();
  return (
    <>
      <Panel pad={false} title={t("اتفاقيات العمولة على المشروع", "Commission agreements on this project")}
        actions={can("commissions.manage") && <button className="btn sm primary" onClick={() => go("/finance/commissions/new")}>{t("+ اتفاقية", "+ Agreement")}</button>}>
        <Table rows={d.data.agreements} exportable={false} onRow={(a) => go(`/finance/commissions/${a.id}`)}
          empty={{ title: t("لا توجد اتفاقية عمولة تشمل هذا المشروع", "No commission agreement covers this project") }} columns={[
            { key: "number", label: t("الرقم", "No."), render: (a) => <span className="mono">{a.number}</span> },
            { key: "agent_name", label: t("الوسيط", "Agent"), primary: true, render: (a) => <>{a.agent_name}{a.second_name && ` + ${a.second_name}`}</> },
            { key: "trigger_type", label: t("الاستحقاق", "Due"), render: (a) => triggerShort(a.trigger_type, t) },
            { key: "rate", label: t("النسبة", "Rate"), n: true, render: (a) => pct(a.rate) },
            { key: "state", label: t("الحالة", "Status"), render: (a) => <StatusBadge status={agreementState(a, day)} /> }]} />
      </Panel>
      <EntriesPanel rows={d.data.entries} onChange={d.reload} showProject={false} param="commission" />
    </>
  );
}
