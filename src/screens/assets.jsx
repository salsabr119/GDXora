// «الأصول الثابتة والإهلاك» — register, asset card with its schedule, monthly depreciation, categories,
// movement report and the «رسملة» of vendor bill lines. The rules (schedule, runs, disposal, transfers)
// live in Postgres (0047); src/lib/assets.js mirrors the schedule for the previews.
import { useEffect, useMemo, useState } from "react";
import { rpc } from "../supabase.js";
import { Resource } from "../crud.jsx";
import { useApp, useData, useAction, Issues, useIssues, PageHead, Panel, Table, Money, DateText, StatusBadge, Field, Modal, Tabs, Select,
         go, goBack, replacePath, Loading, NoPermission, useDirtyGuard, confirmDialog, counted } from "../ui.jsx";
import { editorMode } from "../lib/editorMode.js";
import { useListFilter } from "../filters.jsx";
import * as L from "../lookups.js";
import { today, num, money, fmtDate } from "../lib/format.js";
import { withParam } from "../lib/filters.js";
import { BranchField, SaveContext, useBranches, useBranchChips, chipBars, branchColumn } from "../branches.jsx";
import { registerTotals, movementTotals, monthOf, monthEnd, addMonths, assetSchedule, toCalc, round2 } from "../lib/assets.js";

export const methodLabel = (m, t) => ({ straight_line: t("القسط الثابت", "Straight line"), declining_balance: t("القسط المتناقص", "Declining balance"),
  none: t("لا يُهلك", "Not depreciated") })[m] || m;
export const prorationLabel = (p, t) => ({ next_month: t("من الشهر التالي لتاريخ التشغيل (أشهر كاملة)", "From the month after in-service (full months)"),
  same_month: t("من شهر التشغيل نفسه (أشهر كاملة)", "From the in-service month (full months)"),
  daily: t("بالأيام في الشهر الأول وشهر الاستبعاد", "By days in the first and the disposal month") })[p] || p;
const sourceLabel = (s, t) => ({ manual: t("يدوي", "Manual"), bill: t("فاتورة مورد", "Vendor bill"), opening: t("رصيد افتتاحي", "Opening balance"),
  journal: t("قيد يومية", "Journal entry") })[s] || s;
const kindLabel = (k, t) => ({ opening: t("رصيد افتتاحي", "Opening"), booked: t("مُرحّل", "Posted"), projected: t("متوقع", "Projected"),
  disposal: t("حتى الاستبعاد", "To disposal") })[k] || k;
const moveLabel = (k, t) => ({ capitalisation: t("رسملة من فاتورة", "Capitalised"), opening: t("رصيد افتتاحي", "Opening balance"),
  in_service: t("تشغيل", "Placed in service"), transfer: t("نقل", "Transfer"), revision: t("تعديل التقدير", "Change of estimate"),
  disposal: t("بيع / استبعاد", "Sale / disposal"), write_off: t("شطب", "Write-off") })[k] || k;
const ym = (d) => (d ? String(d).slice(0, 7) : "—");
const opt = (list, label) => (list || []).map((x) => ({ id: x.id, label: label(x) }));
const empLabel = (e) => `${e.code ? `${e.code} — ` : ""}${e.name}`;
const prjLabel = (p) => `${p.code} — ${p.name_ar}`;
const accLabel = (a) => `${a.code} — ${a.name_ar}`;
const assetStatus = (s) => (s === "in_service" ? "active" : s === "fully_depreciated" ? "completed" : s === "disposed" ? "closed" : s === "written_off" ? "cancelled" : s);
function AssetBadge({ status }) {
  const { t } = useApp();
  const label = { draft: t("مسودة", "Draft"), in_service: t("في الخدمة", "In service"), fully_depreciated: t("مُهلك بالكامل", "Fully depreciated"),
                  disposed: t("مُستبعد (مباع)", "Disposed (sold)"), written_off: t("مشطوب", "Written off") }[status];
  const kind = { draft: "", in_service: "ok", fully_depreciated: "info", disposed: "", written_off: "bad" }[status];
  return label ? <span className={`badge ${kind}`}>{label}</span> : <StatusBadge status={assetStatus(status)} />;
}

/* ── register ─────────────────────────────────────────────────────────── */
export function AssetRegister() {
  const { t, can } = useApp();
  const q = new URLSearchParams(window.location.hash.split("?")[1] || "");
  const [view, setViewState] = useState(q.get("view") === "bills" ? "bills" : "assets");
  const setView = (k) => { setViewState(k); replacePath(withParam(window.location.hash, "view", k === "assets" ? "" : k)); };
  const [asOf, setAsOf] = useState(today());
  const [opening, setOpening] = useState(false);
  const [cap, setCap] = useState(null);
  const br = useBranches();
  const reg = useData(() => rpc("asset_register", { p_as_of: asOf || null }), [asOf]);
  const bills = useData(() => rpc("uncapitalised_bill_lines"), []);
  const f = useListFilter(reg.data, [
    { key: "in_service", label: t("في الخدمة", "In service"), test: (a) => a.held && a.status === "in_service" },
    { key: "fully_depreciated", label: t("مُهلكة بالكامل", "Fully depreciated"), test: (a) => a.held && a.status === "fully_depreciated" },
    { key: "draft", label: t("مسودات", "Drafts"), test: (a) => a.status === "draft" },
    { key: "no_custodian", label: t("بلا عهدة", "No custodian"), kind: "bad", test: (a) => a.held && a.track_custodian && !a.custodian_id },
    { key: "disposed", label: t("مُستبعدة / مشطوبة", "Disposed / written off"), unscoped: true, test: (a) => !a.held && (a.status === "disposed" || a.status === "written_off") },
  ], { scope: (a) => a.held || a.status === "draft" });
  const fb = useBranchChips(f.rows);
  const tot = registerTotals(reg.data);
  const manage = can("assets.manage"), capitalise = can("assets.capitalize");   // 0057: capitalising is its own permission
  return (
    <>
      <PageHead title={t("سجل الأصول الثابتة", "Fixed asset register")}
        sub={t("التكلفة ومجمع الإهلاك وصافي القيمة الدفترية لكل أصل في تاريخ تختاره", "Cost, accumulated depreciation and net book value of each asset on a date you choose")}>
        <button className="btn" onClick={() => go("/assets/depreciation")}>{t("الإهلاك الشهري", "Monthly depreciation")}</button>
        {capitalise && <button className="btn" onClick={() => setOpening(true)}>⬆ {t("أرصدة افتتاحية", "Opening balances")}</button>}
        {manage && <button className="btn primary fab" onClick={() => go("/assets/new")}>{t("+ أصل", "+ Asset")}</button>}
      </PageHead>
      <div className="grid k4" style={{ marginBottom: 12 }}>
        <div className="panel kpi"><div className="l">{t("عدد الأصول", "Assets")}</div><div className="v">{tot.count}</div></div>
        <div className="panel kpi"><div className="l">{t("التكلفة", "Cost")}</div><div className="v"><Money v={tot.cost} /></div></div>
        <div className="panel kpi"><div className="l">{t("مجمع الإهلاك", "Accumulated depreciation")}</div><div className="v"><Money v={tot.accum} /></div></div>
        <div className="panel kpi dark"><div className="l">{t("صافي القيمة الدفترية", "Net book value")}</div><div className="v"><Money v={tot.nbv} /></div></div>
      </div>
      <Tabs value={view} onChange={setView} tabs={[["assets", t("الأصول", "Assets")],
        ["bills", counted(t("فواتير على حسابات الأصول لم تُرسمل", "Bill lines on asset accounts not capitalised"), (bills.data || []).length, true)]]} />
      {view === "assets" && <Panel pad={false} title={<span className="row" style={{ gap: 8, alignItems: "center", flexWrap: "wrap" }}>
          {t("الأصول كما في", "Assets as of")}<input type="date" style={{ width: "auto" }} value={asOf} onChange={(e) => setAsOf(e.target.value)} aria-label={t("كما في تاريخ", "As of")} /></span>}>
        <Table rows={fb.rows} loading={reg.loading} toolbar={chipBars(f.bar, fb.bar)} onRow={(a) => go(`/assets/${a.id}`)}
          exportName={`${t("سجل الأصول الثابتة", "Fixed asset register")} ${asOf}`}
          exportTotals={{ code: t("الإجمالي", "Total"), cost: tot.cost, accum: tot.accum, nbv: tot.nbv }}
          empty={fb.empty(f.empty({ title: t("لا توجد أصول بعد", "No assets yet"),
            hint: t("رسمل بنود فواتير الموردين، أو استورد الأصول القائمة بأرصدتها الافتتاحية، أو أضف أصلاً.", "Capitalise vendor bill lines, import existing assets with their opening balances, or add an asset."),
            action: (manage || capitalise) && [...(manage ? [{ label: t("أضف أصلاً", "Add an asset"), onClick: () => go("/assets/new") }] : []),
                               ...(capitalise ? [{ label: `⬆ ${t("استيراد الأرصدة الافتتاحية", "Import opening balances")}`, onClick: () => setOpening(true) }] : [])] }))}
          columns={[
            { key: "code", label: t("الرمز", "Code"), caption: true, render: (a) => <span className="mono">{a.code}</span> },
            { key: "name_ar", label: t("الأصل", "Asset"), primary: true, render: (a) => <>{a.name_ar}{(a.plate_no || a.serial_no) && <div className="muted" style={{ fontSize: 12 }}>{a.plate_no || a.serial_no}</div>}</>,
              exportValue: (a) => a.name_ar },
            { key: "category_name", label: t("الفئة", "Category"), secondary: true },
            ...branchColumn(br, t),
            { key: "custodian_name", label: t("العهدة", "Custodian"), hideOnMobile: true, render: (a) => a.custodian_name || (a.track_custodian && a.held ? <span className="badge warn">{t("بلا عهدة", "None")}</span> : "—"),
              exportValue: (a) => a.custodian_name || "" },
            { key: "in_service_date", label: t("التشغيل", "In service"), type: "date", hideOnMobile: true, render: (a) => <span style={{ whiteSpace: "nowrap" }}><DateText v={a.in_service_date} /></span> },
            { key: "cost", label: t("التكلفة", "Cost"), type: "money" },
            { key: "accum", label: t("مجمع الإهلاك", "Accum. dep."), type: "money", hideOnMobile: true },
            { key: "nbv", label: t("صافي القيمة", "NBV"), type: "money" },
            { key: "status", label: t("الحالة", "Status"), badge: true, render: (a) => <AssetBadge status={a.status} />, exportValue: (a) => a.status },
          ]} />
      </Panel>}
      {view === "bills" && <Panel pad={false} title={t("بنود فواتير موردين مرحّلة على حسابات الأصول ولم تُسجّل في السجل", "Posted bill lines on asset accounts not in the register")}>
        <Table rows={bills.data} loading={bills.loading} exportName={t("بنود لم تُرسمل", "Lines not capitalised")}
          empty={{ title: t("لا توجد بنود معلّقة", "Nothing pending"), hint: t("كل بند على حساب أصل مسجّل في سجل الأصول. لرسملة بند على حساب مصروف افتح الفاتورة واضغط «رسملة».", "Every line on an asset account is in the register. To capitalise a line coded to an expense, open the bill and press «Capitalise».") }}
          columns={[
            { key: "bill_number", label: t("الفاتورة", "Bill"), caption: true, render: (r) => <a className="mono" href={`#/finance/bills/${r.bill_id}`} onClick={(e) => e.stopPropagation()}>{r.bill_number}</a> },
            { key: "bill_date", label: t("التاريخ", "Date"), type: "date" },
            { key: "vendor_name", label: t("المورد", "Vendor"), secondary: true },
            { key: "description", label: t("البند", "Line"), primary: true },
            { key: "account_name", label: t("الحساب", "Account"), hideOnMobile: true, render: (r) => `${r.account_code} — ${r.account_name}` },
            { key: "remaining", label: t("المتبقي للرسملة", "Left to capitalise"), type: "money" },
            ...(capitalise ? [{ key: "x", label: "", exportValue: () => "", render: (r) => <button className="btn sm primary" onClick={(e) => { e.stopPropagation(); setCap(r); }}>{t("رسملة", "Capitalise")}</button> }] : []),
          ]} />
      </Panel>}
      {opening && <OpeningAssetsDialog onClose={() => setOpening(false)} onDone={() => { setOpening(false); reg.reload(); }} />}
      {cap && <CapitaliseModal line={{ id: cap.bill_line_id, description: cap.description, remaining: cap.remaining, bill_date: cap.bill_date, project_id: cap.project_id }}
        onClose={() => setCap(null)} onDone={(id) => { setCap(null); go(`/assets/${id}`); }} />}
    </>
  );
}

/* ── «رسملة» of a bill line (also used on the bill screen) ─────────────── */
export function CapitaliseModal({ line, onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const lk = useData(() => rpc("asset_lookups"), []);
  const [f, setF] = useState({ category_id: null, name_ar: line.description || "", amount: Number(line.remaining) || null, in_service_date: line.bill_date || today(),
                               date: line.bill_date || today(), serial_no: "", plate_no: "", location: "", custodian_id: null, project_id: line.project_id || null });
  const cats = (lk.data?.categories || []).filter((c) => c.active);
  const cat = cats.find((c) => c.id === f.category_id);
  const set = (k) => (v) => setF({ ...f, [k]: v?.target ? v.target.value : v });
  async function submit() {
    const out = [];
    if (!f.category_id) out.push({ key: "category", msg: t("اختر فئة الأصل", "Choose the asset category") });
    if (!String(f.name_ar || "").trim()) out.push({ key: "name", msg: t("أدخل اسم الأصل", "Enter the asset name") });
    if (!(Number(f.amount) > 0)) out.push({ key: "amount", msg: t("المبلغ أكبر من صفر", "The amount must be above zero") });
    if (Number(f.amount) > Number(line.remaining) + 0.001) out.push({ key: "amount", msg: t(`المتبقي من البند ${money(line.remaining)} فقط`, `Only ${money(line.remaining)} left on the line`) });
    if (!iss.check(out)) return;
    const id = await act(() => rpc("capitalize_bill_line", { p: { ...f, bill_line_id: line.id, amount: Number(f.amount) } }),
      t("تمت الرسملة — أُضيف الأصل إلى السجل", "Capitalised — the asset is in the register"));
    if (id) onDone(id);
  }
  return (
    <Modal title={t("رسملة بند فاتورة مورد", "Capitalise a bill line")} onClose={onClose} wide
      footer={<><span style={{ flex: 1 }} /><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button>
        <button className="btn primary" onClick={submit} disabled={busy}>{t("رسملة", "Capitalise")}</button></>}>
      <Issues issues={iss.issues} />
      <div className="alert note">{line.description} — {t("المتبقي للرسملة", "Left to capitalise")} <b><Money v={line.remaining} /></b>
        <div className="muted" style={{ fontSize: 12 }}>{t("يُنقل المبلغ من حساب البند إلى حساب تكلفة الفئة بقيد رسملة (لا قيد إن كان البند على حساب الأصل نفسه). يمكن رسملة البند على عدة أصول.",
          "The amount moves from the line's account to the category's cost account (no entry when the line is already on it). One line can make several assets.")}</div></div>
      {!lk.data ? <Loading /> : <div className="form">
        <Field label={t("الفئة", "Category")} required invalid={iss.has("category")}
          hint={cat && `${methodLabel(cat.method, t)}${cat.life_months ? ` — ${cat.life_months} ${t("شهراً", "months")}` : ""}${Number(cat.residual_pct) ? ` — ${t("خردة", "residual")} ${cat.residual_pct}%` : ""}`}>
          <Select value={f.category_id} onChange={set("category_id")} options={opt(cats, (c) => `${c.code} — ${c.name_ar}`)} /></Field>
        <Field label={t("اسم الأصل", "Asset name")} required invalid={iss.has("name")}><input value={f.name_ar} onChange={set("name_ar")} /></Field>
        <Field label={t("المبلغ", "Amount")} required invalid={iss.has("amount")}><input className="num" type="number" step="0.01" value={f.amount ?? ""} onChange={set("amount")} /></Field>
        <Field label={t("تاريخ التشغيل", "In-service date")}><input type="date" value={f.in_service_date} onChange={set("in_service_date")} /></Field>
        <Field label={t("تاريخ قيد الرسملة", "Capitalisation date")} hint={t("افتراضياً تاريخ الفاتورة", "Defaults to the bill date")}><input type="date" value={f.date} onChange={set("date")} /></Field>
        <Field label={t("الرقم التسلسلي", "Serial no.")}><input value={f.serial_no} onChange={set("serial_no")} dir="ltr" /></Field>
        <Field label={t("رقم اللوحة", "Plate no.")}><input value={f.plate_no} onChange={set("plate_no")} /></Field>
        <Field label={t("الموقع", "Location")}><input value={f.location} onChange={set("location")} /></Field>
        <Field label={t("العهدة (الموظف المسؤول)", "Custodian")}><Select value={f.custodian_id} onChange={set("custodian_id")} options={opt(lk.data.employees, empLabel)} /></Field>
        <Field label={t("المشروع (توزيع تكلفة المعدة)", "Project (equipment cost)")}><Select value={f.project_id} onChange={set("project_id")} options={opt(lk.data.projects, prjLabel)} /></Field>
      </div>}
    </Modal>
  );
}

/* ── opening balances from Excel (all-or-nothing) ─────────────────────── */
function OpeningAssetsDialog({ onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const v = useIssues();
  const br = useBranches();
  const [asOf, setAsOf] = useState(monthEnd(addMonths(monthOf(today()), -1)));
  const [offset, setOffset] = useState(null);
  const [res, setRes] = useState(null);
  const lk = useData(() => rpc("asset_lookups"), []);
  const looks = useMemo(() => lk.data && ({
    categories: opt(lk.data.categories, (c) => `${c.code} — ${c.name_ar}`).map((o, i) => ({ ...o, code: lk.data.categories[i].code })),
    branches: br.list.map((b) => ({ id: b.id, label: `${b.code} — ${b.name_ar}`, code: b.code, name_ar: b.name_ar })),
    employees: opt(lk.data.employees, empLabel).map((o, i) => ({ ...o, code: lk.data.employees[i].code })),
    projects: opt(lk.data.projects, prjLabel).map((o, i) => ({ ...o, code: lk.data.projects[i].code })),
  }), [lk.data, br.list]);
  const fields = [
    { key: "code", label: t("الرمز", "Code"), hint: t("اتركه فارغاً لترقيم تلقائي", "Leave empty for an automatic code") },
    { key: "name_ar", label: t("اسم الأصل", "Asset name"), required: true },
    { key: "category_id", label: t("الفئة", "Category"), type: "select", required: true, options: (x) => x.categories || [] },
    { key: "branch_id", label: t("الفرع", "Branch"), type: "select", options: (x) => x.branches || [] },
    { key: "in_service_date", label: t("تاريخ التشغيل", "In-service date"), type: "date", required: true },
    { key: "acquisition_date", label: t("تاريخ الشراء", "Acquisition date"), type: "date" },
    { key: "cost", label: t("التكلفة", "Cost"), type: "money", required: true },
    { key: "accumulated", label: t("مجمع الإهلاك حتى تاريخ الأرصدة", "Accumulated depreciation to date"), type: "money" },
    { key: "residual_value", label: t("قيمة الخردة", "Residual value"), type: "money", hint: t("فارغ = نسبة الفئة", "Empty = the category's %") },
    { key: "life_months", label: t("العمر الكلي بالأشهر", "Total life (months)"), type: "number", hint: t("فارغ = عمر الفئة", "Empty = the category's life") },
    { key: "serial_no", label: t("الرقم التسلسلي", "Serial no.") },
    { key: "plate_no", label: t("رقم اللوحة", "Plate no.") },
    { key: "location", label: t("الموقع", "Location") },
    { key: "custodian_id", label: t("العهدة", "Custodian"), type: "select", options: (x) => x.employees || [] },
    { key: "project_id", label: t("المشروع", "Project"), type: "select", options: (x) => x.projects || [] },
  ];
  async function template() {
    const { downloadTemplate } = await import("../lib/excel.js");
    await act(() => downloadTemplate({ name: t("قالب الأصول الافتتاحية", "Opening assets template"), entity: "opening_assets", fields, lookups: looks, t,
                                       rtl: document.documentElement.dir !== "ltr" }).then(() => true));
  }
  async function read(file) {
    v.clear(); setRes(null);
    if (!file || !looks) return;
    await act(async () => {
      const { readWorkbook, convertRow } = await import("../lib/excel.js");
      const wb = await readWorkbook(file, fields);
      if (wb.entity && wb.entity !== "opening_assets") { v.check([t("هذا الملف قالب لقسم آخر. نزّل قالب الأصول الافتتاحية.", "This file is a template for another screen.")]); return true; }
      if (!wb.rows.length) { v.check([t("الملف لا يحتوي على أسطر.", "The file has no rows.")]); return true; }
      const errors = [], rows = [];
      for (const { line, cells } of wb.rows) {
        const { record, errors: e } = convertRow(cells, fields, looks, t);
        const where = t(`سطر ${line}`, `Row ${line}`);
        e.forEach((m) => errors.push(`${where}: ${m}`));
        for (const fl of fields) if (fl.required && (record[fl.key] === undefined || record[fl.key] === "")) errors.push(`${where}: ${t(`«${fl.label}» مطلوب`, `"${fl.label}" is required`)}`);
        if (record.in_service_date && record.in_service_date > asOf) errors.push(t(`${where}: تاريخ التشغيل بعد تاريخ الأرصدة`, `${where}: in service after the opening date`));
        if (Number(record.accumulated || 0) > Number(record.cost || 0)) errors.push(t(`${where}: مجمع الإهلاك أكبر من التكلفة`, `${where}: accumulated depreciation above cost`));
        rows.push({ line, ...record });
      }
      const cost = round2(rows.reduce((n, r) => n + Number(r.cost || 0), 0)), acc = round2(rows.reduce((n, r) => n + Number(r.accumulated || 0), 0));
      setRes({ file: file.name, rows, errors, cost, acc });
      v.check(errors.slice(0, 200));
      return true;
    });
  }
  async function commit() {
    if (!res) { v.check([t("اختر ملف الأصول أولاً", "Choose the assets file first")]); return; }
    if (asOf !== monthEnd(asOf)) { v.check([t("تاريخ الأرصدة آخر يوم في شهر", "The opening date must be the last day of a month")]); return; }
    if (!v.check(res.errors.slice(0, 200))) return;
    if (!await confirmDialog(t(`استيراد ${res.rows.length} أصل بتاريخ ${fmtDate(asOf)}؟\nإما أن تُستورد كلها أو لا شيء.`, `Import ${res.rows.length} assets as of ${fmtDate(asOf)}? All or nothing.`))) return;
    const n = await act(() => rpc("import_opening_assets", { p_as_of: asOf, p_offset_account: offset || null,
      p_rows: res.rows.map(({ line, ...r }) => r) }), t("تم استيراد الأصول الافتتاحية", "Opening assets imported"));
    if (n) onDone();
  }
  return (
    <Modal title={t("استيراد الأصول القائمة بأرصدتها الافتتاحية", "Import existing assets with their opening balances")} onClose={onClose} wide
      footer={<><span style={{ flex: 1 }} /><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button>
        <button className="btn primary" onClick={commit} disabled={busy}>{t("استيراد", "Import")}</button></>}>
      <ol className="steps">
        <li>{t("نزّل القالب: سطر لكل أصل — التكلفة ومجمع الإهلاك حتى تاريخ الأرصدة.", "Download the template: one row per asset — cost and accumulated depreciation to the opening date.")}
          {" "}<button className="btn sm" onClick={template} disabled={busy || !looks}>⬇ {t("تنزيل القالب", "Download template")}</button></li>
        <li>{t("يُكمل الإهلاك بعد تاريخ الأرصدة على العمر المتبقي. الاستيراد كله أو لا شيء: أي سطر خاطئ يوقف الملف كاملاً.", "Depreciation continues after the opening date over the remaining life. All or nothing: one wrong row stops the whole file.")}
          <div className="row" style={{ marginTop: 6, gap: 12, flexWrap: "wrap" }}>
            <Field label={t("تاريخ الأرصدة (آخر يوم في شهر)", "Opening date (a month end)")} required><input type="date" value={asOf} onChange={(e) => setAsOf(e.target.value)} /></Field>
            <Field label={t("قيد الأرصدة", "Opening journal")} hint={t("فارغ: السجل فقط — الأرصدة موجودة في قيد الأرصدة الافتتاحية للحسابات", "Empty: the register only — the balances are already in the opening trial balance")}>
              <Select value={offset} onChange={setOffset} placeholder={t("لا قيد (السجل فقط)", "No journal (register only)")}
                options={opt((lk.data?.accounts || []).filter((a) => a.type === "equity"), accLabel)} /></Field>
            <input type="file" accept=".xlsx" onChange={(e) => read(e.target.files?.[0])} /></div></li>
      </ol>
      <Issues issues={v.issues} title={res ? t("الرجاء تصحيح ما يلي في الملف ثم رفعه مرة أخرى:", "Please fix the following in the file and upload it again:") : undefined} />
      {res && <div className={`alert ${res.errors.length ? "bad" : "ok"}`}>
        {t(`${res.file}: ${res.rows.length} أصل — التكلفة ${num(res.cost)} / مجمع الإهلاك ${num(res.acc)}`, `${res.file}: ${res.rows.length} assets — cost ${num(res.cost)} / accumulated ${num(res.acc)}`)}</div>}
    </Modal>
  );
}

/* ── one asset ────────────────────────────────────────────────────────── */
const blankAsset = () => ({ code: "", name_ar: "", name_en: "", category_id: null, serial_no: "", plate_no: "", location: "", custodian_id: null, branch_id: null,
  project_id: null, acquisition_date: today(), in_service_date: today(), cost: null, residual_value: null, life_months: null, method: null,
  source_type: "manual", source_journal_id: null, reference: "", notes: "" });

export function AssetDetail({ params }) {
  const { t, can } = useApp();
  const isNew = params.id === "new";
  const br = useBranches();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [form, setForm] = useState(null);
  const [modal, setModal] = useState(null);
  const [all, setAll] = useState(false);
  const lk = useData(() => rpc("asset_lookups"), []);
  const d = useData(async () => {
    if (isNew) return null;
    const [a, schedule] = await Promise.all([rpc("asset_detail", { p_asset: params.id }), rpc("asset_schedule", { p_asset: params.id })]);
    return { a, schedule };
  }, [params.id]);
  useEffect(() => {
    if (isNew && !form) setForm({ ...blankAsset(), branch_id: br.myBranchId || br.list.find((b) => b.is_default)?.id || null });
    if (!isNew && d.data?.a) setForm({ ...d.data.a });
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [d.data, isNew]);
  useDirtyGuard(can("assets.manage") ? form : null, d.data);
  if (isNew && !can("assets.manage")) return <NoPermission back="/assets" />;
  if (!lk.data || !form || (!isNew && !d.data)) return <Loading />;
  const a = isNew ? null : d.data.a;
  const manage = can("assets.manage");
  const draft = isNew || a.status === "draft";
  const live = !isNew && (a.status === "in_service" || a.status === "fully_depreciated");
  const cats = lk.data.categories || [];
  const cat = cats.find((c) => c.id === form.category_id);
  const set = (k) => (v) => setForm({ ...form, [k]: v?.target ? v.target.value : v });
  const sched = d.data?.schedule || [];
  const projected = sched.filter((s) => s.kind === "projected");
  const shown = all ? sched : [...sched.filter((s) => s.kind !== "projected"), ...projected.slice(0, 12)];
  const nextMonth = projected[0];
  // a draft: preview the schedule with the browser calculator (same rules as the database)
  const preview = draft && cat && Number(form.cost) > 0 && form.in_service_date
    ? assetSchedule(toCalc({ ...form, method: form.method || cat.method, life_months: form.life_months || cat.life_months,
                             residual_value: form.residual_value ?? round2(Number(form.cost) * Number(cat.residual_pct) / 100) }, lk.data.proration)) : null;

  function problems() {
    const out = [];
    if (!String(form.name_ar || "").trim()) out.push({ key: "name_ar", msg: t("أدخل اسم الأصل", "Enter the asset name") });
    if (!form.category_id) out.push({ key: "category_id", msg: t("اختر الفئة", "Choose the category") });
    if (draft && !(Number(form.cost) > 0)) out.push({ key: "cost", msg: t("التكلفة أكبر من صفر", "The cost must be above zero") });
    if (draft && Number(form.residual_value) > Number(form.cost)) out.push({ key: "residual_value", msg: t("الخردة أكبر من التكلفة", "Residual above cost") });
    if (draft && form.source_type === "journal" && !form.source_journal_id) out.push({ key: "source", msg: t("اختر القيد الذي سجّل الأصل", "Choose the journal entry that recorded the asset") });
    return out;
  }
  async function save(andService) {
    if (!iss.check(problems())) return;
    const payload = { ...form, id: isNew ? null : params.id, cost: form.cost === null || form.cost === "" ? null : Number(form.cost),
      residual_value: form.residual_value === null || form.residual_value === "" ? null : Number(form.residual_value),
      life_months: form.life_months ? Number(form.life_months) : null };
    const id = await act(async () => {
      const id = await rpc("save_fixed_asset", { p: payload });
      if (andService) await rpc("place_asset_in_service", { p_asset: id, p_date: form.in_service_date || null });
      return id;
    }, andService ? t("الأصل في الخدمة — يبدأ إهلاكه حسب قاعدة الشركة", "The asset is in service") : t("تم الحفظ", "Saved"));
    if (!id) return;
    if (isNew) go(`/assets/${id}`); else d.reload();
  }
  async function remove() {
    if (!await confirmDialog(t("حذف مسودة الأصل؟", "Delete the draft asset?"))) return;
    if (await act(async () => { await rpc("delete_fixed_asset", { p_asset: params.id }); return true; })) go("/assets");
  }
  const title = isNew ? t("أصل جديد", "New asset") : `${a.code} — ${a.name_ar}`;
  return (
    <>
      <PageHead stickyActions title={title} record={isNew ? t("جديد", "New") : a.code} sub={!isNew && <AssetBadge status={a.status} />}>
        <button className="btn" onClick={() => goBack("/assets")}>{t("رجوع", "Back")}</button>
        {!isNew && draft && manage && <button className="btn danger" onClick={remove} disabled={busy}>{t("حذف", "Delete")}</button>}
        {manage && (draft || live) && <SaveContext branchId={form?.branch_id} />}
        {manage && (draft || live) && <button className="btn" onClick={() => save(false)} disabled={busy}>{t("حفظ", "Save")}</button>}
        {manage && draft && <button className="btn primary" onClick={() => save(true)} disabled={busy}>{t("حفظ وتشغيل", "Save & place in service")}</button>}
        {manage && live && <button className="btn" onClick={() => setModal("transfer")}>{t("نقل / عهدة", "Transfer / custodian")}</button>}
        {manage && live && a.method !== "none" && <button className="btn" onClick={() => setModal("revise")}>{t("تعديل التقدير", "Change estimate")}</button>}
        {can("assets.dispose") && live && <button className="btn danger" onClick={() => setModal("dispose")}>{t("بيع / شطب", "Sell / write off")}</button>}
      </PageHead>
      <Issues issues={iss.issues} />
      {!isNew && <div className="grid k4" style={{ marginBottom: 12 }}>
        <div className="panel kpi"><div className="l">{t("التكلفة", "Cost")}</div><div className="v"><Money v={a.cost} /></div>
          <div className="s">{t("الخردة", "Residual")} {money(a.residual_value)}</div></div>
        <div className="panel kpi"><div className="l">{t("مجمع الإهلاك", "Accumulated depreciation")}</div><div className="v"><Money v={a.accum_depreciation} /></div>
          <div className="s">{a.depreciated_to ? `${t("حتى", "to")} ${fmtDate(a.depreciated_to)}` : t("لم يُرحّل إهلاك بعد", "Nothing posted yet")}</div></div>
        <div className="panel kpi dark"><div className="l">{t("صافي القيمة الدفترية", "Net book value")}</div>
          <div className="v"><Money v={a.status === "disposed" || a.status === "written_off" ? 0 : Number(a.cost) - Number(a.accum_depreciation)} /></div></div>
        <div className="panel kpi"><div className="l">{t("إهلاك الشهر القادم", "Next month's depreciation")}</div>
          <div className="v">{nextMonth ? <Money v={nextMonth.amount} /> : "—"}</div>
          <div className="s">{nextMonth ? ym(nextMonth.period) : a.method === "none" ? methodLabel("none", t) : ""}</div></div>
      </div>}
      {!isNew && a.status === "written_off" && <div className="alert bad">{t("شُطب الأصل في", "Written off on")} <DateText v={a.disposed_on} /></div>}
      <Panel title={t("بيانات الأصل", "Asset details")}>
        <div className="form">
          <Field label={t("اسم الأصل", "Asset name")} required invalid={iss.has("name_ar")}><input value={form.name_ar || ""} disabled={!manage || !(draft || live)} onChange={set("name_ar")} /></Field>
          <Field label={t("الاسم بالإنجليزية", "Name (English)")}><input value={form.name_en || ""} dir="ltr" disabled={!manage || !(draft || live)} onChange={set("name_en")} /></Field>
          <Field label={t("الرمز", "Code")} hint={draft ? t("فارغ = ترقيم تلقائي حسب الفرع", "Empty = automatic, per branch") : null}>
            <input value={form.code || ""} dir="ltr" disabled={!draft || !manage} onChange={set("code")} /></Field>
          <Field label={t("الفئة", "Category")} required invalid={iss.has("category_id")}>
            <Select value={form.category_id} disabled={!draft || !manage} onChange={set("category_id")} options={opt(cats.filter((c) => c.active || c.id === form.category_id), (c) => `${c.code} — ${c.name_ar}`)} /></Field>
          <Field label={t("الرقم التسلسلي", "Serial no.")}><input value={form.serial_no || ""} dir="ltr" disabled={!manage || !(draft || live)} onChange={set("serial_no")} /></Field>
          <Field label={t("رقم اللوحة", "Plate no.")}><input value={form.plate_no || ""} disabled={!manage || !(draft || live)} onChange={set("plate_no")} /></Field>
          <Field label={t("الموقع", "Location")}><input value={form.location || ""} disabled={!draft || !manage} onChange={set("location")} /></Field>
          <Field label={t("العهدة (الموظف المسؤول)", "Custodian")} hint={live ? t("تتغير بالنقل ليبقى التاريخ", "Changes through a transfer (history kept)") : null}>
            <Select value={form.custodian_id} disabled={!draft || !manage} onChange={set("custodian_id")} options={opt(lk.data.employees, empLabel)} /></Field>
          {draft ? <BranchField value={form.branch_id} onChange={set("branch_id")} disabled={!manage} />
                 : br.multi && <Field label={t("الفرع", "Branch")}><input disabled value={br.name(form.branch_id)} /></Field>}
          <Field label={t("المشروع (توزيع تكلفة المعدة)", "Project (equipment cost)")}>
            <Select value={form.project_id} disabled={!draft || !manage} onChange={set("project_id")} options={opt(lk.data.projects, prjLabel)} /></Field>
          <Field label={t("تاريخ الشراء", "Acquisition date")}><input type="date" value={form.acquisition_date || ""} disabled={!draft || !manage} onChange={set("acquisition_date")} /></Field>
          <Field label={t("تاريخ التشغيل", "In-service date")}><input type="date" value={form.in_service_date || ""} disabled={!draft || !manage} onChange={set("in_service_date")} /></Field>
          <Field label={t("التكلفة", "Cost")} required={draft} invalid={iss.has("cost")}>
            <input className="num" type="number" step="0.01" value={form.cost ?? ""} disabled={!draft || !manage} onChange={set("cost")} /></Field>
          <Field label={t("قيمة الخردة", "Residual value")} invalid={iss.has("residual_value")} hint={draft && cat ? t(`فارغ = ${cat.residual_pct}% من التكلفة`, `Empty = ${cat.residual_pct}% of cost`) : null}>
            <input className="num" type="number" step="0.01" value={form.residual_value ?? ""} disabled={!draft || !manage} onChange={set("residual_value")} /></Field>
          <Field label={t("طريقة الإهلاك", "Method")}>
            <Select value={form.method} disabled={!draft || !manage} onChange={set("method")} placeholder={cat ? `${methodLabel(cat.method, t)} (${t("الفئة", "category")})` : "—"}
              options={["straight_line", "declining_balance", "none"].map((m) => ({ id: m, label: methodLabel(m, t) }))} /></Field>
          <Field label={t("العمر الإنتاجي (أشهر)", "Useful life (months)")} hint={draft && cat?.life_months ? t(`فارغ = ${cat.life_months} شهراً`, `Empty = ${cat.life_months} months`) : null}>
            <input className="num" type="number" value={form.life_months ?? ""} disabled={!draft || !manage} onChange={set("life_months")} /></Field>
          {draft && <Field label={t("مصدر التكلفة", "Source of the cost")} invalid={iss.has("source")} hint={t("الأصل من فاتورة مورد يُضاف بزر «رسملة» في الفاتورة", "Assets from a vendor bill come from «Capitalise» on the bill")}>
            <Select value={form.source_type} disabled={!manage} onChange={(v) => setForm({ ...form, source_type: v || "manual" })}
              options={[{ id: "manual", label: sourceLabel("manual", t) }, { id: "journal", label: sourceLabel("journal", t) }]} /></Field>}
          {draft && form.source_type === "journal" && <JournalPicker value={form.source_journal_id} onChange={set("source_journal_id")} invalid={iss.has("source")} />}
          {!draft && <Field label={t("المصدر", "Source")}><div>{sourceLabel(a.source_type, t)}
            {a.bill && <> — <a href={`#/finance/bills/${a.bill.id}`}>{a.bill.number}</a></>}
            {a.capitalisation_entry_id && <> — <a className="mono" href={`#/accounting/journals/${a.capitalisation_entry_id}`}>{a.capitalisation_number}</a></>}
            {a.source_journal_id && <> — <a className="mono" href={`#/accounting/journals/${a.source_journal_id}`}>{a.source_journal_number}</a></>}</div></Field>}
          {!draft && <Field label={t("قاعدة الشهر الأول", "First-month rule")}><div>{prorationLabel(a.proration_effective, t)}</div></Field>}
          <Field label={t("المرجع", "Reference")}><input value={form.reference || ""} disabled={!manage || !(draft || live)} onChange={set("reference")} /></Field>
          <Field label={t("ملاحظات", "Notes")} wide><textarea rows={2} value={form.notes || ""} disabled={!manage || !(draft || live)} onChange={set("notes")} /></Field>
        </div>
      </Panel>

      {!isNew && a.disposal && <Panel title={a.disposal.kind === "sale" ? t("البيع", "Sale") : t("الشطب", "Write-off")}>
        <div className="form">
          <Field label={t("التاريخ", "Date")}><DateText v={a.disposal.disposal_date} /></Field>
          <Field label={t("صافي القيمة الدفترية", "Net book value")}><Money v={a.disposal.nbv} /></Field>
          <Field label={t("المتحصلات", "Proceeds")}><Money v={a.disposal.proceeds} />{a.disposal.invoice_number && <> — {a.disposal.invoice_number}</>}</Field>
          <Field label={Number(a.disposal.gain_loss) >= 0 ? t("ربح الاستبعاد", "Gain") : t("خسارة الاستبعاد", "Loss")}><Money v={Math.abs(Number(a.disposal.gain_loss))} /></Field>
          <Field label={t("القيد", "Journal")}><a className="mono" href={`#/accounting/journals/${a.disposal.journal_entry_id}`}>{a.disposal.journal_number}</a></Field>
          {a.disposal.reason && <Field label={t("السبب", "Reason")}>{a.disposal.reason}</Field>}
        </div>
      </Panel>}

      {(sched.length > 0 || preview) && <Panel pad={false} title={t("جدول الإهلاك", "Depreciation schedule")}
        actions={projected.length > 12 && <button className="btn sm ghost" onClick={() => setAll(!all)}>{all ? t("أول 12 شهراً متوقعاً", "First 12 projected") : t(`كل الجدول (${sched.length})`, `Whole schedule (${sched.length})`)}</button>}>
        {preview && <div className="alert note" style={{ margin: 12 }}>{t("معاينة قبل التشغيل حسب قاعدة الشركة", "Preview before placing in service, by the company rule")}: {prorationLabel(lk.data.proration, t)}</div>}
        <Table exportName={`${t("جدول الإهلاك", "Depreciation schedule")} ${a?.code || ""}`}
          rows={preview ? preview.map((r) => ({ ...r, kind: "projected", nbv: round2(Number(form.cost) - r.accumulated) })) : shown}
          columns={[
            { key: "period", label: t("الشهر", "Month"), caption: true, render: (r) => <span className="mono">{ym(r.period)}</span>, exportValue: (r) => ym(r.period) },
            { key: "kind", label: t("النوع", "Kind"), badge: true, render: (r) => <span className={`badge ${r.kind === "booked" ? "ok" : r.kind === "projected" ? "" : "info"}`}>{kindLabel(r.kind, t)}</span>,
              exportValue: (r) => kindLabel(r.kind, t) },
            { key: "amount", label: t("الإهلاك", "Depreciation"), type: "money", primary: true },
            { key: "accumulated", label: t("المجمع", "Accumulated"), type: "money" },
            { key: "nbv", label: t("صافي القيمة", "NBV"), type: "money" },
            { key: "journal_number", label: t("القيد", "Journal"), hideOnMobile: true, render: (r) => r.journal_entry_id
              ? <a className="mono" href={`#/accounting/journals/${r.journal_entry_id}`} onClick={(e) => e.stopPropagation()}>{r.journal_number}</a> : "—" },
          ]} />
      </Panel>}

      {!isNew && a.movements?.length > 0 && <Panel pad={false} title={t("الحركات والتاريخ", "Movements & history")}>
        <Table exportable={false} rows={a.movements} columns={[
          { key: "movement_date", label: t("التاريخ", "Date"), type: "date", caption: true },
          { key: "kind", label: t("الحركة", "Movement"), primary: true, render: (m) => moveLabel(m.kind, t) },
          { key: "what", label: t("التفاصيل", "Details"), render: (m) => <MoveDetails m={m} br={br} /> },
          { key: "amount", label: t("المبلغ", "Amount"), type: "money", hideOnMobile: true, render: (m) => (m.amount === null ? "—" : <Money v={m.amount} currency={null} />) },
          { key: "journal_number", label: t("القيد", "Journal"), render: (m) => m.journal_entry_id ? <a className="mono" href={`#/accounting/journals/${m.journal_entry_id}`}>{m.journal_number}</a> : "—" },
        ]} />
      </Panel>}

      {modal === "transfer" && <TransferModal a={a} lk={lk.data} onClose={() => setModal(null)} onDone={() => { setModal(null); d.reload(); }} />}
      {modal === "dispose" && <DisposeModal a={a} lk={lk.data} onClose={() => setModal(null)} onDone={() => { setModal(null); d.reload(); }} />}
      {modal === "revise" && <ReviseModal a={a} onClose={() => setModal(null)} onDone={() => { setModal(null); d.reload(); }} />}
    </>
  );
}

function MoveDetails({ m, br }) {
  const { t } = useApp();
  const parts = [];
  if (m.from_branch_id !== m.to_branch_id && (m.from_branch_id || m.to_branch_id) && m.kind === "transfer") parts.push(`${t("الفرع", "Branch")}: ${br.name(m.from_branch_id)} ← ${br.name(m.to_branch_id)}`.replace("←", "→"));
  if (m.kind === "transfer" && m.from_custodian_id !== m.to_custodian_id) parts.push(`${t("العهدة", "Custodian")}: ${m.from_custodian || "—"} → ${m.to_custodian || "—"}`);
  if (m.kind === "transfer" && m.from_project_id !== m.to_project_id) parts.push(`${t("المشروع", "Project")}: ${m.from_project || "—"} → ${m.to_project || "—"}`);
  if (m.kind === "transfer" && (m.from_location || "") !== (m.to_location || "")) parts.push(`${t("الموقع", "Location")}: ${m.from_location || "—"} → ${m.to_location || "—"}`);
  if (m.notes) parts.push(m.notes);
  return parts.length ? <>{parts.map((p, i) => <div key={i}>{p}</div>)}</> : "—";
}

function JournalPicker({ value, onChange, invalid }) {
  const { t } = useApp();
  const j = useData(async () => {
    const { supabase, run } = await import("../supabase.js");
    return run(supabase.from("journal_entries").select("id, number, entry_date, memo, total").in("status", ["posted"]).order("entry_date", { ascending: false }).limit(300))
      .catch(() => []);
  }, []);
  return <Field label={t("القيد الذي سجّل الأصل", "Journal entry that recorded it")} required invalid={invalid}>
    <Select value={value} onChange={onChange} options={(j.data || []).map((x) => ({ id: x.id, label: `${x.number} — ${fmtDate(x.entry_date)} — ${x.memo || ""} (${num(x.total)})` }))} /></Field>;
}

function TransferModal({ a, lk, onClose, onDone }) {
  const { t } = useApp();
  const br = useBranches();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [f, setF] = useState({ date: today(), branch_id: a.branch_id, custodian_id: a.custodian_id, project_id: a.project_id, location: a.location || "", notes: "" });
  const set = (k) => (v) => setF({ ...f, [k]: v?.target ? v.target.value : v });
  async function submit() {
    const changed = f.branch_id !== a.branch_id || (f.custodian_id || null) !== (a.custodian_id || null) || (f.project_id || null) !== (a.project_id || null)
      || (f.location || "") !== (a.location || "");
    if (!iss.check(changed ? [] : [t("غيّر الفرع أو العهدة أو المشروع أو الموقع", "Change the branch, custodian, project or location")])) return;
    if (f.branch_id !== a.branch_id && !await confirmDialog(t("نقل الأصل إلى فرع آخر يُنشئ قيداً عبر «جاري الفروع» بالتكلفة ومجمع الإهلاك. متابعة؟",
      "Moving to another branch posts cost and accumulated depreciation through the inter-branch account. Continue?"))) return;
    const id = await act(() => rpc("transfer_asset", { p: { asset_id: a.id, ...f } }), t("تم النقل وسُجّل في تاريخ الأصل", "Transferred — recorded in the history"));
    if (id) onDone();
  }
  return (
    <Modal title={t("نقل الأصل أو تغيير العهدة", "Transfer or change custodian")} onClose={onClose}
      footer={<><span style={{ flex: 1 }} /><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button><button className="btn primary" onClick={submit} disabled={busy}>{t("نقل", "Transfer")}</button></>}>
      <Issues issues={iss.issues} />
      <div className="form">
        <Field label={t("التاريخ", "Date")}><input type="date" value={f.date} onChange={set("date")} /></Field>
        {br.multi && <BranchField value={f.branch_id} onChange={set("branch_id")} />}
        <Field label={t("العهدة", "Custodian")}><Select value={f.custodian_id} onChange={set("custodian_id")} options={opt(lk.employees, empLabel)} /></Field>
        <Field label={t("المشروع", "Project")}><Select value={f.project_id} onChange={set("project_id")} options={opt(lk.projects, prjLabel)} /></Field>
        <Field label={t("الموقع", "Location")}><input value={f.location} onChange={set("location")} /></Field>
        <Field label={t("ملاحظات", "Notes")} wide><input value={f.notes} onChange={set("notes")} /></Field>
      </div>
    </Modal>
  );
}

function DisposeModal({ a, lk, onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [f, setF] = useState({ kind: "sale", date: today(), via: "cash", proceeds: "", proceeds_account_id: null, invoice_id: null, reason: "" });
  const set = (k) => (v) => setF({ ...f, [k]: v?.target ? v.target.value : v });
  const prv = useData(() => (f.date ? rpc("asset_disposal_preview", { p_asset: a.id, p_date: f.date, p_proceeds: f.kind === "sale" && f.via === "cash" ? Number(f.proceeds || 0) : 0 })
    : Promise.resolve(null)), [f.date, f.kind, f.via, f.proceeds]);
  const invs = useData(async () => {
    const { supabase, run } = await import("../supabase.js");
    return run(supabase.from("invoices").select("id, number, issue_date, subtotal").eq("status", "issued").eq("doc_type", "invoice").order("issue_date", { ascending: false }).limit(100)).catch(() => []);
  }, []);
  const cash = (lk.accounts || []).filter((x) => x.is_cash);
  async function submit() {
    const out = [];
    if (!f.date) out.push({ key: "date", msg: t("أدخل التاريخ", "Enter the date") });
    if (f.kind === "sale" && f.via === "cash" && !(Number(f.proceeds) > 0)) out.push({ key: "proceeds", msg: t("أدخل مبلغ البيع", "Enter the sale amount") });
    if (f.kind === "sale" && f.via === "cash" && !f.proceeds_account_id) out.push({ key: "account", msg: t("اختر الصندوق أو البنك", "Choose the cash or bank account") });
    if (f.kind === "sale" && f.via === "invoice" && !f.invoice_id) out.push({ key: "invoice", msg: t("اختر فاتورة البيع", "Choose the sales invoice") });
    if (f.kind === "write_off" && !String(f.reason).trim()) out.push({ key: "reason", msg: t("أدخل سبب الشطب", "Enter the reason") });
    if (!iss.check(out)) return;
    if (!await confirmDialog(f.kind === "sale" ? t("ترحيل بيع الأصل؟ يُستبعد من السجل ويُسجّل الربح أو الخسارة.", "Post the sale? The asset leaves the register with its gain or loss.")
                                               : t("شطب الأصل؟ صافي قيمته الدفترية خسارة.", "Write off the asset? Its net book value is a loss."))) return;
    const id = await act(() => rpc("dispose_asset", { p: { asset_id: a.id, date: f.date, kind: f.kind, reason: f.reason || null,
      ...(f.kind === "sale" && f.via === "cash" ? { proceeds: Number(f.proceeds), proceeds_account_id: f.proceeds_account_id } : {}),
      ...(f.kind === "sale" && f.via === "invoice" ? { invoice_id: f.invoice_id } : {}) } }), t("تم الترحيل", "Posted"));
    if (id) onDone();
  }
  const p = prv.data;
  return (
    <Modal title={t("بيع أو شطب الأصل", "Sell or write off the asset")} onClose={onClose} wide
      footer={<><span style={{ flex: 1 }} /><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button><button className="btn danger" onClick={submit} disabled={busy}>{t("ترحيل", "Post")}</button></>}>
      <Issues issues={iss.issues} />
      <div className="form">
        <Field label={t("العملية", "Operation")}><Select value={f.kind} onChange={(v) => setF({ ...f, kind: v || "sale" })}
          options={[{ id: "sale", label: t("بيع", "Sale") }, { id: "write_off", label: t("شطب (تلف / فقد)", "Write-off (damage / loss)") }]} /></Field>
        <Field label={t("التاريخ", "Date")} required invalid={iss.has("date")}><input type="date" value={f.date} onChange={set("date")} /></Field>
        {f.kind === "sale" && <Field label={t("المتحصلات عبر", "Proceeds through")} wide><Select value={f.via} onChange={(v) => setF({ ...f, via: v || "cash" })} options={[
          { id: "cash", label: t("الصندوق / البنك مباشرة (بلا ضريبة قيمة مضافة)", "Cash / bank directly (no VAT)") },
          { id: "invoice", label: t("فاتورة مبيعات بندها على حساب «متحصلات بيع أصول تحت التسوية» (مع الضريبة)", "A sales invoice whose line credits «asset sale clearing» (with VAT)") }]} /></Field>}
        {f.kind === "sale" && f.via === "cash" && <>
          <Field label={t("مبلغ البيع", "Sale amount")} required invalid={iss.has("proceeds")}><input className="num" type="number" step="0.01" value={f.proceeds} onChange={set("proceeds")} /></Field>
          <Field label={t("إلى", "Into")} required invalid={iss.has("account")}><Select value={f.proceeds_account_id} onChange={set("proceeds_account_id")} options={opt(cash, accLabel)} /></Field></>}
        {f.kind === "sale" && f.via === "invoice" && <Field label={t("فاتورة البيع", "Sales invoice")} required invalid={iss.has("invoice")} wide>
          <Select value={f.invoice_id} onChange={set("invoice_id")} options={(invs.data || []).map((i) => ({ id: i.id, label: `${i.number} — ${fmtDate(i.issue_date)} — ${num(i.subtotal)}` }))} /></Field>}
        <Field label={t("السبب / ملاحظات", "Reason / notes")} required={f.kind === "write_off"} invalid={iss.has("reason")} wide><input value={f.reason} onChange={set("reason")} /></Field>
      </div>
      {p && <div className="tbl-wrap"><table className="tbl"><tbody>
        <tr><td>{t("التكلفة", "Cost")}</td><td className="n"><Money v={p.cost} /></td></tr>
        <tr><td>{t("مجمع الإهلاك المُرحّل", "Accumulated depreciation posted")}</td><td className="n"><Money v={p.accum_before} /></td></tr>
        <tr><td>{t("إهلاك حتى تاريخ البيع", "Depreciation to the disposal date")}</td><td className="n"><Money v={p.dep_adjustment} /></td></tr>
        <tr><td><b>{t("صافي القيمة الدفترية", "Net book value")}</b></td><td className="n"><b><Money v={p.nbv} /></b></td></tr>
        {f.kind === "sale" && f.via === "cash" && <tr><td>{Number(p.gain_loss) >= 0 ? t("ربح البيع", "Gain") : t("خسارة البيع", "Loss")}</td>
          <td className={`n ${Number(p.gain_loss) < 0 ? "neg" : ""}`}><Money v={Math.abs(Number(p.gain_loss))} /></td></tr>}
      </tbody></table></div>}
    </Modal>
  );
}

function ReviseModal({ a, onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [f, setF] = useState({ life: a.life_months, residual: a.residual_value, notes: "" });
  async function submit() {
    const out = [];
    if (!(Number(f.life) >= 1)) out.push({ key: "life", msg: t("العمر شهر واحد على الأقل", "At least one month") });
    if (Number(f.residual) < 0 || Number(f.residual) > Number(a.cost) - Number(a.accum_depreciation)) out.push({ key: "residual", msg: t("الخردة بين صفر وصافي القيمة الدفترية", "Residual between 0 and the NBV") });
    if (!iss.check(out)) return;
    if (await act(async () => { await rpc("revise_asset_estimate", { p_asset: a.id, p_life_months: Number(f.life), p_residual: Number(f.residual), p_notes: f.notes || null }); return true; },
      t("عُدّل التقدير — يُوزّع الباقي على العمر المتبقي", "Estimate changed — the rest spreads over the remaining life"))) onDone();
  }
  return (
    <Modal title={t("تعديل العمر الإنتاجي أو الخردة", "Change useful life or residual")} onClose={onClose}
      footer={<><span style={{ flex: 1 }} /><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button><button className="btn primary" onClick={submit} disabled={busy}>{t("حفظ", "Save")}</button></>}>
      <Issues issues={iss.issues} />
      <p className="muted">{t("التعديل مستقبلي: لا يُعدّل ما رُحّل، ويُوزّع صافي القيمة ناقص الخردة على الأشهر المتبقية.", "Prospective: nothing posted changes; the NBV less residual spreads over the remaining months.")}</p>
      <div className="form">
        <Field label={t("العمر الكلي (أشهر من التشغيل)", "Total life (months from in-service)")} invalid={iss.has("life")}><input className="num" type="number" value={f.life ?? ""} onChange={(e) => setF({ ...f, life: e.target.value })} /></Field>
        <Field label={t("قيمة الخردة", "Residual value")} invalid={iss.has("residual")}><input className="num" type="number" step="0.01" value={f.residual ?? ""} onChange={(e) => setF({ ...f, residual: e.target.value })} /></Field>
        <Field label={t("السبب", "Reason")} wide><input value={f.notes} onChange={(e) => setF({ ...f, notes: e.target.value })} /></Field>
      </div>
    </Modal>
  );
}

/* ── monthly depreciation ─────────────────────────────────────────────── */
export function Depreciation() {
  const { t, can } = useApp();
  const br = useBranches();
  const [act, busy] = useAction();
  const [month, setMonth] = useState(addMonths(monthOf(today()), -1).slice(0, 7));
  const period = `${month}-01`;
  const prv = useData(() => (month ? rpc("depreciation_preview", { p_period: period }) : Promise.resolve([])), [month]);
  const runs = useData(() => rpc("depreciation_runs"), []);
  const posted = (runs.data || []).find((r) => r.period === period && r.status === "posted");
  const total = round2((prv.data || []).reduce((n, r) => n + Number(r.amount || 0), 0));
  const may = can("assets.depreciate") && !br.restricted;
  async function post() {
    if (!await confirmDialog(t(`ترحيل إهلاك ${month}: ${money(total)} على ${(prv.data || []).length} أصل؟\nقيد واحد بتاريخ آخر الشهر.`, `Post depreciation for ${month}: ${money(total)}?`))) return;
    const id = await act(() => rpc("run_depreciation", { p_period: period }), t("رُحّل الإهلاك", "Depreciation posted"));
    if (id) { runs.reload(); prv.reload(); }
  }
  async function reverse(r) {
    if (!await confirmDialog(t(`عكس إهلاك ${ym(r.period)}؟ يُعكس القيد بنفس التاريخ.`, `Reverse depreciation for ${ym(r.period)}?`))) return;
    if (await act(async () => { await rpc("reverse_depreciation_run", { p_run: r.id }); return true; }, t("عُكس الإهلاك", "Reversed"))) { runs.reload(); prv.reload(); }
  }
  return (
    <>
      <PageHead title={t("الإهلاك الشهري", "Monthly depreciation")}
        sub={t("معاينة ثم ترحيل قيد واحد للشهر (مدين مصروف الإهلاك / دائن مجمع الإهلاك لكل فئة وفرع ومشروع)", "Preview, then post one entry for the month (Dr depreciation / Cr accumulated per category, branch and project)")}>
        <button className="btn" onClick={() => go("/assets")}>{t("سجل الأصول", "Register")}</button>
      </PageHead>
      {br.restricted && <div className="alert warn">{t("الإهلاك قيد على مستوى الشركة: يرحّله مستخدم له صلاحية كل الفروع. تظهر لك معاينة فروعك فقط.", "Depreciation is posted company-wide by a user with access to every branch. You see your branches' preview only.")}</div>}
      <Panel title={<span className="row" style={{ gap: 8, alignItems: "center", flexWrap: "wrap" }}>{t("الشهر", "Month")}
          <input type="month" style={{ width: "auto" }} value={month} onChange={(e) => setMonth(e.target.value)} aria-label={t("الشهر", "Month")} /></span>}
        actions={may && !posted && (prv.data || []).length > 0 && <button className="btn primary" onClick={post} disabled={busy}>{t(`ترحيل الإهلاك (${money(total)})`, `Post (${money(total)})`)}</button>} pad={false}>
        {posted && <div className="alert ok" style={{ margin: 12 }}>{t("رُحّل إهلاك هذا الشهر", "This month is posted")} — <a className="mono" href={`#/accounting/journals/${posted.journal_entry_id}`}>{posted.journal_number}</a> (<Money v={posted.total} />)</div>}
        <Table rows={prv.data} loading={prv.loading} onRow={(r) => go(`/assets/${r.asset_id}`)} exportName={`${t("إهلاك", "Depreciation")} ${month}`}
          exportTotals={{ code: t("الإجمالي", "Total"), amount: total }}
          empty={{ title: posted ? t("لا شيء متبقٍ لهذا الشهر", "Nothing left for this month") : t("لا يوجد إهلاك لهذا الشهر", "No depreciation for this month"),
                   hint: t("يظهر هنا كل أصل في الخدمة يستحق إهلاكاً حتى نهاية الشهر (ويُستدرك أي شهر لم يُرحّل).", "Every asset in service with depreciation due to the month end shows here (missed months are caught up).") }}
          footer={(prv.data || []).length > 0 && <><td colSpan={3}>{t("الإجمالي", "Total")}</td><td className="n"><Money v={total} currency={null} /></td><td colSpan={2} /></>}
          columns={[
            { key: "code", label: t("الرمز", "Code"), caption: true, render: (r) => <span className="mono">{r.code}</span> },
            { key: "name_ar", label: t("الأصل", "Asset"), primary: true },
            { key: "category_name", label: t("الفئة", "Category"), secondary: true },
            { key: "amount", label: t("إهلاك الشهر", "This month"), type: "money" },
            { key: "accum_after", label: t("المجمع بعده", "Accumulated after"), type: "money", hideOnMobile: true },
            { key: "nbv_after", label: t("صافي القيمة بعده", "NBV after"), type: "money" },
          ]} />
      </Panel>
      {!br.restricted && <Panel pad={false} title={t("الدفعات المُرحّلة", "Posted runs")}>
        <Table rows={runs.data} loading={runs.loading} exportName={t("دفعات الإهلاك", "Depreciation runs")}
          empty={{ title: t("لم يُرحّل إهلاك بعد", "No depreciation posted yet") }}
          columns={[
            { key: "period", label: t("الشهر", "Month"), caption: true, render: (r) => <span className="mono">{ym(r.period)}</span>, exportValue: (r) => ym(r.period) },
            { key: "total", label: t("المبلغ", "Amount"), type: "money", primary: true },
            { key: "assets_count", label: t("الأصول", "Assets"), n: true },
            { key: "journal_number", label: t("القيد", "Journal"), render: (r) => r.journal_entry_id ? <a className="mono" href={`#/accounting/journals/${r.journal_entry_id}`}>{r.journal_number}</a> : "—" },
            { key: "status", label: t("الحالة", "Status"), badge: true, render: (r) => <StatusBadge status={r.status} /> },
            ...(may ? [{ key: "x", label: "", exportValue: () => "", render: (r) => r.is_latest && <button className="btn sm ghost" onClick={(e) => { e.stopPropagation(); reverse(r); }} disabled={busy}>{t("عكس", "Reverse")}</button> }] : []),
          ]} />
      </Panel>}
    </>
  );
}

/* ── categories + the company's first-month rule ──────────────────────── */
export function AssetCategories() {
  const { t, can } = useApp();
  const [act, busy] = useAction();
  const s = useData(() => rpc("asset_lookups"), []);
  const accounts = async () => (await L.accounts()).map((a) => ({ id: a.id, label: a.label, type: a.type }));
  const cfg = {
    table: "asset_categories", title: t("فئات الأصول", "Asset categories"), order: "code.asc", managePerm: "assets.manage",
    sub: t("القيم الافتراضية (العمر والطريقة والخردة) اقتراحات شائعة — راجعها مع محاسبك. الإهلاك الضريبي/الزكوي يختلف عن المحاسبي ويُحسب خارج النظام.",
           "Defaults (life, method, residual) are common suggestions — confirm them with your accountant. Tax / Zakat depreciation differs and is computed outside the system."),
    loadLookups: async () => ({ accounts: await accounts() }),
    columns: [
      { key: "code", label: t("الرمز", "Code"), caption: true },
      { key: "name_ar", label: t("الفئة", "Category"), primary: true },
      { key: "method", label: t("الطريقة", "Method"), render: (c) => methodLabel(c.method, t) },
      { key: "life_months", label: t("العمر (أشهر)", "Life (months)"), n: true, render: (c) => c.life_months ? `${c.life_months} (${Math.round(c.life_months / 12 * 10) / 10} ${t("سنة", "yrs")})` : "—" },
      { key: "residual_pct", label: t("الخردة %", "Residual %"), n: true },
      { key: "tax_rate", label: t("نسبة الإهلاك الضريبي (للعلم)", "Tax rate (reference)"), n: true, hideOnMobile: true, render: (c) => c.tax_rate ? `${Number(c.tax_rate)}% (${t("مجموعة", "group")} ${c.tax_group})` : "—" },
    ],
    fields: [
      { key: "code", label: t("الرمز", "Code"), required: true },
      { key: "name_ar", label: t("الاسم", "Name"), required: true },
      { key: "name_en", label: t("الاسم بالإنجليزية", "Name (English)") },
      { key: "method", label: t("طريقة الإهلاك", "Method"), type: "select", required: true, options: ["straight_line", "declining_balance", "none"].map((m) => ({ id: m, label: methodLabel(m, t) })) },
      { key: "life_months", label: t("العمر الإنتاجي (أشهر)", "Useful life (months)"), type: "number", validate: (v, r) => (r.method !== "none" && !(Number(v) >= 1) ? t("أدخل العمر بالأشهر", "Enter the life in months") : null) },
      { key: "residual_pct", label: t("نسبة الخردة %", "Residual %"), type: "number" },
      { key: "db_factor", label: t("معامل القسط المتناقص", "Declining-balance factor"), type: "number", hint: t("2 = ضعف القسط الثابت", "2 = double declining") },
      { key: "asset_account_id", label: t("حساب التكلفة", "Cost account"), type: "select", required: true, options: (x) => (x.accounts || []).filter((a) => a.type === "asset") },
      { key: "accum_account_id", label: t("حساب مجمع الإهلاك", "Accumulated depreciation account"), type: "select", options: (x) => (x.accounts || []).filter((a) => a.type === "asset") },
      { key: "expense_account_id", label: t("حساب مصروف الإهلاك", "Depreciation expense account"), type: "select", options: (x) => (x.accounts || []).filter((a) => a.type === "expense"),
        hint: t("معدات المشاريع: حساب تكلفة (5) ليظهر في تكلفة المبيعات", "Project equipment: a cost account (5…) to report in cost of sales") },
      { key: "track_custodian", label: t("تتبّع العهدة (تنبيه إن لم تُحدد)", "Track custodian (warn when none)"), type: "checkbox" },
      { key: "tax_group", label: t("مجموعة الإهلاك الضريبي (للعلم)", "Tax depreciation group (reference)"), type: "number" },
      { key: "tax_rate", label: t("نسبة الإهلاك الضريبي % (للعلم)", "Tax depreciation rate % (reference)"), type: "number" },
      { key: "active", label: t("نشطة", "Active"), type: "checkbox" },
    ],
    defaults: { method: "straight_line", residual_pct: 0, db_factor: 2, track_custodian: true, active: true },
    importable: false,
    banner: () => <Panel title={t("قاعدة إهلاك الشهر الأول", "First-month rule")}>
        <div className="row" style={{ gap: 12, flexWrap: "wrap", alignItems: "center" }}>
          <select style={{ width: "auto", maxWidth: "100%" }} value={s.data?.proration || "next_month"} disabled={!can("assets.manage") || busy} onChange={(e) => setRule(e.target.value)}
            aria-label={t("قاعدة الشهر الأول", "First-month rule")}>
            {["next_month", "same_month", "daily"].map((p) => <option key={p} value={p}>{prorationLabel(p, t)}</option>)}
          </select>
          <span className="muted" style={{ fontSize: 13 }}>{t("تُحفظ القاعدة على كل أصل عند تشغيله، فتغييرها لا يغيّر الأصول القائمة.", "Each asset keeps the rule it was placed in service with; changing it does not alter existing assets.")}</span>
        </div>
      </Panel>,
  };
  async function setRule(v) {
    if (await act(async () => { await rpc("set_asset_settings", { p_proration: v }); return true; }, t("حُفظت القاعدة — تسري على الأصول التي تُشغّل من الآن", "Saved — applies to assets placed in service from now"))) s.reload();
  }
  return <Resource cfg={cfg} />;
}

/* ── reports: movement per category + reconciliation to the ledger ───── */
export function AssetReports() {
  const { t } = useApp();
  const y = today().slice(0, 4);
  const [from, setFrom] = useState(`${y}-01-01`);
  const [to, setTo] = useState(today());
  const mv = useData(() => (from && to ? rpc("asset_movement_report", { p_from: from, p_to: to }) : Promise.resolve([])), [from, to]);
  const rc = useData(() => (to ? rpc("asset_gl_reconciliation", { p_as_of: to }) : Promise.resolve([])), [to]);
  const tot = movementTotals(mv.data);
  const rcOk = (rc.data || []).every((r) => Number(r.difference) === 0);
  const m = (k) => <td className="n"><Money v={tot.total[k]} currency={null} /></td>;
  return (
    <>
      <PageHead title={t("تقارير الأصول الثابتة", "Fixed asset reports")} sub={t("حركة الأصول لكل فئة (لمراجع الحسابات وإيضاح الممتلكات والمعدات في «قوائم») ومطابقتها مع دفتر الأستاذ", "Movement per category (for the auditor and the PP&E note in Qawaem) and its reconciliation to the ledger")} />
      <div className="row" style={{ gap: 12, flexWrap: "wrap", marginBottom: 12 }}>
        <Field label={t("من", "From")}><input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></Field>
        <Field label={t("إلى", "To")}><input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></Field>
      </div>
      {mv.data && !tot.balanced && <div className="alert bad">{t("حركة إحدى الفئات لا تتوازن — راجع الدعم", "A category does not add up — contact support")}</div>}
      <Panel pad={false} title={t("حركة الأصول حسب الفئة", "Movement by category")}>
        <Table rows={(mv.data || []).filter((r) => Number(r.cost_open) || Number(r.cost_close) || Number(r.additions) || Number(r.disposals) || Number(r.charge))} loading={mv.loading}
          exportName={`${t("حركة الأصول الثابتة", "Fixed asset movement")} ${from} ${to}`} exportTotals={{ name_ar: t("الإجمالي", "Total"), ...tot.total }}
          empty={{ title: t("لا حركة في الفترة", "No movement in the period") }}
          footer={<><td colSpan={2}>{t("الإجمالي", "Total")}</td>{m("cost_open")}{m("additions")}{m("disposals")}{m("cost_close")}{m("accum_open")}{m("charge")}{m("accum_disposals")}{m("accum_close")}{m("nbv_close")}</>}
          columns={[
            { key: "code", label: t("الرمز", "Code"), caption: true },
            { key: "name_ar", label: t("الفئة", "Category"), primary: true },
            { key: "cost_open", label: t("التكلفة أول الفترة", "Cost, opening"), type: "money" },
            { key: "additions", label: t("الإضافات", "Additions"), type: "money" },
            { key: "disposals", label: t("الاستبعادات", "Disposals"), type: "money" },
            { key: "cost_close", label: t("التكلفة آخر الفترة", "Cost, closing"), type: "money" },
            { key: "accum_open", label: t("المجمع أول الفترة", "Accum., opening"), type: "money", hideOnMobile: true },
            { key: "charge", label: t("إهلاك الفترة", "Charge"), type: "money" },
            { key: "accum_disposals", label: t("مجمع المستبعد", "Accum. on disposals"), type: "money", hideOnMobile: true },
            { key: "accum_close", label: t("المجمع آخر الفترة", "Accum., closing"), type: "money" },
            { key: "nbv_close", label: t("صافي القيمة", "NBV"), type: "money" },
          ]} />
      </Panel>
      <Panel pad={false} title={<>{t("المطابقة مع دفتر الأستاذ في", "Reconciliation to the ledger on")} {fmtDate(to)} {rc.data && <span className={`badge ${rcOk ? "ok" : "bad"}`}>{rcOk ? t("مطابق", "Agrees") : t("يوجد فرق", "Difference")}</span>}</>}>
        <Table rows={rc.data} loading={rc.loading} exportName={t("مطابقة الأصول مع الأستاذ", "Asset reconciliation")}
          empty={{ title: t("لا حسابات أصول", "No asset accounts") }}
          columns={[
            { key: "code", label: t("الحساب", "Account"), caption: true, render: (r) => <span className="mono">{r.code}</span> },
            { key: "name_ar", label: t("الاسم", "Name"), primary: true },
            { key: "kind", label: t("النوع", "Kind"), render: (r) => r.kind === "cost" ? t("تكلفة", "Cost") : t("مجمع إهلاك", "Accumulated") },
            { key: "register", label: t("السجل", "Register"), type: "money" },
            { key: "ledger", label: t("الأستاذ", "Ledger"), type: "money" },
            { key: "difference", label: t("الفرق", "Difference"), type: "money", render: (r) => <span className={Number(r.difference) ? "neg" : ""}><Money v={r.difference} currency={null} /></span> },
          ]} />
        <p className="muted" style={{ padding: "0 12px 12px", fontSize: 13 }}>{t("الفرق يعني قيوداً على حساب الأصل خارج السجل (رسملها أو اربط القيد بأصل) أو أصلاً في السجل بلا قيد.", "A difference means postings to the account outside the register (capitalise them or link the journal to an asset) or an asset in the register without a posting.")}</p>
      </Panel>
    </>
  );
}
