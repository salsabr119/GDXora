import { useEffect, useState } from "react";
import { supabase, rpc, run } from "../supabase.js";
import { Resource, RecordForm, validateRecord } from "../crud.jsx";
import { useApp, useData, useAction, Issues, useIssues, PageHead, Panel, Table, Money, DateText, StatusBadge, Badge, Field, Modal, Tabs, Select, go, Loading, NoPermission, useDirtyGuard, goBack, confirmDialog, counted } from "../ui.jsx";
import { editorMode } from "../lib/editorMode.js";
import { useListFilter } from "../filters.jsx";
import { daysBetween } from "../lib/periods.js";
import * as L from "../lookups.js";
import { today, num, money, fmtDate, plainDate, isVatNumber, isSaIban } from "../lib/format.js";
import { DateRange } from "./accounting.jsx";
import { BranchField, SaveContext, BranchFilterSelect, useBranches, useBranchChips, chipBars, branchColumn } from "../branches.jsx";
import { defaultBranchFor, branchLabel } from "../lib/branches.js";
import { BillMatchPanel } from "./purchasing.jsx";
import { liveBillMatch } from "../lib/purchasing.js";
import { payState, defaultAccountFor, methodAccountMismatch, followMethod, methodKind } from "../lib/payments.js";
import { DocPayments, PayStateBadge } from "./docPayments.jsx";
import { CapitaliseModal } from "./assets.jsx";

/* ── vendors ─────────────────────────────────────────────────────────── */
export function Vendors() {
  const { t } = useApp();
  return <Resource cfg={{
    table: "vendors", title: t("الموردون ومقاولو الباطن", "Vendors & subcontractors"), order: "name_ar.asc", managePerm: "finance.manage",
    search: ["code", "name_ar", "name_en", "vat_number"], defaults: { vendor_type: "supplier", payment_terms_days: 30, active: true },
    empty: { title: t("لا يوجد موردون بعد", "No vendors yet"),
             hint: t("سجّل الموردين ومقاولي الباطن لتسجّل فواتيرهم وتحمّل تكاليفها على المشاريع.", "Add suppliers and subcontractors to record their bills and charge them to projects."),
             actionLabel: t("أضف أول مورد", "Add the first vendor") },
    columns: [
      { key: "code", label: t("الرمز", "Code"), caption: true, render: (r) => <span className="mono">{r.code}</span> },
      { key: "name_ar", label: t("الاسم", "Name"), primary: true },
      { key: "vendor_type", label: t("النوع", "Type"), secondary: true, render: (r) => ({ supplier: t("مورد", "Supplier"), subcontractor: t("مقاول باطن", "Subcontractor"), service: t("خدمات", "Services"), government: t("جهة حكومية", "Government") })[r.vendor_type] },
      { key: "vat_number", label: t("الرقم الضريبي", "VAT no."), render: (r) => <span className="mono">{r.vat_number || "—"}</span> },
      { key: "phone", label: t("الجوال", "Phone"), render: (r) => <span className="mono">{r.phone || "—"}</span> },
    ],
    fields: [
      { key: "name_ar", label: t("الاسم (عربي)", "Name (Arabic)"), required: true },
      { key: "name_en", label: t("الاسم (إنجليزي)", "Name (English)"), ltr: true },
      { key: "vendor_type", label: t("النوع", "Type"), type: "select", options: [
        { id: "supplier", label: t("مورد", "Supplier") }, { id: "subcontractor", label: t("مقاول باطن", "Subcontractor") },
        { id: "service", label: t("خدمات", "Services") }, { id: "government", label: t("جهة حكومية", "Government") }] },
      { key: "vat_number", label: t("الرقم الضريبي", "VAT number"), ltr: true, validate: (v) => (isVatNumber(v) ? null : t("الرقم الضريبي غير صحيح — 15 رقماً يبدأ وينتهي بـ 3", "Invalid VAT number — 15 digits starting and ending with 3")) },
      { key: "cr_number", label: t("السجل التجاري", "CR number"), ltr: true },
      { key: "phone", label: t("الجوال", "Phone"), ltr: true },
      { key: "email", label: t("البريد", "E-mail"), type: "email", ltr: true },
      { key: "city", label: t("المدينة", "City") },
      { key: "address", label: t("العنوان", "Address") },
      { key: "iban", label: t("الآيبان", "IBAN"), ltr: true, validate: (v) => (isSaIban(v) ? null : t("الآيبان غير صحيح — SA متبوعاً بـ 22 رقماً", "Invalid IBAN — SA followed by 22 digits")) },
      { key: "payment_terms_days", label: t("مدة السداد (يوم)", "Payment terms (days)"), type: "number" },
      { key: "active", label: t("نشط", "Active"), type: "checkbox" },
      { key: "is_broker", label: t("وسيط (يستحق عمولات)", "Broker (earns referral commissions)"), type: "checkbox" },
      { key: "notes", label: t("ملاحظات", "Notes"), type: "textarea", wide: true },
    ],
  }} />;
}

/* ── vendor bills ────────────────────────────────────────────────────── */
const billBalance = (b) => (b.status === "posted" ? Number(b.net_payable) - Number(b.amount_paid) : 0);

export function Bills() {
  const { t, can } = useApp();
  const list = useData(() => run(supabase.from("bills").select("id, number, vendor_ref, bill_date, due_date, status, total, net_payable, amount_paid, branch_id, vendors(name_ar), projects(name_ar)")
    .order("bill_date", { ascending: false }).limit(1000)), []);
  const day = today();
  const f = useListFilter(list.data, [
    { key: "draft", label: t("مسودة", "Draft"), test: (b) => b.status === "draft" },
    { key: "posted", label: t("مُرحّل", "Posted"), test: (b) => b.status === "posted" },
    { key: "unpaid", label: t("غير مسددة", "Unpaid"), test: (b) => billBalance(b) > 0.004 },
    { key: "partial", label: t("مدفوعة جزئياً", "Partially paid"), test: (b) => payState(b) === "partial" },
    { key: "paid", label: t("مسددة بالكامل", "Fully paid"), test: (b) => b.status === "posted" && billBalance(b) <= 0.004 },
    { key: "overdue", label: t("متأخرة السداد", "Overdue"), kind: "bad", test: (b) => billBalance(b) > 0.004 && daysBetween(b.due_date || b.bill_date, day) > 0 },
    // the dashboard alert «فواتير موردين مستحقة خلال 7 أيام» opens this chip (same rule as attention_items 'bills_due')
    { key: "due7", label: t("مستحقة خلال 7 أيام", "Due within 7 days"), test: (b) => b.status === "posted" && billBalance(b) > 0.004 && daysBetween(day, b.due_date || b.bill_date) <= 7 },
    { key: "cancelled", label: t("ملغاة", "Cancelled"), test: (b) => b.status === "cancelled" }]);
  const br = useBranches();
  const fb = useBranchChips(f.rows);
  const manage = can("finance.manage");
  return (
    <>
      <PageHead title={t("فواتير الموردين", "Vendor bills")} sub={t("ضريبة المدخلات تُسجّل تلقائياً وتظهر في الإقرار الضريبي", "Input VAT is recorded automatically for the VAT return")}>
        {manage && <button className="btn primary fab" onClick={() => go("/finance/bills/new")}>{t("+ فاتورة مورد", "+ Bill")}</button>}
      </PageHead>
      <Panel pad={false}>
        <Table rows={fb.rows} loading={list.loading} toolbar={chipBars(f.bar, fb.bar)} onRow={(r) => go(`/finance/bills/${r.id}`)}
          empty={fb.empty(f.empty({ title: t("لا توجد فواتير موردين بعد", "No vendor bills yet"),
            hint: t("سجّل فواتير الموردين ومقاولي الباطن وحمّلها على المشاريع؛ ضريبة المدخلات تُحتسب تلقائياً.", "Record supplier and subcontractor bills and charge them to projects; input VAT is computed automatically."),
            action: manage && { label: t("سجّل أول فاتورة مورد", "Record the first bill"), onClick: () => go("/finance/bills/new") } }))} columns={[
          { key: "number", label: t("الرقم", "No."), caption: true, render: (r) => <span className="mono">{r.number || "—"}</span>, mobile: (r) => r.number && <span className="mono">{r.number}</span> },
          { key: "vendor_ref", label: t("رقم فاتورة المورد", "Vendor ref"), mobileLabel: t("مرجع المورد", "Vendor ref"), render: (r) => <span className="mono">{r.vendor_ref || "—"}</span> },
          { key: "v", label: t("المورد", "Vendor"), primary: true, render: (r) => r.vendors?.name_ar },
          { key: "p", label: t("المشروع", "Project"), secondary: true, render: (r) => r.projects?.name_ar || "—", mobile: (r) => r.projects?.name_ar },
          { key: "bill_date", label: t("التاريخ", "Date"), type: "date" },
          ...branchColumn(br, t),
          { key: "total", label: t("الإجمالي", "Total"), type: "money" },
          { key: "bal", label: t("المتبقي", "Balance"), n: true, render: (r) => r.status === "posted" ? <Money v={r.net_payable - r.amount_paid} currency={null} /> : "—" },
          { key: "status", label: t("الحالة", "Status"), badge: true, render: (r) => <span className="row"><StatusBadge status={r.status} /><PayStateBadge doc={r} /></span> },
        ]} />
      </Panel>
    </>
  );
}

const blankBillLine = (tax) => ({ description: "", account_id: null, project_id: null, quantity: 1, unit_price: 0, tax_code_id: tax || null });

export function BillEditor({ params }) {
  const { t, can } = useApp();
  const br = useBranches();
  const isNew = params.id === "new";
  const [act, busy] = useAction();
  const iss = useIssues();
  const [form, setForm] = useState(null);
  const [ov, setOv] = useState(null);           // «اعتماد الفرق» of the three-way match: { reason }
  const lk = useData(async () => ({
    vendors: await L.vendors(), projects: await L.projects(), tax: await L.taxCodes(),
    accounts: (await L.accounts()).filter((a) => a.type === "expense" || a.type === "asset"),
  }), []);
  const bill = useData(async () => {
    if (isNew) return null;
    const b = await run(supabase.from("bills").select("*, vendors(name_ar)").eq("id", params.id).single());
    const lines = await run(supabase.from("bill_lines").select("*, accounts(code, name_ar), projects(name_ar)").eq("bill_id", params.id).order("line_no"));
    const pays = await run(supabase.from("payments").select("id, number, payment_date, amount, status, journal_entry_id").eq("bill_id", params.id));
    // the order lines behind PO-linked lines, the price tolerance and any approved variance (0056) — the live match
    const match = b.status === "draft" ? await rpc("bill_match_check", { p_bill: params.id }).catch(() => null) : null;
    // fixed assets made from the lines (0047) — users without assets.view simply get none
    const cap = b.status === "posted" ? Object.fromEntries(((await rpc("bill_lines_capitalisation", { p_bill: params.id }).catch(() => [])) || []).map((x) => [x.bill_line_id, x])) : {};
    return { ...b, lines, pays, cap, match };
  }, [params.id]);
  const std = lk.data?.tax?.find((x) => x.category === "S")?.id;
  useEffect(() => {
    // opened from a project ("+ فاتورة تكلفة"): ?project=<id> preselects it
    const fromProject = new URLSearchParams(window.location.hash.split("?")[1] || "").get("project");
    if (isNew && lk.data && !form) setForm({ vendor_id: null, vendor_ref: "", project_id: fromProject || null, bill_date: today(), retention_amount: 0, notes: "", lines: [blankBillLine(std)],
      branch_id: defaultBranchFor({ branches: br.list, projectBranchId: lk.data.projects.find((x) => x.id === fromProject)?.branch_id, userBranchId: br.myBranchId }) });
    if (!isNew && bill.data?.status === "draft" && !form) setForm({ ...bill.data, lines: bill.data.lines.length ? bill.data.lines : [blankBillLine(std)] });
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [lk.data, bill.data, form]);

  const b = bill.data;
  const editable = (isNew || b?.status === "draft") && can("finance.manage");
  useDirtyGuard(form, b);
  const mode = editorMode({ isNew, canManage: can("finance.manage"), ready: !!lk.data, record: b, form, editable });
  if (mode === "denied") return <NoPermission back="/finance/bills" />;
  // a draft this user edits shows its form once built — never a read-only face of a record that is about to change
  if (mode === "loading" || (mode === "view" && editable)) return <Loading />;

  if (mode === "view") {
    const balance = Number(b.net_payable) - Number(b.amount_paid);
    return (
      <>
        <PageHead title={`${t("فاتورة مورد", "Bill")} ${b.number || ""}`} record={b.number || t("فاتورة مورد", "Bill")} sub={<span className="row"><StatusBadge status={b.status} /><PayStateBadge doc={b} /></span>}>
          <button className="btn" onClick={() => goBack("/finance/bills")}>{t("رجوع", "Back")}</button>
          {b.status === "posted" && balance > 0 && can("finance.manage") && <button className="btn primary" onClick={() => go(`/finance/payments?bill=${b.id}`)}>{t("تسجيل سداد", "Record payment")}</button>}
          {b.journal_entry_id && <a className="btn" href={`#/accounting/journals/${b.journal_entry_id}`}>{t("القيد", "Journal")}</a>}
        </PageHead>
        <Panel><div className="form">
          <Field label={t("المورد", "Vendor")}>{b.vendors?.name_ar}</Field><Field label={t("رقم فاتورة المورد", "Vendor ref")}>{b.vendor_ref || "—"}</Field>
          <Field label={t("التاريخ", "Date")}><DateText v={b.bill_date} /></Field><Field label={t("الاستحقاق", "Due")}><DateText v={b.due_date} /></Field>
          <Field label={t("الإجمالي", "Total")}><Money v={b.total} /></Field><Field label={t("المحتجزات", "Retention")}><Money v={b.retention_amount} /></Field>
          <Field label={t("صافي المستحق", "Net payable")}><Money v={b.net_payable} /></Field><Field label={t("المتبقي", "Balance")}><Money v={balance} /></Field>
          {br.multi && <Field label={t("الفرع", "Branch")}>{br.name(b.branch_id)}</Field>}
        </div></Panel>
        <Panel pad={false}><Table rows={b.lines} columns={[
          { key: "description", label: t("الوصف", "Description") }, { key: "a", label: t("الحساب", "Account"), render: (r) => `${r.accounts?.code} — ${r.accounts?.name_ar}` },
          { key: "p", label: t("المشروع", "Project"), render: (r) => r.projects?.name_ar || "—" },
          { key: "line_net", label: t("الصافي", "Net"), type: "money" }, { key: "line_vat", label: t("الضريبة", "VAT"), type: "money" },
          ...(b.status === "posted" && can("assets.view") ? [{ key: "fa", label: t("الأصول الثابتة", "Fixed assets"), exportValue: () => "",
            render: (r) => <BillLineAssets line={r} cap={bill.data.cap?.[r.id]} bill={b} onDone={bill.reload} /> }] : [])]} /></Panel>
        {b.status === "posted" && <DocPayments doc={b} pays={b.pays} kind="payment" />}
        <BillMatchPanel billId={b.id} draft={b.status === "draft"} />
      </>
    );
  }

  const lines = form.lines;
  const taxById = Object.fromEntries(lk.data.tax.map((x) => [x.id, x]));
  const calc = lines.map((l) => { const net = Math.round(Number(l.quantity || 0) * Number(l.unit_price || 0) * 100) / 100; return { net, vat: Math.round(net * Number(taxById[l.tax_code_id]?.rate || 0)) / 100 }; });
  const sub = calc.reduce((n, c) => n + c.net, 0), vat = calc.reduce((n, c) => n + c.vat, 0);
  const setLine = (k, patch) => setForm({ ...form, lines: lines.map((l, j) => (j === k ? { ...l, ...patch } : l)) });
  // three-way match recomputed on every keystroke (same rule as the server's _bill_po_variances; posting re-checks it)
  const live = liveBillMatch(lines, b?.match);
  const unresolved = live.open.length > 0;

  function problems(posting) {
    const out = [];
    if (!form.vendor_id) out.push({ key: "vendor", msg: t("اختر المورد", "Choose the vendor") });
    if (!form.bill_date) out.push({ key: "date", msg: t("أدخل تاريخ الفاتورة", "Enter the bill date") });
    lines.forEach((l, k) => {
      const n = k + 1, started = l.description || l.account_id || Number(l.unit_price);
      if (!started) return;
      if (!String(l.description || "").trim()) out.push({ key: `line${k}`, msg: t(`البند ${n}: أدخل الوصف`, `Line ${n}: enter a description`) });
      if (!l.account_id) out.push({ key: `line${k}`, msg: t(`البند ${n}: اختر حساب المصروف أو التكلفة`, `Line ${n}: choose the expense/cost account`) });
      if (!(Number(l.quantity) > 0)) out.push({ key: `line${k}`, msg: t(`البند ${n}: الكمية يجب أن تكون أكبر من صفر`, `Line ${n}: quantity must be above zero`) });
      if (Number(l.unit_price) < 0) out.push({ key: `line${k}`, msg: t(`البند ${n}: السعر لا يكون سالباً`, `Line ${n}: price cannot be negative`) });
    });
    if (!lines.some((l) => String(l.description || "").trim() && l.account_id)) out.push(t("أضف بنداً واحداً على الأقل (وصف + حساب + مبلغ)", "Add at least one line (description, account, amount)"));
    if (posting && sub + vat <= 0) out.push(t("إجمالي الفاتورة يجب أن يكون أكبر من صفر", "The bill total must be above zero"));
    if (Number(form.retention_amount) < 0) out.push({ key: "retention", msg: t("المحتجزات لا تكون سالبة", "Retention cannot be negative") });
    if (Number(form.retention_amount) > sub + vat) out.push({ key: "retention", msg: t("المحتجزات أكبر من إجمالي الفاتورة", "Retention exceeds the bill total") });
    if (posting) for (const v of live.open) {
      const k = lines.findIndex((l) => l.po_line_id === v.po_line_id);
      out.push({ key: `line${k}`, msg: matchText(v) });
    }
    return out;
  }
  async function save() {
    const header = { vendor_id: form.vendor_id, vendor_ref: form.vendor_ref || null, project_id: form.project_id || null, bill_date: form.bill_date,
                     due_date: form.due_date || null, retention_amount: Number(form.retention_amount || 0), notes: form.notes || null, branch_id: form.branch_id || null };
    if (!header.vendor_id) throw new Error(t("اختر المورد", "Select a vendor"));
    let id = params.id;
    if (isNew) id = (await run(supabase.from("bills").insert(header).select("id").single())).id;
    else await run(supabase.from("bills").update(header).eq("id", id));
    await run(supabase.from("bill_lines").delete().eq("bill_id", id));
    const rows = lines.filter((l) => l.description && l.account_id).map((l, k) => ({ bill_id: id, line_no: k + 1, description: l.description, account_id: l.account_id,
      project_id: l.project_id || form.project_id || null, quantity: Number(l.quantity || 1), unit_price: Number(l.unit_price || 0), tax_code_id: l.tax_code_id || null,
      po_line_id: l.po_line_id || null }));
    if (rows.length) await run(supabase.from("bill_lines").insert(rows));
    return id;
  }
  // the saved record first, then the form is rebuilt from it (clearing the form first would rebuild it from the stale record)
  const after = async (id) => { if (isNew) go(`/finance/bills/${id}`); else { await bill.reload(); setForm(null); } };
  // a variance described in words (live, before saving)
  function matchText(v) {
    const ref = `${v.order_number || t("أمر الشراء", "PO")} ${t("بند", "line")} ${v.line_no}`;
    return v.kind === "qty"
      ? t(`${ref}: الكمية المفوترة ${num(v.bill_qty)}${Number(v.billed_before) ? ` (+${num(v.billed_before)} فوترت سابقاً)` : ""} أكبر من المستلم ${num(v.received_qty)}`,
          `${ref}: billing ${num(v.bill_qty)}${Number(v.billed_before) ? ` (+${num(v.billed_before)} billed before)` : ""} exceeds the ${num(v.received_qty)} received`)
      : t(`${ref}: سعر الفاتورة ${money(v.bill_price)} يختلف عن سعر أمر الشراء ${money(v.po_price)} (السماحية ${Number(v.tolerance_pct)}%)`,
          `${ref}: unit price ${money(v.bill_price, "en")} differs from the order price ${money(v.po_price, "en")} (tolerance ${Number(v.tolerance_pct)}%)`);
  }
  // the override: save the draft as it is now, approve its variances with a reason (approve_bill_variance), rebuild the form
  async function approveVariance(e) {
    e.preventDefault();
    if (!iss.check([!String(ov.reason || "").trim() && { key: "reason", msg: t("اكتب سبب قبول الفرق — يُحفظ مع الفاتورة", "Give the reason — it is kept with the bill") }])) return;
    const ok = await act(async () => {
      const id = await save();
      await rpc("approve_bill_variance", { p_bill: id, p_reason: ov.reason });
      await bill.reload(); setForm(null);
      return true;
    }, t("حُفظت الفاتورة واعتُمد الفرق — يمكن ترحيلها الآن", "Bill saved and variance approved — it can be posted now"));
    if (ok) setOv(null);
  }
  async function onSave() { if (!iss.check(problems(false))) return; const id = await act(save, t("تم الحفظ", "Saved")); if (id) after(id); }
  async function onPost() {
    if (!iss.check(problems(true))) return;
    if (!await confirmDialog(t("ترحيل فاتورة المورد؟\nبعد الترحيل لا يمكن تعديلها، ويُسجّل المبلغ على حساب المورد.", "Post the vendor bill? It can't be edited afterwards."))) return;
    // the posted bill (number, «مُرحّل», journal link, payment button) is loaded before the success message
    await act(async () => {
      const id = await save();
      const number = await rpc("post_bill", { p_bill: id });
      if (isNew) go(`/finance/bills/${id}`); else { await bill.reload(); setForm(null); }
      return number || "";
    }, (n) => t(`تم ترحيل فاتورة المورد ${n}\nسُجّل القيد والمستحق للمورد. السداد من «سندات القبض والصرف».`, `Bill ${n} posted`));
  }

  return (
    <>
      <PageHead stickyActions title={isNew ? t("فاتورة مورد جديدة", "New bill") : t("فاتورة مورد — مسودة", "Bill — draft")}
                record={isNew ? t("جديد", "New") : b?.number || t("مسودة", "Draft")}>
        <button className="btn" onClick={() => goBack("/finance/bills")}>{t("رجوع", "Back")}</button>
        {!isNew && <button className="btn danger" disabled={busy} onClick={async () => { if (await confirmDialog(t("حذف المسودة؟", "Delete draft?")) && await act(async () => { await run(supabase.from("bills").delete().eq("id", params.id)); return true; })) go("/finance/bills"); }}>{t("حذف", "Delete")}</button>}
        <SaveContext branchId={form?.branch_id} />
        <button className="btn" onClick={onSave} disabled={busy}>{t("حفظ كمسودة", "Save draft")}</button>
        {can("finance.approve") && <button className="btn primary" onClick={onPost} disabled={busy || unresolved}
          title={unresolved ? t("لا تُرحّل حتى تُصحّح فروقات المطابقة الثلاثية أو تُعتمد", "Resolve or approve the three-way match differences first") : undefined}>{t("ترحيل", "Post")}</button>}
      </PageHead>
      <Issues issues={ov ? [] : iss.issues} />
      <Panel><div className="form">
        <Field label={t("المورد", "Vendor")} required invalid={iss.has("vendor")}><Select value={form.vendor_id} onChange={(v) => setForm({ ...form, vendor_id: v })} options={lk.data.vendors} /></Field>
        <Field label={t("رقم فاتورة المورد", "Vendor invoice no.")}><input value={form.vendor_ref || ""} onChange={(e) => setForm({ ...form, vendor_ref: e.target.value })} /></Field>
        <Field label={t("المشروع (اختياري)", "Project (optional)")}><Select value={form.project_id} onChange={(v) => setForm({ ...form, project_id: v, ...(form.branchPicked ? {} : {
          branch_id: defaultBranchFor({ branches: br.list, projectBranchId: lk.data.projects.find((x) => x.id === v)?.branch_id, userBranchId: br.myBranchId }) }) })}
          options={lk.data.projects} placeholder={t("بدون مشروع — مصروف عام للشركة", "No project — company overhead")} /></Field>
        <BranchField value={form.branch_id} onChange={(v) => setForm({ ...form, branch_id: v, branchPicked: true })} />
        <Field label={t("التاريخ", "Date")} required invalid={iss.has("date")}><input type="date" value={form.bill_date} onChange={(e) => setForm({ ...form, bill_date: e.target.value })} /></Field>
        <Field label={t("الاستحقاق", "Due date")}><input type="date" value={form.due_date || ""} onChange={(e) => setForm({ ...form, due_date: e.target.value })} /></Field>
        <Field label={t("محتجزات (مقاول باطن)", "Retention (subcontractor)")} invalid={iss.has("retention")}><input className="num" type="number" step="0.01" min="0" value={form.retention_amount ?? 0} onChange={(e) => setForm({ ...form, retention_amount: e.target.value })} /></Field>
      </div></Panel>
      <Panel pad={false} title={t("البنود", "Lines")}>
        <div className="tbl-wrap"><table className="tbl edit">
          <thead><tr><th style={{ minWidth: 200 }}>{t("الوصف", "Description")}</th><th style={{ minWidth: 220 }}>{t("حساب المصروف/التكلفة", "Expense/cost account")}</th><th style={{ minWidth: 160 }}>{t("المشروع", "Project")}</th>
            <th className="n">{t("الكمية", "Qty")}</th><th className="n">{t("السعر", "Price")}</th><th style={{ minWidth: 140 }}>{t("الضريبة", "Tax")}</th><th className="n">{t("الصافي", "Net")}</th><th /></tr></thead>
          <tbody>{lines.map((l, k) => [
            <tr key={k} className={iss.has(`line${k}`) || live.perLine[k]?.open.length ? "invalid" : ""}>
              <td><input value={l.description} onChange={(e) => setLine(k, { description: e.target.value })} />{l.po_line_id && <small className="muted">{t("من أمر الشراء — المشروع من الأمر", "From the purchase order — project from the order")}</small>}</td>
              <td><select value={l.account_id || ""} onChange={(e) => setLine(k, { account_id: e.target.value || null })}><option value="">—</option>{lk.data.accounts.map((a) => <option key={a.id} value={a.id}>{a.label}</option>)}</select></td>
              <td><select value={l.project_id || ""} onChange={(e) => setLine(k, { project_id: e.target.value || null })}><option value="">{form.project_id ? t("(نفس مشروع الفاتورة)", "(same as bill)") : t("بدون مشروع", "No project")}</option>{lk.data.projects.map((a) => <option key={a.id} value={a.id}>{a.label}</option>)}</select></td>
              <td><input className="num" type="number" step="any" style={{ width: 80 }} value={l.quantity} onChange={(e) => setLine(k, { quantity: e.target.value })} /></td>
              <td><input className="num" type="number" step="0.01" style={{ width: 110 }} value={l.unit_price} onChange={(e) => setLine(k, { unit_price: e.target.value })} /></td>
              <td><select value={l.tax_code_id || ""} onChange={(e) => setLine(k, { tax_code_id: e.target.value || null })}><option value="">{t("بدون ضريبة", "No VAT")}</option>{lk.data.tax.map((x) => <option key={x.id} value={x.id}>{x.label}</option>)}</select></td>
              <td className="n">{num(calc[k].net)}</td>
              <td><button className="btn ghost sm" disabled={lines.length <= 1} onClick={() => setForm({ ...form, lines: lines.filter((_, j) => j !== k) })}>✕</button></td>
            </tr>,
            live.perLine[k] && <MatchLineRow key={`m${k}`} m={live.perLine[k]} line={l} />,
          ])}</tbody>
          <tfoot><tr><td colSpan={6}><button className="btn sm" onClick={() => setForm({ ...form, lines: [...lines, blankBillLine(std)] })}>{t("+ بند", "+ Line")}</button></td>
            <td className="n"><Money v={sub} currency={null} /></td><td /></tr></tfoot>
        </table></div>
        <div className="panel-body row" style={{ justifyContent: "flex-end", gap: 24 }}>
          <span>{t("الضريبة", "VAT")}: <Money v={vat} /></span><b>{t("الإجمالي", "Total")}: <Money v={sub + vat} /></b>
          {Number(form.retention_amount) > 0 && <span>{t("الصافي بعد المحتجزات", "Net after retention")}: <Money v={sub + vat - Number(form.retention_amount)} /></span>}
        </div>
      </Panel>
      {live.linked > 0 && <Panel title={<span className="row" style={{ gap: 8 }}>{t("المطابقة الثلاثية (أمر الشراء ← الاستلام ← الفاتورة)", "Three-way match (order → receipt → bill)")}
          {unresolved ? <Badge kind="bad">{t(`${live.open.length} فرق`, `${live.open.length} difference(s)`)}</Badge> : <Badge kind="ok">{t("مطابقة", "Matched")}</Badge>}</span>}
        actions={unresolved && can("purchasing.override") && <button className="btn sm" disabled={busy} onClick={() => { iss.clear(); setOv({ reason: "" }); }}>{t("اعتماد الفرق", "Approve variance")}</button>}>
        <div className="grid" style={{ gap: 6 }}>
          <div>{t("أوامر الشراء:", "Purchase orders:")} {(b?.match?.orders || []).map((o, i) => <span key={o.id}>{i > 0 && "، "}<a href={`#/purchasing/orders/${o.id}`} className="mono">{o.number}</a></span>)}</div>
          {!live.variances.length && <div className="muted">{t("الكميات لا تتجاوز المستلم والأسعار مطابقة لأمر الشراء.", "Quantities within what was received, prices as ordered.")}</div>}
          {live.variances.map((v, i) => <div key={i} className={`alert ${v.approved ? "ok" : "bad"}`} style={{ margin: 0 }}>{matchText(v)}{v.approved && <b> — {t("معتمد", "approved")}</b>}</div>)}
          {unresolved && <div className="muted" style={{ fontSize: 12 }}>{can("purchasing.override")
            ? t("صحّح الكمية أو السعر، أو اضغط «اعتماد الفرق» واكتب السبب — تُحفظ الفاتورة ثم يُعتمد الفرق كما هو.", "Correct the quantity or price, or «Approve variance» with a reason — the bill is saved and the variance approved as it is.")
            : t("لا تُرحّل الفاتورة حتى تُصحّح، أو يعتمد الفرق صاحب صلاحية «تجاوز فروقات المطابقة الثلاثية».", "The bill cannot be posted until corrected, or a holder of the override permission approves the variance.")}</div>}
          {b?.match?.override && <div className="muted" style={{ fontSize: 12 }}>{t("اعتمد الفرق:", "Variance approved by:")} {b.match.override.approved_name} — {b.match.override.reason} ({fmtDate(b.match.override.approved_at)})</div>}
        </div>
      </Panel>}
      {ov && <Modal title={t("اعتماد فرق المطابقة", "Approve the match variance")} onClose={() => setOv(null)}
        footer={<><button className="btn" onClick={() => setOv(null)}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="bmov-live" disabled={busy}>{t("حفظ واعتماد", "Save & approve")}</button></>}>
        <form id="bmov-live" onSubmit={approveVariance} noValidate>
          {live.open.map((v, i) => <p key={i}>{matchText(v)}</p>)}
          <Issues issues={iss.issues} />
          <Field label={t("السبب", "Reason")} required wide invalid={iss.has("reason")}><textarea rows={3} value={ov.reason} onChange={(e) => setOv({ reason: e.target.value })} /></Field>
          <p className="muted" style={{ fontSize: 12 }}>{t("تُحفظ الفاتورة كمسودة بالبنود الحالية ثم يُعتمد الفرق كما هو؛ أي تغيير لاحق في الكمية أو السعر يحتاج اعتماداً جديداً.", "The draft is saved with the current lines and the variance approved as it is; a later change needs a new approval.")}</p>
        </form>
      </Modal>}
    </>
  );
}

/** under a bill line from a purchase order: ordered / received / billed before / this bill / order price, live */
function MatchLineRow({ m, line }) {
  const { t } = useApp();
  const qtyBad = m.open.some((v) => v.kind === "qty"), priceBad = m.open.some((v) => v.kind === "price");
  const cell = (bad, label, value) => <span style={{ color: bad ? "var(--bad)" : undefined, fontWeight: bad ? 700 : 400 }}>{label}: <span className="mono">{value}</span></span>;
  return (
    <tr className="match-line"><td colSpan={8} style={{ paddingTop: 0, fontSize: 12 }}>
      <span className="row" style={{ gap: 14, flexWrap: "wrap" }}>
        <span className="muted mono">{m.po.order_number} · {t("بند", "line")} {m.po.line_no}</span>
        {cell(false, t("المطلوب", "Ordered"), num(m.po.ordered_qty))}
        {cell(qtyBad, t("المستلم", "Received"), num(m.po.received_qty))}
        {cell(false, t("فوتر سابقاً", "Billed before"), num(m.po.billed_qty))}
        {cell(qtyBad, t("في هذه الفاتورة", "This bill"), num(m.billed))}
        {cell(priceBad, t("سعر الأمر", "Order price"), num(m.po.unit_price))}
        {priceBad && cell(true, t("سعر الفاتورة", "Bill price"), num(line.unit_price))}
        {!m.open.length && <Badge kind="ok">{t("مطابق", "Matched")}</Badge>}
      </span>
    </td></tr>
  );
}

/* ── receipt & payment vouchers ──────────────────────────────────────── */
export function Payments() {
  const { t, can, lang } = useApp();
  const br = useBranches();
  const [act, busy] = useAction();
  const iss = useIssues();
  const q = new URLSearchParams(window.location.hash.split("?")[1] || "");
  const [edit, setEdit] = useState(null);
  const list = useData(() => run(supabase.from("payments").select("*, accounts!payments_account_id_fkey(name_ar), customers(name_ar), vendors(name_ar), invoices(number), bills(number)")
    .order("payment_date", { ascending: false }).order("created_at", { ascending: false }).limit(500)), []);
  const lk = useData(async () => ({
    cash: await L.accounts({ cash: true }), customers: await L.customers(), vendors: await L.vendors(), projects: await L.projects(),
    accounts: await L.accounts(),
    invoices: (await run(supabase.from("invoices").select("id, number, customer_id, net_payable, amount_paid, project_id, branch_id").eq("status", "issued").neq("doc_type", "credit_note")))
      .filter((i) => Number(i.net_payable) - Number(i.amount_paid) > 0).map((i) => ({ ...i, label: `${i.number} — ${money(i.net_payable - i.amount_paid, lang)}` })),
    bills: (await run(supabase.from("bills").select("id, number, vendor_ref, vendor_id, net_payable, amount_paid, project_id, branch_id").eq("status", "posted")))
      .filter((b) => Number(b.net_payable) - Number(b.amount_paid) > 0).map((b) => ({ ...b, label: `${b.number} ${b.vendor_ref ? `(${b.vendor_ref})` : ""} — ${money(b.net_payable - b.amount_paid, lang)}` })),
  }), []);

  // { account_id, _autoAccount }: the account the screen chose for a method; a hand-picked account is kept when the method changes
  const autoAccount = (method) => { const id = defaultAccountFor(method, lk.data?.cash); return { account_id: id, _autoAccount: id }; };
  useEffect(() => {
    if (!lk.data || edit) return;
    const inv = q.get("invoice") && lk.data.invoices.find((i) => i.id === q.get("invoice"));
    const bill = q.get("bill") && lk.data.bills.find((b) => b.id === q.get("bill"));
    // the account follows the method: bank transfer → the bank account, cash → the cash box (still editable)
    const acc = autoAccount("bank_transfer");
    if (inv) setEdit({ direction: "receipt", purpose: "invoice", invoice_id: inv.id, customer_id: inv.customer_id, amount: Number(inv.net_payable) - Number(inv.amount_paid), payment_date: today(), method: "bank_transfer", ...acc, branch_id: inv.branch_id });
    if (bill) setEdit({ direction: "payment", purpose: "bill", bill_id: bill.id, vendor_id: bill.vendor_id, amount: Number(bill.net_payable) - Number(bill.amount_paid), payment_date: today(), method: "bank_transfer", ...acc, branch_id: bill.branch_id });
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [lk.data]);

  const purposes = {
    receipt: [["invoice", t("تحصيل فاتورة", "Invoice receipt")], ["customer_advance", t("دفعة مقدمة من عميل", "Customer advance")],
              ["customer_on_account", t("دفعة على الحساب من عميل", "Customer on account")], ["other", t("قبض آخر", "Other receipt")]],
    payment: [["bill", t("سداد فاتورة مورد", "Bill payment")], ["vendor_on_account", t("دفعة لمورد على الحساب", "Vendor on account")],
              ["salaries", t("صرف رواتب", "Salaries")], ["gosi", t("سداد التأمينات الاجتماعية", "GOSI")], ["other", t("مصروف / صرف آخر", "Other payment / expense")]],
  };
  const e = edit || {};
  const fields = lk.data ? [
    { key: "direction", label: t("نوع السند", "Voucher type"), type: "select", required: true, options: [{ id: "receipt", label: t("سند قبض", "Receipt") }, { id: "payment", label: t("سند صرف", "Payment") }] },
    { key: "purpose", label: t("الغرض", "Purpose"), type: "select", required: true, options: (purposes[e.direction] || []).map(([id, label]) => ({ id, label })) },
    { key: "payment_date", label: t("التاريخ", "Date"), type: "date", required: true },
    { key: "account_id", label: t("الصندوق / البنك", "Cash / bank"), type: "select", required: true, options: lk.data.cash },
    { key: "amount", label: t("المبلغ", "Amount"), type: "money", required: true },
    { key: "method", label: t("طريقة الدفع", "Method"), type: "select", options: [{ id: "bank_transfer", label: t("تحويل بنكي", "Bank transfer") }, { id: "cash", label: t("نقداً", "Cash") },
      { id: "cheque", label: t("شيك", "Cheque") }, { id: "card", label: t("بطاقة", "Card") }, { id: "sadad", label: t("سداد", "SADAD") }] },
    ...(e.purpose === "invoice" ? [{ key: "invoice_id", label: t("الفاتورة", "Invoice"), type: "select", required: true, options: lk.data.invoices }] : []),
    ...(e.purpose === "bill" ? [{ key: "bill_id", label: t("فاتورة المورد", "Bill"), type: "select", required: true, options: lk.data.bills }] : []),
    ...(["customer_advance", "customer_on_account"].includes(e.purpose) ? [{ key: "customer_id", label: t("العميل", "Customer"), type: "select", required: true, options: lk.data.customers }] : []),
    ...(e.purpose === "vendor_on_account" ? [{ key: "vendor_id", label: t("المورد", "Vendor"), type: "select", required: true, options: lk.data.vendors }] : []),
    ...(e.purpose === "other" ? [{ key: "counter_account_id", label: t("الحساب المقابل", "Counter account"), type: "select", required: true, options: lk.data.accounts.filter((a) => !a.is_cash) }] : []),
    { key: "project_id", label: t("المشروع", "Project"), type: "select", options: lk.data.projects },
    ...(br.multi ? [{ key: "branch_id", label: t("الفرع", "Branch"), type: "select", required: true,
                      options: br.list.filter((x) => x.active || x.id === e.branch_id).map((x) => ({ id: x.id, label: branchLabel(x, lang) })) }] : []),
    { key: "reference", label: t("المرجع (رقم الحوالة/الشيك)", "Reference"), ltr: true },
    { key: "memo", label: t("البيان", "Memo"), wide: true },
  ] : [];

  async function save(post) {
    const out = validateRecord(fields, e, t);
    if (!(Number(e.amount) > 0)) out.push({ key: "amount", msg: t("المبلغ يجب أن يكون أكبر من صفر", "The amount must be above zero") });
    const inv = e.purpose === "invoice" && lk.data.invoices.find((x) => x.id === e.invoice_id);
    if (inv && Number(e.amount) > Number(inv.net_payable) - Number(inv.amount_paid) + 0.001)
      out.push({ key: "amount", msg: t(`المبلغ أكبر من المتبقي على الفاتورة (${money(Number(inv.net_payable) - Number(inv.amount_paid), lang)})`, "Amount exceeds the invoice balance") });
    const bl = e.purpose === "bill" && lk.data.bills.find((x) => x.id === e.bill_id);
    if (bl && Number(e.amount) > Number(bl.net_payable) - Number(bl.amount_paid) + 0.001)
      out.push({ key: "amount", msg: t(`المبلغ أكبر من المتبقي على فاتورة المورد (${money(Number(bl.net_payable) - Number(bl.amount_paid), lang)})`, "Amount exceeds the bill balance") });
    if (!iss.check(out)) return;
    if (mismatch && !await confirmDialog({ title: t("الحساب لا يناسب طريقة الدفع", "Account and method differ"), message: mismatchText(), danger: true,
                                          confirm: post ? t("نعم، رحّل بهذا الحساب", "Yes, post with this account") : t("نعم، احفظ بهذا الحساب", "Yes, save with this account") })) return;
    if (post && !await confirmDialog(t(`ترحيل سند ${e.direction === "receipt" ? "القبض" : "الصرف"} بمبلغ ${money(e.amount, lang)}؟\nبعد الترحيل لا يمكن تعديله.`, `Post this voucher of ${money(e.amount, lang)}? It can't be edited afterwards.`))) return;
    const rec = {};
    for (const f of fields) rec[f.key] = e[f.key] ?? null;
    for (const k of ["invoice_id", "bill_id", "customer_id", "vendor_id", "counter_account_id"]) if (!fields.find((f) => f.key === k)) rec[k] = null;
    const id = await act(async () => {
      let id = e.id;
      if (id) await run(supabase.from("payments").update(rec).eq("id", id));
      else id = (await run(supabase.from("payments").insert(rec).select("id").single())).id;
      if (post) await rpc("post_payment", { p_payment: id });
      return id;
    }, post ? t("تم ترحيل السند\nسُجّل القيد وتحدّث رصيد الصندوق/البنك والطرف المقابل.", "Voucher posted") : t("تم حفظ السند كمسودة", "Saved as draft"));
    if (id) { setEdit(null); list.reload(); lk.reload(); window.location.hash = "#/finance/payments"; }
  }
  const dir = { receipt: t("قبض", "Receipt"), payment: t("صرف", "Payment") };
  const selAccount = lk.data?.cash.find((a) => a.id === e.account_id);
  const mismatch = Boolean(edit && methodAccountMismatch(e.method, selAccount));
  function mismatchText() {
    const bankMethod = methodKind(e.method) === "bank";
    const name = selAccount ? `«${selAccount.name_ar}»` : "";
    return bankMethod
      ? t(`طريقة الدفع بنكية لكن الحساب المختار ${name} صندوق نقدية — هل هذا مقصود؟ عادةً يُختار حساب البنك.`, `The method is a bank method but ${selAccount?.name_en || selAccount?.name_ar || "the account"} is a cash box — is that intended? Usually the bank account is chosen.`)
      : t(`طريقة الدفع «نقداً» لكن الحساب المختار ${name} حساب بنكي — هل هذا مقصود؟ عادةً يُختار الصندوق.`, `The method is cash but ${selAccount?.name_en || selAccount?.name_ar || "the account"} is a bank account — is that intended? Usually the cash box is chosen.`);
  }
  const fb = useBranchChips(list.data);
  const newVoucher = (v) => setEdit({ payment_date: today(), method: "bank_transfer", ...autoAccount("bank_transfer"),
                                      branch_id: defaultBranchFor({ branches: br.list, userBranchId: br.myBranchId }), ...v });
  const allPurposes = Object.fromEntries([...purposes.receipt, ...purposes.payment]);

  return (
    <>
      <PageHead title={t("سندات القبض والصرف", "Receipts & payments")}>
        {can("finance.manage") && <>
          <button className="btn" onClick={() => newVoucher({ direction: "payment", purpose: "other" })}>{t("+ سند صرف", "+ Payment")}</button>
          <button className="btn primary fab" onClick={() => newVoucher({ direction: "receipt", purpose: "invoice" })}>{t("+ سند قبض", "+ Receipt")}</button></>}
      </PageHead>
      <Panel pad={false}>
        <Table rows={fb.rows} loading={list.loading} toolbar={fb.bar} empty={fb.empty(undefined)} onRow={(r) => r.status === "draft" ? setEdit({ ...r }) : r.journal_entry_id && go(`/accounting/journals/${r.journal_entry_id}`)} columns={[
          { key: "number", label: t("الرقم", "No."), caption: true, render: (r) => <span className="mono">{r.number || "—"}</span>, mobile: (r) => r.number && <span className="mono">{r.number}</span> },
          { key: "direction", label: t("النوع", "Type"), caption: true, render: (r) => <span className={r.direction === "receipt" ? "pos" : "neg"}>{dir[r.direction]}</span> },
          { key: "payment_date", label: t("التاريخ", "Date"), type: "date" },
          { key: "purpose", label: t("الغرض", "Purpose"), render: (r) => allPurposes[r.purpose] },
          { key: "party", label: t("الطرف / المستند", "Party / document"), primary: true, render: (r) => r.invoices?.number || r.bills?.number || r.customers?.name_ar || r.vendors?.name_ar || r.memo || "—" },
          { key: "acc", label: t("الحساب", "Account"), render: (r) => r.accounts?.name_ar },
          ...branchColumn(br, t),
          { key: "amount", label: t("المبلغ", "Amount"), type: "money" },
          { key: "status", label: t("الحالة", "Status"), badge: true, render: (r) => <StatusBadge status={r.status} /> },
        ]} />
      </Panel>
      {edit && lk.data && (
        <Modal wide title={e.direction === "receipt" ? t("سند قبض", "Receipt voucher") : t("سند صرف", "Payment voucher")} onClose={() => { setEdit(null); iss.clear(); }}
          footer={<>
            {e.id && <button className="btn danger" disabled={busy} onClick={async () => { if (await act(async () => { await run(supabase.from("payments").delete().eq("id", e.id)); return true; })) { setEdit(null); list.reload(); } }}>{t("حذف", "Delete")}</button>}
            <span style={{ flex: 1 }} />
            <button className="btn" onClick={() => setEdit(null)}>{t("إلغاء", "Cancel")}</button>
            <button className="btn" onClick={() => save(false)} disabled={busy}>{t("حفظ كمسودة", "Save draft")}</button>
            {can("finance.approve") && <button className="btn primary" onClick={() => save(true)} disabled={busy}>{t("ترحيل", "Post")}</button>}
          </>}>
          <Issues issues={iss.issues} />
          {mismatch && <div className="alert warn">{mismatchText()}</div>}
          <RecordForm fields={fields} value={e} invalid={iss.has} onChange={(v) => {
            if (v.direction !== e.direction) v.purpose = purposes[v.direction][0][0];
            // a new method moves an automatically chosen account to the method's side (bank / cash box)
            if (v.method !== e.method && followMethod(e.account_id, e._autoAccount)) Object.assign(v, autoAccount(v.method));
            if (v.invoice_id && v.invoice_id !== e.invoice_id) { const i = lk.data.invoices.find((x) => x.id === v.invoice_id); v.amount = Number(i.net_payable) - Number(i.amount_paid); v.project_id = i.project_id; v.branch_id = i.branch_id || v.branch_id; }
            if (v.bill_id && v.bill_id !== e.bill_id) { const b = lk.data.bills.find((x) => x.id === v.bill_id); v.amount = Number(b.net_payable) - Number(b.amount_paid); v.project_id = b.project_id; v.branch_id = b.branch_id || v.branch_id; }
            setEdit(v);
          }} />
        </Modal>
      )}
    </>
  );
}

/* ── aging ───────────────────────────────────────────────────────────── */
export function Aging() {
  const { t } = useApp();
  const [tab, setTab] = useState("ar");
  const [asOf, setAsOf] = useState(today());
  const [branch, setBranch] = useState(null);
  // both sides load together so each tab shows its count (red when something is past due)
  const d = useData(async () => {
    const b = branch ? { p_branch: branch } : {};
    const [ar, ap] = await Promise.all([rpc("ar_aging", { p_as_of: asOf, ...b }), rpc("ap_aging", { p_as_of: asOf, ...b })]);
    return { ar: ar || [], ap: ap || [] };
  }, [asOf, branch]);
  const rows = d.data?.[tab] || [];
  const late = (list) => (list || []).some((r) => ["d30", "d60", "d90", "over90"].some((k) => Number(r[k]) > 0.004));
  const sum = (k) => rows.reduce((n, r) => n + Number(r[k]), 0);
  const cols = [
    { key: tab === "ar" ? "customer" : "vendor", label: tab === "ar" ? t("العميل", "Customer") : t("المورد", "Vendor") },
    { key: "current_amt", label: t("غير مستحق", "Current"), type: "money" }, { key: "d30", label: "1–30", type: "money" },
    { key: "d60", label: "31–60", type: "money" }, { key: "d90", label: "61–90", type: "money" },
    { key: "over90", label: t("أكثر من 90", "90+"), type: "money" }, { key: "total", label: t("الإجمالي", "Total"), type: "money" },
  ];
  return (
    <>
      <PageHead title={t("أعمار الذمم", "Aging")}>
        <BranchFilterSelect value={branch} onChange={setBranch} />
        <label className="muted">{t("كما في", "As of")}</label><input type="date" style={{ width: 160 }} value={asOf} onChange={(e) => setAsOf(e.target.value)} />
      </PageHead>
      <Tabs value={tab} onChange={setTab} tabs={[["ar", counted(t("مستحقات العملاء", "Receivables"), d.data?.ar.length, late(d.data?.ar))],
        ["ap", counted(t("مستحقات الموردين", "Payables"), d.data?.ap.length, late(d.data?.ap))]]} />
      <Panel pad={false}>
        <Table rows={d.data ? rows : null} loading={d.loading} columns={cols} exportName={`${tab === "ar" ? t("أعمار ذمم العملاء", "AR aging") : t("أعمار ذمم الموردين", "AP aging")} ${plainDate(asOf)}`}
          empty={tab === "ar" ? { title: t("لا توجد مستحقات على العملاء", "No receivables"), hint: t("كل الفواتير المصدرة محصّلة حتى هذا التاريخ.", "Every issued invoice is collected as of this date.") }
                              : { title: t("لا توجد مستحقات للموردين", "No payables"), hint: t("كل فواتير الموردين المرحّلة مسددة حتى هذا التاريخ.", "Every posted bill is paid as of this date.") }} footer={<><td>{t("الإجمالي", "Total")}</td>
          {["current_amt", "d30", "d60", "d90", "over90", "total"].map((k) => <td key={k} className="n"><Money v={sum(k)} currency={null} /></td>)}</>} />
      </Panel>
    </>
  );
}

/* ── VAT return ──────────────────────────────────────────────────────── */
export function VatReturn() {
  const { t } = useApp();
  const y = today().slice(0, 4);
  const qStart = `${y}-${String(Math.floor((Number(today().slice(5, 7)) - 1) / 3) * 3 + 1).padStart(2, "0")}-01`;
  const [from, setFrom] = useState(qStart);
  const [to, setTo] = useState(today());
  const d = useData(() => rpc("vat_return", { p_from: from, p_to: to }), [from, to]);
  const rows = Object.fromEntries((d.data || []).map((r) => [r.line, r]));
  const g = (k, f) => Number(rows[k]?.[f] || 0);
  const outVat = g("sales_standard", "vat") + g("sales_advance_recovery", "vat");
  const inVat = g("purchases_standard", "vat");
  const Line = ({ label, k }) => <tr><td>{label}</td><td className="n"><Money v={g(k, "taxable")} currency={null} /></td><td className="n"><Money v={g(k, "vat")} currency={null} /></td></tr>;
  return (
    <>
      <PageHead title={t("إقرار ضريبة القيمة المضافة", "VAT return")} sub={t("ملخص بحسب نموذج الإقرار لدى هيئة الزكاة والضريبة والجمارك", "Summary following the ZATCA return form")}>
        <DateRange from={from} to={to} setFrom={setFrom} setTo={setTo} />
      </PageHead>
      <Panel pad={false}>
        <table className="tbl">
          <thead><tr><th>{t("البند", "Line")}</th><th className="n">{t("المبلغ", "Amount")}</th><th className="n">{t("الضريبة", "VAT")}</th></tr></thead>
          <tbody>
            <Line label={t("المبيعات الخاضعة للنسبة الأساسية", "Standard-rated sales")} k="sales_standard" />
            <Line label={t("تعديلات: استرداد دفعات مقدمة", "Adjustments: advance recoveries")} k="sales_advance_recovery" />
            <Line label={t("المبيعات الخاضعة للنسبة الصفرية", "Zero-rated sales")} k="sales_zero_rated" />
            <Line label={t("المبيعات المعفاة / خارج النطاق", "Exempt / out-of-scope sales")} k="sales_exempt" />
            <tr><td><b>{t("إجمالي ضريبة المخرجات", "Total output VAT")}</b></td><td /><td className="n"><b><Money v={outVat} currency={null} /></b></td></tr>
            <Line label={t("المشتريات الخاضعة للنسبة الأساسية", "Standard-rated purchases")} k="purchases_standard" />
            <tr><td><b>{t("إجمالي ضريبة المدخلات", "Total input VAT")}</b></td><td /><td className="n"><b><Money v={inVat} currency={null} /></b></td></tr>
          </tbody>
          <tfoot><tr><td>{t("صافي الضريبة المستحقة (المستردة)", "Net VAT due (refundable)")}</td><td /><td className="n"><Money v={outVat - inVat} /></td></tr></tfoot>
        </table>
      </Panel>
    </>
  );
}

/** «رسملة» on a posted bill line: the assets made from it, and the action while some of it is left (0047) */
function BillLineAssets({ line, cap, bill, onDone }) {
  const { t, can } = useApp();
  const [open, setOpen] = useState(false);
  const left = Number(cap?.remaining ?? line.line_net);
  return (
    <span className="row" style={{ gap: 6, flexWrap: "wrap" }} onClick={(e) => e.stopPropagation()}>
      {(cap?.assets || []).map((a) => <a key={a.id} className="mono" href={`#/assets/${a.id}`}>{a.code}</a>)}
      {can("assets.capitalize") && left > 0 && <button className="btn sm" onClick={() => setOpen(true)}>{t("رسملة", "Capitalise")}</button>}
      {open && <CapitaliseModal line={{ id: line.id, description: line.description, remaining: left, bill_date: bill.bill_date, project_id: line.project_id || bill.project_id }}
        onClose={() => setOpen(false)} onDone={() => { setOpen(false); onDone(); }} />}
    </span>
  );
}
