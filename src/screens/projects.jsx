import { useRef, useState } from "react";
import { supabase, rpc, run, fetchAll } from "../supabase.js";
import { Resource, RecordForm, validateRecord } from "../crud.jsx";
import { useApp, useData, useAction, Issues, useIssues, PageHead, Panel, Table, Money, StatusBadge, Modal, Tabs, go, goBack, confirmDialog, Loading, counted, statusLabel } from "../ui.jsx";
import * as L from "../lookups.js";
import { num, today } from "../lib/format.js";
import { ProgressBillingDocument, VariationOrderModal, RetentionTab } from "./claims.jsx";
import { BudgetTab } from "./budget.jsx";
import { A4Viewer } from "./InvoiceDocument.jsx";
import { useLetterhead } from "../lib/letterhead.js";
import { ApprovalBox, ApprovalBadge, useApproval, latestApprovals } from "./approvals.jsx";
import { HealthBanner, HealthBadges } from "./projectHealth.jsx";
import { HEALTH_ACTIONS, compact } from "../lib/projectHealth.js";
import { useListFilter } from "../filters.jsx";
import { useBranches, useDocumentOrg } from "../branches.jsx";
import { useDocLang, DocLangPicker } from "../docLang.jsx";
import { branchLabel } from "../lib/branches.js";
import { BoqTab, ProgressTab, useBillFromProgress, unbilledValue } from "./boq.jsx";
import { ProjectCommissions } from "./commissions.jsx";

const projectFields = (t, br) => [
  { section: t("بيانات المشروع", "Project") },
  { key: "name_ar", label: t("اسم المشروع", "Project name"), required: true },
  { key: "name_en", label: t("الاسم (إنجليزي)", "Name (English)"), ltr: true },
  { key: "customer_id", label: t("العميل (المالك)", "Customer (owner)"), type: "select", options: (lk) => lk.customers || [] },
  { key: "status", label: t("الحالة", "Status"), type: "select", options: [
    { id: "planned", label: t("مخطط", "Planned") }, { id: "active", label: t("نشط", "Active") }, { id: "on_hold", label: t("متوقف", "On hold") },
    { id: "completed", label: t("مكتمل", "Completed") }, { id: "closed", label: t("مغلق", "Closed") }] },
  { key: "manager_name", label: t("مدير المشروع", "Project manager") },
  { key: "manager_employee_id", label: t("مدير المشروع (موظف — يعتمد جداول الساعات)", "Project manager (employee — approves timesheets)"), type: "select", import: false,
    options: (lk, r) => { const l = lk.employees || []; return r?.manager_employee_id && !l.some((e) => e.id === r.manager_employee_id) ? [...l, { id: r.manager_employee_id, label: "…" }] : l; } },
  { key: "location", label: t("الموقع", "Location") },
  // the project's documents (invoices, bills, vouchers) default to its branch
  ...(br?.multi ? [{ key: "branch_id", label: t("الفرع", "Branch"), type: "select",
                     options: (_lk, r) => br.list.filter((b) => b.active || b.id === r?.branch_id).map((b) => ({ id: b.id, label: branchLabel(b, br.lang) })) }] : []),
  { key: "start_date", label: t("تاريخ البدء", "Start"), type: "date" },
  { key: "end_date", label: t("تاريخ الانتهاء", "End"), type: "date", validate: (v, r) => (r.start_date && v < r.start_date ? t("تاريخ الانتهاء قبل تاريخ البدء", "End date is before the start date") : null) },
  { section: t("العقد", "Contract") },
  { key: "contract_no", label: t("رقم العقد", "Contract no."), ltr: true },
  { key: "contract_value", label: t("قيمة العقد (بدون ضريبة)", "Contract value (excl. VAT)"), type: "money", validate: (v) => (Number(v) < 0 ? t("القيمة لا تكون سالبة", "Value cannot be negative") : null) },
  { key: "retention_pct", label: t("نسبة محتجزات الضمان %", "Retention %"), type: "number", validate: (v) => (Number(v) < 0 || Number(v) > 100 ? t("النسبة بين 0 و 100", "Percentage must be between 0 and 100") : null) },
  { key: "advance_amount", label: t("الدفعة المقدمة", "Advance payment"), type: "money", validate: (v) => (Number(v) < 0 ? t("القيمة لا تكون سالبة", "Value cannot be negative") : null) },
  { key: "advance_recovery_pct", label: t("نسبة استرداد الدفعة من كل مستخلص %", "Advance recovery per billing %"), type: "number", validate: (v) => (Number(v) < 0 || Number(v) > 100 ? t("النسبة بين 0 و 100", "Percentage must be between 0 and 100") : null) },
  { section: t("مشروع قائم قبل النظام (اختياري)", "Project already under way (optional)") },
  { key: "opening_billing_count", label: t("عدد المستخلصات الصادرة قبل النظام", "Billings issued before the system"), type: "number",
    hint: t("المستخلص القادم يأخذ الرقم التالي", "The next billing takes the following number"),
    validate: (v) => (Number(v) < 0 || !Number.isInteger(Number(v)) ? t("عدد صحيح موجب", "A whole number, zero or more") : null) },
  { key: "opening_advance_recovered", label: t("الدفعة المقدمة المستردة سابقاً", "Advance already recovered"), type: "money",
    validate: (v, r) => (Number(v) < 0 ? t("القيمة لا تكون سالبة", "Value cannot be negative")
      : Number(v) > Number(r.advance_amount || 0) ? t("أكبر من الدفعة المقدمة", "Exceeds the advance payment") : null) },
  { key: "notes", label: t("ملاحظات", "Notes"), type: "textarea", wide: true },
];

/** Import one project (contract, BOQ, optional new customer) from the Excel template. */
function ProjectImportDialog({ lookups, existing, onClose }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const v = useIssues();
  const [res, setRes] = useState(null);
  async function read(file) {
    v.clear(); setRes(null);
    if (!file) return;
    await act(async () => {
      const { parseProjectWorkbook } = await import("../lib/projectImport.js");
      const r = await parseProjectWorkbook(await file.arrayBuffer(), { customers: lookups?.customers || [], projects: existing, t });
      setRes({ ...r, file: file.name });
      v.check(r.errors);
      return true;
    });
  }
  async function commit() {
    if (!res) { v.check([t("اختر ملف المشروع أولاً", "Choose the project file first")]); return; }
    if (!v.check(res.errors)) return;
    if (!await confirmDialog(t(`رفع المشروع «${res.summary.name}» مع ${res.summary.items} بند${res.summary.newCustomer ? " وإضافة العميل الجديد" : ""}؟`, `Import project "${res.summary.name}" with ${res.summary.items} items?`))) return;
    const id = await act(() => rpc("import_project", { p: res.payload }), t(`تم رفع المشروع «${res.summary.name}»\nجدول الكميات جاهز — يمكنك إعداد المستخلص القادم من تبويب المستخلصات.`, "Project imported"));
    if (id) { onClose(); go(`/projects/${id}`); }
  }
  const s = res?.summary;
  return (
    <Modal title={t("رفع مشروع من Excel", "Import a project from Excel")} onClose={onClose} wide
           footer={<><span style={{ flex: 1 }} /><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button>
             <button className="btn primary" onClick={commit} disabled={busy}>{t("تأكيد رفع المشروع", "Import project")}</button></>}>
      <ol className="steps">
        <li>{t("نزّل القالب وعبّئ ورقة «المشروع» و«جدول الكميات» (و«العميل» إذا كان جديداً).", "Download the template and fill the project and BOQ sheets (and the customer sheet for a new customer).")}
          {" "}<a className="btn sm" href="/templates/project-import.xlsx" download="قالب رفع مشروع.xlsx">⬇ {t("تنزيل القالب", "Download template")}</a></li>
        <li>{t("للمشاريع القائمة: عبّئ الكميات المفوترة سابقاً وعدد المستخلصات السابقة، ليبدأ المستخلص القادم من حيث توقفتم.", "For running projects: fill the previously billed quantities and the number of previous billings so the next billing continues from there.")}</li>
        <li>{t("ارفع الملف وراجع الملخص. لا يُحفظ شيء حتى تكون البيانات سليمة.", "Upload the file and review the summary. Nothing is saved until the data is valid.")}
          <div style={{ marginTop: 6 }}><input type="file" accept=".xlsx" onChange={(e) => read(e.target.files?.[0])} /></div></li>
      </ol>
      <Issues issues={v.issues} title={res ? t("الرجاء تصحيح ما يلي في الملف ثم رفعه مرة أخرى:", "Please fix the following in the file and upload it again:") : undefined} />
      {res?.warnings?.length > 0 && <div className="alert warn"><b>{t("تنبيه (لا يمنع الرفع):", "Note (does not block the import):")}</b><ul>{res.warnings.map((w, i) => <li key={i}>{w}</li>)}</ul></div>}
      {s && (
        <>
          <div className="grid k4" style={{ marginBottom: 12 }}>
            <div className="panel kpi"><div className="l">{t("المشروع", "Project")}</div><div className="v" style={{ fontSize: 16 }}>{s.name || "—"}</div></div>
            <div className="panel kpi"><div className="l">{t("العميل", "Customer")}</div><div className="v" style={{ fontSize: 16 }}>{s.customer || "—"}</div>
              {s.newCustomer && <div className="s">{t("عميل جديد — سيُضاف", "New customer — will be added")}</div>}</div>
            <div className="panel kpi"><div className="l">{t("بنود جدول الكميات", "BOQ items")}</div><div className="v">{s.items}</div></div>
            <div className="panel kpi"><div className="l">{t("إجمالي جدول الكميات", "BOQ total")}</div><div className="v"><Money v={s.total} /></div>
              {s.billed > 0 && <div className="s">{t("مفوتر سابقاً", "Billed before")}: <Money v={s.billed} /></div>}</div>
          </div>
          {s.previewBoq.length > 0 && <div className="tbl-wrap" style={{ maxHeight: 300 }}><table className="tbl">
            <thead><tr><th>{t("البند", "Item")}</th><th>{t("الوصف", "Description")}</th><th>{t("الوحدة", "Unit")}</th>
              <th className="n">{t("الكمية", "Qty")}</th><th className="n">{t("سعر الوحدة", "Rate")}</th><th className="n">{t("مفوتر سابقاً", "Billed before")}</th></tr></thead>
            <tbody>{s.previewBoq.map((b) => <tr key={b.line}><td>{b.item_no}</td><td>{b.description}</td><td>{b.unit}</td>
              <td className="n">{b.quantity}</td><td className="n">{num(b.unit_price)}</td><td className="n">{b.opening_billed_qty || "—"}</td></tr>)}</tbody>
          </table></div>}
        </>
      )}
    </Modal>
  );
}

/** billed of the contract value, with a progress bar; `long` = the phone card line «المفوتر 395,000 من 1,000,000 ر.س» */
function Billed({ billed, contract, long }) {
  const { t } = useApp();
  const b = Number(billed || 0), c = Number(contract || 0);
  if (!b && !c) return long ? null : <span className="muted">—</span>;
  const pct = c > 0 ? (b / c) * 100 : 0;
  return (
    <div className={`billed ${pct > 100.5 ? "over" : ""}`}>
      <div className="txt row" style={{ justifyContent: "space-between", gap: 6 }}>
        {long ? <span>{t("المفوتر", "Billed")} <b>{compact(b)}</b> {t("من", "of")} {compact(c)} {t("ر.س", "SAR")}</span> : <b>{compact(b)}</b>}
        <span>{Math.round(pct)}%</span>
      </div>
      <div className="bar" role="progressbar" aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.min(100, Math.round(pct))}
           aria-label={t("نسبة المفوتر من العقد", "Billed of contract")}><span style={{ width: `${Math.min(100, pct)}%` }} /></div>
    </div>
  );
}

export function Projects() {
  const { t, lang } = useApp();
  const br = { ...useBranches(), lang };
  return <Resource cfg={{
    table: "projects", title: t("المشاريع والعقود", "Projects & contracts"),
    sub: t("كل الإيرادات والتكاليف (فواتير، موردين، رواتب) تُحمّل على المشروع لتظهر ربحيته مباشرة", "Revenue and costs (invoices, bills, payroll) are tagged to projects for live profitability"),
    select: "*", order: "created_at.desc", managePerm: "projects.manage",
    search: ["code", "name_ar", "contract_no"], onRow: (r) => go(`/projects/${r.id}`), importer: ProjectImportDialog,
    loadLookups: async () => {
      // warnings are advisory: the list still opens if they cannot be read
      const [customers, health, billings] = await Promise.all([L.customerNames(), rpc("projects_health_summary").catch(() => []),
        run(supabase.from("progress_billings").select("project_id, current_gross").eq("status", "invoiced")).catch(() => [])]);
      const billed = {};   // invoiced progress billings per project (as on the project page)
      for (const b of billings || []) billed[b.project_id] = (billed[b.project_id] || 0) + Number(b.current_gross || 0);
      const employees = await L.employees().catch(() => []);
      return { customers, employees, billed, health: Object.fromEntries((health || []).map((h) => [h.project_id, h.items])) };
    },
    defaults: { status: "active", contract_value: 0, retention_pct: 10, advance_amount: 0, advance_recovery_pct: 0 },
    filters: ["planned", "active", "on_hold", "completed", "closed"].map((s) => ({ key: s, label: statusLabel(s, t), test: (r) => r.status === s })),
    empty: { title: t("لا توجد مشاريع بعد", "No projects yet"),
             hint: t("أضف مشروعاً وعقده، أو ارفعه من Excel مع جدول الكميات، لتتابع المستخلصات والتكاليف والربحية.", "Add a project and its contract, or import it from Excel with its BOQ, to track billings, costs and profit."),
             actionLabel: t("أنشئ أول مشروع", "Create the first project") },
    columns: [
      { key: "code", label: t("الرمز", "Code"), caption: true, render: (r) => <span className="mono">{r.code}</span> },
      { key: "name_ar", label: t("المشروع", "Project"), primary: true },
      { key: "c", label: t("العميل", "Customer"), secondary: true, render: (r, lk) => lk?.customers?.find((c) => c.id === r.customer_id)?.name_ar || "—" },
      { key: "contract_value", label: t("قيمة العقد", "Contract value"), type: "money", hideOnMobile: true },
      { key: "billed", label: t("المفوتر", "Billed"), n: true, mobileWide: true, exportValue: (r, lk) => lk?.billed?.[r.id] || 0,
        render: (r, lk) => <Billed billed={lk?.billed?.[r.id]} contract={r.contract_value} />,
        mobile: (r, lk) => <Billed long billed={lk?.billed?.[r.id]} contract={r.contract_value} /> },
      { key: "status", label: t("الحالة", "Status"), badge: true, render: (r) => <StatusBadge status={r.status} /> },
      { key: "health", label: t("تنبيهات", "Alerts"), mobileWide: true, render: (r, lk) => <HealthBadges items={lk?.health?.[r.id]} />,
        mobile: (r, lk) => (lk?.health?.[r.id]?.length ? <HealthBadges items={lk.health[r.id]} /> : null) },
    ],
    fields: projectFields(t, br),
  }} />;
}

export function ProjectDetail({ params }) {
  const { t, can, lang } = useApp();
  const br = { ...useBranches(), lang };
  const [tab, setTab] = useState("boq");
  const [edit, setEdit] = useState(null);
  const [boqEdit, setBoqEdit] = useState(null);
  const [vo, setVo] = useState(null);
  const [act, busy] = useAction();
  const iss = useIssues();
  const tabsRef = useRef(null);
  const d = useData(async () => {
    const [p, sum, boq, billings, invoices, bills, health] = await Promise.all([
      run(supabase.from("projects").select("*").eq("id", params.id).single()),
      rpc("project_summary", { p_project: params.id }),
      rpc("project_boq", { p_project: params.id }),   // the whole BOQ (no 1000-row cap) with totals, billed qty and progress
      run(supabase.from("progress_billings").select("*, invoices(number, status)").eq("project_id", params.id).order("billing_no"))
        .then(async (rows) => { const ap = await latestApprovals("progress_billing", rows.filter((b) => b.status === "draft").map((b) => b.id));
                               return rows.map((b) => ({ ...b, approval: ap[b.id]?.status })); }),
      run(supabase.from("invoices").select("id, number, doc_type, status, issue_date, total, net_payable, amount_paid").eq("project_id", params.id).order("created_at", { ascending: false })),
      run(supabase.from("bills").select("id, number, vendor_ref, status, bill_date, total, vendors(name_ar)").eq("project_id", params.id).order("bill_date", { ascending: false })),
      rpc("project_health", { p_project: params.id }).catch(() => []),   // advisory only
    ]);
    return { p, s: sum?.[0], boq, billings, invoices, bills, health };
  }, [params.id]);
  const lk = useData(async () => ({ customers: await L.customerNames(), employees: await L.employees().catch(() => []) }), []);
  const bf = useListFilter(d.data?.billings, [
    { key: "draft", label: t("مسودة", "Draft"), test: (b) => b.status === "draft" },
    { key: "awaiting", label: t("بانتظار الاعتماد", "Awaiting approval"), test: (b) => b.status === "draft" && b.approval === "pending" },
    { key: "invoiced", label: t("مفوتر", "Invoiced"), test: (b) => b.status === "invoiced" }], { param: "billing" });

  const unbilled = unbilledValue(d.data?.boq);
  const billFromProgress = useBillFromProgress({ project: d.data?.p || {}, unbilled, act, iss,
    hasDraft: (d.data?.billings || []).some((b) => b.status === "draft") });
  if (!d.data) return <Loading />;
  const { p, s, boq, billings, invoices, bills, health } = d.data;
  const leafCount = boq.filter((b) => !b.is_group).length;
  const variations = boq.filter((b) => b.variation_no).reduce((n, b) => n + Number(b.amount), 0);
  const billed = billings.filter((b) => b.status === "invoiced").reduce((n, b) => n + Number(b.current_gross), 0);
  const manage = can("projects.manage");
  const openFor = (h) => { const a = HEALTH_ACTIONS[h.action]; if (!a) return; setTab(a.tab); tabsRef.current?.scrollIntoView({ behavior: "smooth", block: "start" }); };

  async function saveProject(e) {
    e.preventDefault();
    if (!iss.check(validateRecord(projectFields(t, br), edit, t))) return;
    const rec = {}; for (const f of projectFields(t, br)) if (f.key) rec[f.key] = edit[f.key] ?? (f.type === "money" || f.type === "number" ? 0 : null);
    if (await act(async () => { await run(supabase.from("projects").update(rec).eq("id", p.id)); return true; }, t("تم الحفظ", "Saved"))) { setEdit(null); d.reload(); }
  }
  const groups = boq.filter((b) => b.is_group && b.id !== boqEdit?.id).map((b) => ({ id: b.id, label: `${b.wbs_code || b.item_no || ""} ${b.description}`.trim() }));
  const hasKids = (id) => boq.some((b) => b.parent_id === id);
  const boqFields = [
          { key: "wbs_code", label: t("الكود الهرمي", "Hierarchical code"), ltr: true, hint: t("اختياري، فريد في المشروع. مثال: 01.02.0003", "Optional, unique in the project, e.g. 01.02.0003") },
          { key: "item_no", label: t("رقم البند", "Item no.") }, { key: "bill_ref", label: "Bill/Ref" },
          ...(groups.length ? [{ key: "parent_id", label: t("تحت العنوان", "Under heading"), type: "select", options: groups }] : []),
          { key: "is_group", label: t("عنوان (بلا كمية ولا سعر)", "Heading (no quantity or rate)"), type: "checkbox" },
          { key: "description", label: t("الوصف", "Description"), required: true, wide: true },
          ...(boqEdit?.is_group ? [] : [
          { key: "unit", label: t("الوحدة", "Unit") }, { key: "quantity", label: t("الكمية التعاقدية", "Contract qty"), type: "number", required: true },
          { key: "unit_price", label: t("سعر الوحدة", "Rate"), type: "money", required: true }]),
          { key: "sort", label: t("الترتيب", "Order"), type: "number" },
          ...(boqEdit?.is_group ? [] : [
          { key: "opening_billed_qty", label: t("الكمية المفوترة قبل النظام", "Qty billed before the system"), type: "number",
            hint: t("للمشاريع القائمة فقط — المستخلص القادم يبدأ منها", "Running projects only — the next billing starts from it"),
            validate: (v, r) => (Number(v) < 0 ? t("لا تكون سالبة", "Cannot be negative") : Number(v) > Number(r.quantity || 0) ? t("أكبر من الكمية التعاقدية", "Exceeds the contract quantity") : null) }])];
  async function saveBoq(e) {
    e.preventDefault();
    const out = validateRecord(boqFields, boqEdit, t);
    const group = Boolean(boqEdit.is_group);
    if (!group && boqEdit.quantity !== null && boqEdit.quantity !== undefined && !(Number(boqEdit.quantity) > 0)) out.push({ key: "quantity", msg: t("الكمية التعاقدية يجب أن تكون أكبر من صفر", "Contract quantity must be above zero") });
    if (!group && Number(boqEdit.unit_price) < 0) out.push({ key: "unit_price", msg: t("السعر لا يكون سالباً", "Rate cannot be negative") });
    const code = String(boqEdit.wbs_code || "").trim();
    if (code && boq.some((b) => b.id !== boqEdit.id && b.wbs_code === code)) out.push({ key: "wbs_code", msg: t(`الكود ${code} مستخدم لبند آخر في المشروع`, `Code ${code} is already used in this project`) });
    if (boqEdit.id && !group && hasKids(boqEdit.id)) out.push({ key: "is_group", msg: t("هذا العنوان له بنود فرعية فيبقى عنواناً", "This heading has sub-items, so it stays a heading") });
    if (boqEdit.id && group && !boqEdit._was_group && (boqEdit.in_billing || boqEdit.progress_qty !== null && boqEdit.progress_qty !== undefined))
      out.push({ key: "is_group", msg: t("البند مستخدم في مستخلص أو عليه إنجاز — لا يتحول إلى عنوان", "The item is billed or has progress — it cannot become a heading") });
    if (!iss.check(out)) return;
    const rec = { project_id: p.id, item_no: boqEdit.item_no || null, description: boqEdit.description, unit: group ? null : boqEdit.unit || null,
                  quantity: group ? 0 : Number(boqEdit.quantity || 0), unit_price: group ? 0 : Number(boqEdit.unit_price || 0), sort: Number(boqEdit.sort || 0),
                  opening_billed_qty: group ? 0 : Number(boqEdit.opening_billed_qty || 0),
                  wbs_code: code || null, bill_ref: boqEdit.bill_ref || null, parent_id: boqEdit.parent_id || null, is_group: group };
    const ok = await act(async () => {
      if (boqEdit.id) await run(supabase.from("project_boq_items").update(rec).eq("id", boqEdit.id));
      else await run(supabase.from("project_boq_items").insert(rec));
      return true;
    });
    if (ok) { setBoqEdit(null); d.reload(); }
  }
  async function newBilling() {
    if (!await confirmDialog(t("إعداد مستخلص جديد لهذا المشروع؟\nيُنشأ كمسودة بالكميات السابقة، وتدخل أنت الكميات التراكمية.", "Prepare a new progress billing for this project?"))) return;
    const id = await act(() => rpc("prepare_progress_billing", { p_project: p.id, p_period_to: today() }),
      t("تم إنشاء مسودة المستخلص\nأدخل الكميات التراكمية لكل بند، ثم «إنشاء الفاتورة».", "Draft billing created"));
    if (id) go(`/projects/${p.id}/billing/${id}`);
  }
  return (
    <>
      <PageHead title={`${p.code} — ${p.name_ar}`} record={p.code} sub={<span className="row"><StatusBadge status={p.status} />{lk.data?.customers?.find((c) => c.id === p.customer_id)?.name_ar}</span>}>
        <button className="btn" onClick={() => goBack("/projects")}>{t("رجوع", "Back")}</button>
        {manage && <button className="btn" onClick={() => setEdit({ ...p })}>{t("تعديل", "Edit")}</button>}
        {can("finance.manage") && <button className="btn" onClick={() => go(`/finance/bills/new?project=${p.id}`)}>{t("+ فاتورة تكلفة", "+ Cost bill")}</button>}
        {manage && leafCount > 0 && <button className="btn primary" onClick={newBilling} disabled={busy}>{t("+ مستخلص جديد", "+ New progress billing")}</button>}
      </PageHead>
      <HealthBanner items={health} onAction={openFor} />
      <div className="grid k4" style={{ marginBottom: 16 }}>
        <div className="panel kpi"><div className="l">{t("قيمة العقد", "Contract value")}</div><div className="v"><Money v={p.contract_value} /></div>
          {variations > 0 && <div className="s">{t("بعد أوامر التغيير", "With variations")}: <Money v={Number(p.contract_value) + variations} /></div>}
          <div className="s">{t("المفوتر", "Billed")}: <Money v={billed} /> ({p.contract_value > 0 ? Math.round(billed / (Number(p.contract_value) + variations) * 100) : 0}%)</div></div>
        <div className="panel kpi"><div className="l">{t("الإيرادات", "Revenue")}</div><div className="v"><Money v={s?.revenue} /></div></div>
        <div className="panel kpi"><div className="l">{t("التكاليف", "Costs")}</div><div className="v"><Money v={s?.cost} /></div>
          <div className="s">{t("الميزانية", "Budget")}: <Money v={s?.budget} /></div></div>
        <div className="panel kpi"><div className="l">{t("الربح", "Profit")}</div><div className="v"><Money v={s?.profit} /></div>
          <div className="s">{t("الهامش", "Margin")}: {s?.margin_pct ?? "—"}%</div></div>
      </div>
      <div ref={tabsRef} style={{ scrollMarginTop: 12 }}>
      <Tabs value={tab} onChange={setTab} tabs={[["boq", counted(t("جدول الكميات", "BOQ"), leafCount)], ["progress", t("الإنجاز", "Progress")],
        ["billings", counted(t("المستخلصات", "Progress billings"), billings.length)],
        ["retention", t("المحتجزات", "Retention")], ["budget", t("الميزانية", "Budget")], ["invoices", counted(t("الفواتير", "Invoices"), invoices.length)],
        ["bills", counted(t("فواتير الموردين", "Vendor bills"), bills.length)],
        ...(can("commissions.view") ? [["commissions", t("العمولات", "Commissions")]] : [])]} />
      </div>

      {tab === "boq" && <BoqTab project={p} items={boq} manage={manage} onChange={d.reload} onVariation={() => setVo(true)}
        onAdd={() => setBoqEdit({ quantity: 0, unit_price: 0, sort: boq.reduce((m, b) => Math.max(m, Number(b.sort || 0)), 0) + 1 })} onEdit={(r) => setBoqEdit({ ...r, _was_group: r.is_group })} />}

      {tab === "progress" && <ProgressTab project={p} items={boq} manage={manage} onChange={d.reload}
        hasDraft={billings.some((b) => b.status === "draft")} />}

      {tab === "billings" && <Panel pad={false}>
        {manage && unbilled > 0 && <div className="alert note" style={{ margin: 12 }}>
          {t("على المشروع إنجاز مسجّل غير مفوتر بقيمة", "Recorded progress not yet billed:")} <b><Money v={unbilled} /></b>{" "}
          <button className="btn sm primary" onClick={billFromProgress} disabled={busy}>{t("إعداد مستخلص من الإنجاز", "Billing from progress")}</button></div>}
        {tab === "billings" && <Issues issues={iss.issues} />}
        <Table rows={bf.rows} toolbar={bf.bar} onRow={(r) => go(`/projects/${p.id}/billing/${r.id}`)}
               empty={bf.empty({ title: t("لا توجد مستخلصات بعد", "No progress billings yet"),
                 hint: leafCount ? t("المستخلص يُعدّ من جدول الكميات: أدخل الكميات التراكمية ثم أنشئ الفاتورة.", "A billing is prepared from the BOQ: enter cumulative quantities, then create the invoice.")
                                  : t("أضف بنود جدول الكميات أولاً، ثم أعدّ المستخلص.", "Add the BOQ items first, then prepare a billing."),
                 action: manage && leafCount > 0 && { label: t("أعدّ أول مستخلص", "Prepare the first billing"), onClick: newBilling } })} columns={[
          { key: "billing_no", label: t("رقم المستخلص", "No.") }, { key: "period_to", label: t("حتى تاريخ", "Period to"), type: "date" },
          { key: "current_gross", label: t("أعمال الفترة", "This period"), type: "money" },
          { key: "retention", label: t("المحتجزات", "Retention"), type: "money" },
          { key: "advance_recovery", label: t("استرداد الدفعة", "Advance recovery"), type: "money" },
          { key: "gross_to_date", label: t("الأعمال التراكمية", "To date"), type: "money" },
          { key: "status", label: t("الحالة", "Status"), render: (r) => <span className="row"><StatusBadge status={r.status} />{r.status === "draft" && <ApprovalBadge status={r.approval} />}{r.invoices?.number && <span className="mono">{r.invoices.number}</span>}</span> }]} />
      </Panel>}

      {tab === "retention" && <RetentionTab project={p} customer={lk.data?.customers?.find((c) => c.id === p.customer_id)} />}

      {tab === "commissions" && <ProjectCommissions project={p} />}

      {tab === "budget" && <BudgetTab project={p} actualCost={s?.cost} onChange={d.reload} />}

      {tab === "invoices" && <Panel pad={false}><Table rows={invoices} onRow={(r) => go(`/sales/invoices/${r.id}`)} columns={[
        { key: "number", label: t("الرقم", "No."), render: (r) => <span className="mono">{r.number || "—"}</span> },
        { key: "issue_date", label: t("التاريخ", "Date"), type: "date" }, { key: "total", label: t("الإجمالي", "Total"), type: "money" },
        { key: "status", label: t("الحالة", "Status"), render: (r) => <StatusBadge status={r.status} /> }]} /></Panel>}

      {tab === "bills" && <Panel pad={false} title={t("فواتير التكلفة على المشروع", "Cost bills on this project")}
        actions={can("finance.manage") && <button className="btn sm primary" onClick={() => go(`/finance/bills/new?project=${p.id}`)}>{t("+ فاتورة تكلفة", "+ Cost bill")}</button>}>
        {!bills.length && <div className="alert" style={{ margin: 12 }}>{t("فواتير الموردين ومقاولي الباطن وتأجير المعدات ومنشآت أجير تُسجّل هنا: اضغط «+ فاتورة تكلفة»، واختر لكل بند حساب التكلفة (مواد، عمالة، مقاولو باطن، إيجار معدات)، ثم «ترحيل». بعد الترحيل تظهر في بطاقة التكاليف.",
          "Supplier, subcontractor, equipment-rental and Ajeer bills go here: press “+ Cost bill”, choose each line's cost account, then Post.")}</div>}
        <Table rows={bills} onRow={(r) => go(`/finance/bills/${r.id}`)} columns={[
        { key: "number", label: t("الرقم", "No."), render: (r) => <span className="mono">{r.number || "—"}</span> },
        { key: "v", label: t("المورد", "Vendor"), render: (r) => r.vendors?.name_ar }, { key: "bill_date", label: t("التاريخ", "Date"), type: "date" },
        { key: "total", label: t("الإجمالي", "Total"), type: "money" }, { key: "status", label: t("الحالة", "Status"), render: (r) => <StatusBadge status={r.status} /> }]} /></Panel>}

      {edit && <Modal wide title={t("تعديل المشروع", "Edit project")} onClose={() => { setEdit(null); iss.clear(); }}
        footer={<><button className="btn" onClick={() => setEdit(null)}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="prj" disabled={busy}>{t("حفظ", "Save")}</button></>}>
        <form id="prj" onSubmit={saveProject} noValidate><Issues issues={iss.issues} /><RecordForm fields={projectFields(t, br)} value={edit} onChange={setEdit} lookups={lk.data} invalid={iss.has} /></form>
      </Modal>}
      {boqEdit && <Modal title={t("بند جدول الكميات", "BOQ item")} onClose={() => { setBoqEdit(null); iss.clear(); }}
        footer={<>
          {boqEdit.id && <button className="btn danger" disabled={busy} onClick={async () => {
            if (hasKids(boqEdit.id)) { iss.check([t("احذف البنود الفرعية تحت هذا العنوان أولاً", "Delete the sub-items under this heading first")]); return; }
            if (await act(async () => { await run(supabase.from("project_boq_items").delete().eq("id", boqEdit.id)); return true; })) { setBoqEdit(null); d.reload(); }
          }}>{t("حذف", "Delete")}</button>}<span style={{ flex: 1 }} />
          <button className="btn" onClick={() => setBoqEdit(null)}>{t("إلغاء", "Cancel")}</button><button className="btn primary" form="boq" disabled={busy}>{t("حفظ", "Save")}</button></>}>
        <form id="boq" onSubmit={saveBoq} noValidate><Issues issues={iss.issues} /><RecordForm value={boqEdit} onChange={setBoqEdit} invalid={iss.has} fields={boqFields} /></form>
      </Modal>}
      {vo && <VariationOrderModal project={p} existing={boq} onClose={() => setVo(null)} onDone={() => { setVo(null); d.reload(); }} />}
    </>
  );
}

export function ProgressBilling({ params }) {
  const { t, can } = useApp();
  const docRef = useRef(null);
  const owners = useData(() => L.customerNames().catch(() => []), []);
  const [act, busy] = useAction();
  const iss = useIssues();
  const [qty, setQty] = useState({});
  const d = useData(async () => {
    const pb = await run(supabase.from("progress_billings").select("*, projects(code, name_ar, name_en, retention_pct, advance_recovery_pct, contract_no, customer_id, branch_id)").eq("id", params.billingId).single());
    const lines = await fetchAll(() => supabase.from("progress_billing_lines").select("*, project_boq_items(item_no, wbs_code, description, unit, quantity, sort, variation_no)").eq("billing_id", params.billingId).order("id"));
    lines.sort((a, b) => (a.project_boq_items.sort - b.project_boq_items.sort) || String(a.project_boq_items.item_no).localeCompare(String(b.project_boq_items.item_no), undefined, { numeric: true }));
    return { pb, lines };
  }, [params.billingId]);
  const ap = useApproval("progress_billing", params.billingId);
  // printed under the project's branch identity (logo, address, bank, letterhead), in its document language
  const branchId = d.data?.pb?.projects?.branch_id || null;
  const letterhead = useLetterhead(branchId);
  const org = useDocumentOrg(branchId);
  const docLang = useDocLang(d.data?.pb?.doc_language);
  if (!d.data) return <Loading />;
  const { pb, lines } = d.data;
  const underApproval = Boolean(ap.data?.live);
  const needsApproval = Boolean(ap.data?.enabled) && ap.data?.live?.status !== "approved";
  const canPrepare = pb.status === "draft" && can("projects.manage");
  const draft = canPrepare && !underApproval;     // quantities editable
  const cum = (l) => Number(qty[l.id] ?? l.cumulative_qty);
  const current = lines.reduce((n, l) => n + Math.round((cum(l) - Number(l.previous_qty)) * Number(l.unit_price) * 100) / 100, 0);
  const ret = Math.round(current * Number(pb.projects.retention_pct)) / 100;

  async function saveQty() {
    const changed = lines.filter((l) => qty[l.id] !== undefined && Number(qty[l.id]) !== Number(l.cumulative_qty));
    for (const l of changed) await run(supabase.from("progress_billing_lines").update({ cumulative_qty: Number(qty[l.id]) }).eq("id", l.id));
  }
  function problems(invoicing) {
    const out = [];
    for (const l of lines) {
      const b = l.project_boq_items, c = cum(l), name = `${b.item_no || ""} ${b.description}`.trim();
      if (Number.isNaN(c)) out.push({ key: l.id, msg: t(`«${name}»: أدخل رقماً صحيحاً`, `"${name}": enter a valid number`) });
      else if (c < Number(l.previous_qty)) out.push({ key: l.id, msg: t(`«${name}»: الكمية التراكمية (${c}) أقل من السابقة (${Number(l.previous_qty)})`, `"${name}": cumulative below previous`) });
      else if (c > Number(b.quantity)) out.push({ key: l.id, msg: t(`«${name}»: الكمية التراكمية (${c}) أكبر من كمية العقد (${Number(b.quantity)})`, `"${name}": cumulative exceeds contract quantity`) });
    }
    if (invoicing && !out.length && current <= 0) out.push(t("لا توجد أعمال جديدة في هذا المستخلص — ارفع الكمية التراكمية لبند واحد على الأقل", "No new work in this billing — raise the cumulative quantity of at least one item"));
    return out;
  }
  async function onSave() { if (!iss.check(problems(false))) return; if (await act(async () => { await saveQty(); return true; }, t("تم الحفظ", "Saved"))) { setQty({}); d.reload(); } }
  async function onInvoice() {
    if (needsApproval) {
      iss.check([ap.data?.live ? t("المستخلص بانتظار اعتماد المالية — لا تُنشأ الفاتورة قبل الاعتماد", "The billing is waiting for finance approval — the invoice comes after approval")
                               : t("ارفع المستخلص للاعتماد أولاً (زر «رفع للاعتماد» في قسم الاعتماد)، وبعد اعتماد المالية تُنشأ الفاتورة", "Submit the billing for approval first; the invoice is created after finance approves")]);
      return;
    }
    if (!iss.check(problems(true))) return;
    if (!await confirmDialog(t("إنشاء فاتورة المستخلص؟ ستُحسب المحتجزات واسترداد الدفعة المقدمة تلقائياً.", "Create the billing invoice? Retention and advance recovery are applied automatically."))) return;
    const inv = await act(async () => { await saveQty(); return rpc("invoice_progress_billing", { p_billing: pb.id }); }, t("تم إنشاء مسودة فاتورة المستخلص\nراجعها ثم «إصدار» لتوليد رمز QR وترحيل القيد.", "Draft invoice created"));
    if (inv) go(`/sales/invoices/${inv}`);
  }
  async function onPdf() {
    await act(async () => {
      const { nodeToPdf, downloadBlob } = await import("../lib/pdf.js");
      downloadBlob(await nodeToPdf(docRef.current), `${t("مستخلص", "Billing")} ${pb.billing_no} - ${pb.projects.code}.pdf`);
      return true;
    });
  }
  async function onDelete() {
    if (!await confirmDialog(t("حذف المستخلص؟", "Delete billing?"))) return;
    if (await act(async () => { await run(supabase.from("progress_billings").delete().eq("id", pb.id)); return true; })) go(`/projects/${params.id}`);
  }

  return (
    <>
      <PageHead stickyActions title={`${t("مستخلص رقم", "Progress billing #")} ${pb.billing_no} — ${pb.projects.name_ar}`}
        record={[{ label: pb.projects.code, path: `/projects/${params.id}` }, { label: `${t("مستخلص", "Billing")} ${pb.billing_no}` }]} sub={<span className="row"><StatusBadge status={pb.status} />{pb.status === "draft" && <ApprovalBadge status={ap.data?.latest?.status} />}</span>}>
        <button className="btn" onClick={() => goBack(`/projects/${params.id}`)}>{t("رجوع", "Back")}</button>
        {draft && <button className="btn danger" onClick={onDelete} disabled={busy}>{t("حذف", "Delete")}</button>}
        {draft && <button className="btn" onClick={onSave} disabled={busy}>{t("حفظ الكميات", "Save quantities")}</button>}
        {canPrepare && <button className="btn primary" onClick={onInvoice} disabled={busy}>{t("إنشاء الفاتورة", "Create invoice")}</button>}
        {pb.invoice_id && <a className="btn primary" href={`#/sales/invoices/${pb.invoice_id}`}>{t("عرض الفاتورة", "View invoice")}</a>}
        <button className="btn" onClick={onPdf} disabled={busy}>⬇ {t("المستخلص PDF", "Billing PDF")}</button>
      </PageHead>
      <Issues issues={iss.issues} />
      <ApprovalBox ap={ap} draft={pb.status === "draft"} canSubmit={can("projects.manage")} onChange={() => { setQty({}); d.reload(); }}
        validate={() => iss.check(problems(true))} prepare={saveQty} />
      <Panel pad={false}>
        <div className="tbl-wrap"><table className="tbl edit">
          <thead><tr><th>{t("البند", "Item")}</th><th>{t("الوصف", "Description")}</th><th>{t("الوحدة", "Unit")}</th><th className="n">{t("كمية العقد", "Contract")}</th>
            <th className="n">{t("السابق", "Previous")}</th><th className="n">{t("التراكمي", "Cumulative")}</th><th className="n">{t("الحالي", "Current")}</th>
            <th className="n">{t("السعر", "Rate")}</th><th className="n">{t("قيمة الفترة", "Amount")}</th></tr></thead>
          <tbody>{lines.map((l) => {
            const b = l.project_boq_items; const c = cum(l); const cur = c - Number(l.previous_qty);
            const over = c > Number(b.quantity); const under = c < Number(l.previous_qty);
            return <tr key={l.id} className={iss.has(l.id) ? "invalid" : ""}>
              <td className="mono">{b.wbs_code || b.item_no}</td><td>{b.description}</td><td>{b.unit}</td><td className="n">{Number(b.quantity)}</td><td className="n">{Number(l.previous_qty)}</td>
              <td className="n">{draft ? <input className="num" type="number" step="any" style={{ width: 110, borderColor: over || under ? "var(--bad)" : undefined }}
                value={qty[l.id] ?? l.cumulative_qty} onChange={(e) => setQty({ ...qty, [l.id]: e.target.value })} /> : Number(l.cumulative_qty)}</td>
              <td className="n">{Number(cur.toFixed(3))}</td><td className="n">{num(l.unit_price)}</td>
              <td className="n"><Money v={Math.round(cur * Number(l.unit_price) * 100) / 100} currency={null} /></td></tr>;
          })}</tbody>
          <tfoot><tr><td colSpan={8}>{t("أعمال الفترة", "Work this period")}</td><td className="n"><Money v={current} currency={null} /></td></tr></tfoot>
        </table></div>
        <div className="panel-body muted">
          {t("المحتجزات المتوقعة", "Expected retention")} ({pb.projects.retention_pct}%): <Money v={ret} /> ·
          {" "}{t("نسبة استرداد الدفعة المقدمة", "Advance recovery")}: {pb.projects.advance_recovery_pct}%
        </div>
      </Panel>
      <div className="section-title row" style={{ justifyContent: "space-between", flexWrap: "wrap", gap: 8 }}>
        <span>{t("المستخلص كما يُطبع (للاستشاري / المالك)", "Billing as printed (for the consultant / owner)")}</span>
        <DocLangPicker value={pb.doc_language} disabled={busy}
          onChange={can("projects.manage") ? async (x) => { if (await act(async () => { await rpc("set_document_language", { p_doc: "progress_billing", p_id: pb.id, p_lang: x }); return true; })) d.reload(); } : null} />
      </div>
      <A4Viewer><ProgressBillingDocument ref={docRef} pb={pb} lines={lines} cum={cum} org={org} letterhead={letterhead} lang={docLang}
        customer={(owners.data || []).find((c) => c.id === pb.projects.customer_id)} /></A4Viewer>
    </>
  );
}
