// Purchasing (المشتريات): طلب شراء ← عروض أسعار الموردين ← أمر شراء ← استلام ← فاتورة مورد مطابقة.
// Rules, numbers, statuses and quantities live in 0044_purchasing.sql — the screens call its functions.
// Pure helpers (remaining quantities, tolerances, the comparison grid): src/lib/purchasing.js.
import { forwardRef, useEffect, useMemo, useRef, useState } from "react";
import { supabase, rpc, run } from "../supabase.js";
import { useApp, useData, useAction, Issues, useIssues, PageHead, Panel, Table, Money, StatusBadge, Field, Select, Modal, Badge,
         go, goBack, Loading, NoPermission, confirmDialog, useNarrow, useDirtyGuard } from "../ui.jsx";
import { editorMode } from "../lib/editorMode.js";
import { useListFilter } from "../filters.jsx";
import * as L from "../lookups.js";
import { today, fmtDate, money } from "../lib/format.js";
import { A4Viewer, inlineFor } from "./InvoiceDocument.jsx";
import { docDir, localName, amountInWords, currencyLabel } from "../lib/docLang.js";
import { labelFor, useDocLang, DocLangPicker } from "../docLang.jsx";
import { useLetterhead, letterheadStyle } from "../lib/letterhead.js";
import { BranchField, SaveContext, useBranches, useBranchChips, chipBars, branchColumn, useDocumentOrg } from "../branches.jsx";
import { defaultBranchFor, formatAddress } from "../lib/branches.js";
import { ApprovalBox, useApproval } from "./approvals.jsx";
import { BUDGET_CATS } from "./budget.jsx";
import * as P from "../lib/purchasing.js";

const nameOf = (list, id) => list?.find((x) => x.id === id)?.label || "—";
const qtyTxt = (v) => Number(v || 0).toLocaleString("en", { maximumFractionDigits: 3 });
const labelled = (rows) => (rows || []).map((r) => ({ ...r, label: [r.code, r.name_ar].filter(Boolean).join(" — ") }));
const vendorsLk = async () => labelled(await rpc("lookup_vendors").catch(() => []));
const projectsLk = async () => (await L.projects().catch(() => []));
const itemsLk = async () => (await L.items().catch(() => []));
// the empty RFQ / receipts lists link straight to the documents they start from
const ORDERABLE_REQUESTS = "/purchasing/requests?status=orderable";
const RECEIVABLE_ORDERS = "/purchasing/orders?status=receivable";
const hashParam = (k) => new URLSearchParams(window.location.hash.split("?")[1] || "").get(k);

/* ════════════════════════════════════════════════════════════════════════
   Purchase requests (طلبات الشراء)
   ════════════════════════════════════════════════════════════════════════ */
const prTotal = (r) => (r.purchase_request_lines || []).reduce((n, l) => n + P.lineNet(l.quantity, l.est_unit_price), 0);

export function PurchaseRequests() {
  const { t, can } = useApp();
  const br = useBranches();
  const list = useData(() => run(supabase.from("purchase_requests").select("*, purchase_request_lines(quantity, est_unit_price)")
    .order("created_at", { ascending: false }).limit(1000)), []);
  const lk = useData(async () => ({ projects: await projectsLk() }), []);
  const f = useListFilter(list.data, [
    { key: "draft", label: t("مسودة", "Draft"), test: (r) => r.status === "draft" },
    { key: "submitted", label: t("بانتظار الاعتماد", "Awaiting approval"), test: (r) => r.status === "submitted" },
    { key: "approved", label: t("معتمد — لم يُطلب", "Approved — not ordered"), test: (r) => r.status === "approved" },
    { key: "partially_ordered", label: t("مطلوب جزئياً", "Partially ordered"), test: (r) => r.status === "partially_ordered" },
    { key: "orderable", label: t("قابل للطلب", "Open to order"), test: (r) => P.isOrderableRequest(r) },
    { key: "ordered", label: t("مطلوب بالكامل", "Ordered"), test: (r) => r.status === "ordered" },
    { key: "rejected", label: t("مرفوض", "Rejected"), kind: "bad", test: (r) => r.status === "rejected" },
    { key: "cancelled", label: t("ملغى", "Cancelled"), test: (r) => r.status === "cancelled" }]);
  const fb = useBranchChips(f.rows);
  const manage = can(["purchasing.manage", "projects.manage"]);
  return (
    <>
      <PageHead title={t("طلبات الشراء", "Purchase requests")} sub={t("يطلب الموقع احتياجه، يعتمده المسؤول، ثم تُطلب عروض الأسعار أو يُصدر أمر الشراء", "Sites request what they need; once approved, request quotes or issue the purchase order")}>
        {manage && <button className="btn primary fab" onClick={() => go("/purchasing/requests/new")}>{t("+ طلب شراء", "+ Request")}</button>}
      </PageHead>
      <Panel pad={false}>
        <Table rows={fb.rows} loading={list.loading} toolbar={chipBars(f.bar, fb.bar)} onRow={(r) => go(`/purchasing/requests/${r.id}`)} exportName={t("طلبات الشراء", "Purchase requests")}
          empty={fb.empty(f.empty({ title: t("لا توجد طلبات شراء بعد", "No purchase requests yet"),
            hint: t("أنشئ طلب شراء من بنود جدول الكميات أو بوصف حر، وارفعه للاعتماد.", "Create a request from the BOQ items or free text and submit it for approval."),
            action: manage && { label: t("أنشئ أول طلب شراء", "Create the first request"), onClick: () => go("/purchasing/requests/new") } }))}
          columns={[
            { key: "number", label: t("الرقم", "No."), caption: true, render: (r) => <span className="mono">{r.number || t("مسودة", "Draft")}</span>, exportValue: (r) => r.number || "" },
            { key: "project", label: t("المشروع", "Project"), primary: true, render: (r) => nameOf(lk.data?.projects, r.project_id), exportValue: (r) => nameOf(lk.data?.projects, r.project_id) },
            { key: "requester_name", label: t("الطالب", "Requested by"), secondary: true, render: (r) => r.requester_name || "—" },
            { key: "request_date", label: t("التاريخ", "Date"), type: "date" },
            { key: "needed_by", label: t("مطلوب قبل", "Needed by"), type: "date" },
            ...branchColumn(br, t),
            { key: "est", label: t("التقدير", "Estimate"), n: true, render: (r) => <Money v={prTotal(r)} currency={null} />, exportValue: (r) => prTotal(r) },
            { key: "status", label: t("الحالة", "Status"), badge: true, render: (r) => <StatusBadge status={r.status} /> },
          ]} />
      </Panel>
    </>
  );
}

const blankPrLine = () => ({ description: "", unit: "", quantity: 1, needed_by: "", budget_category: "materials", est_unit_price: 0, boq_item_id: null, item_id: null });

export function PurchaseRequestEditor({ params }) {
  const { t, can } = useApp();
  const br = useBranches();
  const isNew = params.id === "new";
  const [act, busy] = useAction();
  const iss = useIssues();
  const [form, setForm] = useState(null);
  const [boqPick, setBoqPick] = useState(null);       // { items, chosen: Set }
  const [rfqOpen, setRfqOpen] = useState(null);       // { vendors: Set, due }
  const [poOpen, setPoOpen] = useState(null);         // { vendor }
  const lk = useData(async () => ({ projects: await projectsLk(), vendors: await vendorsLk(), items: await itemsLk() }), []);
  const d = useData(async () => {
    if (isNew) return null;
    const r = await run(supabase.from("purchase_requests").select("*").eq("id", params.id).single());
    const lines = await run(supabase.from("purchase_request_lines").select("*").eq("request_id", params.id).order("line_no"));
    const rfqs = await run(supabase.from("purchase_rfqs").select("id, number, status, rfq_date").eq("request_id", params.id)).catch(() => []);
    const pos = await run(supabase.from("purchase_orders").select("id, number, status, vendor_id, total").eq("request_id", params.id)).catch(() => []);
    return { ...r, lines, rfqs, pos };
  }, [params.id]);
  const ap = useApproval("purchase_request", isNew ? null : params.id);
  const manage = can(["purchasing.manage", "projects.manage"]), buyer = can("purchasing.manage");
  const r = d.data;
  const editable = manage && (isNew || ["draft", "rejected"].includes(r?.status));

  useEffect(() => {
    if (form || !lk.data) return;
    if (isNew) {
      const project = hashParam("project");
      setForm({ project_id: project, request_date: today(), needed_by: "", notes: "", lines: [blankPrLine()],
                branch_id: defaultBranchFor({ branches: br.list, projectBranchId: lk.data.projects.find((x) => x.id === project)?.branch_id, userBranchId: br.myBranchId }) });
    } else if (r && editable) setForm({ ...r, needed_by: r.needed_by || "", lines: r.lines.length ? r.lines.map((l) => ({ ...l, needed_by: l.needed_by || "" })) : [blankPrLine()] });
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [lk.data, r]);

  useDirtyGuard(form, r);
  const mode = editorMode({ isNew, canManage: manage, ready: !!lk.data, record: r, form, editable });
  if (mode === "denied") return <NoPermission back="/purchasing/requests" />;
  if (mode === "loading") return <Loading />;
  const reload = () => { setForm(null); d.reload(); ap.reload?.(); };
  const cats = BUDGET_CATS(t);
  const catName = (id) => cats.find((c) => c.id === id)?.label || id;

  /* ── read-only view (a saved request only) ── */
  if (mode === "view") {
    const open = ["approved", "partially_ordered"].includes(r.status);
    async function onCancel() {
      if (!await confirmDialog(t("إلغاء طلب الشراء؟", "Cancel this purchase request?"))) return;
      if (await act(async () => { await rpc("cancel_purchase_request", { p_id: r.id, p_reason: null }); return true; }, t("أُلغي الطلب", "Request cancelled"))) reload();
    }
    async function onWithdraw() {
      if (!await confirmDialog(t("سحب الطلب من الاعتماد؟ يرجع مسودة قابلة للتعديل.", "Withdraw the request from approval? It becomes an editable draft."))) return;
      if (await act(async () => { await rpc("cancel_approval", { p_request: ap.data?.live?.id, p_note: null }); return true; }, t("سُحب الطلب", "Withdrawn"))) reload();
    }
    return (
      <>
        <PageHead title={`${t("طلب شراء", "Purchase request")} ${r.number || ""}`} record={r.number || t("مسودة", "Draft")} sub={<StatusBadge status={r.status} />}>
          <button className="btn" onClick={() => goBack("/purchasing/requests")}>{t("رجوع", "Back")}</button>
          {r.status === "submitted" && manage && ap.data?.live?.status === "pending" && <button className="btn" disabled={busy} onClick={onWithdraw}>{t("سحب من الاعتماد", "Withdraw")}</button>}
          {["draft", "submitted", "rejected", "approved"].includes(r.status) && manage && <button className="btn danger" disabled={busy} onClick={onCancel}>{t("إلغاء الطلب", "Cancel request")}</button>}
          {open && buyer && <button className="btn" disabled={busy} onClick={() => setPoOpen({ vendor: null })}>{t("أمر شراء مباشر", "Direct purchase order")}</button>}
          {open && buyer && <button className="btn primary" disabled={busy} onClick={() => setRfqOpen({ vendors: new Set(), due: "" })}>{t("طلب عروض أسعار", "Request quotations")}</button>}
        </PageHead>
        {r.status === "rejected" && r.decision_note && <div className="alert bad">{t("سبب الرفض:", "Rejected:")} {r.decision_note}</div>}
        <Panel><div className="form">
          <Field label={t("المشروع", "Project")}>{nameOf(lk.data.projects, r.project_id)}</Field>
          <Field label={t("الطالب", "Requested by")}>{r.requester_name || "—"}</Field>
          <Field label={t("التاريخ", "Date")}>{fmtDate(r.request_date)}</Field>
          <Field label={t("مطلوب قبل", "Needed by")}>{fmtDate(r.needed_by)}</Field>
          {br.multi && <Field label={t("الفرع", "Branch")}>{br.name(r.branch_id)}</Field>}
          {r.approved_name && <Field label={t("اعتمده", "Approved by")}>{r.approved_name} <span className="muted">{fmtDate(r.approved_at)}</span></Field>}
          {r.notes && <Field label={t("ملاحظات", "Notes")} wide>{r.notes}</Field>}
        </div></Panel>
        <Panel pad={false} title={t("البنود", "Lines")}>
          <Table rows={r.lines} exportName={r.number || "PR"} columns={[
            { key: "line_no", label: "#", caption: true },
            { key: "description", label: t("الوصف", "Description"), primary: true },
            { key: "budget_category", label: t("فئة الميزانية", "Budget category"), render: (l) => catName(l.budget_category) },
            { key: "quantity", label: t("الكمية", "Qty"), n: true, render: (l) => <>{qtyTxt(l.quantity)} <small className="muted">{l.unit || ""}</small></> },
            { key: "ordered_qty", label: t("المطلوب بأوامر", "Ordered"), n: true, render: (l) => qtyTxt(l.ordered_qty) },
            { key: "rem", label: t("المتبقي", "Remaining"), n: true, render: (l) => qtyTxt(P.remainingToOrder(l)), exportValue: (l) => P.remainingToOrder(l) },
            { key: "needed_by", label: t("مطلوب قبل", "Needed by"), type: "date" },
            { key: "est_unit_price", label: t("السعر التقديري", "Est. price"), type: "money" },
            { key: "amt", label: t("التقدير", "Estimate"), n: true, render: (l) => <Money v={P.lineNet(l.quantity, l.est_unit_price)} currency={null} />, exportValue: (l) => P.lineNet(l.quantity, l.est_unit_price) },
          ]} />
        </Panel>
        {!isNew && <ApprovalBox ap={ap} draft={["draft", "submitted", "rejected"].includes(r.status)} canSubmit={false} onChange={reload} />}
        {(r.rfqs.length > 0 || r.pos.length > 0) && <Panel pad={false} title={t("طلبات العروض وأوامر الشراء", "RFQs and purchase orders")}>
          <div className="tbl-wrap"><table className="tbl"><tbody>
            {r.rfqs.map((x) => <tr key={x.id} className="click" onClick={() => go(`/purchasing/rfqs/${x.id}`)}><td>{t("طلب عروض", "RFQ")}</td><td className="mono">{x.number}</td><td>{fmtDate(x.rfq_date)}</td><td className="n" /><td><StatusBadge status={x.status} /></td></tr>)}
            {r.pos.map((x) => <tr key={x.id} className="click" onClick={() => go(`/purchasing/orders/${x.id}`)}><td>{t("أمر شراء", "Purchase order")}</td><td className="mono">{x.number || t("مسودة", "Draft")}</td><td>{nameOf(lk.data.vendors, x.vendor_id)}</td><td className="n"><Money v={x.total} currency={null} /></td><td><StatusBadge status={x.status} /></td></tr>)}
          </tbody></table></div>
        </Panel>}
        {rfqOpen && <Modal title={t("طلب عروض أسعار من الموردين", "Request quotations from vendors")} onClose={() => setRfqOpen(null)}
          footer={<><button className="btn" onClick={() => setRfqOpen(null)}>{t("إلغاء", "Cancel")}</button>
            <button className="btn primary" disabled={busy} onClick={async () => {
              if (!iss.check([rfqOpen.vendors.size === 0 && t("اختر مورداً واحداً على الأقل", "Choose at least one vendor")])) return;
              const id = await act(() => rpc("create_rfq", { p_request: r.id, p_vendors: [...rfqOpen.vendors], p_due: rfqOpen.due || null, p_notes: null }),
                t("أُنشئ طلب العروض — سجّل عرض كل مورد عند وصوله", "RFQ created — record each vendor's quote when it arrives"));
              if (id) go(`/purchasing/rfqs/${id}`);
            }}>{t("إنشاء طلب العروض", "Create RFQ")}</button></>}>
          <Issues issues={iss.issues} />
          <p className="muted">{t("تُنسخ البنود المتبقية من الطلب، ويُسجّل عرض كل مورد ثم تُقارن العروض.", "The remaining lines are copied; record each vendor's quote, then compare.")}</p>
          <div className="grid" style={{ gap: 6, maxHeight: 280, overflow: "auto" }}>
            {lk.data.vendors.map((v) => <label key={v.id} className="row" style={{ gap: 8 }}>
              <input type="checkbox" style={{ width: "auto" }} checked={rfqOpen.vendors.has(v.id)} onChange={() => {
                const s = new Set(rfqOpen.vendors); if (s.has(v.id)) s.delete(v.id); else s.add(v.id); setRfqOpen({ ...rfqOpen, vendors: s });
              }} />{v.label}</label>)}
          </div>
          <Field label={t("آخر موعد لاستلام العروض", "Quotes due by")}><input type="date" value={rfqOpen.due} onChange={(e) => setRfqOpen({ ...rfqOpen, due: e.target.value })} /></Field>
        </Modal>}
        {poOpen && <Modal title={t("أمر شراء مباشر (بدون مقارنة عروض)", "Direct purchase order (no RFQ)")} onClose={() => setPoOpen(null)}
          footer={<><button className="btn" onClick={() => setPoOpen(null)}>{t("إلغاء", "Cancel")}</button>
            <button className="btn primary" disabled={busy} onClick={async () => {
              if (!iss.check([!poOpen.vendor && { key: "vendor", msg: t("اختر المورد", "Choose the vendor") }])) return;
              const id = await act(() => rpc("po_from_request", { p_request: r.id, p_vendor: poOpen.vendor }), t("أُنشئ أمر الشراء كمسودة بالأسعار التقديرية — راجع الأسعار ثم ارفعه للاعتماد", "Draft order created at the estimated prices"));
              if (id) go(`/purchasing/orders/${id}`);
            }}>{t("إنشاء أمر الشراء", "Create order")}</button></>}>
          <Issues issues={iss.issues} />
          <Field label={t("المورد", "Vendor")} required invalid={iss.has("vendor")}><Select value={poOpen.vendor} onChange={(v) => setPoOpen({ vendor: v })} options={lk.data.vendors} /></Field>
        </Modal>}
      </>
    );
  }

  /* ── editor ── */
  const lines = form.lines;
  const setLine = (k, patch) => setForm({ ...form, lines: lines.map((l, j) => (j === k ? { ...l, ...patch } : l)) });
  const used = lines.filter((l) => String(l.description || "").trim() || l.item_id);
  const est = used.reduce((n, l) => n + P.lineNet(l.quantity, l.est_unit_price), 0);
  function problems() {
    const out = [];
    used.forEach((l) => {
      const k = lines.indexOf(l), n = k + 1;
      if (!(Number(l.quantity) > 0)) out.push({ key: `line${k}`, msg: t(`البند ${n}: الكمية أكبر من صفر`, `Line ${n}: quantity must be above zero`) });
      if (Number(l.est_unit_price) < 0) out.push({ key: `line${k}`, msg: t(`البند ${n}: السعر لا يكون سالباً`, `Line ${n}: price cannot be negative`) });
    });
    if (!used.length) out.push(t("أضف بنداً واحداً على الأقل (وصف + كمية)", "Add at least one line (description and quantity)"));
    if (form.needed_by && form.needed_by < form.request_date) out.push({ key: "needed_by", msg: t("تاريخ الحاجة قبل تاريخ الطلب", "Needed-by is before the request date") });
    return out;
  }
  const save = () => rpc("save_purchase_request", { p: {
    id: isNew ? null : r.id, project_id: form.project_id || null, branch_id: form.branch_id || null, request_date: form.request_date,
    needed_by: form.needed_by || null, notes: form.notes || null,
    lines: used.map((l) => ({ item_id: l.item_id || null, description: l.description, unit: l.unit, quantity: Number(l.quantity), needed_by: l.needed_by || null,
      boq_item_id: l.boq_item_id || null, budget_category: l.budget_category, est_unit_price: Number(l.est_unit_price || 0), project_id: l.project_id || null })) } });
  const after = (id) => { setForm(null); if (isNew) go(`/purchasing/requests/${id}`); else reload(); };
  async function onSave() { if (!iss.check(problems())) return; const id = await act(save, t("تم حفظ المسودة", "Draft saved")); if (id) after(id); }
  async function onSubmit() {
    if (!iss.check(problems())) return;
    if (!await confirmDialog(t("رفع طلب الشراء؟\nإن كان الاعتماد مفعّلاً يُرسل للمعتمد، وإلا يُعتمد مباشرة.", "Submit the purchase request? It goes to the approver when approvals are on, else it is approved."))) return;
    const id = await act(async () => { const id = await save(); await rpc("submit_purchase_request", { p_id: id, p_note: null }); return id; },
      t("رُفع طلب الشراء", "Request submitted"));
    if (id) after(id);
  }
  async function onDelete() {
    if (!await confirmDialog(t("حذف المسودة نهائياً؟", "Delete this draft?"))) return;
    if (await act(async () => { await rpc("delete_purchase_draft", { p_kind: "request", p_id: r.id }); return true; }, t("تم الحذف", "Deleted"))) go("/purchasing/requests");
  }
  async function openBoq() {
    if (!form.project_id) { iss.check([{ key: "project", msg: t("اختر المشروع أولاً لاختيار بنود جدول كمياته", "Choose the project first") }]); return; }
    const items = await act(async () => {
      const boq = await run(supabase.from("project_boq_items").select("id, item_no, description, unit, quantity, is_group, sort").eq("project_id", form.project_id).order("sort").order("item_no"));
      const prev = await run(supabase.from("purchase_request_lines").select("boq_item_id, quantity, purchase_requests!inner(status, id)")
        .eq("project_id", form.project_id).not("boq_item_id", "is", null)).catch(() => []);
      const requested = {};
      for (const x of prev || []) if (x.purchase_requests?.status !== "cancelled" && x.purchase_requests?.id !== r?.id) requested[x.boq_item_id] = (requested[x.boq_item_id] || 0) + Number(x.quantity);
      return P.boqToRequestLines(boq, requested);
    });
    if (items) setBoqPick({ items, chosen: new Set() });
  }
  return (
    <>
      <PageHead stickyActions title={isNew ? t("طلب شراء جديد", "New purchase request") : `${t("طلب شراء", "Purchase request")} ${r.number || ""}`}
                record={isNew ? t("جديد", "New") : r.number || t("مسودة", "Draft")} sub={!isNew && <StatusBadge status={r.status} />}>
        <button className="btn" onClick={() => goBack("/purchasing/requests")}>{t("رجوع", "Back")}</button>
        {!isNew && !r.number && <button className="btn danger" onClick={onDelete} disabled={busy}>{t("حذف", "Delete")}</button>}
        <SaveContext branchId={form?.branch_id} />
        <button className="btn" onClick={onSave} disabled={busy}>{t("حفظ كمسودة", "Save draft")}</button>
        <button className="btn primary" onClick={onSubmit} disabled={busy}>{t("رفع للاعتماد", "Submit")}</button>
      </PageHead>
      {r?.status === "rejected" && r.decision_note && <div className="alert bad">{t("سبب الرفض:", "Rejected:")} {r.decision_note} — {t("صحّح الطلب ثم أعد رفعه.", "Correct it and submit again.")}</div>}
      <Issues issues={iss.issues} />
      <Panel><div className="form">
        <Field label={t("المشروع", "Project")} invalid={iss.has("project")}><Select value={form.project_id} options={lk.data.projects} placeholder={t("بدون مشروع — للشركة", "No project — company")}
          onChange={(v) => setForm({ ...form, project_id: v, ...(form.branchPicked ? {} : { branch_id: defaultBranchFor({ branches: br.list, projectBranchId: lk.data.projects.find((x) => x.id === v)?.branch_id, userBranchId: br.myBranchId }) }) })} /></Field>
        <BranchField value={form.branch_id} onChange={(v) => setForm({ ...form, branch_id: v, branchPicked: true })} />
        <Field label={t("تاريخ الطلب", "Request date")}><input type="date" value={form.request_date} onChange={(e) => e.target.value && setForm({ ...form, request_date: e.target.value })} /></Field>
        <Field label={t("مطلوب قبل", "Needed by")} invalid={iss.has("needed_by")}><input type="date" value={form.needed_by} onChange={(e) => setForm({ ...form, needed_by: e.target.value })} /></Field>
        <Field label={t("ملاحظات", "Notes")} wide><textarea rows={2} value={form.notes || ""} onChange={(e) => setForm({ ...form, notes: e.target.value })} /></Field>
      </div></Panel>
      <Panel pad={false} title={t("البنود", "Lines")} actions={<button className="btn sm" onClick={openBoq} disabled={busy}>{t("من جدول الكميات", "From the BOQ")}</button>}>
        <div className="tbl-wrap"><table className="tbl edit">
          <thead><tr><th style={{ minWidth: 220 }}>{t("الوصف", "Description")}</th><th style={{ width: 80 }}>{t("الوحدة", "Unit")}</th><th className="n" style={{ width: 90 }}>{t("الكمية", "Qty")}</th>
            <th style={{ width: 140 }}>{t("فئة الميزانية", "Budget category")}</th><th style={{ width: 140 }}>{t("مطلوب قبل", "Needed by")}</th>
            <th className="n" style={{ width: 110 }}>{t("السعر التقديري", "Est. price")}</th><th className="n">{t("التقدير", "Estimate")}</th><th /></tr></thead>
          <tbody>{lines.map((l, k) => (
            <tr key={k} className={iss.has(`line${k}`) ? "invalid" : ""}>
              <td><input value={l.description || ""} onChange={(e) => setLine(k, { description: e.target.value })} />{l.boq_item_id && <small className="muted">{t("من جدول الكميات", "BOQ item")}</small>}</td>
              <td><input value={l.unit || ""} onChange={(e) => setLine(k, { unit: e.target.value })} /></td>
              <td><input className="num" type="number" step="any" value={l.quantity} onChange={(e) => setLine(k, { quantity: e.target.value })} /></td>
              <td><select value={l.budget_category} onChange={(e) => setLine(k, { budget_category: e.target.value })}>{cats.map((c) => <option key={c.id} value={c.id}>{c.label}</option>)}</select></td>
              <td><input type="date" value={l.needed_by || ""} onChange={(e) => setLine(k, { needed_by: e.target.value })} /></td>
              <td><input className="num" type="number" step="0.01" value={l.est_unit_price} onChange={(e) => setLine(k, { est_unit_price: e.target.value })} /></td>
              <td className="n"><Money v={P.lineNet(l.quantity, l.est_unit_price)} currency={null} /></td>
              <td><button className="btn ghost sm" title={t("حذف البند", "Remove line")} onClick={() => setForm({ ...form, lines: lines.length > 1 ? lines.filter((_, j) => j !== k) : [blankPrLine()] })}>✕</button></td>
            </tr>))}</tbody>
          <tfoot><tr><td colSpan={6}><button className="btn sm" onClick={() => setForm({ ...form, lines: [...lines, blankPrLine()] })}>{t("+ بند", "+ Line")}</button></td>
            <td className="n"><b><Money v={est} currency={null} /></b></td><td /></tr></tfoot>
        </table></div>
      </Panel>
      {!isNew && <ApprovalBox ap={ap} draft canSubmit={false} onChange={reload} />}
      {boqPick && <Modal wide title={t("إنشاء من جدول الكميات", "Create from the BOQ")} onClose={() => setBoqPick(null)}
        footer={<><button className="btn" onClick={() => setBoqPick(null)}>{t("إلغاء", "Cancel")}</button>
          <button className="btn primary" onClick={() => {
            const add = boqPick.items.filter((x) => boqPick.chosen.has(x.boq_item_id));
            const keep = lines.filter((l) => String(l.description || "").trim());
            setForm({ ...form, lines: [...keep, ...add].length ? [...keep, ...add] : [blankPrLine()] });
            setBoqPick(null);
          }}>{t(`إضافة ${boqPick.chosen.size} بند`, `Add ${boqPick.chosen.size} line(s)`)}</button></>}>
        {!boqPick.items.length ? <p className="muted">{t("لا توجد بنود متبقية في جدول كميات المشروع (كل الكميات طُلبت من قبل).", "No BOQ items left to request.")}</p>
          : <div className="tbl-wrap" style={{ maxHeight: 380 }}><table className="tbl">
            <thead><tr><th style={{ width: 30 }}><input type="checkbox" style={{ width: "auto" }} checked={boqPick.chosen.size === boqPick.items.length}
              onChange={(e) => setBoqPick({ ...boqPick, chosen: new Set(e.target.checked ? boqPick.items.map((x) => x.boq_item_id) : []) })} /></th>
              <th>{t("البند", "Item")}</th><th className="n">{t("الكمية المتبقية", "Remaining qty")}</th></tr></thead>
            <tbody>{boqPick.items.map((x) => <tr key={x.boq_item_id}>
              <td><input type="checkbox" style={{ width: "auto" }} checked={boqPick.chosen.has(x.boq_item_id)} onChange={() => {
                const s = new Set(boqPick.chosen); if (s.has(x.boq_item_id)) s.delete(x.boq_item_id); else s.add(x.boq_item_id); setBoqPick({ ...boqPick, chosen: s });
              }} /></td><td>{x.description}</td><td className="n">{qtyTxt(x.quantity)} <small className="muted">{x.unit}</small></td></tr>)}</tbody>
          </table></div>}
      </Modal>}
    </>
  );
}

/* ════════════════════════════════════════════════════════════════════════
   RFQs and the comparison grid (طلبات عروض الأسعار والمقارنة)
   ════════════════════════════════════════════════════════════════════════ */
export function Rfqs() {
  const { t } = useApp();
  const br = useBranches();
  const list = useData(() => run(supabase.from("purchase_rfqs").select("*, purchase_requests(number), purchase_quotes(status)").order("created_at", { ascending: false }).limit(1000)), []);
  const lk = useData(async () => ({ projects: await projectsLk() }), []);
  const f = useListFilter(list.data, [
    { key: "open", label: t("مفتوح", "Open"), test: (r) => r.status === "open" },
    { key: "awarded", label: t("تمت الترسية", "Awarded"), test: (r) => r.status === "awarded" },
    { key: "cancelled", label: t("ملغى", "Cancelled"), test: (r) => r.status === "cancelled" }]);
  const fb = useBranchChips(f.rows);
  const answered = (r) => (r.purchase_quotes || []).filter((q) => q.status !== "invited").length;
  return (
    <>
      <PageHead title={t("طلبات عروض الأسعار", "Requests for quotation")} sub={t("تُنشأ من طلب شراء معتمد؛ قارن عروض الموردين ثم رسِّ لكل بند أو لمورد كامل", "Created from an approved request; compare the vendors' quotes and award per line or per vendor")} />
      <Panel pad={false}>
        <Table rows={fb.rows} loading={list.loading} toolbar={chipBars(f.bar, fb.bar)} onRow={(r) => go(`/purchasing/rfqs/${r.id}`)} exportName={t("طلبات العروض", "RFQs")}
          empty={fb.empty(f.empty({ title: t("لا توجد طلبات عروض أسعار", "No RFQs yet"), hint: t("افتح طلب شراء معتمداً واختر «طلب عروض أسعار».", "Open an approved purchase request and choose “Request quotations”."),
            action: { label: t("الطلبات المعتمدة القابلة للطلب", "Approved requests open to order"), onClick: () => go(ORDERABLE_REQUESTS) } }))}
          columns={[
            { key: "number", label: t("الرقم", "No."), caption: true, render: (r) => <span className="mono">{r.number}</span> },
            { key: "pr", label: t("طلب الشراء", "Request"), render: (r) => <span className="mono">{r.purchase_requests?.number || "—"}</span>, exportValue: (r) => r.purchase_requests?.number || "" },
            { key: "project", label: t("المشروع", "Project"), primary: true, render: (r) => nameOf(lk.data?.projects, r.project_id), exportValue: (r) => nameOf(lk.data?.projects, r.project_id) },
            { key: "rfq_date", label: t("التاريخ", "Date"), type: "date" },
            { key: "due_date", label: t("آخر موعد", "Due"), type: "date" },
            ...branchColumn(br, t),
            { key: "q", label: t("العروض المستلمة", "Quotes in"), n: true, render: (r) => `${answered(r)} / ${(r.purchase_quotes || []).length}`, exportValue: (r) => answered(r) },
            { key: "status", label: t("الحالة", "Status"), badge: true, render: (r) => <StatusBadge status={r.status} /> },
          ]} />
      </Panel>
    </>
  );
}

/** the comparison grid: lines × vendors, the cheapest price per line highlighted, totals per vendor incl. VAT */
export function ComparisonGrid({ grid, vendorName, pick, onPick, open }) {
  const { t, lang } = useApp();
  const narrow = useNarrow();
  const qs = grid.quotes;
  if (!qs.length) return <div className="panel-body muted">{t("لم يُسجّل أي عرض بعد — سجّل عرض كل مورد عند وصوله.", "No quote recorded yet — record each vendor's quote as it arrives.")}</div>;
  const sel = (lineId, qid) => open && onPick && (
    <input type="radio" name={`aw-${lineId}`} style={{ width: "auto" }} checked={pick?.[lineId] === qid} onChange={() => onPick({ ...pick, [lineId]: qid })}
           aria-label={t("ترسية هذا البند على هذا المورد", "Award this line to this vendor")} />);
  if (narrow) return (
    <div className="cmp-cards">
      {grid.rows.map((row) => (
        <div key={row.line.id} className="cmp-card">
          <div className="cmp-card-h"><b>{row.line.line_no}. <bdi>{row.line.description}</bdi></b><span className="muted"><bdi>{qtyTxt(row.line.quantity)} {row.line.unit || ""}</bdi></span></div>
          {qs.map((q) => { const c = row.cells[q.id]; return (
            <label key={q.id} className={`cmp-opt ${c?.cheapest ? "best" : ""} ${c ? "" : "none"}`}>
              {c ? sel(row.line.id, q.id) : <span className="cmp-radio-gap" />}
              <span className="grow"><span className="cmp-vname">{vendorName(q)}</span>
                {c ? <span className="cmp-price"><b><Money v={c.price} currency={null} /></b> × {qtyTxt(row.line.quantity)} = <Money v={c.amount} /></span>
                   : <span className="cmp-price muted">{t("لم يُسعّر", "Not quoted")}</span>}</span>
              {c?.cheapest && <Badge kind="ok">{t("الأقل", "Lowest")}</Badge>}
            </label>); })}
        </div>))}
      <div className="cmp-card">
        <div className="cmp-card-h"><b>{t("الإجمالي شامل الضريبة", "Total incl. VAT")}</b></div>
        {qs.map((q) => <div key={q.id} className={`cmp-opt ${grid.cheapestComplete === q.id ? "best" : ""}`}>
          <span className="grow"><span className="cmp-vname">{vendorName(q)}</span>
            <span className="cmp-price muted">{[!grid.totals[q.id].complete && t(`سعّر ${grid.totals[q.id].quoted} من ${grid.rows.length}`, `${grid.totals[q.id].quoted} of ${grid.rows.length} lines`),
              q.delivery_days != null && t(`التوريد ${q.delivery_days} يوم`, `delivery ${q.delivery_days} days`)].filter(Boolean).join(" · ")}</span></span>
          <b className="n"><Money v={grid.totals[q.id].total} /></b></div>)}
      </div>
    </div>);
  return (
    <div className="tbl-wrap"><table className="tbl cmp">
      <thead><tr><th>#</th><th style={{ minWidth: 200 }}>{t("البند", "Line")}</th><th className="n">{t("الكمية", "Qty")}</th>
        {qs.map((q) => <th key={q.id} className="n cmp-v">{vendorName(q)}{q.quote_ref && <div className="muted mono" style={{ fontSize: 11, fontWeight: 400 }}>{q.quote_ref}</div>}</th>)}</tr></thead>
      <tbody>{grid.rows.map((row) => (
        <tr key={row.line.id}>
          <td>{row.line.line_no}</td><td><bdi>{row.line.description}</bdi></td><td className="n"><bdi>{qtyTxt(row.line.quantity)} <small className="muted">{row.line.unit || ""}</small></bdi></td>
          {qs.map((q) => { const c = row.cells[q.id]; return (
            <td key={q.id} className={`n ${c?.cheapest ? "cmp-best" : ""} ${pick?.[row.line.id] === q.id ? "cmp-picked" : ""}`}>
              {c ? <label className="cmp-cell">{sel(row.line.id, q.id)}<span><Money v={c.price} currency={null} /><small className="muted"><Money v={c.amount} /></small></span></label>
                 : <span className="muted">—</span>}
            </td>); })}
        </tr>))}</tbody>
      <tfoot>
        <tr><td colSpan={3}>{t("الإجمالي قبل الضريبة", "Subtotal")}</td>{qs.map((q) => <td key={q.id} className="n"><Money v={grid.totals[q.id].net} currency={null} /></td>)}</tr>
        <tr><td colSpan={3}>{t("ضريبة القيمة المضافة", "VAT")}</td>{qs.map((q) => <td key={q.id} className="n"><Money v={grid.totals[q.id].vat} currency={null} /></td>)}</tr>
        <tr className="cmp-total"><td colSpan={3}><b>{t("الإجمالي شامل الضريبة", "Total incl. VAT")}</b></td>{qs.map((q) => <td key={q.id} className={`n ${grid.cheapestComplete === q.id ? "cmp-best" : ""}`}>
          <b><Money v={grid.totals[q.id].total} currency={null} /></b>{!grid.totals[q.id].complete && <div className="muted" style={{ fontSize: 11 }}>{t(`سعّر ${grid.totals[q.id].quoted} من ${grid.rows.length}`, `${grid.totals[q.id].quoted} of ${grid.rows.length} lines`)}</div>}</td>)}</tr>
        <tr><td colSpan={3}>{t("مدة التوريد", "Delivery")}</td>{qs.map((q) => <td key={q.id} className="n">{q.delivery_days != null ? t(`${q.delivery_days} يوم`, `${q.delivery_days} days`) : "—"}</td>)}</tr>
        <tr><td colSpan={3}>{t("صلاحية العرض", "Valid until")}</td>{qs.map((q) => <td key={q.id} className="n">{fmtDate(q.valid_until)}</td>)}</tr>
        <tr><td colSpan={3}>{t("شروط الدفع", "Payment terms")}</td>{qs.map((q) => <td key={q.id} className="n" style={{ whiteSpace: "normal" }}><bdi>{q.payment_terms || "—"}</bdi></td>)}</tr>
      </tfoot>
    </table></div>);
}

export function RfqView({ params }) {
  const { t, can, lang } = useApp();
  const br = useBranches();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [quote, setQuote] = useState(null);     // the quote being entered
  const [pick, setPick] = useState({});         // { rfqLineId: quoteId }
  const [addVendor, setAddVendor] = useState(null);
  const d = useData(async () => {
    const f = await run(supabase.from("purchase_rfqs").select("*, purchase_requests(number)").eq("id", params.id).single());
    const lines = await run(supabase.from("purchase_rfq_lines").select("*").eq("rfq_id", params.id).order("line_no"));
    const quotes = await run(supabase.from("purchase_quotes").select("*, lines:purchase_quote_lines(*)").eq("rfq_id", params.id).order("created_at"));
    const pos = await run(supabase.from("purchase_orders").select("id, number, status, vendor_id, total").eq("rfq_id", params.id)).catch(() => []);
    return { ...f, lines, quotes, pos };
  }, [params.id]);
  const lk = useData(async () => ({ vendors: await vendorsLk(), projects: await projectsLk() }), []);
  const grid = useMemo(() => (d.data ? P.comparisonGrid(d.data.lines, d.data.quotes) : null), [d.data]);
  if (!d.data || !lk.data) return <Loading />;
  const f = d.data;
  const manage = can("purchasing.manage"), open = f.status === "open" && manage;
  const vendorName = (q) => nameOf(lk.data.vendors, q.vendor_id);
  const plan = P.awardPlan(grid, { perLine: pick });
  const planTotals = P.awardTotals(grid, plan);

  async function award(p, what) {
    if (!p.length) { iss.check([t("اختر مورداً لبند واحد على الأقل", "Pick a vendor for at least one line")]); return; }
    const vendors = [...new Set(p.map((x) => x.quote_id))].map((id) => vendorName(f.quotes.find((q) => q.id === id)));
    if (!await confirmDialog(t(`ترسية ${what}؟\nيُنشأ أمر شراء (مسودة) لكل مورد: ${vendors.join("، ")}. ${p.length < grid.rows.length ? `البنود غير المرسّاة (${grid.rows.length - p.length}) تبقى في طلب الشراء.` : ""}`,
                               `Award ${what}? A draft purchase order is created per vendor: ${vendors.join(", ")}.`))) return;
    const ids = await act(() => rpc("award_rfq", { p_rfq: f.id, p_award: p }), t("تمت الترسية — راجع أوامر الشراء وارفعها للاعتماد", "Awarded — review the purchase orders and submit them"));
    if (ids) { if (ids.length === 1) go(`/purchasing/orders/${ids[0]}`); else d.reload(); }
  }
  async function saveQuote(e) {
    e.preventDefault();
    const priced = quote.lines.filter((l) => l.available && l.unit_price !== "" && l.unit_price != null);
    if (!iss.check([
      !priced.length && t("أدخل سعر المورد لبند واحد على الأقل", "Enter the vendor's price for at least one line"),
      priced.some((l) => Number(l.unit_price) < 0) && t("السعر لا يكون سالباً", "A price cannot be negative"),
      Number(quote.delivery_days) < 0 && { key: "days", msg: t("مدة التوريد لا تكون سالبة", "Delivery days cannot be negative") }])) return;
    const ok = await act(async () => {
      await rpc("save_rfq_quote", { p: { rfq_id: f.id, vendor_id: quote.vendor_id, quote_ref: quote.quote_ref, quote_date: quote.quote_date || null,
        delivery_days: quote.delivery_days === "" ? null : Number(quote.delivery_days), valid_until: quote.valid_until || null, payment_terms: quote.payment_terms,
        vat_rate: Number(quote.vat_rate), notes: quote.notes,
        lines: quote.lines.map((l) => ({ rfq_line_id: l.rfq_line_id, unit_price: l.available && l.unit_price !== "" ? Number(l.unit_price) : null, available: l.available })) } });
      return true;
    }, t("سُجّل عرض المورد", "Quote recorded"));
    if (ok) { setQuote(null); d.reload(); }
  }
  const openQuote = (q) => { iss.clear(); setQuote({ vendor_id: q.vendor_id, quote_ref: q.quote_ref || "", quote_date: q.quote_date || today(), delivery_days: q.delivery_days ?? "",
    valid_until: q.valid_until || "", payment_terms: q.payment_terms || "", vat_rate: Number(q.vat_rate ?? 15), notes: q.notes || "",
    lines: f.lines.map((l) => { const ql = (q.lines || []).find((x) => x.rfq_line_id === l.id); return { rfq_line_id: l.id, line: l, unit_price: ql ? Number(ql.unit_price) : "", available: ql ? ql.available : true }; }) }); };

  return (
    <>
      <PageHead title={`${t("طلب عروض أسعار", "RFQ")} ${f.number}`} record={f.number} sub={<span className="row" style={{ gap: 8 }}><StatusBadge status={f.status} />
        {f.request_id && <a href={`#/purchasing/requests/${f.request_id}`}>{t("طلب الشراء", "Request")} {f.purchase_requests?.number}</a>}</span>}>
        <button className="btn" onClick={() => goBack("/purchasing/rfqs")}>{t("رجوع", "Back")}</button>
        {open && <button className="btn danger" disabled={busy} onClick={async () => { if (await confirmDialog(t("إلغاء طلب العروض؟", "Cancel this RFQ?")) && await act(async () => { await rpc("cancel_rfq", { p_rfq: f.id }); return true; })) d.reload(); }}>{t("إلغاء", "Cancel RFQ")}</button>}
        {open && <button className="btn" disabled={busy} onClick={() => setAddVendor({ vendor: null })}>{t("+ مورد", "+ Vendor")}</button>}
      </PageHead>
      <Issues issues={!quote ? iss.issues : []} />
      <Panel><div className="form">
        <Field label={t("المشروع", "Project")}>{nameOf(lk.data.projects, f.project_id)}</Field>
        <Field label={t("التاريخ", "Date")}>{fmtDate(f.rfq_date)}</Field>
        <Field label={t("آخر موعد للعروض", "Quotes due")}>{fmtDate(f.due_date)}</Field>
        {br.multi && <Field label={t("الفرع", "Branch")}>{br.name(f.branch_id)}</Field>}
      </div></Panel>
      <Panel pad={false} title={t("الموردون وعروضهم", "Vendors and their quotes")}>
        <div className="tbl-wrap"><table className="tbl"><tbody>{f.quotes.map((q) => (
          <tr key={q.id}><td><b>{vendorName(q)}</b>{q.quote_ref && <span className="muted mono"> · {q.quote_ref}</span>}</td>
            <td><StatusBadge status={q.status} /></td>
            <td className="n">{q.status !== "invited" && grid.totals[q.id] ? <Money v={grid.totals[q.id].total} /> : "—"}</td>
            <td style={{ whiteSpace: "nowrap" }}>{open && <button className="btn sm" onClick={() => openQuote(q)}>{q.status === "invited" ? t("تسجيل العرض", "Record quote") : t("تعديل العرض", "Edit quote")}</button>}
              {open && q.status === "received" && <> <button className="btn sm" disabled={busy} onClick={() => award(P.awardPlan(grid, { vendorQuoteId: q.id }), t(`كل البنود المسعّرة على ${vendorName(q)}`, `every quoted line to ${vendorName(q)}`))}>{t("ترسية كاملة", "Award all")}</button></>}</td>
          </tr>))}</tbody></table></div>
      </Panel>
      <Panel pad={false} title={t("مقارنة العروض", "Quote comparison")} actions={open && grid.quotes.length > 0 && <span className="row" style={{ gap: 6 }}>
        <button className="btn sm" onClick={() => setPick(P.cheapestPerLine(grid))}>{t("اختيار الأرخص لكل بند", "Pick the lowest per line")}</button>
        <button className="btn sm primary" disabled={busy || !plan.length} onClick={() => award(plan, t(`${plan.length} بند حسب الاختيار`, `${plan.length} line(s) as picked`))}>{t("ترسية المحدد", "Award selected")}</button></span>}>
        <ComparisonGrid grid={grid} vendorName={vendorName} pick={pick} onPick={setPick} open={open} />
        {open && plan.length > 0 && <div className="panel-body muted" style={{ fontSize: 13 }}>{t("الترسية المختارة:", "Selected award:")} {Object.entries(planTotals).map(([qid, v]) =>
          `${vendorName(f.quotes.find((q) => q.id === qid))} ${money(v, lang)}`).join(" · ")}</div>}
      </Panel>
      {f.pos.length > 0 && <Panel pad={false} title={t("أوامر الشراء الناتجة", "Resulting purchase orders")}>
        <Table rows={f.pos} exportable={false} onRow={(x) => go(`/purchasing/orders/${x.id}`)} columns={[
          { key: "number", label: t("الرقم", "No."), render: (x) => <span className="mono">{x.number || t("مسودة", "Draft")}</span> },
          { key: "v", label: t("المورد", "Vendor"), primary: true, render: (x) => nameOf(lk.data.vendors, x.vendor_id) },
          { key: "total", label: t("الإجمالي", "Total"), type: "money" },
          { key: "status", label: t("الحالة", "Status"), badge: true, render: (x) => <StatusBadge status={x.status} /> }]} />
      </Panel>}
      {quote && <Modal wide title={`${t("عرض المورد", "Vendor quote")} — ${nameOf(lk.data.vendors, quote.vendor_id)}`} onClose={() => setQuote(null)}
        footer={<><button className="btn" onClick={() => setQuote(null)}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="qform" disabled={busy}>{t("حفظ العرض", "Save quote")}</button></>}>
        <form id="qform" onSubmit={saveQuote} noValidate>
          <Issues issues={iss.issues} />
          <div className="form">
            <Field label={t("رقم عرض المورد", "Vendor quote no.")}><input dir="ltr" value={quote.quote_ref} onChange={(e) => setQuote({ ...quote, quote_ref: e.target.value })} /></Field>
            <Field label={t("تاريخ العرض", "Quote date")}><input type="date" value={quote.quote_date} onChange={(e) => setQuote({ ...quote, quote_date: e.target.value })} /></Field>
            <Field label={t("مدة التوريد (يوم)", "Delivery (days)")} invalid={iss.has("days")}><input className="num" type="number" min="0" value={quote.delivery_days} onChange={(e) => setQuote({ ...quote, delivery_days: e.target.value })} /></Field>
            <Field label={t("صالح حتى", "Valid until")}><input type="date" value={quote.valid_until} onChange={(e) => setQuote({ ...quote, valid_until: e.target.value })} /></Field>
            <Field label={t("الضريبة", "VAT")}><select value={quote.vat_rate} onChange={(e) => setQuote({ ...quote, vat_rate: Number(e.target.value) })}><option value={15}>15%</option><option value={0}>0%</option></select></Field>
            <Field label={t("شروط الدفع", "Payment terms")} wide><input value={quote.payment_terms} onChange={(e) => setQuote({ ...quote, payment_terms: e.target.value })} /></Field>
          </div>
          <div className="tbl-wrap"><table className="tbl edit">
            <thead><tr><th>{t("البند", "Line")}</th><th className="n">{t("الكمية", "Qty")}</th><th style={{ width: 70 }}>{t("مُسعّر", "Quoted")}</th><th className="n" style={{ width: 130 }}>{t("سعر الوحدة", "Unit price")}</th><th className="n">{t("المبلغ", "Amount")}</th></tr></thead>
            <tbody>{quote.lines.map((l, k) => <tr key={l.rfq_line_id}>
              <td>{l.line.line_no}. {l.line.description}</td><td className="n">{qtyTxt(l.line.quantity)} {l.line.unit || ""}</td>
              <td><input type="checkbox" style={{ width: "auto" }} checked={l.available} onChange={(e) => setQuote({ ...quote, lines: quote.lines.map((x, j) => (j === k ? { ...x, available: e.target.checked } : x)) })} /></td>
              <td><input className="num" type="number" step="0.01" disabled={!l.available} value={l.unit_price} onChange={(e) => setQuote({ ...quote, lines: quote.lines.map((x, j) => (j === k ? { ...x, unit_price: e.target.value } : x)) })} /></td>
              <td className="n">{l.available && l.unit_price !== "" ? <Money v={P.lineNet(l.line.quantity, l.unit_price)} currency={null} /> : "—"}</td></tr>)}</tbody>
          </table></div>
        </form>
      </Modal>}
      {addVendor && <Modal title={t("إضافة مورد لطلب العروض", "Add a vendor to the RFQ")} onClose={() => setAddVendor(null)}
        footer={<><button className="btn" onClick={() => setAddVendor(null)}>{t("إلغاء", "Cancel")}</button><button className="btn primary" disabled={busy} onClick={async () => {
          if (!iss.check([!addVendor.vendor && { key: "vendor", msg: t("اختر المورد", "Choose the vendor") }])) return;
          if (await act(async () => { await rpc("add_rfq_vendor", { p_rfq: f.id, p_vendor: addVendor.vendor }); return true; })) { setAddVendor(null); d.reload(); }
        }}>{t("إضافة", "Add")}</button></>}>
        <Issues issues={iss.issues} />
        <Field label={t("المورد", "Vendor")} invalid={iss.has("vendor")}><Select value={addVendor.vendor} onChange={(v) => setAddVendor({ vendor: v })}
          options={lk.data.vendors.filter((v) => !f.quotes.some((q) => q.vendor_id === v.id))} /></Field>
      </Modal>}
    </>
  );
}

/* ════════════════════════════════════════════════════════════════════════
   Purchase orders (أوامر الشراء)
   ════════════════════════════════════════════════════════════════════════ */
const poLines = (o) => o.purchase_order_lines || [];
const poReceivedPct = (o) => { const q = poLines(o).reduce((n, l) => n + Number(l.quantity), 0); return q ? Math.round(poLines(o).reduce((n, l) => n + Math.min(Number(l.received_qty), Number(l.quantity)), 0) / q * 100) : 0; };
const poUnbilled = (o) => poLines(o).some((l) => P.billableQty(l) > 0);

export function PurchaseOrders() {
  const { t, can } = useApp();
  const br = useBranches();
  const day = today();
  const list = useData(() => run(supabase.from("purchase_orders").select("*, purchase_order_lines(quantity, received_qty, billed_qty, unit_price)")
    .order("created_at", { ascending: false }).limit(1000)), []);
  const lk = useData(async () => ({ vendors: await vendorsLk(), projects: await projectsLk() }), []);
  const f = useListFilter(list.data, [
    { key: "draft", label: t("مسودة", "Draft"), test: (o) => ["draft", "rejected"].includes(o.status) },
    { key: "submitted", label: t("بانتظار الاعتماد", "Awaiting approval"), test: (o) => o.status === "submitted" },
    { key: "approved", label: t("معتمد", "Approved"), test: (o) => o.status === "approved" },
    { key: "sent", label: t("مُرسل للمورد", "Sent"), test: (o) => o.status === "sent" },
    { key: "partially_received", label: t("مستلم جزئياً", "Partially received"), test: (o) => o.status === "partially_received" },
    { key: "receivable", label: t("بانتظار الاستلام", "Awaiting receipt"), test: (o) => P.isReceivableOrder(o) },
    { key: "received", label: t("مستلم", "Received"), test: (o) => o.status === "received" },
    { key: "overdue", label: t("تأخر التوريد", "Overdue"), kind: "bad", test: (o) => P.isPoOverdue(o, day) },
    { key: "unbilled", label: t("مستلم غير مفوتر", "Received, not billed"), kind: "bad", test: (o) => !["closed", "cancelled"].includes(o.status) && poUnbilled(o) },
    { key: "closed", label: t("مغلق", "Closed"), test: (o) => o.status === "closed" },
    { key: "cancelled", label: t("ملغى", "Cancelled"), test: (o) => o.status === "cancelled" }]);
  const fb = useBranchChips(f.rows);
  const manage = can("purchasing.manage");
  return (
    <>
      <PageHead title={t("أوامر الشراء", "Purchase orders")} sub={t("الأوامر المعتمدة غير المفوترة تُحسب التزاماً على ميزانية المشروع", "Approved, not yet billed orders count as committed cost on the project budget")}>
        {can("settings.manage") && <PurchaseSettingsButton />}
        {manage && <button className="btn primary fab" onClick={() => go("/purchasing/orders/new")}>{t("+ أمر شراء", "+ Order")}</button>}
      </PageHead>
      <Panel pad={false}>
        <Table rows={fb.rows} loading={list.loading} toolbar={chipBars(f.bar, fb.bar)} onRow={(o) => go(`/purchasing/orders/${o.id}`)} exportName={t("أوامر الشراء", "Purchase orders")}
          empty={fb.empty(f.empty({ title: t("لا توجد أوامر شراء بعد", "No purchase orders yet"),
            hint: t("تُنشأ من ترسية طلب عروض، أو من طلب شراء معتمد، أو مباشرة.", "Created from an RFQ award, an approved request, or directly."),
            action: manage && { label: t("أنشئ أمر شراء", "Create a purchase order"), onClick: () => go("/purchasing/orders/new") } }))}
          columns={[
            { key: "number", label: t("الرقم", "No."), caption: true, render: (o) => <span className="mono">{o.number || t("مسودة", "Draft")}</span>, exportValue: (o) => o.number || "" },
            { key: "vendor", label: t("المورد", "Vendor"), primary: true, render: (o) => nameOf(lk.data?.vendors, o.vendor_id), exportValue: (o) => nameOf(lk.data?.vendors, o.vendor_id) },
            { key: "project", label: t("المشروع", "Project"), secondary: true, render: (o) => nameOf(lk.data?.projects, o.project_id), exportValue: (o) => nameOf(lk.data?.projects, o.project_id) },
            { key: "order_date", label: t("التاريخ", "Date"), type: "date" },
            { key: "delivery_date", label: t("التوريد", "Delivery"), render: (o) => <span className={P.isPoOverdue(o, day) ? "neg" : ""}>{fmtDate(o.delivery_date)}</span>, exportValue: (o) => o.delivery_date || "" },
            ...branchColumn(br, t),
            { key: "total", label: t("الإجمالي", "Total"), type: "money" },
            { key: "rcv", label: t("المستلم", "Received"), n: true, render: (o) => `${poReceivedPct(o)}%`, exportValue: (o) => poReceivedPct(o) },
            { key: "status", label: t("الحالة", "Status"), badge: true, render: (o) => <StatusBadge status={o.status} /> },
          ]} />
      </Panel>
    </>
  );
}

const blankPoLine = () => ({ description: "", unit: "", quantity: 1, unit_price: 0, vat_rate: 15, budget_category: "materials" });

export function PurchaseOrderEditor({ params }) {
  const { t, can } = useApp();
  const br = useBranches();
  const isNew = params.id === "new";
  const [act, busy] = useAction();
  const iss = useIssues();
  const docRef = useRef(null);
  const [form, setForm] = useState(null);
  const [receiving, setReceiving] = useState(null);     // { date, notes, qty: { lineId: q } }
  const [closing, setClosing] = useState(null);         // { kind: 'close' | 'cancel', reason }
  const lk = useData(async () => ({ vendors: await vendorsLk(), projects: await projectsLk(),
    settings: await run(supabase.from("purchase_settings").select("*").maybeSingle()).catch(() => null) }), []);
  const d = useData(async () => {
    if (isNew) return null;
    const o = await run(supabase.from("purchase_orders").select("*, purchase_requests(number), purchase_rfqs(number)").eq("id", params.id).single());
    const lines = await run(supabase.from("purchase_order_lines").select("*").eq("order_id", params.id).order("line_no"));
    const receipts = await run(supabase.from("purchase_receipts").select("*, purchase_receipt_lines(order_line_id, quantity)").eq("order_id", params.id).order("receipt_date")).catch(() => []);
    const bills = await run(supabase.from("bills").select("id, number, status, total, bill_date").eq("purchase_order_id", params.id)).catch(() => []);
    return { ...o, lines, receipts, bills };
  }, [params.id]);
  const ap = useApproval("purchase_order", isNew ? null : params.id);
  const o = d.data;
  const manage = can("purchasing.manage");
  const editable = manage && (isNew || ["draft", "rejected"].includes(o?.status));
  const docBranch = form?.branch_id || o?.branch_id || null;
  const letterhead = useLetterhead(docBranch);
  const docOrg = useDocumentOrg(docBranch);
  const docLang = useDocLang(form ? form.doc_language : o?.doc_language);

  useEffect(() => {
    if (form || !lk.data) return;
    if (isNew) setForm({ vendor_id: null, project_id: hashParam("project"), order_date: today(), delivery_date: "", payment_terms: "", delivery_place: "", notes: "", doc_language: null,
      lines: [blankPoLine()], branch_id: defaultBranchFor({ branches: br.list, userBranchId: br.myBranchId }) });
    else if (o && editable) setForm({ ...o, delivery_date: o.delivery_date || "", lines: o.lines.length ? o.lines.map((l) => ({ ...l })) : [blankPoLine()] });
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [lk.data, o]);

  useDirtyGuard(form, o);
  const mode = editorMode({ isNew, canManage: manage, ready: !!lk.data, record: o, form, editable });
  if (mode === "denied") return <NoPermission back="/purchasing/orders" />;
  if (mode === "loading") return <Loading />;
  const cats = BUDGET_CATS(t);
  const reload = () => { setForm(null); d.reload(); ap.reload?.(); };
  const vendor = lk.data.vendors.find((v) => v.id === (form?.vendor_id || o?.vendor_id));
  const project = lk.data.projects.find((p) => p.id === (form?.project_id || o?.project_id));
  const lines = form ? form.lines : o.lines;
  const used = form ? lines.filter((l) => String(l.description || "").trim()) : lines;
  const tot = P.docTotals(used);
  const docData = { ...(o || {}), ...(form || {}), lines: used, subtotal: tot.net, vat_amount: tot.vat, total: tot.total, vendor, project,
                    request_number: o?.purchase_requests?.number, rfq_number: o?.purchase_rfqs?.number };
  async function onPdf() {
    await act(async () => {
      const { nodeToPdf, downloadBlob } = await import("../lib/pdf.js");
      downloadBlob(await nodeToPdf(docRef.current), `${o?.number || "purchase-order"}.pdf`);
      return true;
    });
  }
  async function onLang(x) {
    if (form) { setForm({ ...form, doc_language: x }); return; }
    if (await act(async () => { await rpc("set_document_language", { p_doc: "purchase_order", p_id: o.id, p_lang: x }); return true; })) d.reload();
  }
  const preview = (
    <>
      <div className="section-title row" style={{ justifyContent: "space-between", flexWrap: "wrap", gap: 8 }}>
        <span>{t("معاينة أمر الشراء كما يُطبع", "Preview as printed")}</span>
        <DocLangPicker value={form ? form.doc_language : o?.doc_language} disabled={busy} onChange={manage ? onLang : null} />
      </div>
      <A4Viewer><PurchaseOrderDocument ref={docRef} po={docData} org={docOrg} letterhead={letterhead} lang={docLang} /></A4Viewer>
    </>
  );

  /* ── view (a saved order only) ── */
  if (mode === "view") {
    const openRcv = ["approved", "sent", "partially_received"].includes(o.status);
    const billable = o.lines.some((l) => P.billableQty(l) > 0) && ["approved", "sent", "partially_received", "received"].includes(o.status);
    const tol = Number(lk.data.settings?.receipt_tolerance_pct || 0);
    async function onReceive(e) {
      e.preventDefault();
      const rows = Object.entries(receiving.qty).filter(([, q]) => Number(q) > 0);
      const over = o.lines.filter((l) => P.isOverReceipt(l, receiving.qty[l.id], tol));
      if (!iss.check([!rows.length && t("أدخل الكمية المستلمة لبند واحد على الأقل", "Enter the received quantity of at least one line"),
        ...over.map((l) => ({ key: `r${l.id}`, msg: t(`البند ${l.line_no}: الحد الأقصى ${qtyTxt(P.maxReceivable(l, tol))}`, `Line ${l.line_no}: at most ${qtyTxt(P.maxReceivable(l, tol))}`) }))])) return;
      const ok = await act(async () => { await rpc("create_purchase_receipt", { p: { order_id: o.id, receipt_date: receiving.date, notes: receiving.notes,
        lines: rows.map(([id, q]) => ({ order_line_id: id, quantity: Number(q) })) } }); return true; },
        t("سُجّل الاستلام — التكلفة تُسجّل عند ترحيل فاتورة المورد", "Receipt recorded — the cost is recognised when the vendor bill is posted"));
      if (ok) { setReceiving(null); reload(); }
    }
    async function onClose(e) {
      e.preventDefault();
      if (!iss.check([closing.kind === "cancel" && !["draft", "rejected"].includes(o.status) && !String(closing.reason || "").trim() && { key: "reason", msg: t("اكتب السبب", "Give the reason") }])) return;
      const ok = await act(async () => { await rpc(closing.kind === "close" ? "close_purchase_order" : "cancel_purchase_order", { p_id: o.id, p_reason: closing.reason || null }); return true; },
        closing.kind === "close" ? t("أُغلق أمر الشراء — لم يعد المتبقي التزاماً على الميزانية", "Order closed") : t("أُلغي أمر الشراء", "Order cancelled"));
      if (ok) { setClosing(null); reload(); }
    }
    async function onBill() {
      const id = await act(() => rpc("bill_from_po", { p_po: o.id }), t("أُنشئت فاتورة مورد (مسودة) بالكميات المستلمة غير المفوترة — أدخل رقم فاتورة المورد ثم رحّلها", "Draft bill created from the received quantities"));
      if (id) go(`/finance/bills/${id}`);
    }
    async function onWithdraw() {
      if (!await confirmDialog(t("سحب أمر الشراء من الاعتماد؟ يرجع مسودة قابلة للتعديل.", "Withdraw the order from approval?"))) return;
      if (await act(async () => { await rpc("cancel_approval", { p_request: ap.data?.live?.id, p_note: null }); return true; }, t("سُحب الطلب", "Withdrawn"))) reload();
    }
    return (
      <>
        <PageHead title={`${t("أمر شراء", "Purchase order")} ${o.number || ""}`} record={o.number || t("مسودة", "Draft")}
          sub={<span className="row" style={{ gap: 8 }}><StatusBadge status={o.status} />{o.request_id && <a href={`#/purchasing/requests/${o.request_id}`}>{t("طلب الشراء", "Request")} {o.purchase_requests?.number}</a>}
            {o.rfq_id && <a href={`#/purchasing/rfqs/${o.rfq_id}`}>{t("طلب العروض", "RFQ")} {o.purchase_rfqs?.number}</a>}</span>}>
          <button className="btn" onClick={() => goBack("/purchasing/orders")}>{t("رجوع", "Back")}</button>
          {o.status === "submitted" && manage && ap.data?.live?.status === "pending" && <button className="btn" disabled={busy} onClick={onWithdraw}>{t("سحب من الاعتماد", "Withdraw")}</button>}
          {manage && ["draft", "submitted", "rejected", "approved", "sent"].includes(o.status) && !o.lines.some((l) => Number(l.received_qty) > 0) &&
            <button className="btn danger" disabled={busy} onClick={() => { iss.clear(); setClosing({ kind: "cancel", reason: "" }); }}>{t("إلغاء الأمر", "Cancel order")}</button>}
          {manage && ["approved", "sent", "partially_received", "received"].includes(o.status) && <button className="btn" disabled={busy} onClick={() => { iss.clear(); setClosing({ kind: "close", reason: "" }); }}>{t("إغلاق", "Close")}</button>}
          {manage && o.status === "approved" && <button className="btn" disabled={busy} onClick={async () => { if (await act(async () => { await rpc("mark_purchase_order_sent", { p_id: o.id }); return true; }, t("سُجّل الإرسال للمورد", "Marked as sent"))) reload(); }}>{t("تم الإرسال للمورد", "Mark as sent")}</button>}
          {can("finance.manage") && billable && <button className="btn" disabled={busy} onClick={onBill}>{t("فاتورة مورد من الأمر", "Vendor bill from order")}</button>}
          {can("purchasing.receive") && openRcv && <button className="btn primary" disabled={busy} onClick={() => { iss.clear(); setReceiving({ date: today(), notes: "", qty: {} }); }}>{t("تسجيل استلام", "Record receipt")}</button>}
          <button className="btn" onClick={onPdf} disabled={busy}>⬇ PDF</button>
        </PageHead>
        {o.status === "rejected" && o.decision_note && <div className="alert bad">{t("سبب الرفض:", "Rejected:")} {o.decision_note}</div>}
        <Panel><div className="form">
          <Field label={t("المورد", "Vendor")}>{vendor?.label || "—"}</Field>
          <Field label={t("المشروع", "Project")}>{project?.label || "—"}</Field>
          <Field label={t("تاريخ الأمر", "Order date")}>{fmtDate(o.order_date)}</Field>
          <Field label={t("تاريخ التوريد", "Delivery date")}><span className={P.isPoOverdue(o, today()) ? "neg" : ""}>{fmtDate(o.delivery_date)}</span></Field>
          <Field label={t("الإجمالي", "Total")}><Money v={o.total} /></Field>
          {br.multi && <Field label={t("الفرع", "Branch")}>{br.name(o.branch_id)}</Field>}
          {o.approved_name && <Field label={t("اعتمده", "Approved by")}>{o.approved_name} <span className="muted">{fmtDate(o.approved_at)}</span></Field>}
          {o.payment_terms && <Field label={t("شروط الدفع", "Payment terms")}>{o.payment_terms}</Field>}
        </div></Panel>
        <Panel pad={false} title={t("البنود والاستلام والفوترة", "Lines, receipts and billing")}>
          <Table rows={o.lines} exportName={o.number || "PO"} columns={[
            { key: "line_no", label: "#", caption: true },
            { key: "description", label: t("الوصف", "Description"), primary: true },
            { key: "quantity", label: t("المطلوب", "Ordered"), n: true, render: (l) => <>{qtyTxt(l.quantity)} <small className="muted">{l.unit || ""}</small></> },
            { key: "received_qty", label: t("المستلم", "Received"), n: true, render: (l) => qtyTxt(l.received_qty) },
            { key: "billed_qty", label: t("المفوتر", "Billed"), n: true, render: (l) => qtyTxt(l.billed_qty) },
            { key: "rem", label: t("المتبقي للاستلام", "To receive"), n: true, render: (l) => qtyTxt(P.remainingToReceive(l)), exportValue: (l) => P.remainingToReceive(l) },
            { key: "unit_price", label: t("السعر", "Price"), type: "money" },
            { key: "line_net", label: t("الصافي", "Net"), type: "money" },
          ]} />
        </Panel>
        {!isNew && <ApprovalBox ap={ap} draft={["draft", "submitted", "rejected"].includes(o.status)} canSubmit={false} onChange={reload} />}
        {(o.receipts.length > 0 || o.bills.length > 0) && <Panel pad={false} title={t("الاستلامات وفواتير المورد", "Receipts and vendor bills")}>
          <div className="tbl-wrap"><table className="tbl"><tbody>
            {o.receipts.map((x) => <tr key={x.id}><td>{t("استلام", "Receipt")}</td><td className="mono">{x.number}</td><td>{fmtDate(x.receipt_date)}</td>
              <td>{x.receiver_name || ""}</td><td className="n">{qtyTxt((x.purchase_receipt_lines || []).reduce((n, l) => n + Number(l.quantity), 0))}</td></tr>)}
            {o.bills.map((x) => <tr key={x.id} className="click" onClick={() => go(`/finance/bills/${x.id}`)}><td>{t("فاتورة مورد", "Vendor bill")}</td><td className="mono">{x.number || t("مسودة", "Draft")}</td>
              <td>{fmtDate(x.bill_date)}</td><td><StatusBadge status={x.status} /></td><td className="n"><Money v={x.total} currency={null} /></td></tr>)}
          </tbody></table></div>
          <div className="panel-body muted" style={{ fontSize: 12 }}>{t("الاستلام سجل تشغيلي فقط (بلا تقييم مخزون)؛ التكلفة تُسجّل على المشروع عند ترحيل فاتورة المورد بعد المطابقة الثلاثية.",
            "Receipts are operational records (no stock valuation); the cost hits the project when the vendor bill is posted after the three-way match.")}</div>
        </Panel>}
        {preview}
        {receiving && <Modal wide title={t("تسجيل استلام", "Record a receipt")} onClose={() => setReceiving(null)}
          footer={<><button className="btn" onClick={() => setReceiving(null)}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="rcv" disabled={busy}>{t("حفظ الاستلام", "Save receipt")}</button></>}>
          <form id="rcv" onSubmit={onReceive} noValidate>
            <Issues issues={iss.issues} />
            <div className="form">
              <Field label={t("تاريخ الاستلام", "Receipt date")}><input type="date" value={receiving.date} onChange={(e) => setReceiving({ ...receiving, date: e.target.value })} /></Field>
              <Field label={t("ملاحظات", "Notes")} wide><input value={receiving.notes} placeholder={t("مثال: رقم إذن التسليم من المورد", "e.g. the vendor's delivery note")} onChange={(e) => setReceiving({ ...receiving, notes: e.target.value })} /></Field>
            </div>
            <div className="tbl-wrap"><table className="tbl edit">
              <thead><tr><th>{t("البند", "Line")}</th><th className="n">{t("المطلوب", "Ordered")}</th><th className="n">{t("المستلم سابقاً", "Received")}</th><th className="n" style={{ width: 130 }}>{t("المستلم الآن", "Receiving now")}</th></tr></thead>
              <tbody>{o.lines.map((l) => <tr key={l.id} className={iss.has(`r${l.id}`) ? "invalid" : ""}>
                <td>{l.line_no}. {l.description}</td><td className="n">{qtyTxt(l.quantity)} {l.unit || ""}</td><td className="n">{qtyTxt(l.received_qty)}</td>
                <td><input className="num" type="number" step="any" min="0" placeholder={qtyTxt(P.remainingToReceive(l))} value={receiving.qty[l.id] ?? ""}
                  onChange={(e) => setReceiving({ ...receiving, qty: { ...receiving.qty, [l.id]: e.target.value } })} /></td></tr>)}</tbody>
            </table></div>
            <button type="button" className="btn sm" style={{ marginTop: 8 }} onClick={() => setReceiving({ ...receiving, qty: Object.fromEntries(o.lines.map((l) => [l.id, P.remainingToReceive(l) || ""])) })}>{t("استلام كل المتبقي", "Receive everything left")}</button>
            {tol > 0 && <p className="muted" style={{ fontSize: 12 }}>{t(`يُسمح بزيادة حتى ${tol}% فوق الكمية المطلوبة.`, `Up to ${tol}% over the ordered quantity is accepted.`)}</p>}
          </form>
        </Modal>}
        {closing && <Modal title={closing.kind === "close" ? t("إغلاق أمر الشراء", "Close the order") : t("إلغاء أمر الشراء", "Cancel the order")} onClose={() => setClosing(null)}
          footer={<><button className="btn" onClick={() => setClosing(null)}>{t("تراجع", "Back")}</button><button className={`btn ${closing.kind === "close" ? "primary" : "danger"}`} form="pocl" disabled={busy}>{closing.kind === "close" ? t("إغلاق", "Close") : t("إلغاء الأمر", "Cancel order")}</button></>}>
          <form id="pocl" onSubmit={onClose} noValidate>
            <Issues issues={iss.issues} />
            <p className="muted">{closing.kind === "close" ? t("لا يُنتظر من المورد شيء آخر؛ المتبقي غير المفوتر لم يعد التزاماً على ميزانية المشروع.", "Nothing more is expected; the unbilled rest is no longer committed.")
              : t("يُلغى الأمر وتعود كمياته متاحة في طلب الشراء.", "The order is cancelled and its quantities return to the request.")}</p>
            <Field label={t("السبب", "Reason")} wide invalid={iss.has("reason")}><textarea rows={2} value={closing.reason} onChange={(e) => setClosing({ ...closing, reason: e.target.value })} /></Field>
          </form>
        </Modal>}
      </>
    );
  }

  /* ── editor (draft / rejected) ── */
  const setLine = (k, patch) => setForm({ ...form, lines: lines.map((l, j) => (j === k ? { ...l, ...patch } : l)) });
  function problems() {
    const out = [];
    if (!form.vendor_id) out.push({ key: "vendor", msg: t("اختر المورد", "Choose the vendor") });
    used.forEach((l) => {
      const k = lines.indexOf(l), n = k + 1;
      if (!(Number(l.quantity) > 0)) out.push({ key: `line${k}`, msg: t(`البند ${n}: الكمية أكبر من صفر`, `Line ${n}: quantity must be above zero`) });
      if (Number(l.unit_price) < 0) out.push({ key: `line${k}`, msg: t(`البند ${n}: السعر لا يكون سالباً`, `Line ${n}: price cannot be negative`) });
    });
    if (!used.length) out.push(t("أضف بنداً واحداً على الأقل", "Add at least one line"));
    return out;
  }
  const save = () => rpc("save_purchase_order", { p: {
    id: isNew ? null : o.id, vendor_id: form.vendor_id, project_id: form.project_id || null, branch_id: form.branch_id || null, request_id: form.request_id || null,
    order_date: form.order_date, delivery_date: form.delivery_date || null, payment_terms: form.payment_terms, delivery_place: form.delivery_place,
    notes: form.notes, doc_language: form.doc_language || null,
    lines: used.map((l) => ({ request_line_id: l.request_line_id || null, quote_line_id: l.quote_line_id || null, item_id: l.item_id || null,
      description: l.description, unit: l.unit, quantity: Number(l.quantity), unit_price: Number(l.unit_price || 0), vat_rate: Number(l.vat_rate ?? 15),
      project_id: l.project_id || null, boq_item_id: l.boq_item_id || null, budget_category: l.budget_category })) } });
  const after = (id) => { setForm(null); if (isNew) go(`/purchasing/orders/${id}`); else reload(); };
  async function onSave() { if (!iss.check(problems())) return; const id = await act(save, t("تم حفظ المسودة", "Draft saved")); if (id) after(id); }
  async function onSubmit() {
    if (!iss.check(problems())) return;
    if (!await confirmDialog(t("رفع أمر الشراء للاعتماد؟\nيُرقّم عند اعتماده، ولا يُعدّل بعد ذلك.", "Submit the purchase order? It is numbered when approved and locked afterwards."))) return;
    const res = await act(async () => { const id = await save(); return { id, status: await rpc("submit_purchase_order", { p_id: id, p_note: null }) }; });
    if (res) { if (res.status === "approved") window.dispatchEvent(new Event("gdx-approvals")); after(res.id); }
  }
  async function onDelete() {
    if (!await confirmDialog(t("حذف المسودة نهائياً؟", "Delete this draft?"))) return;
    if (await act(async () => { await rpc("delete_purchase_draft", { p_kind: "order", p_id: o.id }); return true; }, t("تم الحذف", "Deleted"))) go("/purchasing/orders");
  }
  return (
    <>
      <PageHead stickyActions title={isNew ? t("أمر شراء جديد", "New purchase order") : t("أمر شراء — مسودة", "Purchase order — draft")}
                record={isNew ? t("جديد", "New") : t("مسودة", "Draft")} sub={!isNew && <StatusBadge status={o.status} />}>
        <button className="btn" onClick={() => goBack("/purchasing/orders")}>{t("رجوع", "Back")}</button>
        {!isNew && !o.number && o.status === "draft" && <button className="btn danger" onClick={onDelete} disabled={busy}>{t("حذف", "Delete")}</button>}
        <SaveContext branchId={form?.branch_id} />
        <button className="btn" onClick={onSave} disabled={busy}>{t("حفظ كمسودة", "Save draft")}</button>
        <button className="btn primary" onClick={onSubmit} disabled={busy}>{t("رفع للاعتماد", "Submit")}</button>
      </PageHead>
      {o?.status === "rejected" && o.decision_note && <div className="alert bad">{t("سبب الرفض:", "Rejected:")} {o.decision_note}</div>}
      {isNew && !form.request_id && <div className="alert">
        {t("أمر شراء مباشر بدون طلب شراء. لإصداره من طلب معتمد افتح الطلب واختر «أمر شراء» — تُنسخ بنوده ومشروعه.",
           "A direct order without a purchase request. To issue it from an approved request, open the request and choose “Purchase order” — its lines and project are copied.")}{" "}
        <a href={`#${ORDERABLE_REQUESTS}`}>{t("الطلبات المعتمدة القابلة للطلب", "Approved requests open to order")}</a>
      </div>}
      <Issues issues={iss.issues} />
      <Panel><div className="form">
        <Field label={t("المورد", "Vendor")} required invalid={iss.has("vendor")}><Select value={form.vendor_id} onChange={(v) => setForm({ ...form, vendor_id: v })} options={lk.data.vendors} /></Field>
        <Field label={t("المشروع", "Project")}><Select value={form.project_id} options={lk.data.projects} placeholder={t("بدون مشروع", "No project")}
          onChange={(v) => setForm({ ...form, project_id: v, ...(form.branchPicked ? {} : { branch_id: defaultBranchFor({ branches: br.list, projectBranchId: lk.data.projects.find((x) => x.id === v)?.branch_id, userBranchId: br.myBranchId }) }) })} /></Field>
        <BranchField value={form.branch_id} onChange={(v) => setForm({ ...form, branch_id: v, branchPicked: true })} />
        <Field label={t("تاريخ الأمر", "Order date")}><input type="date" value={form.order_date} onChange={(e) => e.target.value && setForm({ ...form, order_date: e.target.value })} /></Field>
        <Field label={t("تاريخ التوريد", "Delivery date")}><input type="date" value={form.delivery_date} onChange={(e) => setForm({ ...form, delivery_date: e.target.value })} /></Field>
        <Field label={t("مكان التسليم", "Delivery place")}><input value={form.delivery_place || ""} placeholder={t("مثال: موقع المشروع", "e.g. the project site")} onChange={(e) => setForm({ ...form, delivery_place: e.target.value })} /></Field>
        <Field label={t("شروط الدفع", "Payment terms")} wide><input value={form.payment_terms || ""} placeholder={t("مثال: 30 يوماً من استلام الفاتورة", "e.g. 30 days from the invoice")} onChange={(e) => setForm({ ...form, payment_terms: e.target.value })} /></Field>
        <Field label={t("ملاحظات وشروط", "Notes & terms")} wide><textarea rows={2} value={form.notes || ""} onChange={(e) => setForm({ ...form, notes: e.target.value })} /></Field>
      </div></Panel>
      <Panel pad={false} title={t("البنود", "Lines")}>
        <div className="tbl-wrap"><table className="tbl edit">
          <thead><tr><th style={{ minWidth: 220 }}>{t("الوصف", "Description")}</th><th style={{ width: 80 }}>{t("الوحدة", "Unit")}</th><th className="n" style={{ width: 90 }}>{t("الكمية", "Qty")}</th>
            <th className="n" style={{ width: 110 }}>{t("سعر الوحدة", "Unit price")}</th><th style={{ width: 80 }}>{t("الضريبة", "VAT")}</th><th style={{ width: 130 }}>{t("فئة الميزانية", "Budget category")}</th><th className="n">{t("المبلغ", "Amount")}</th><th /></tr></thead>
          <tbody>{lines.map((l, k) => (
            <tr key={k} className={iss.has(`line${k}`) ? "invalid" : ""}>
              <td><input value={l.description || ""} onChange={(e) => setLine(k, { description: e.target.value })} /></td>
              <td><input value={l.unit || ""} onChange={(e) => setLine(k, { unit: e.target.value })} /></td>
              <td><input className="num" type="number" step="any" value={l.quantity} onChange={(e) => setLine(k, { quantity: e.target.value })} /></td>
              <td><input className="num" type="number" step="0.01" value={l.unit_price} onChange={(e) => setLine(k, { unit_price: e.target.value })} /></td>
              <td><select value={Number(l.vat_rate ?? 15)} onChange={(e) => setLine(k, { vat_rate: Number(e.target.value) })}><option value={15}>15%</option><option value={0}>0%</option></select></td>
              <td><select value={l.budget_category || "materials"} onChange={(e) => setLine(k, { budget_category: e.target.value })}>{cats.map((c) => <option key={c.id} value={c.id}>{c.label}</option>)}</select></td>
              <td className="n"><Money v={P.lineNet(l.quantity, l.unit_price)} currency={null} /></td>
              <td><button className="btn ghost sm" title={t("حذف البند", "Remove line")} onClick={() => setForm({ ...form, lines: lines.length > 1 ? lines.filter((_, j) => j !== k) : [blankPoLine()] })}>✕</button></td>
            </tr>))}</tbody>
          <tfoot>
            <tr><td colSpan={6}><button className="btn sm" onClick={() => setForm({ ...form, lines: [...lines, blankPoLine()] })}>{t("+ بند", "+ Line")}</button></td><td className="n"><Money v={tot.net} currency={null} /></td><td /></tr>
            <tr><td colSpan={6}>{t("ضريبة القيمة المضافة", "VAT")}</td><td className="n"><Money v={tot.vat} currency={null} /></td><td /></tr>
            <tr><td colSpan={6}><b>{t("الإجمالي شامل الضريبة", "Total incl. VAT")}</b></td><td className="n"><b><Money v={tot.total} currency={null} /></b></td><td /></tr>
          </tfoot>
        </table></div>
      </Panel>
      {!isNew && <ApprovalBox ap={ap} draft canSubmit={false} onChange={reload} />}
      {preview}
    </>
  );
}

/* ── purchasing settings (tolerances, approval threshold) ─────────────── */
export function PurchaseSettingsButton() {
  const { t } = useApp();
  const [open, setOpen] = useState(false);
  return <>
    <button className="btn" onClick={() => setOpen(true)}>{t("إعدادات المشتريات", "Purchasing settings")}</button>
    {open && <PurchaseSettingsModal onClose={() => setOpen(false)} />}
  </>;
}
function PurchaseSettingsModal({ onClose }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const d = useData(() => run(supabase.from("purchase_settings").select("*").maybeSingle()).catch(() => null), []);
  const [f, setF] = useState(null);
  useEffect(() => { if (!f && d.data !== undefined && !d.loading) setF({ rt: d.data?.receipt_tolerance_pct ?? 0, pt: d.data?.price_tolerance_pct ?? 0, th: d.data?.po_approval_threshold ?? "" }); }, [d.data, d.loading, f]);
  async function save(e) {
    e.preventDefault();
    const bad = (v) => !(Number(v) >= 0 && Number(v) <= 100);
    if (!iss.check([bad(f.rt) && { key: "rt", msg: t("نسبة بين 0 و 100", "A percentage between 0 and 100") }, bad(f.pt) && { key: "pt", msg: t("نسبة بين 0 و 100", "A percentage between 0 and 100") },
      f.th !== "" && Number(f.th) < 0 && { key: "th", msg: t("الحد لا يكون سالباً", "Cannot be negative") }])) return;
    if (await act(async () => { await rpc("set_purchase_settings", { p_receipt_tolerance: Number(f.rt), p_price_tolerance: Number(f.pt), p_po_threshold: f.th === "" ? null : Number(f.th) }); return true; }, t("تم الحفظ", "Saved"))) onClose();
  }
  return (
    <Modal title={t("إعدادات المشتريات", "Purchasing settings")} onClose={onClose}
      footer={<><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="pset" disabled={busy || !f}>{t("حفظ", "Save")}</button></>}>
      {!f ? <Loading /> : <form id="pset" onSubmit={save} noValidate>
        <Issues issues={iss.issues} />
        <div className="form">
          <Field label={t("سماحية زيادة الاستلام %", "Over-receipt tolerance %")} invalid={iss.has("rt")} hint={t("0 = لا يُستلم أكثر من المطلوب", "0 = never more than ordered")}><input className="num" type="number" step="0.01" value={f.rt} onChange={(e) => setF({ ...f, rt: e.target.value })} /></Field>
          <Field label={t("سماحية فرق السعر في فاتورة المورد %", "Bill price tolerance %")} invalid={iss.has("pt")} hint={t("أكثر منها يحتاج موافقة صاحب صلاحية التجاوز", "Beyond it needs an override approval")}><input className="num" type="number" step="0.01" value={f.pt} onChange={(e) => setF({ ...f, pt: e.target.value })} /></Field>
          <Field label={t("حد اعتماد أوامر الشراء (ر.س)", "PO approval threshold (SAR)")} invalid={iss.has("th")} hint={t("الأوامر الأقل منه تُعتمد دون مسار الاعتماد؛ فارغ = كل الأوامر", "Orders below it skip the workflow; empty = every order")}><input className="num" type="number" step="0.01" value={f.th} onChange={(e) => setF({ ...f, th: e.target.value })} /></Field>
        </div>
      </form>}
    </Modal>
  );
}

/* ════════════════════════════════════════════════════════════════════════
   Receipts (الاستلامات)
   ════════════════════════════════════════════════════════════════════════ */
export function PurchaseReceipts() {
  const { t } = useApp();
  const br = useBranches();
  const list = useData(() => run(supabase.from("purchase_receipts").select("*, purchase_orders(number, vendor_id, project_id), purchase_receipt_lines(quantity)")
    .order("receipt_date", { ascending: false }).order("created_at", { ascending: false }).limit(1000)), []);
  const lk = useData(async () => ({ vendors: await vendorsLk(), projects: await projectsLk() }), []);
  const fb = useBranchChips(list.data);
  return (
    <>
      <PageHead title={t("استلام المواد والخدمات", "Goods & service receipts")} sub={t("سجل تشغيلي للاستلام؛ التكلفة تُسجّل عند ترحيل فاتورة المورد المطابقة", "Operational records; the cost is recognised when the matching vendor bill is posted")} />
      <Panel pad={false}>
        <Table rows={fb.rows} loading={list.loading} toolbar={fb.bar} onRow={(r) => go(`/purchasing/orders/${r.order_id}`)} exportName={t("الاستلامات", "Receipts")}
          empty={fb.empty({ title: t("لا توجد استلامات بعد", "No receipts yet"), hint: t("افتح أمر شراء معتمداً واختر «تسجيل استلام».", "Open an approved purchase order and choose “Record receipt”."),
            action: { label: t("أوامر الشراء بانتظار الاستلام", "Orders awaiting receipt"), onClick: () => go(RECEIVABLE_ORDERS) } })}
          columns={[
            { key: "number", label: t("الرقم", "No."), caption: true, render: (r) => <span className="mono">{r.number}</span> },
            { key: "po", label: t("أمر الشراء", "Order"), render: (r) => <span className="mono">{r.purchase_orders?.number}</span>, exportValue: (r) => r.purchase_orders?.number || "" },
            { key: "vendor", label: t("المورد", "Vendor"), primary: true, render: (r) => nameOf(lk.data?.vendors, r.purchase_orders?.vendor_id), exportValue: (r) => nameOf(lk.data?.vendors, r.purchase_orders?.vendor_id) },
            { key: "project", label: t("المشروع", "Project"), secondary: true, render: (r) => nameOf(lk.data?.projects, r.purchase_orders?.project_id), exportValue: (r) => nameOf(lk.data?.projects, r.purchase_orders?.project_id) },
            { key: "receipt_date", label: t("التاريخ", "Date"), type: "date" },
            ...branchColumn(br, t),
            { key: "receiver_name", label: t("المستلم", "Received by"), render: (r) => r.receiver_name || "—" },
            { key: "q", label: t("الكمية", "Qty"), n: true, render: (r) => qtyTxt((r.purchase_receipt_lines || []).reduce((n, l) => n + Number(l.quantity), 0)),
              exportValue: (r) => (r.purchase_receipt_lines || []).reduce((n, l) => n + Number(l.quantity), 0) },
          ]} />
      </Panel>
    </>
  );
}

/* ════════════════════════════════════════════════════════════════════════
   The printed purchase order (A4) — lang 'ar' | 'en' (LTR) | 'bi'; the branch identity (0037)
   ════════════════════════════════════════════════════════════════════════ */
const num2 = (v) => Number(v || 0).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
export const PurchaseOrderDocument = forwardRef(function PurchaseOrderDocument({ po, org, letterhead, lang = "bi" }, ref) {
  const L = labelFor(lang), tx = inlineFor(lang), en = lang === "en";
  const cur = currencyLabel(lang);
  const v = po.vendor || {};
  const orgName = en ? org.name_en || org.legal_name || org.name_ar : org.legal_name || org.name_ar;
  const final = po.number && !["draft", "submitted", "rejected"].includes(po.status);
  return (
    <div className={`a4 ${letterhead ? "lh" : ""}`} ref={ref} dir={docDir(lang)} lang={en ? "en" : "ar"} style={letterheadStyle(letterhead)}>
      {!final && <div className="a4-stamp">{tx("مسودة", "Draft")}</div>}
      {po.status === "cancelled" && <div className="a4-stamp">{tx("ملغى", "Cancelled")}</div>}
      <header className="a4-head">
        <div className="a4-org">
          {!letterhead && org.logo_data && <img className="a4-logo" src={org.logo_data} alt="" />}
          <div>
            <div className="a4-org-name">{orgName}</div>
            {lang === "bi" && org.name_en && <div className="a4-org-en">{org.name_en}</div>}
            <div className="a4-meta">
              {org.vat_number && <span>{tx("الرقم الضريبي", "VAT No.", ":")} <b className="ltr">{org.vat_number}</b></span>}
              {org.cr_number && <span>{tx("س.ت", "CR", ":")} <b className="ltr">{org.cr_number}</b></span>}
            </div>
            {org.branch_name && <div className="a4-meta"><span>{tx("الفرع", "Branch", ":")} <b>{en ? org.branch_name_en || org.branch_name : org.branch_name}</b></span></div>}
            {formatAddress(org) && <div className="a4-meta">{formatAddress(org)}</div>}
          </div>
        </div>
        <div className="a4-title-box">
          <div className="a4-title">{en ? "Purchase Order" : "أمر شراء"}</div>
          {lang === "bi" && <div className="a4-title-en">Purchase Order</div>}
        </div>
      </header>
      <section className="a4-grid">
        <div className="a4-box">
          <div className="a4-box-h">{L("بيانات الأمر", "Order details")}</div>
          <table className="a4-kv"><tbody>
            <tr><th>{L("رقم الأمر", "PO no.")}</th><td className="ltr"><b>{po.number || "—"}</b></td></tr>
            <tr><th>{L("التاريخ", "Date")}</th><td className="ltr">{fmtDate(po.order_date)}</td></tr>
            {po.delivery_date && <tr><th>{L("تاريخ التوريد", "Delivery date")}</th><td className="ltr">{fmtDate(po.delivery_date)}</td></tr>}
            {po.project && <tr><th>{L("المشروع", "Project")}</th><td>{localName(po.project, lang)}</td></tr>}
            {po.delivery_place && <tr><th>{L("مكان التسليم", "Deliver to")}</th><td dir="auto">{po.delivery_place}</td></tr>}
            {(po.rfq_number || po.request_number) && <tr><th>{L("المرجع", "Reference")}</th><td className="ltr">{[po.request_number, po.rfq_number].filter(Boolean).join(" · ")}</td></tr>}
          </tbody></table>
        </div>
        <div className="a4-box">
          <div className="a4-box-h">{L("المورد", "Vendor")}</div>
          <table className="a4-kv"><tbody>
            <tr><th>{L("الاسم", "Name")}</th><td><b>{localName(v, lang) || "—"}</b>{lang === "bi" && v.name_en && <div className="ltr muted">{v.name_en}</div>}</td></tr>
            {v.vat_number && <tr><th>{L("الرقم الضريبي", "VAT no.")}</th><td className="ltr">{v.vat_number}</td></tr>}
            {(v.phone || v.email) && <tr><th>{L("التواصل", "Contact")}</th><td className="ltr">{[v.phone, v.email].filter(Boolean).join(" · ")}</td></tr>}
            {(v.city || v.address) && <tr><th>{L("العنوان", "Address")}</th><td dir="auto">{[v.address, v.city].filter(Boolean).join("، ")}</td></tr>}
          </tbody></table>
        </div>
      </section>
      <table className="a4-lines">
        <thead><tr>
          <th style={{ width: 32 }}>#</th><th className="desc">{L("الوصف", "Description")}</th><th>{L("الوحدة", "Unit")}</th>
          <th>{L("الكمية", "Qty")}</th><th>{L("سعر الوحدة", "Unit price")}</th><th>{L("الضريبة", "VAT")}</th><th>{L("المبلغ", "Amount")}</th>
        </tr></thead>
        <tbody>{(po.lines || []).map((l, k) => (
          <tr key={l.id || k}><td>{k + 1}</td><td className="desc" dir="auto">{l.description}</td><td>{l.unit || ""}</td>
            <td className="n">{qtyTxt(l.quantity)}</td><td className="n">{num2(l.unit_price)}</td><td className="n">{Number(l.vat_rate ?? 15)}%</td>
            <td className="n"><b>{num2(P.lineNet(l.quantity, l.unit_price))}</b></td></tr>))}
        </tbody>
      </table>
      <section className="a4-bottom">
        <div className="a4-words">
          <div className="a4-box-h">{L("المبلغ كتابةً", "Amount in words")}</div>
          <p>{amountInWords(po.total, lang)}</p>
          {po.payment_terms && <><div className="a4-box-h">{L("شروط الدفع", "Payment terms")}</div><p dir="auto">{po.payment_terms}</p></>}
          {po.notes && <><div className="a4-box-h">{L("ملاحظات وشروط", "Notes & terms")}</div><p dir="auto" style={{ whiteSpace: "pre-line" }}>{po.notes}</p></>}
        </div>
        <table className="a4-totals"><tbody>
          <tr><th>{L("الإجمالي قبل الضريبة", "Subtotal")}</th><td>{num2(po.subtotal)} {cur}</td></tr>
          <tr><th>{L("ضريبة القيمة المضافة", "VAT")}</th><td>{num2(po.vat_amount)} {cur}</td></tr>
          <tr className="grand"><th>{L("الإجمالي شامل الضريبة", "Total incl. VAT")}</th><td>{num2(po.total)} {cur}</td></tr>
        </tbody></table>
      </section>
      <div className="po-note">
        {lang !== "en" && <p dir="rtl">يُرجى ذكر رقم أمر الشراء في إذن التسليم والفاتورة الضريبية. لا تُقبل فاتورة بكميات أو أسعار تخالف هذا الأمر.</p>}
        {lang !== "ar" && <p dir="ltr">Please quote the PO number on the delivery note and the tax invoice. Invoices that differ from this order in quantity or price are not accepted.</p>}
      </div>
      <div className="po-sign">
        <div><div>{L("أعدّه", "Prepared by")}</div><div className="po-sign-line">&nbsp;</div></div>
        <div><div>{L("اعتمده", "Approved by")}</div><div className="po-sign-line">{po.approved_name || "\u00a0"}</div></div>
        <div><div>{L("قبول المورد (الاسم والتوقيع والختم)", "Vendor acceptance (name, signature, stamp)")}</div><div className="po-sign-line">&nbsp;</div></div>
      </div>
      {!letterhead && <footer className="a4-foot">
        {org.invoice_footer && <div className="a4-foot-note">{org.invoice_footer}</div>}
        <div className="a4-contact">{[org.phone, org.email, org.website].filter(Boolean).map((x) => <span key={x} className="ltr">{x}</span>)}</div>
        <div className="a4-gen">GDXora · Global Drive IT Solutions</div>
      </footer>}
    </div>
  );
});

/* ════════════════════════════════════════════════════════════════════════
   Vendor bill ↔ purchase order: the three-way match panel on a bill (finance.jsx)
   ════════════════════════════════════════════════════════════════════════ */
export function BillMatchPanel({ billId, draft, onChange }) {
  const { t, can } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [ov, setOv] = useState(null);
  const d = useData(() => (billId ? rpc("bill_match_check", { p_bill: billId }) : Promise.resolve(null)), [billId]);
  const m = d.data;
  if (!m || (!Number(m.linked) && !m.override)) return null;
  const open = (m.variances || []).filter((v) => !v.approved);
  const describe = (v) => (v.kind === "qty"
    ? t(`${v.order_number} بند ${v.line_no}: يُفوتر ${qtyTxt(v.bill_qty)} (+${qtyTxt(v.billed_before)} سابقاً) والمستلم ${qtyTxt(v.received_qty)} فقط`,
        `${v.order_number} line ${v.line_no}: billing ${qtyTxt(v.bill_qty)} (+${qtyTxt(v.billed_before)} before) but only ${qtyTxt(v.received_qty)} received`)
    : t(`${v.order_number} بند ${v.line_no}: سعر الفاتورة ${money(v.bill_price)} وسعر الأمر ${money(v.po_price)} (السماحية ${Number(v.tolerance_pct)}%)`,
        `${v.order_number} line ${v.line_no}: billed at ${money(v.bill_price, "en")}, ordered at ${money(v.po_price, "en")} (tolerance ${Number(v.tolerance_pct)}%)`));
  async function approve(e) {
    e.preventDefault();
    if (!iss.check([!String(ov.reason || "").trim() && { key: "reason", msg: t("اكتب سبب قبول الفرق — يُحفظ مع الفاتورة", "Give the reason — it is kept with the bill") }])) return;
    if (await act(async () => { await rpc("approve_bill_variance", { p_bill: billId, p_reason: ov.reason }); return true; }, t("اعتُمد الفرق — يمكن ترحيل الفاتورة الآن", "Variance approved — the bill can be posted"))) { setOv(null); d.reload(); onChange?.(); }
  }
  return (
    <Panel title={<span className="row" style={{ gap: 8 }}>{t("المطابقة الثلاثية (أمر الشراء ← الاستلام ← الفاتورة)", "Three-way match (order → receipt → bill)")}
      {draft && (open.length ? <Badge kind="bad">{t(`${open.length} فرق`, `${open.length} variance(s)`)}</Badge> : <Badge kind="ok">{t("مطابقة", "Matched")}</Badge>)}</span>}
      actions={draft && open.length > 0 && can("purchasing.override") && <button className="btn sm" onClick={() => { iss.clear(); setOv({ reason: "" }); }}>{t("اعتماد الفرق", "Approve variance")}</button>}>
      <div className="grid" style={{ gap: 6 }}>
        <div>{t("أوامر الشراء:", "Purchase orders:")} {(m.orders || []).map((o, i) => <span key={o.id}>{i > 0 && "، "}<a href={`#/purchasing/orders/${o.id}`} className="mono">{o.number}</a></span>)}</div>
        {draft && !(m.variances || []).length && <div className="muted">{t("الكميات لا تتجاوز المستلم والأسعار مطابقة لأمر الشراء.", "Quantities within what was received, prices as ordered.")}</div>}
        {(m.variances || []).map((v, i) => <div key={i} className={`alert ${v.approved ? "ok" : "bad"}`} style={{ margin: 0 }}>{describe(v)}{v.approved && <b> — {t("معتمد", "approved")}</b>}</div>)}
        {draft && open.length > 0 && !can("purchasing.override") && <div className="muted" style={{ fontSize: 12 }}>{t("لا تُرحّل الفاتورة حتى تُصحّح، أو يعتمد الفرق صاحب صلاحية «تجاوز فروقات المطابقة الثلاثية».", "The bill cannot be posted until corrected, or a holder of the override permission approves the variance.")}</div>}
        {m.override && <div className="muted" style={{ fontSize: 12 }}>{t("اعتمد الفرق:", "Variance approved by:")} {m.override.approved_name} — {m.override.reason} ({fmtDate(m.override.approved_at)})</div>}
      </div>
      {ov && <Modal title={t("اعتماد فرق المطابقة", "Approve the match variance")} onClose={() => setOv(null)}
        footer={<><button className="btn" onClick={() => setOv(null)}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="bmov" disabled={busy}>{t("اعتماد", "Approve")}</button></>}>
        <form id="bmov" onSubmit={approve} noValidate>
          {open.map((v, i) => <p key={i}>{describe(v)}</p>)}
          <Issues issues={iss.issues} />
          <Field label={t("السبب", "Reason")} required wide invalid={iss.has("reason")}><textarea rows={3} value={ov.reason} onChange={(e) => setOv({ reason: e.target.value })} /></Field>
          <p className="muted" style={{ fontSize: 12 }}>{t("يُعتمد الفرق كما هو الآن؛ أي تغيير لاحق في الكمية أو السعر يحتاج اعتماداً جديداً.", "The variance is approved as it is now; a later change needs a new approval.")}</p>
        </form>
      </Modal>}
    </Panel>
  );
}
