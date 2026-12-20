import { useEffect, useRef, useState } from "react";
import QRCode from "qrcode";
import { supabase, rpc, run, api } from "../supabase.js";
import { Resource } from "../crud.jsx";
import { useApp, useData, useAction, Issues, useIssues, PageHead, Panel, Table, Money, DateText, StatusBadge, Field, Badge, Select, go, Loading, NoPermission, useDirtyGuard, goBack, confirmDialog } from "../ui.jsx";
import { editorMode } from "../lib/editorMode.js";
import * as L from "../lookups.js";
import { processInvoice } from "../lib/zatca/index.js";
import { today, num, isVatNumber, money, shareText } from "../lib/format.js";
import { daysOverdue } from "../lib/periods.js";
import { useListFilter } from "../filters.jsx";
import { InvoiceDocument, A4Viewer, docTitle } from "./InvoiceDocument.jsx";
import { nodeToPdf, downloadBlob, shareOrDownload } from "../lib/pdf.js";
import { useLetterhead } from "../lib/letterhead.js";
import { BranchField, SaveContext, useBranches, useBranchChips, chipBars, branchColumn, useDocumentOrg } from "../branches.jsx";
import { defaultBranchFor } from "../lib/branches.js";
import { useDocLang, DocLangPicker } from "../docLang.jsx";

/* ── customers ───────────────────────────────────────────────────────── */
export function Customers() {
  const { t } = useApp();
  return <Resource cfg={{
    table: "customers", title: t("العملاء", "Customers"), order: "name_ar.asc", managePerm: "sales.manage",
    search: ["code", "name_ar", "name_en", "vat_number", "phone"],
    defaults: { customer_type: "business", country: "SA", payment_terms_days: 30, active: true },
    empty: { title: t("لا يوجد عملاء بعد", "No customers yet"),
             hint: t("أضف عملاءك ببياناتهم الضريبية وعنوانهم الوطني لتصدر لهم فواتير ضريبية، أو استوردهم دفعة واحدة من Excel.", "Add customers with their VAT number and national address to invoice them, or import them all from Excel."),
             actionLabel: t("أضف أول عميل", "Add the first customer") },
    columns: [
      { key: "code", label: t("الرمز", "Code"), caption: true, render: (r) => <span className="mono">{r.code}</span> },
      { key: "name_ar", label: t("الاسم", "Name"), primary: true },
      { key: "vat_number", label: t("الرقم الضريبي", "VAT no."), render: (r) => <span className="mono">{r.vat_number || "—"}</span> },
      { key: "city", label: t("المدينة", "City") },
      { key: "phone", label: t("الجوال", "Phone"), render: (r) => <span className="mono">{r.phone || "—"}</span> },
      { key: "active", label: "", badge: true, render: (r) => !r.active && <Badge kind="bad">{t("موقوف", "Inactive")}</Badge> },
    ],
    fields: [
      { section: t("البيانات الأساسية", "Basics") },
      { key: "name_ar", label: t("الاسم (عربي)", "Name (Arabic)"), required: true },
      { key: "name_en", label: t("الاسم (إنجليزي)", "Name (English)"), ltr: true },
      { key: "customer_type", label: t("النوع", "Type"), type: "select", options: [
        { id: "business", label: t("منشأة", "Business") }, { id: "government", label: t("جهة حكومية", "Government") },
        { id: "individual", label: t("فرد", "Individual") }] },
      { key: "vat_number", label: t("الرقم الضريبي", "VAT number"), ltr: true, hint: t("إلزامي للفواتير الضريبية للمنشآت", "Required on B2B tax invoices"), validate: (v) => (isVatNumber(v) ? null : t("الرقم الضريبي غير صحيح — 15 رقماً يبدأ وينتهي بـ 3", "Invalid VAT number — 15 digits starting and ending with 3")) },
      { key: "cr_number", label: t("السجل التجاري", "CR number"), ltr: true },
      { key: "phone", label: t("الجوال", "Phone"), type: "tel", ltr: true },
      { key: "email", label: t("البريد", "E-mail"), type: "email", ltr: true, hint: t("تُرسل إليه تذكيرات السداد إن فُعّلت", "Payment reminders go here when turned on") },
      { key: "no_reminders", label: t("إيقاف التذكيرات (لا ترسل تذكيرات سداد لهذا العميل)", "Stop reminders (never send payment reminders to this customer)"), type: "checkbox" },
      { section: t("العنوان الوطني (إلزامي للفاتورة الضريبية)", "National address (required on tax invoices)") },
      { key: "street", label: t("الشارع", "Street") },
      { key: "building_no", label: t("رقم المبنى", "Building no."), ltr: true, validate: (v) => (/^\d{4}$/.test(v) ? null : t("رقم المبنى في العنوان الوطني 4 أرقام", "Building number is 4 digits")) },
      { key: "district", label: t("الحي", "District") },
      { key: "city", label: t("المدينة", "City") },
      { key: "postal_code", label: t("الرمز البريدي", "Postal code"), ltr: true, validate: (v) => (/^\d{5}$/.test(v) ? null : t("الرمز البريدي 5 أرقام", "Postal code is 5 digits")) },
      { key: "country", label: t("الدولة", "Country"), ltr: true },
      { section: t("الائتمان", "Credit") },
      { key: "payment_terms_days", label: t("مدة السداد (يوم)", "Payment terms (days)"), type: "number" },
      { key: "credit_limit", label: t("حد الائتمان", "Credit limit"), type: "money", validate: (v) => (Number(v) < 0 ? t("القيمة لا تكون سالبة", "Value cannot be negative") : null) },
      { key: "active", label: t("نشط", "Active"), type: "checkbox" },
      { key: "notes", label: t("ملاحظات", "Notes"), type: "textarea", wide: true },
    ],
  }} />;
}

/* ── items / services ────────────────────────────────────────────────── */
export function Items() {
  const { t } = useApp();
  return <Resource cfg={{
    table: "items", title: t("الخدمات والأصناف", "Services & items"), order: "name_ar.asc", managePerm: "sales.manage",
    loadLookups: async () => ({ tax: await L.taxCodes(), rev: (await L.accounts()).filter((a) => a.type === "revenue") }),
    defaults: { kind: "service", unit: "وحدة", unit_price: 0, active: true },
    columns: [
      { key: "code", label: t("الرمز", "Code"), render: (r) => <span className="mono">{r.code}</span> },
      { key: "name_ar", label: t("الاسم", "Name") },
      { key: "unit", label: t("الوحدة", "Unit") },
      { key: "unit_price", label: t("السعر", "Price"), type: "money" },
    ],
    fields: [
      { key: "name_ar", label: t("الاسم (عربي)", "Name (Arabic)"), required: true },
      { key: "name_en", label: t("الاسم (إنجليزي)", "Name (English)"), ltr: true },
      { key: "kind", label: t("النوع", "Kind"), type: "select", options: [{ id: "service", label: t("خدمة", "Service") }, { id: "goods", label: t("سلعة", "Goods") }] },
      { key: "unit", label: t("الوحدة", "Unit") },
      { key: "unit_price", label: t("سعر الوحدة", "Unit price"), type: "money", validate: (v) => (Number(v) < 0 ? t("القيمة لا تكون سالبة", "Value cannot be negative") : null) },
      { key: "tax_code_id", label: t("رمز الضريبة", "Tax code"), type: "select", options: (lk) => lk.tax || [] },
      { key: "revenue_account_id", label: t("حساب الإيراد", "Revenue account"), type: "select", options: (lk) => lk.rev || [] },
      { key: "active", label: t("نشط", "Active"), type: "checkbox" },
    ],
  }} />;
}

/* ── invoices list ───────────────────────────────────────────────────── */
export function payState(inv) {
  if (inv.status !== "issued" || inv.doc_type === "credit_note") return null;
  const bal = Number(inv.net_payable) - Number(inv.amount_paid);
  return bal <= 0.004 ? "paid" : Number(inv.amount_paid) > 0 ? "partial" : "unpaid";
}
const DOC = (t) => ({ invoice: t("فاتورة", "Invoice"), credit_note: t("إشعار دائن", "Credit note"), debit_note: t("إشعار مدين", "Debit note") });

/** chips of the invoices list — `?status=overdue` is linked to from elsewhere (keep the keys) */
export const invoiceFilters = (t, day = today()) => [
  { key: "draft", label: t("مسودة", "Draft"), test: (r) => r.status === "draft" },
  { key: "issued", label: t("مُصدرة", "Issued"), test: (r) => r.status === "issued" },
  { key: "unpaid", label: t("غير مدفوعة", "Unpaid"), test: (r) => payState(r) === "unpaid" || payState(r) === "partial" },
  { key: "paid", label: t("مدفوعة", "Paid"), test: (r) => payState(r) === "paid" },
  { key: "overdue", label: t("متأخرة السداد", "Overdue"), kind: "bad", test: (r) => daysOverdue(r, day) > 0 },
];

export function Invoices() {
  const { t, can } = useApp();
  const list = useData(() => run(supabase.from("invoices").select("id, number, doc_type, invoice_kind, status, issue_date, due_date, total, net_payable, amount_paid, zatca_status, zatca_hash, branch_id, customers(name_ar), projects(name_ar)")
    .order("created_at", { ascending: false }).limit(1000)), []);
  const f = useListFilter(list.data, invoiceFilters(t));
  const br = useBranches();
  const fb = useBranchChips(f.rows);
  const doc = DOC(t);
  const day = today();
  const manage = can("sales.manage");
  return (
    <>
      <PageHead title={t("الفواتير الضريبية", "Tax invoices")} sub={t("متوافقة مع متطلبات هيئة الزكاة والضريبة والجمارك (فاتورة)", "ZATCA (Fatoora) compliant")}>
        {manage && <button className="btn primary fab" onClick={() => go("/sales/invoices/new")}>{t("+ فاتورة", "+ Invoice")}</button>}
      </PageHead>
      <Panel pad={false}>
        <Table rows={fb.rows} loading={list.loading} toolbar={chipBars(f.bar, fb.bar)} onRow={(r) => go(`/sales/invoices/${r.id}`)}
          empty={fb.empty(f.empty({ title: t("لا توجد فواتير بعد", "No invoices yet"),
            hint: t("الفاتورة تُصدر متوافقة مع زاتكا (رمز QR وبصمة) ويُرحّل قيدها تلقائياً.", "Invoices are issued ZATCA-compliant (QR and hash) and posted to the ledger automatically."),
            action: manage && { label: t("أنشئ أول فاتورة", "Create the first invoice"), onClick: () => go("/sales/invoices/new") } }))} columns={[
          { key: "number", label: t("الرقم", "No."), caption: true, render: (r) => <span className="mono">{r.number || "—"}</span>, mobile: (r) => r.number && <span className="mono">{r.number}</span> },
          { key: "doc_type", label: t("النوع", "Type"), render: (r) => <>{doc[r.doc_type]} <span className="muted">· {r.invoice_kind === "standard" ? "B2B" : "B2C"}</span></> },
          { key: "issue_date", label: t("التاريخ", "Date"), type: "date" },
          { key: "c", label: t("العميل", "Customer"), primary: true, render: (r) => r.customers?.name_ar || t("عميل نقدي", "Cash customer") },
          { key: "p", label: t("المشروع", "Project"), secondary: true, render: (r) => r.projects?.name_ar || "—", mobile: (r) => r.projects?.name_ar },
          ...branchColumn(br, t),
          { key: "total", label: t("الإجمالي", "Total"), type: "money" },
          { key: "status", label: t("الحالة", "Status"), badge: true,
            // card: one state badge (overdue wins over the payment state) + ZATCA pending; the table keeps every badge
            mobile: (r) => <span className="row">{daysOverdue(r, day) > 0 ? <Badge kind="bad">{t(`متأخرة ${daysOverdue(r, day)} يوم`, `${daysOverdue(r, day)}d overdue`)}</Badge>
              : <StatusBadge status={payState(r) || r.status} />}{r.status === "issued" && !r.zatca_hash && <Badge kind="bad">ZATCA</Badge>}</span>,
            render: (r) => <span className="row"><StatusBadge status={r.status} />{payState(r) && <StatusBadge status={payState(r)} />}
            {daysOverdue(r, day) > 0 && <Badge kind="bad">{t(`متأخرة ${daysOverdue(r, day)} يوم`, `${daysOverdue(r, day)} days overdue`)}</Badge>}
            {r.status === "issued" && !r.zatca_hash && <Badge kind="bad">{t("ZATCA معلّقة", "ZATCA pending")}</Badge>}</span> },
        ]} />
      </Panel>
    </>
  );
}

/* ── invoice editor / viewer ─────────────────────────────────────────── */
const blank = (tax) => ({ item_id: null, description: "", quantity: 1, unit_price: 0, discount: 0, tax_code_id: tax || null });

/**
 * After issuing: phase 2 (company onboarded) → the server signs and clears /
 * reports with ZATCA; otherwise phase 1 here in the browser (XML, hash, QR).
 * @returns {{ phase, status?, messages?, retry? }}
 */
async function zatcaProcess(id) {
  const st = await rpc("zatca_onboarding_status").catch(() => null);
  if (st?.active) {
    const r2 = await api("/api/zatca/submit", { invoice_id: id });
    if (r2.phase === 2 || r2.legacy) return r2;
  }
  await zatcaPhase1(id);
  return { phase: 1 };
}

/** human message for the toast after issuing / resubmitting */
export function zatcaMessage(r, t) {
  if (!r || r.phase === 1) return { kind: "ok", text: t("تم إصدار الفاتورة\nتولّد رمز QR وبصمة ZATCA وتم ترحيل القيد. يمكنك الآن تنزيل PDF أو مشاركتها.", "Invoice issued") };
  const msgs = (r.messages || []).map((m) => `${m.code}: ${m.message}`).slice(0, 4).join("\n");
  if (r.status === "cleared") return { kind: "ok", text: t("تم إصدار الفاتورة واعتمادها من زاتكا ✓\nأصبحت جاهزة للمشاركة مع العميل.", "Issued and cleared by ZATCA") };
  if (r.status === "reported") return { kind: "ok", text: t("تم إصدار الفاتورة والإبلاغ عنها لزاتكا ✓", "Issued and reported to ZATCA") };
  if (r.status === "warning") return { kind: "ok", text: t(`قبلت زاتكا الفاتورة مع تنبيهات:\n${msgs}`, `Accepted by ZATCA with warnings:\n${msgs}`) };
  if (r.status === "rejected") return { kind: "bad", text: t(`رفضت زاتكا الفاتورة:\n${msgs}\nصحّح البيانات وأصدر فاتورة جديدة.`, `Rejected by ZATCA:\n${msgs}`) };
  return { kind: "bad", text: t("صدرت الفاتورة لكن تعذّر الوصول لزاتكا الآن\nسيُعاد الإرسال تلقائياً، أو اضغط «إعادة الإرسال لزاتكا» من صفحة الفاتورة.", "Issued, but ZATCA could not be reached — it will be retried") };
}

async function zatcaPhase1(id) {
  const inv = await run(supabase.from("invoices").select("*").eq("id", id).single());
  const lines = await run(supabase.from("invoice_lines").select("*, tax_codes(exemption_code, exemption_reason)").eq("invoice_id", id).order("line_no"));
  const seller = await run(supabase.from("organizations").select("*").eq("id", inv.org_id).single());
  const buyer = inv.customer_id ? await run(supabase.from("customers").select("*").eq("id", inv.customer_id).single()) : null;
  const ref = inv.ref_invoice_id ? await run(supabase.from("invoices").select("number").eq("id", inv.ref_invoice_id).single()) : null;
  const r = await processInvoice({
    invoice: inv, seller, buyer, refNumber: ref?.number,
    lines: lines.map((l) => ({ ...l, exemption_code: l.tax_codes?.exemption_code, exemption_reason: l.tax_codes?.exemption_reason })),
  });
  await rpc("zatca_attach", { p_invoice: id, p_hash: r.hash, p_qr: r.qr, p_xml: r.xml });
}

export function InvoiceEditor({ params }) {
  const { t, can, org, lang, notify } = useApp();
  const br = useBranches();
  const isNew = params.id === "new";
  const [act, busy] = useAction();
  const v = useIssues();
  const lk = useData(async () => ({
    customers: await L.customers(), projects: await L.projects(), items: await L.items(), tax: await L.taxCodes(),
    invoices: await run(supabase.from("invoices").select("id, number, customer_id, branch_id").eq("status", "issued").eq("doc_type", "invoice").order("issue_date", { ascending: false }).limit(300)),
  }), []);
  const std = lk.data?.tax?.find((x) => x.category === "S")?.id;
  const q = new URLSearchParams(window.location.hash.split("?")[1] || "");
  const [form, setForm] = useState(null);
  const inv = useData(async () => {
    if (isNew) return null;
    const i = await run(supabase.from("invoices").select("*, customers(*), projects(code, name_ar, name_en), ref:ref_invoice_id(number)").eq("id", params.id).single());
    const lines = await run(supabase.from("invoice_lines").select("*, items(name_en)").eq("invoice_id", params.id).order("line_no"));
    const pays = await run(supabase.from("payments").select("id, number, payment_date, amount, status").eq("invoice_id", params.id));
    return { ...i, lines, pays };
  }, [params.id]);

  useEffect(() => {
    if (isNew && lk.data && !form) {
      const ref = lk.data.invoices.find((x) => x.id === q.get("ref"));
      setForm({ invoice_kind: "standard", doc_type: q.get("doc") || "invoice", customer_id: q.get("customer"), project_id: null,
                ref_invoice_id: q.get("ref"), reason: "", issue_date: today(), supply_date: today(), retention_amount: 0, notes: "",
                branch_id: defaultBranchFor({ branches: br.list, sourceBranchId: ref?.branch_id, userBranchId: br.myBranchId }),
                lines: [blank(std)] });
    }
    if (!isNew && inv.data?.status === "draft" && !form) {
      const i = inv.data;
      setForm({ ...i, lines: i.lines.length ? i.lines : [blank(std)] });
    }
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [lk.data, inv.data]);

  const i = inv.data;
  const editable = isNew || i?.status === "draft";
  const taxById = Object.fromEntries((lk.data?.tax || []).map((x) => [x.id, x]));

  useDirtyGuard(form, i);
  // a saved draft is edited in place (the database refuses the save without sales.manage); a new one needs it
  const mode = editorMode({ isNew, canManage: can("sales.manage"), ready: !!lk.data || (!isNew && !editable), record: i, form, editable });
  if (mode === "denied") return <NoPermission back="/sales/invoices" />;
  if (mode === "loading" || (mode === "view" && editable)) return <Loading />;
  if (mode === "view") return <InvoiceView inv={i} reload={inv.reload} />;

  const lines = form.lines;
  const calc = lines.map((l) => {
    const net = Math.round((Number(l.quantity || 0) * Number(l.unit_price || 0) - Number(l.discount || 0)) * 100) / 100;
    const vat = Math.round(net * Number(taxById[l.tax_code_id]?.rate || 0)) / 100;
    return { net, vat };
  });
  const sub = calc.reduce((n, c) => n + c.net, 0);
  const vat = calc.reduce((n, c) => n + c.vat, 0);
  const setLine = (k, patch) => setForm({ ...form, lines: lines.map((l, j) => (j === k ? { ...l, ...patch } : l)) });
  const customer = lk.data.customers.find((c) => c.id === form.customer_id);

  // what is missing — `issuing` adds the ZATCA requirements for a tax invoice
  function problems(issuing) {
    const out = [];
    lines.forEach((l, k) => {
      const n = k + 1, started = l.description || Number(l.unit_price) || l.item_id;
      if (!started) return;
      if (!String(l.description || "").trim()) out.push({ key: `line${k}`, msg: t(`البند ${n}: أدخل الوصف`, `Line ${n}: enter a description`) });
      if (!(Number(l.quantity) > 0)) out.push({ key: `line${k}`, msg: t(`البند ${n}: الكمية يجب أن تكون أكبر من صفر`, `Line ${n}: quantity must be above zero`) });
      if (Number(l.unit_price) < 0) out.push({ key: `line${k}`, msg: t(`البند ${n}: السعر لا يكون سالباً`, `Line ${n}: price cannot be negative`) });
      if (Number(l.discount) > Number(l.quantity || 0) * Number(l.unit_price || 0)) out.push({ key: `line${k}`, msg: t(`البند ${n}: الخصم أكبر من قيمة البند`, `Line ${n}: discount exceeds the line amount`) });
    });
    if (!lines.some((l) => String(l.description || "").trim() && Number(l.quantity) > 0)) out.push(t("أضف بنداً واحداً على الأقل (وصف + كمية + سعر)", "Add at least one line (description, quantity, price)"));
    if (form.doc_type !== "invoice") {
      if (!form.ref_invoice_id) out.push({ key: "ref", msg: t("اختر الفاتورة الأصلية التي يعدّلها الإشعار", "Choose the original invoice this note adjusts") });
      if (!String(form.reason || "").trim()) out.push({ key: "reason", msg: t("أدخل سبب الإشعار", "Enter the reason for the note") });
    }
    if (Number(form.retention_amount) < 0) out.push({ key: "retention", msg: t("المحتجزات لا تكون سالبة", "Retention cannot be negative") });
    if (issuing) {
      if (!org.vat_number) out.push(t("أدخل الرقم الضريبي للشركة من «الإعدادات ← بيانات الشركة»", "Add the company VAT number in Settings → Company"));
      if (!org.street || !org.building_no || !org.city || !org.postal_code) out.push(t("أكمل العنوان الوطني للشركة من «الإعدادات ← بيانات الشركة»", "Complete the company national address in Settings → Company"));
      if (sub + vat <= 0) out.push(t("إجمالي الفاتورة يجب أن يكون أكبر من صفر", "The invoice total must be above zero"));
      if (form.invoice_kind === "standard") {
        if (!customer) out.push({ key: "customer", msg: t("الفاتورة الضريبية (B2B) تتطلب اختيار العميل — أو اختر «مبسطة»", "A standard (B2B) invoice needs a customer — or choose simplified") });
        else {
          if (customer.customer_type === "business" && !isVatNumber(customer.vat_number)) out.push({ key: "customer", msg: t(`العميل «${customer.name_ar}» بدون رقم ضريبي صحيح — أكمله من شاشة العملاء`, `Customer "${customer.name_ar}" has no valid VAT number`) });
          const miss = [[customer.street, t("الشارع", "street")], [customer.building_no, t("رقم المبنى", "building no.")], [customer.district, t("الحي", "district")],
                        [customer.city, t("المدينة", "city")], [customer.postal_code, t("الرمز البريدي", "postal code")]].filter(([x]) => !x).map(([, n]) => n);
          if (miss.length) out.push({ key: "customer", msg: t(`العنوان الوطني للعميل ناقص: ${miss.join("، ")}`, `Customer national address is missing: ${miss.join(", ")}`) });
        }
      }
    }
    return out;
  }

  async function save() {
    const header = {
      invoice_kind: form.invoice_kind, doc_type: form.doc_type, customer_id: form.customer_id || null,
      project_id: form.project_id || null, ref_invoice_id: form.doc_type === "invoice" ? null : form.ref_invoice_id || null,
      reason: form.reason || null, issue_date: form.issue_date || null, supply_date: form.supply_date || null,
      due_date: form.due_date || null, retention_amount: Number(form.retention_amount || 0), notes: form.notes || null,
      branch_id: form.branch_id || null,
    };
    let id = params.id;
    if (isNew) id = (await run(supabase.from("invoices").insert(header).select("id").single())).id;
    else await run(supabase.from("invoices").update(header).eq("id", id));
    await run(supabase.from("invoice_lines").delete().eq("invoice_id", id));
    const rows = lines.filter((l) => l.description && Number(l.quantity) > 0).map((l, k) => ({
      invoice_id: id, line_no: k + 1, item_id: l.item_id || null, description: l.description, unit: l.unit || null,
      quantity: Number(l.quantity), unit_price: Number(l.unit_price || 0), discount: Number(l.discount || 0),
      tax_code_id: l.tax_code_id || std,
    }));
    if (rows.length) await run(supabase.from("invoice_lines").insert(rows));
    return id;
  }
  async function onSave() {
    if (!v.check(problems(false))) return;
    const id = await act(save, t("تم الحفظ", "Saved"));
    if (id && isNew) go(`/sales/invoices/${id}`); else if (id) { setForm(null); inv.reload(); }
  }
  async function onIssue() {
    if (!v.check(problems(true))) return;
    if (!await confirmDialog(t("إصدار الفاتورة؟ بعد الإصدار لا يمكن تعديلها (التصحيح بإشعار دائن/مدين فقط).",
                          "Issue the invoice? It becomes immutable (corrections via credit/debit notes only)."))) return;
    let zr = null;
    const id = await act(async () => {
      const id = await save();
      await rpc("issue_invoice", { p_invoice: id });
      zr = await zatcaProcess(id);
      return id;
    });
    if (id) { const m = zatcaMessage(zr, t); notify(m.text, m.kind); }
    if (id) { if (isNew) go(`/sales/invoices/${id}`); else { setForm(null); inv.reload(); } }
  }
  async function onDelete() {
    if (!await confirmDialog(t("حذف المسودة؟", "Delete draft?"))) return;
    if (await act(async () => { await run(supabase.from("invoices").delete().eq("id", params.id)); return true; })) go("/sales/invoices");
  }

  const doc = DOC(t);
  return (
    <>
      <PageHead stickyActions title={isNew ? `${doc[form.doc_type]} ${t("جديدة", "— new")}` : `${doc[form.doc_type]} — ${t("مسودة", "draft")}`}
                record={isNew ? t("جديد", "New") : i?.number || t("مسودة", "Draft")}>
        <button className="btn" onClick={() => goBack("/sales/invoices")}>{t("رجوع", "Back")}</button>
        {!isNew && can("sales.manage") && <button className="btn danger" onClick={onDelete} disabled={busy}>{t("حذف", "Delete")}</button>}
        {can("sales.manage") && <SaveContext branchId={form?.branch_id} />}
        {can("sales.manage") && <button className="btn" onClick={onSave} disabled={busy}>{t("حفظ كمسودة", "Save draft")}</button>}
        {can("sales.issue") && <button className="btn primary" onClick={onIssue} disabled={busy}>{t("إصدار الفاتورة", "Issue invoice")}</button>}
      </PageHead>
      <Issues issues={v.issues} />
      <Panel>
        <div className="form">
          <Field label={t("نوع المستند", "Document")}>
            <select value={form.doc_type} onChange={(e) => setForm({ ...form, doc_type: e.target.value })}>
              <option value="invoice">{doc.invoice}</option><option value="credit_note">{doc.credit_note}</option><option value="debit_note">{doc.debit_note}</option>
            </select></Field>
          <Field label={t("فئة الفاتورة", "Invoice kind")}>
            <select value={form.invoice_kind} onChange={(e) => setForm({ ...form, invoice_kind: e.target.value })}>
              <option value="standard">{t("ضريبية (منشآت B2B)", "Standard (B2B)")}</option><option value="simplified">{t("مبسطة (أفراد B2C)", "Simplified (B2C)")}</option>
            </select></Field>
          <Field label={t("العميل", "Customer")} required={form.invoice_kind === "standard"} invalid={v.has("customer")}>
            <Select value={form.customer_id} onChange={(v) => setForm({ ...form, customer_id: v })} options={lk.data.customers} /></Field>
          <Field label={t("المشروع", "Project")}>
            <Select value={form.project_id} onChange={(v) => setForm({ ...form, project_id: v, ...(form.branchPicked ? {} : {
              branch_id: defaultBranchFor({ branches: br.list, projectBranchId: lk.data.projects.find((x) => x.id === v)?.branch_id, userBranchId: br.myBranchId }) }) })}
                    options={lk.data.projects} /></Field>
          <BranchField value={form.branch_id} onChange={(v) => setForm({ ...form, branch_id: v, branchPicked: true })} />
          {form.doc_type !== "invoice" && <>
            <Field label={t("الفاتورة الأصلية", "Original invoice")} required invalid={v.has("ref")}>
              <Select value={form.ref_invoice_id} onChange={(v) => setForm({ ...form, ref_invoice_id: v, ...(form.branchPicked ? {} : {
                        branch_id: defaultBranchFor({ branches: br.list, sourceBranchId: lk.data.invoices.find((x) => x.id === v)?.branch_id, userBranchId: br.myBranchId }) }) })}
                      options={lk.data.invoices.filter((x) => !form.customer_id || x.customer_id === form.customer_id).map((x) => ({ id: x.id, label: x.number }))} /></Field>
            <Field label={t("سبب الإشعار", "Reason")} required invalid={v.has("reason")}><input value={form.reason || ""} onChange={(e) => setForm({ ...form, reason: e.target.value })} /></Field>
          </>}
          <Field label={t("تاريخ الإصدار", "Issue date")}><input type="date" value={form.issue_date || ""} onChange={(e) => setForm({ ...form, issue_date: e.target.value })} /></Field>
          <Field label={t("تاريخ التوريد", "Supply date")}><input type="date" value={form.supply_date || ""} onChange={(e) => setForm({ ...form, supply_date: e.target.value })} /></Field>
          <Field label={t("تاريخ الاستحقاق", "Due date")} hint={t("افتراضياً حسب مدة سداد العميل", "Defaults to customer terms")}>
            <input type="date" value={form.due_date || ""} onChange={(e) => setForm({ ...form, due_date: e.target.value })} /></Field>
          <Field label={t("محتجزات ضمان", "Retention")}><input className="num" type="number" step="0.01" min="0" value={form.retention_amount ?? 0}
            onChange={(e) => setForm({ ...form, retention_amount: e.target.value })} /></Field>
          <Field label={t("ملاحظات", "Notes")} wide><input value={form.notes || ""} onChange={(e) => setForm({ ...form, notes: e.target.value })} /></Field>
        </div>
      </Panel>
      <Panel pad={false} title={t("البنود", "Lines")}>
        <div className="tbl-wrap">
          <table className="tbl edit">
            <thead><tr><th style={{ minWidth: 170 }}>{t("الخدمة", "Item")}</th><th style={{ minWidth: 220 }}>{t("الوصف", "Description")}</th>
              <th className="n">{t("الكمية", "Qty")}</th><th className="n">{t("السعر", "Price")}</th><th className="n">{t("خصم", "Discount")}</th>
              <th style={{ minWidth: 150 }}>{t("الضريبة", "Tax")}</th><th className="n">{t("الصافي", "Net")}</th><th className="n">{t("الضريبة", "VAT")}</th><th /></tr></thead>
            <tbody>{lines.map((l, k) => (
              <tr key={k} className={v.has(`line${k}`) ? "invalid" : ""}>
                <td><select value={l.item_id || ""} onChange={(e) => {
                  const it = lk.data.items.find((x) => x.id === e.target.value);
                  setLine(k, it ? { item_id: it.id, description: it.name_ar, unit: it.unit, unit_price: it.unit_price, tax_code_id: it.tax_code_id || std } : { item_id: null });
                }}><option value="">—</option>{lk.data.items.map((x) => <option key={x.id} value={x.id}>{x.label}</option>)}</select></td>
                <td><input value={l.description} onChange={(e) => setLine(k, { description: e.target.value })} /></td>
                <td><input className="num" type="number" step="any" min="0" style={{ width: 90 }} value={l.quantity} onChange={(e) => setLine(k, { quantity: e.target.value })} /></td>
                <td><input className="num" type="number" step="0.01" min="0" style={{ width: 110 }} value={l.unit_price} onChange={(e) => setLine(k, { unit_price: e.target.value })} /></td>
                <td><input className="num" type="number" step="0.01" min="0" style={{ width: 90 }} value={l.discount} onChange={(e) => setLine(k, { discount: e.target.value })} /></td>
                <td><select value={l.tax_code_id || ""} onChange={(e) => setLine(k, { tax_code_id: e.target.value })}>
                  {lk.data.tax.map((x) => <option key={x.id} value={x.id}>{x.label}</option>)}</select></td>
                <td className="n">{num(calc[k].net)}</td><td className="n">{num(calc[k].vat)}</td>
                <td><button className="btn ghost sm" disabled={lines.length <= 1} onClick={() => setForm({ ...form, lines: lines.filter((_, j) => j !== k) })}>✕</button></td>
              </tr>))}
            </tbody>
            <tfoot><tr><td colSpan={6}><button className="btn sm" onClick={() => setForm({ ...form, lines: [...lines, blank(std)] })}>{t("+ بند", "+ Line")}</button></td>
              <td className="n"><Money v={sub} currency={null} /></td><td className="n"><Money v={vat} currency={null} /></td><td /></tr></tfoot>
          </table>
        </div>
        <div className="panel-body" style={{ display: "flex", justifyContent: "flex-end" }}>
          <div style={{ minWidth: 280 }}>
            <div className="row" style={{ justifyContent: "space-between" }}><span>{t("الإجمالي قبل الضريبة", "Total excl. VAT")}</span><Money v={sub} /></div>
            <div className="row" style={{ justifyContent: "space-between" }}><span>{t("ضريبة القيمة المضافة", "VAT")}</span><Money v={vat} /></div>
            <div className="row" style={{ justifyContent: "space-between", fontWeight: 700, fontSize: 16 }}><span>{t("الإجمالي", "Total")}</span><Money v={sub + vat} /></div>
            {Number(form.retention_amount) > 0 && <div className="row" style={{ justifyContent: "space-between" }}><span>{t("صافي المستحق بعد المحتجزات", "Net after retention")}</span><Money v={sub + vat - Number(form.retention_amount)} /></div>}
          </div>
        </div>
      </Panel>
      <p className="muted" style={{ fontSize: 12 }}>{lang === "ar" ? "الأرقام النهائية تحسبها قاعدة البيانات عند الحفظ والإصدار." : "Final figures are computed by the database on save/issue."}</p>
    </>
  );
}

function InvoiceView({ inv, reload }) {
  const { t, can, org, lang, notify } = useApp();
  const [act, busy] = useAction();
  const [qrImg, setQrImg] = useState(null);
  const docRef = useRef(null);
  const br = useBranches();
  const letterhead = useLetterhead(inv.branch_id);
  const docOrg = useDocumentOrg(inv.branch_id, { taxInvoice: true });
  const docLang = useDocLang(inv.doc_language);
  useEffect(() => {
    if (inv.zatca_qr) QRCode.toDataURL(inv.zatca_qr, { margin: 1, width: 300, errorCorrectionLevel: "M" }).then(setQrImg).catch(() => setQrImg(null));
  }, [inv.zatca_qr]);
  const pdfName = `${inv.number || "invoice"}.pdf`;
  async function makePdf() { return nodeToPdf(docRef.current); }
  async function onPdf() { await act(async () => { downloadBlob(await makePdf(), pdfName); return true; }); }
  async function onShare() {
    await act(async () => shareOrDownload(await makePdf(), pdfName,
      shareText({ title: docTitle(inv), number: inv.number, org: docOrg, total: inv.total, lang })));
  }
  const c = inv.customers;
  const titles = {
    invoice: inv.invoice_kind === "standard" ? t("فاتورة ضريبية", "Tax invoice") : t("فاتورة ضريبية مبسطة", "Simplified tax invoice"),
    credit_note: t("إشعار دائن", "Credit note"), debit_note: t("إشعار مدين", "Debit note"),
  };
  const balance = Number(inv.net_payable) - Number(inv.amount_paid);

  async function onRemind() {
    if (!c?.email) { notify(t("لا يوجد بريد إلكتروني للعميل — أضفه من شاشة العملاء", "The customer has no e-mail — add it in Customers"), "bad"); return; }
    if (c.no_reminders) { notify(t("العميل أوقف التذكيرات («إيقاف التذكيرات» في بطاقته)", "The customer has opted out of reminders"), "bad"); return; }
    if (!await confirmDialog(t(`إرسال تذكير بالسداد إلى ${c.email}؟ يُرسل مع الدفعة التالية (خلال ساعة).`,
                               `Send a payment reminder to ${c.email}? It goes out with the next batch (within the hour).`))) return;
    await act(() => rpc("queue_invoice_reminder", { p_invoice: inv.id }), t("أُضيف التذكير إلى قائمة الإرسال", "Reminder queued"));
  }
  function downloadXml() {
    const blob = new Blob([`<?xml version="1.0" encoding="UTF-8"?>\n${inv.zatca_xml}`], { type: "application/xml" });
    const a = document.createElement("a"); a.href = URL.createObjectURL(blob); a.download = `${inv.number}.xml`; a.click();
  }

  return (
    <>
      <PageHead title={`${titles[inv.doc_type]} ${inv.number}`} record={inv.number} sub={<span className="row"><StatusBadge status="issued" />{payState(inv) && <StatusBadge status={payState(inv)} />}{br.multi && <span className="muted">{t("الفرع:", "Branch:")} {br.name(inv.branch_id)}</span>}</span>}>
        <button className="btn no-print" onClick={() => goBack("/sales/invoices")}>{t("رجوع", "Back")}</button>
        {(!inv.zatca_hash || (inv.zatca_status === "not_submitted" && String(inv.zatca_xml || "").includes("<ext:UBLExtensions>"))) && can("sales.issue") &&
          <button className="btn accent no-print" disabled={busy} onClick={async () => {
            const r = await act(() => zatcaProcess(inv.id));
            if (r) { const m = zatcaMessage(r, t); notify(m.text, m.kind); reload(); } }}>{t("إعادة الإرسال لزاتكا", "Resend to ZATCA")}</button>}
        {inv.zatca_xml && <button className="btn no-print" onClick={downloadXml}>{t("تنزيل XML", "Download XML")}</button>}
        {inv.doc_type === "invoice" && can("sales.manage") && <button className="btn no-print" onClick={() => go(`/sales/invoices/new?doc=credit_note&ref=${inv.id}&customer=${inv.customer_id || ""}`)}>{t("إشعار دائن", "Credit note")}</button>}
        {balance > 0 && inv.doc_type !== "credit_note" && inv.customer_id && can("sales.manage") && <button className="btn no-print" disabled={busy} onClick={onRemind}>{t("إرسال تذكير الآن", "Send reminder now")}</button>}
        {balance > 0 && inv.doc_type !== "credit_note" && can("finance.manage") && <button className="btn no-print" onClick={() => go(`/finance/payments?invoice=${inv.id}`)}>{t("تسجيل تحصيل", "Record receipt")}</button>}
        <button className="btn no-print" onClick={() => window.print()}>{t("طباعة", "Print")}</button>
        <button className="btn no-print" onClick={onShare} disabled={busy}>{t("مشاركة", "Share")}</button>
        <button className="btn primary no-print" onClick={onPdf} disabled={busy}>{busy ? t("جارِ التجهيز…", "Preparing…") : t("تنزيل PDF", "Download PDF")}</button>
      </PageHead>
      <div className="row no-print" style={{ justifyContent: "flex-end", margin: "0 0 8px" }}>
        <DocLangPicker value={inv.doc_language} disabled={busy}
          onChange={can("sales.manage") ? async (x) => { if (await act(async () => { await rpc("set_document_language", { p_doc: "invoice", p_id: inv.id, p_lang: x }); return true; })) reload(); } : null} />
      </div>
      <A4Viewer><InvoiceDocument ref={docRef} inv={inv} org={docOrg} qrImg={qrImg} letterhead={letterhead} lang={docLang} /></A4Viewer>
      <div className="grid c2 no-print" style={{ marginTop: 16 }}>
        <Panel title="ZATCA">
          <div className="grid" style={{ gap: 6 }}>
            <div>{t("الحالة", "Status")}: <StatusBadge status={inv.zatca_status} />
              {inv.zatca_response?.environment && inv.zatca_response.environment !== "production" && <span className="muted"> ({t("بيئة اختبار", "test environment")}: {inv.zatca_response.environment})</span>}</div>
            {(inv.zatca_response?.messages || []).length > 0 && <ul className={inv.zatca_status === "rejected" ? "neg" : "muted"} style={{ margin: 0, paddingInlineStart: 18, fontSize: 12 }}>
              {inv.zatca_response.messages.map((m, i) => <li key={i}><b>{m.code}</b>: {m.message}</li>)}</ul>}
            {inv.zatca_status === "rejected" && <div className="alert bad" style={{ margin: 0 }}>{t("رفضت زاتكا هذه الفاتورة فلا يُعتد بها. صحّح البيانات المذكورة وأصدر فاتورة جديدة.", "ZATCA rejected this invoice. Fix the data and issue a new invoice.")}</div>}
            <div>UUID: <span className="mono">{inv.zatca_uuid}</span></div>
            <div>ICV: <span className="mono">{inv.zatca_icv}</span></div>
            <div>{t("بصمة الفاتورة", "Invoice hash")}: <span className="mono" style={{ wordBreak: "break-all" }}>{inv.zatca_hash || "—"}</span></div>
            <div>PIH: <span className="mono" style={{ wordBreak: "break-all" }}>{inv.zatca_pih}</span></div>
            {inv.journal_entry_id && <a href={`#/accounting/journals/${inv.journal_entry_id}`}>{t("عرض القيد المحاسبي", "View journal entry")}</a>}
          </div>
        </Panel>
        {inv.doc_type !== "credit_note" && <Panel title={t("التحصيلات", "Receipts")} pad={false}>
          <Table rows={inv.pays} empty={t("لا توجد تحصيلات", "No receipts yet")} columns={[
            { key: "number", label: t("السند", "Voucher"), render: (r) => <span className="mono">{r.number || "—"}</span> },
            { key: "payment_date", label: t("التاريخ", "Date"), type: "date" },
            { key: "amount", label: t("المبلغ", "Amount"), type: "money" },
            { key: "status", label: "", render: (r) => <StatusBadge status={r.status} /> },
          ]} footer={<><td colSpan={2}>{t("المتبقي", "Balance")}</td><td className="n"><Money v={balance} currency={null} /></td><td /></>} />
        </Panel>}
      </div>
    </>
  );
}
