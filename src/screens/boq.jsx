// Bill of quantities on the project page: a collapsible tree (headings with
// their subtotals, search, export), the Excel import into an existing project,
// and the «الإنجاز» tab — progress per item and the next billing from it.
// Rules live in 0038_boq_hierarchy_progress.sql; the tree helpers in lib/boqTree.js.
import { useMemo, useState } from "react";
import { rpc } from "../supabase.js";
import { useApp, useAction, Issues, useIssues, Panel, Money, Modal, EmptyState, go, confirmDialog } from "../ui.jsx";
import { today, fmtDate } from "../lib/format.js";
import { buildTree, visibleRows, defaultExpanded, allGroups, leafOrder, matchesQuery } from "../lib/boqTree.js";
import { boqRowsFromSheet, planBoq, readSheetRows, boqWorkbook, progressFromSheet, progressEntry, toNum } from "../lib/boqImport.js";
import { downloadBuffer, safeName } from "../lib/excel.js";

const PAGE = 300;
const qtyTxt = (v) => (v === null || v === undefined ? "—" : Number(Number(v).toFixed(3)).toLocaleString("en-US", { maximumFractionDigits: 3 }));
const r2 = (n) => Math.round(n * 100) / 100;

/** the BOQ as a tree: expand / collapse, subtotals, search; only the open rows are rendered (in pages of 300) */
export function BoqTab({ project, items, manage, onEdit, onAdd, onVariation, onChange }) {
  const { t } = useApp();
  const tree = useMemo(() => buildTree(items), [items]);
  const [expanded, setExpanded] = useState(() => defaultExpanded(tree, 1));
  const [q, setQ] = useState("");
  const [limit, setLimit] = useState(PAGE);
  const [importing, setImporting] = useState(false);
  const [act, busy] = useAction();
  const rows = useMemo(() => visibleRows(tree, expanded, q), [tree, expanded, q]);
  const hasGroups = tree.order.some((b) => b.is_group);
  const hasRef = tree.order.some((b) => b.bill_ref);
  const hasOpening = tree.order.some((b) => Number(b.opening_billed_qty));
  const hasVo = tree.order.some((b) => b.variation_no);
  const total = tree.order.reduce((n, b) => n + (b.is_group ? 0 : Number(b.amount || 0)), 0);
  const leaves = tree.order.length - allGroups(tree).size;
  const toggle = (id) => { const s = new Set(expanded); if (s.has(id)) s.delete(id); else s.add(id); setExpanded(s); };

  const onExport = () => act(async () => {
    const wb = await boqWorkbook(tree.order, tree.depth, tree.totals, { t, title: `${t("جدول الكميات", "Bill of quantities")} — ${project.code} ${project.name_ar}` });
    downloadBuffer(await wb.xlsx.writeBuffer(), `${safeName(`${t("جدول الكميات", "BOQ")} ${project.code}`)}.xlsx`);
    return true;
  });
  const cols = 5 + (hasRef ? 1 : 0);
  return (
    <Panel pad={false} title={t("جدول الكميات (BOQ)", "Bill of quantities")}
      actions={<span className="row" style={{ gap: 6, flexWrap: "wrap" }}>
        <button className="btn sm ghost" onClick={onExport} disabled={busy || !items.length}>⬇ {t("تصدير Excel", "Export to Excel")}</button>
        {manage && <button className="btn sm" onClick={() => setImporting(true)}>⬆ {t("رفع من Excel", "Import from Excel")}</button>}
        {manage && <button className="btn sm" onClick={onVariation}>{t("+ أمر تغيير", "+ Variation order")}</button>}
        {manage && <button className="btn sm" onClick={() => onAdd()}>{t("+ بند", "+ Item")}</button>}</span>}>
      {!items.length ? <EmptyState empty={{ title: t("لا يوجد جدول كميات بعد", "No bill of quantities yet"),
          hint: t("أضف بنود العقد يدوياً أو ارفع جدول الكميات من Excel (يدعم الأكواد الهرمية مثل 01.01.0001)، لتتمكن من إعداد المستخلصات.",
                  "Add the contract items or import the BOQ from Excel (hierarchical codes such as 01.01.0001 are supported) to prepare billings."),
          action: manage && { label: t("رفع جدول الكميات من Excel", "Import the BOQ from Excel"), onClick: () => setImporting(true) } }} /> : <>
      <div className="tbl-tools has-filters boq-tools">
        <input type="search" className="boq-search" placeholder={t("بحث في البنود: كود، وصف، مرجع…", "Search items: code, description, ref…")}
               value={q} onChange={(e) => { setQ(e.target.value); setLimit(PAGE); }} />
        {hasGroups && !q && <><button className="btn sm ghost" onClick={() => setExpanded(allGroups(tree))}>{t("توسيع الكل", "Expand all")}</button>
          <button className="btn sm ghost" onClick={() => setExpanded(new Set())}>{t("طي الكل", "Collapse all")}</button></>}
        <span className="muted" style={{ fontSize: 12 }}>{q ? t(`${rows.filter((r) => r.hit).length} نتيجة`, `${rows.filter((r) => r.hit).length} found`)
          : t(`${leaves} بند${hasGroups ? ` في ${tree.order.length - leaves} عنوان` : ""}`, `${leaves} items${hasGroups ? ` under ${tree.order.length - leaves} headings` : ""}`)}</span>
      </div>
      <div className="tbl-wrap">
        <table className="tbl boq">
          <thead><tr><th>{t("البند", "Item")}</th>{hasRef && <th>Bill/Ref</th>}<th>{t("الوصف", "Description")}</th><th>{t("الوحدة", "Unit")}</th>
            <th className="n">{t("الكمية", "Qty")}</th><th className="n">{t("سعر الوحدة", "Rate")}</th><th className="n">{t("القيمة", "Amount")}</th>
            {hasOpening && <th className="n">{t("مفوتر قبل النظام", "Billed before")}</th>}{hasVo && <th>{t("أمر التغيير", "Variation")}</th>}</tr></thead>
          <tbody>{rows.slice(0, limit).map(({ item: b, depth, group, open, hit }) => (
            <tr key={b.id} className={`${group ? "boq-group" : ""} ${hit ? "boq-hit" : ""} ${group || manage ? "click" : ""}`}
                onClick={() => (group ? (q ? manage && onEdit(b) : toggle(b.id)) : manage && onEdit(b))}>
              <td className="mono boq-code">{b.wbs_code || b.item_no || ""}</td>
              {hasRef && <td className="mono">{b.bill_ref || ""}</td>}
              <td><div className="boq-desc" style={{ paddingInlineStart: (depth - 1) * 16 }}>
                {group ? <span className="boq-caret" aria-hidden="true">{open ? "▾" : "▸"}</span> : hasGroups && <span className="boq-caret" />}
                <span>{b.description}</span>
                {group && manage && !q && <button className="btn ghost sm boq-edit" title={t("تعديل العنوان", "Edit heading")} onClick={(e) => { e.stopPropagation(); onEdit(b); }}>✎</button>}
              </div></td>
              <td>{group ? "" : b.unit}</td>
              <td className="n">{group ? "" : qtyTxt(b.quantity)}</td>
              <td className="n">{group ? "" : <Money v={b.unit_price} currency={null} />}</td>
              <td className="n">{group ? <b><Money v={tree.totals.get(b.id)} currency={null} /></b> : <Money v={b.amount} currency={null} />}</td>
              {hasOpening && <td className="n">{group || !Number(b.opening_billed_qty) ? "" : qtyTxt(b.opening_billed_qty)}</td>}
              {hasVo && <td>{b.variation_no ? <span className="mono" title={b.variation_ref || ""}>{b.variation_no}</span> : ""}</td>}
            </tr>))}</tbody>
          <tfoot><tr><td colSpan={cols}>{t("الإجمالي", "Total")}</td><td className="n"><Money v={total} currency={null} /></td>
            {hasOpening && <td />}{hasVo && <td />}</tr></tfoot>
        </table>
      </div>
      {rows.length > limit && <div className="panel-body center"><button className="btn sm" onClick={() => setLimit(limit + 1000)}>
        {t(`عرض المزيد (${rows.length - limit} سطر متبقٍ)`, `Show more (${rows.length - limit} rows left)`)}</button></div>}
      </>}
      {importing && <BoqImportDialog project={project} items={items} onClose={() => setImporting(false)} onDone={() => { setImporting(false); onChange(); }} />}
    </Panel>
  );
}

/** Excel → BOQ of an existing project: preview with every problem by row, then all-or-nothing save */
export function BoqImportDialog({ project, items, onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const v = useIssues();
  const [file, setFile] = useState(null);
  const [mode, setMode] = useState(items.length ? "add" : "replace");
  const used = items.some((b) => b.in_billing) || items.some((b) => b.progress_qty !== null && b.progress_qty !== undefined);
  const plan = useMemo(() => (file?.rows ? planBoq(file.rows, { existing: items, mode, t }) : null), [file, items, mode, t]);
  const errors = useMemo(() => [...(file?.errors || []), ...(plan?.errors || [])].sort((a, b) => (a.line ?? 0) - (b.line ?? 0)), [file, plan]);

  async function read(f) {
    v.clear(); setFile(null);
    if (!f) return;
    await act(async () => {
      const { rows } = await readSheetRows(await f.arrayBuffer());
      const r = boqRowsFromSheet(rows, { t });
      setFile({ name: f.name, ...r });
      return true;
    });
  }
  const msg = (e) => (e.line ? t(`سطر ${e.line}: ${e.msg}`, `Row ${e.line}: ${e.msg}`) : e.msg);
  async function commit() {
    const out = [];
    if (!file) out.push(t("اختر ملف جدول الكميات أولاً", "Choose the BOQ file first"));
    else if (!plan?.items.length && !errors.length) out.push(t("الملف لا يحتوي على بنود", "The file has no items"));
    if (mode === "replace" && used) out.push(t("لا يمكن الاستبدال: بنود جدول الكميات مستخدمة في مستخلصات أو عليها إنجاز مسجّل — اختر «إضافة»", "Cannot replace: the BOQ is used in billings or has recorded progress — choose Add"));
    if (errors.length) out.push(...errors.slice(0, 100).map(msg), ...(errors.length > 100 ? [t(`… و${errors.length - 100} مشكلة أخرى`, `… and ${errors.length - 100} more`)] : []));
    if (!v.check(out)) return;
    const s = plan.summary;
    if (!await confirmDialog(mode === "replace"
      ? t(`استبدال جدول الكميات الحالي (${items.length} سطر) بـ ${s.rows} سطر (${s.leaves} بند، ${s.groups} عنوان)؟`, `Replace the current BOQ (${items.length} rows) with ${s.rows} rows?`)
      : t(`إضافة ${s.rows} سطر (${s.leaves} بند، ${s.groups} عنوان) إلى جدول الكميات؟`, `Add ${s.rows} rows to the BOQ?`))) return;
    const res = await act(() => rpc("import_boq", { p_project: project.id, p_items: plan.items, p_mode: mode }),
      t("تم رفع جدول الكميات", "BOQ imported"));
    if (res) onDone();
  }
  const s = plan?.summary;
  const bad = new Set(errors.map((e) => e.line));
  const preview = plan ? [...plan.rows.filter((r) => bad.has(r.line)), ...plan.rows.filter((r) => !bad.has(r.line))].slice(0, 300) : [];
  const template = () => act(async () => {
    const wb = await boqWorkbook([], null, null, { t, examples: true });
    downloadBuffer(await wb.xlsx.writeBuffer(), `${t("قالب جدول الكميات", "BOQ template")}.xlsx`);
    return true;
  });
  return (
    <Modal wide title={t("رفع جدول الكميات من Excel", "Import the BOQ from Excel")} onClose={onClose}
      footer={<><span style={{ flex: 1 }} /><button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button>
        <button className="btn primary" onClick={commit} disabled={busy}>{t("تأكيد الرفع", "Import")}</button></>}>
      <ol className="steps">
        <li>{t("الأعمدة: الكود، Bill/Ref، الوصف، الوحدة، الكمية، سعر الوحدة، الإجمالي (اختياري للتحقق). العناوين بلا كمية ولا سعر، والبند الأعلى يُستنتج من الكود (01.01.0001 تحت 01.01).",
               "Columns: code, Bill/Ref, description, unit, qty, rate, amount (optional, checked). Headings have no qty or rate; the parent comes from the code (01.01.0001 under 01.01).")}
          {" "}<button className="btn sm" onClick={template} disabled={busy}>⬇ {t("تنزيل القالب", "Download template")}</button></li>
        <li>{t("طريقة الرفع:", "Mode:")}{" "}
          <label className="row" style={{ display: "inline-flex", gap: 4 }}><input type="radio" checked={mode === "add"} onChange={() => setMode("add")} />{t("إضافة إلى البنود الحالية", "Add to the current items")}</label>{"  "}
          <label className="row" style={{ display: "inline-flex", gap: 4 }}><input type="radio" checked={mode === "replace"} onChange={() => setMode("replace")} />{t("استبدال جدول الكميات بالكامل", "Replace the whole BOQ")}</label>
          <div className="muted" style={{ fontSize: 12 }}>{t("الاستبدال مسموح فقط قبل أي مستخلص أو إنجاز مسجّل على البنود.", "Replace is only allowed before any billing or recorded progress.")}</div></li>
        <li>{t("ارفع الملف وراجع المعاينة. لا يُحفظ شيء حتى تكون كل الأسطر سليمة.", "Upload the file and review the preview. Nothing is saved until every row is valid.")}
          <div style={{ marginTop: 6 }}><input type="file" accept=".xlsx" onChange={(e) => read(e.target.files?.[0])} /></div></li>
      </ol>
      <Issues issues={v.issues} title={file ? t("الرجاء تصحيح ما يلي في الملف ثم رفعه مرة أخرى:", "Please fix the following in the file and upload it again:") : undefined} />
      {plan?.warnings?.length > 0 && <div className="alert warn"><b>{t("تنبيه (لا يمنع الرفع):", "Note (does not block the import):")}</b>
        <ul>{plan.warnings.slice(0, 20).map((w, i) => <li key={i}>{w.msg}</li>)}</ul></div>}
      {s && <>
        <div className="grid k4" style={{ marginBottom: 12 }}>
          <div className="panel kpi"><div className="l">{t("الأسطر", "Rows")}</div><div className="v">{s.rows.toLocaleString("en")}</div>
            <div className="s">{t(`${s.leaves} بند · ${s.groups} عنوان`, `${s.leaves} items · ${s.groups} headings`)}</div></div>
          <div className="panel kpi"><div className="l">{t("المستويات", "Levels")}</div><div className="v">{s.levels}</div></div>
          <div className="panel kpi"><div className="l">{t("إجمالي البنود", "Items total")}</div><div className="v"><Money v={s.total} /></div></div>
          <div className={`panel kpi ${errors.length ? "bad" : ""}`}><div className="l">{t("أسطر بها أخطاء", "Rows with errors")}</div><div className="v">{bad.size}</div></div>
        </div>
        <div className="tbl-wrap" style={{ maxHeight: 360 }}><table className="tbl boq">
          <thead><tr><th>{t("سطر", "Row")}</th><th>{t("الكود", "Code")}</th><th>Bill/Ref</th><th>{t("الوصف", "Description")}</th><th>{t("الوحدة", "Unit")}</th>
            <th className="n">{t("الكمية", "Qty")}</th><th className="n">{t("السعر", "Rate")}</th><th className="n">{t("القيمة", "Amount")}</th><th>{t("الخطأ", "Error")}</th></tr></thead>
          <tbody>{preview.map((r) => <tr key={r.line} className={`${r.errors.length || bad.has(r.line) ? "invalid" : ""} ${r.is_group ? "boq-group" : ""}`}>
            <td className="mono">{r.line}</td><td className="mono">{r.code || r.item_no || ""}</td><td>{r.bill_ref || ""}</td>
            <td><div className="boq-desc" style={{ paddingInlineStart: (r.level - 1) * 14 }}>{r.description}</div></td><td>{r.unit || ""}</td>
            <td className="n">{r.is_group ? "" : qtyTxt(r.quantity)}</td><td className="n">{r.is_group || r.unit_price === null ? "" : <Money v={r.unit_price} currency={null} />}</td>
            <td className="n">{r.is_group ? <b><Money v={r.total} currency={null} /></b> : <Money v={r.total} currency={null} />}</td>
            <td className="bad-text">{[...r.errors, ...(file.errors || []).filter((e) => e.line === r.line).map((e) => e.msg)].join(" · ")}</td></tr>)}</tbody>
        </table></div>
        {plan.rows.length > preview.length && <div className="muted" style={{ fontSize: 12, marginTop: 4 }}>{t(`المعاينة تعرض أول ${preview.length} سطر من ${plan.rows.length}`, `Showing ${preview.length} of ${plan.rows.length} rows`)}</div>}
      </>}
    </Modal>
  );
}

/** the next draft billing from recorded progress (used by the progress tab and the billings tab) */
export function useBillFromProgress({ project, unbilled, hasDraft, pending = 0, asOf, act, iss }) {
  const { t } = useApp();
  return async function billFromProgress() {
    const to = asOf || today();
    const errs = [];
    if (pending) errs.push(t("احفظ الإنجاز المدخل أولاً، ثم أعدّ المستخلص", "Save the progress you entered first"));
    if (hasDraft) errs.push(t("توجد مسودة مستخلص لهذا المشروع — أكملها أو احذفها أولاً", "A draft billing exists for this project — finish or delete it first"));
    if (!(unbilled > 0)) errs.push(t("الإنجاز المسجّل لا يتجاوز الكميات المفوترة — سجّل الإنجاز في تبويب «الإنجاز» أولاً", "Recorded progress is not ahead of the billed quantities — record progress in the Progress tab first"));
    if (!iss.check(errs)) return;
    if (!await confirmDialog(t(`إعداد مستخلص من الإنجاز المسجّل حتى ${fmtDate(to)}؟\nكمية الفترة لكل بند = آخر إنجاز − المفوتر سابقاً (بحد أقصى كمية العقد). يُنشأ كمسودة تراجعها ثم ترفعها للاعتماد أو تنشئ الفاتورة.`,
      "Prepare a billing from recorded progress? This period = latest progress − billed (capped at the contract quantity). It is created as a draft."))) return;
    const id = await act(() => rpc("prepare_billing_from_progress", { p_project: project.id, p_period_to: to }), t("تم إنشاء مسودة المستخلص من الإنجاز", "Draft billing created from progress"));
    if (id) go(`/projects/${project.id}/billing/${id}`);
  };
}

/** value of recorded progress not yet billed */
export function unbilledValue(items) {
  let n = 0;
  for (const b of items || []) if (!b.is_group) n += r2(Math.max(Math.min(Number(b.progress_qty ?? 0), Number(b.quantity)) - Number(b.billed_qty ?? 0), 0) * Number(b.unit_price));
  return r2(n);
}

/** «الإنجاز»: progress per item (cumulative quantity or %), bulk entry and Excel, and the next billing from it */
export function ProgressTab({ project, items, manage, hasDraft, onChange }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const tree = useMemo(() => buildTree(items), [items]);
  const leaves = useMemo(() => leafOrder(tree), [tree]);
  const [asOf, setAsOf] = useState(today());
  const [mode, setMode] = useState("qty");
  const [inputs, setInputs] = useState({});
  const [q, setQ] = useState("");
  const [onlyOpen, setOnlyOpen] = useState(false);
  const [limit, setLimit] = useState(PAGE);
  const pending = Object.keys(inputs).length;

  const figures = useMemo(() => {
    let done = 0, billed = 0, unbilled = 0;
    for (const b of leaves) {
      const rate = Number(b.unit_price), p = Math.min(Number(b.progress_qty ?? 0), Number(b.quantity)), bq = Number(b.billed_qty ?? 0);
      done += r2(p * rate); billed += r2(bq * rate); unbilled += r2(Math.max(p - bq, 0) * rate);
    }
    return { done, billed, unbilled };
  }, [leaves]);
  const shown = useMemo(() => leaves.filter((b) => matchesQuery(b, q) && (!onlyOpen || Number(b.progress_qty ?? 0) < Number(b.quantity))), [leaves, q, onlyOpen]);
  const setInput = (id, patch) => {
    const next = { ...inputs, [id]: { ...(inputs[id] || {}), kind: mode, ...patch } };
    if (next[id].v === "" && !next[id].note) delete next[id];
    setInputs(next);
  };
  function entries() {
    const out = []; const errs = [];
    for (const [id, x] of Object.entries(inputs)) {
      const b = tree.byId.get(id); if (!b || x.v === undefined || x.v === "") continue;
      const n = toNum(x.v);
      const e = progressEntry(b, x.kind === "qty" ? n : null, x.kind === "pct" ? n : null, t);
      if (e.error) errs.push({ key: id, msg: e.error }); else out.push({ ...e.entry, note: x.note || undefined });
    }
    return { out, errs };
  }
  async function save() {
    const { out, errs } = entries();
    if (!asOf) errs.unshift(t("اختر تاريخ الإنجاز", "Choose the progress date"));
    else if (asOf > today()) errs.unshift(t("تاريخ الإنجاز لا يكون في المستقبل", "The progress date cannot be in the future"));
    if (!out.length && !errs.length) errs.push(t("أدخل الكمية التراكمية أو النسبة لبند واحد على الأقل", "Enter the cumulative quantity or % for at least one item"));
    if (!iss.check(errs)) return;
    const n = await act(() => rpc("record_boq_progress", { p_project: project.id, p_as_of: asOf, p_items: out }),
      t(`تم حفظ الإنجاز حتى ${fmtDate(asOf)}`, "Progress saved"));
    if (n) { setInputs({}); onChange(); }
  }
  const billFromProgress = useBillFromProgress({ project, unbilled: figures.unbilled, hasDraft, pending, asOf, act, iss });
  const sheet = () => act(async () => {
    const ExcelJS = (await import("exceljs")).default;
    const wb = new ExcelJS.Workbook();
    const ws = wb.addWorksheet(t("الإنجاز", "Progress"), { views: [{ rightToLeft: true, state: "frozen", ySplit: 1 }] });
    const heads = [["id", 8], [t("الكود", "Code"), 18], [t("الوصف", "Description"), 50], [t("الوحدة", "Unit"), 9], [t("كمية العقد", "Contract qty"), 13],
      [t("المفوتر", "Billed"), 12], [t("آخر إنجاز", "Last progress"), 13], [t("الكمية التراكمية الجديدة", "New cumulative qty"), 18],
      [t("نسبة الإنجاز % الجديدة", "New % complete"), 16], [t("ملاحظة", "Note"), 30]];
    heads.forEach(([h, w], j) => { const c = ws.getCell(1, j + 1); c.value = h; c.font = { bold: true, color: { argb: "FFFFFFFF" } };
      c.fill = { type: "pattern", pattern: "solid", fgColor: { argb: j >= 7 ? "FF8A6A1F" : "FF111111" } }; ws.getColumn(j + 1).width = w; });
    ws.getColumn(1).hidden = true;
    leaves.forEach((b, i) => {
      ws.getRow(i + 2).values = [b.id, b.wbs_code || b.item_no || null, b.description, b.unit || null, Number(b.quantity), Number(b.billed_qty ?? 0),
        b.progress_qty === null || b.progress_qty === undefined ? null : Number(b.progress_qty)];
    });
    downloadBuffer(await wb.xlsx.writeBuffer(), `${safeName(`${t("الإنجاز", "Progress")} ${project.code}`)}.xlsx`);
    return true;
  });
  async function upload(f) {
    iss.clear();
    if (!f) return;
    await act(async () => {
      const { rows } = await readSheetRows(await f.arrayBuffer(), { progress: true });
      const r = progressFromSheet(rows, leaves, { t });
      if (r.errors.length) { iss.check(r.errors.map((e) => (e.line ? { key: null, msg: e.msg } : e.msg))); return true; }
      const next = { ...inputs };
      for (const e of r.entries) next[e.boq_item_id] = { kind: e.cumulative_qty !== undefined ? "qty" : "pct", v: String(e.cumulative_qty ?? e.pct), note: e.note };
      setInputs(next);
      iss.check([]);
      return true;
    }, t("تمت قراءة الملف — راجع الكميات ثم «حفظ الإنجاز»", "File read — review, then save the progress"));
  }

  if (!leaves.length) return <Panel><EmptyState empty={{ title: t("لا توجد بنود لتسجيل الإنجاز", "No items to record progress on"), hint: t("أضف جدول الكميات أولاً.", "Add the BOQ first.") }} /></Panel>;
  return (
    <Panel pad={false} title={t("الإنجاز (نسبة الإنجاز لكل بند)", "Progress per item")}
      actions={<span className="row" style={{ gap: 6, flexWrap: "wrap" }}>
        <button className="btn sm ghost" onClick={sheet} disabled={busy}>⬇ {t("نموذج Excel", "Excel sheet")}</button>
        {manage && <label className="btn sm">⬆ {t("رفع من Excel", "Upload Excel")}<input type="file" accept=".xlsx" hidden onChange={(e) => { upload(e.target.files?.[0]); e.target.value = ""; }} /></label>}
        {manage && <button className="btn sm" onClick={save} disabled={busy}>{t("حفظ الإنجاز", "Save progress")}{pending ? ` (${pending})` : ""}</button>}
        {manage && <button className="btn sm primary" onClick={billFromProgress} disabled={busy}>{t("إعداد مستخلص من الإنجاز", "Billing from progress")}</button>}</span>}>
      <div className="grid k4" style={{ padding: 12, paddingBottom: 0 }}>
        <div className="panel kpi"><div className="l">{t("الأعمال المنجزة", "Work done")}</div><div className="v"><Money v={figures.done} /></div></div>
        <div className="panel kpi"><div className="l">{t("المفوتر", "Billed")}</div><div className="v"><Money v={figures.billed} /></div></div>
        <div className="panel kpi"><div className="l">{t("منجز غير مفوتر", "Done, not billed")}</div><div className="v"><Money v={figures.unbilled} /></div></div>
        <div className="panel kpi"><div className="l">{t("الإدخال", "Entry")}</div>
          <div className="row" style={{ gap: 6, flexWrap: "wrap" }}>
            <input type="date" value={asOf} max={today()} onChange={(e) => setAsOf(e.target.value)} aria-label={t("تاريخ الإنجاز", "Progress date")} />
            <select value={mode} onChange={(e) => setMode(e.target.value)} aria-label={t("طريقة الإدخال", "Entry mode")}>
              <option value="qty">{t("كمية تراكمية", "Cumulative qty")}</option><option value="pct">{t("نسبة إنجاز %", "% complete")}</option></select></div></div>
      </div>
      <Issues issues={iss.issues} />
      <div className="tbl-tools has-filters boq-tools">
        <input type="search" className="boq-search" placeholder={t("بحث في البنود…", "Search items…")} value={q} onChange={(e) => { setQ(e.target.value); setLimit(PAGE); }} />
        <label className="row" style={{ gap: 4, fontSize: 12 }}><input type="checkbox" checked={onlyOpen} onChange={(e) => setOnlyOpen(e.target.checked)} />{t("غير المكتملة فقط", "Unfinished only")}</label>
        <span className="muted" style={{ fontSize: 12 }}>{t(`${shown.length} بند`, `${shown.length} items`)}</span>
      </div>
      <div className="tbl-wrap"><table className="tbl edit boq">
        <thead><tr><th>{t("البند", "Item")}</th><th>{t("الوصف", "Description")}</th><th>{t("الوحدة", "Unit")}</th><th className="n">{t("كمية العقد", "Contract")}</th>
          <th className="n">{t("المفوتر", "Billed")}</th><th className="n">{t("آخر إنجاز", "Last progress")}</th>
          {manage && <th className="n">{mode === "qty" ? t("الكمية التراكمية الجديدة", "New cumulative qty") : t("النسبة % الجديدة", "New %")}</th>}
          <th className="n">{t("منجز غير مفوتر", "Unbilled")}</th></tr></thead>
        <tbody>{shown.slice(0, limit).map((b) => {
          const x = inputs[b.id]; const p = b.progress_qty;
          const unb = r2(Math.max(Math.min(Number(p ?? 0), Number(b.quantity)) - Number(b.billed_qty ?? 0), 0) * Number(b.unit_price));
          return <tr key={b.id} className={iss.has(b.id) ? "invalid" : ""}>
            <td className="mono">{b.wbs_code || b.item_no || ""}</td><td>{b.description}</td><td>{b.unit}</td>
            <td className="n">{qtyTxt(b.quantity)}</td><td className="n">{qtyTxt(b.billed_qty)}</td>
            <td className="n">{p === null || p === undefined ? <span className="muted">—</span>
              : <span title={fmtDate(b.progress_as_of)}>{qtyTxt(p)} <span className="muted">· {Math.round(Number(b.progress_pct ?? 0))}%</span></span>}</td>
            {manage && <td className="n"><span className="row" style={{ gap: 4, justifyContent: "flex-end" }}>
              <input className="num" type="number" step="any" min={0} style={{ width: 110 }} value={x?.v ?? ""}
                     placeholder={mode === "pct" ? "%" : b.unit || ""} onChange={(e) => setInput(b.id, { v: e.target.value, kind: mode })} />
              {x && x.kind !== mode && <span className="muted">{x.kind === "pct" ? "%" : b.unit}</span>}</span></td>}
            <td className="n">{unb ? <Money v={unb} currency={null} /> : <span className="muted">—</span>}</td></tr>;
        })}</tbody>
      </table></div>
      {shown.length > limit && <div className="panel-body center"><button className="btn sm" onClick={() => setLimit(limit + 1000)}>
        {t(`عرض المزيد (${shown.length - limit} بند متبقٍ)`, `Show more (${shown.length - limit} left)`)}</button></div>}
    </Panel>
  );
}
