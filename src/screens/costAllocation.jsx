// Payroll cost allocation: an employee's split over projects (employee page),
// the bulk employees × projects screen with Excel round trip, and the split of
// a payroll run (preview / posted snapshot / re-distribution).
import { useMemo, useRef, useState } from "react";
import { supabase, rpc, run } from "../supabase.js";
import { useApp, useData, useAction, Issues, useIssues, PageHead, Panel, Money, Select, confirmDialog, Loading } from "../ui.jsx";
import * as L from "../lookups.js";
import { today, fmtDate } from "../lib/format.js";
import { allocationIssues, remainderOn, totalOn, activeOn, monthStart } from "../lib/costAllocation.js";

let seq = 0;
const newKey = () => `n${++seq}`;
const pctText = (n) => `${Math.round(Number(n || 0) * 100) / 100}%`;

/* ── one employee (shown under the employee form) ──────────────────────── */
export function EmployeeAllocations({ employeeId }) {
  const { t, can } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [rows, setRows] = useState(null);
  const manage = can("payroll.manage");
  const d = useData(async () => {
    const [list, projects] = await Promise.all([
      run(supabase.from("employee_project_allocations").select("*").eq("employee_id", employeeId).order("valid_from").order("pct", { ascending: false })),
      L.projects()]);
    setRows(list.map((r) => ({ ...r, key: r.id, orig_project_id: r.project_id })));
    return { projects };
  }, [employeeId]);
  if (!can("payroll.view")) return null;
  if (!d.data || !rows) return <Loading />;
  const projects = d.data.projects;
  const day = today();
  const total = totalOn(rows, day);
  const rest = remainderOn(rows, day);
  const set = (key, k, v) => setRows(rows.map((r) => (r.key === key ? { ...r, [k]: v } : r)));
  const options = (r) => projects.filter((p) => p.status === "active" || p.id === r.project_id)
    .map((p) => ({ id: p.id, label: p.status === "active" ? p.label : `${p.label} (${t("غير نشط", "inactive")})` }));

  async function save() {
    if (!iss.check(allocationIssues(rows, projects, t))) return;
    const payload = rows.map((r) => ({ id: r.id || null, project_id: r.project_id, pct: Number(r.pct), valid_from: r.valid_from, valid_to: r.valid_to || null, note: r.note || null }));
    if (await act(async () => { await rpc("set_employee_allocations", { p_employee: employeeId, p_rows: payload }); return true; },
      t("تم حفظ توزيع التكلفة\nيُطبَّق عند ترحيل المسيّرات القادمة، ويمكن إعادة توزيع المسيّرات المرحّلة من صفحة المسيّر.", "Cost allocation saved"))) d.reload();
  }

  return (
    <div style={{ marginTop: 16 }}>
      <h3 style={{ margin: "0 0 4px" }}>{t("توزيع تكلفة الراتب على المشاريع", "Salary cost by project")}</h3>
      <p className="muted" style={{ fontSize: 12, margin: "0 0 8px" }}>{t("بدون توزيع يُحمَّل الراتب كاملاً على «المشروع» أعلاه، أو على المصروفات العامة إن لم يُحدَّد مشروع.",
        "Without a split the whole salary goes to the project above, or to general expense when there is none.")}</p>
      <Issues issues={iss.issues} />
      <div className="tbl-wrap"><table className={`tbl ${manage ? "edit" : ""}`}>
        <thead><tr><th>{t("المشروع", "Project")}</th><th className="n">%</th><th>{t("من", "From")}</th><th>{t("إلى", "To")}</th><th>{t("ملاحظة", "Note")}</th>{manage && <th />}</tr></thead>
        <tbody>{rows.map((r) => (
          <tr key={r.key} className={iss.has(r.key) ? "invalid" : ""}>
            <td style={{ minWidth: 200 }}>{manage ? <Select value={r.project_id} onChange={(v) => set(r.key, "project_id", v)} options={options(r)} />
              : projects.find((p) => p.id === r.project_id)?.label}</td>
            <td className="n">{manage ? <input className="num" type="number" step="0.01" min="0" max="100" style={{ width: 80 }} value={r.pct ?? ""} onChange={(e) => set(r.key, "pct", e.target.value)} /> : pctText(r.pct)}</td>
            <td>{manage ? <input type="date" value={r.valid_from || ""} onChange={(e) => set(r.key, "valid_from", e.target.value)} /> : r.valid_from}</td>
            <td>{manage ? <input type="date" value={r.valid_to || ""} onChange={(e) => set(r.key, "valid_to", e.target.value || null)} /> : r.valid_to || "—"}</td>
            <td>{manage ? <input value={r.note || ""} onChange={(e) => set(r.key, "note", e.target.value)} /> : r.note}</td>
            {manage && <td><button type="button" className="btn ghost sm" title={t("حذف السطر", "Remove")} onClick={() => setRows(rows.filter((x) => x.key !== r.key))}>✕</button></td>}
          </tr>))}
          {!rows.length && <tr><td colSpan={6} className="muted">{t("لا يوجد توزيع", "No split")}</td></tr>}
        </tbody>
      </table></div>
      <div className="row" style={{ gap: 12, marginTop: 8, flexWrap: "wrap", alignItems: "center" }}>
        <span>{t("الإجمالي اليوم", "Total today")}: <b className={total > 100 ? "neg" : ""}>{pctText(total)}</b></span>
        {rest !== null && rest > 0 && <span className="muted">{t(`يُحمَّل على المصروفات العامة: ${pctText(rest)}`, `Charged to general expense: ${pctText(rest)}`)}</span>}
        <span style={{ flex: 1 }} />
        {manage && <>
          <button type="button" className="btn sm" onClick={() => setRows([...rows, { key: newKey(), project_id: null, pct: rest ?? 100, valid_from: monthStart(day), valid_to: null }])}>{t("+ مشروع", "+ Project")}</button>
          <button type="button" className="btn sm primary" onClick={save} disabled={busy}>{t("حفظ التوزيع", "Save split")}</button></>}
      </div>
    </div>
  );
}

/* ── bulk: employees × projects ─────────────────────────────────────── */
export function PayrollAllocations() {
  const { t, can } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [from, setFrom] = useState(monthStart(today()));
  const [q, setQ] = useState("");
  const [edits, setEdits] = useState({});        // employee id → { project id → pct }
  const fileRef = useRef(null);
  const manage = can("payroll.manage");
  const d = useData(async () => {
    const [employees, projects, allocs, defaults] = await Promise.all([
      L.employees(), L.projects(), run(supabase.from("employee_project_allocations").select("*")),
      run(supabase.from("employees").select("id, project_id")).catch(() => [])]);
    return { employees: employees.filter((e) => e.status !== "terminated"), projects, allocs, defaults: Object.fromEntries(defaults.map((e) => [e.id, e.project_id])) };
  }, []);

  const model = useMemo(() => {
    if (!d.data) return null;
    const { employees, projects, allocs } = d.data;
    const current = {};                           // employee → { project → pct } active on the date
    for (const a of activeOn(allocs, from)) (current[a.employee_id] ||= {})[a.project_id] = Number(a.pct);
    const used = new Set(Object.values(current).flatMap((m) => Object.keys(m)));
    const cols = projects.filter((p) => p.status === "active" || used.has(p.id));
    return { employees, projects, cols, current };
  }, [d.data, from]);
  if (!model) return <Loading />;
  const { employees, projects, cols, current } = model;

  const cell = (eid, pid) => edits[eid]?.[pid] ?? current[eid]?.[pid] ?? "";
  const rowOf = (eid) => Object.fromEntries(cols.map((p) => [p.id, cell(eid, p.id)]).filter(([, v]) => v !== "" && Number(v) !== 0));
  const sum = (eid) => Object.values(rowOf(eid)).reduce((n, v) => n + Number(v || 0), 0);
  const changed = (eid) => edits[eid] && JSON.stringify(Object.entries(rowOf(eid)).map(([k, v]) => [k, Number(v)]).sort())
    !== JSON.stringify(Object.entries(current[eid] || {}).map(([k, v]) => [k, Number(v)]).sort());
  const setCell = (eid, pid, v) => setEdits({ ...edits, [eid]: { ...edits[eid], [pid]: v } });
  const name = (e) => `${e.code} — ${e.first_name_ar} ${e.last_name_ar}`;
  const shown = employees.filter((e) => !q.trim() || name(e).toLowerCase().includes(q.trim().toLowerCase()));
  const dirty = employees.filter((e) => changed(e.id));
  const fallback = (e) => projects.find((p) => p.id === d.data.defaults[e.id])?.label;

  function problems() {
    const out = [];
    for (const e of dirty) {
      const row = rowOf(e.id);
      for (const [pid, v] of Object.entries(row)) {
        const n = Number(v), p = projects.find((x) => x.id === pid);
        if (!Number.isFinite(n) || n < 0 || n > 100) out.push({ key: e.id, msg: t(`${name(e)}: النسبة على «${p?.label}» بين 0 و100`, `${name(e)}: the share on "${p?.label}" is between 0 and 100`) });
        else if (n > 0 && p?.status !== "active") out.push({ key: e.id, msg: t(`${name(e)}: المشروع «${p?.label}» غير نشط — اجعل نسبته صفراً`, `${name(e)}: project "${p?.label}" is not active — set its share to zero`) });
      }
      if (sum(e.id) > 100.0001) out.push({ key: e.id, msg: t(`${name(e)}: مجموع النسب ${Math.round(sum(e.id) * 100) / 100}% — لا يتجاوز 100%`, `${name(e)}: the shares add up to more than 100%`) });
    }
    return out;
  }
  async function save() {
    if (!dirty.length) { iss.check([t("لا توجد تغييرات للحفظ", "Nothing changed")]); return; }
    if (!iss.check(problems())) return;
    if (!await confirmDialog(t(`حفظ توزيع ${dirty.length} موظف ابتداءً من ${from}؟\nالتوزيع السابق ينتهي في اليوم السابق، ويُحفظ كل شيء دفعة واحدة.`, `Save the split of ${dirty.length} employee(s) from ${from}?`))) return;
    const rows = dirty.map((e) => ({ employee_id: e.id, allocations: Object.entries(rowOf(e.id)).map(([project_id, pct]) => ({ project_id, pct: Number(pct) })) }));
    if (await act(async () => { await rpc("save_cost_allocations", { p_from: from, p_rows: rows }); return true; },
      t("تم حفظ التوزيع\nيُطبَّق على المسيّرات التي تنتهي من هذا التاريخ فصاعداً عند ترحيلها، وعلى المرحّلة عند «إعادة التوزيع».", "Allocation saved"))) { setEdits({}); d.reload(); }
  }

  // Excel: one row per employee, one column per project (%), read back by the hidden key row
  const fields = [{ key: "code", label: t("رقم الموظف", "Employee no."), required: true, ltr: true },
    { key: "name", label: t("الاسم", "Name") },
    ...cols.map((p) => ({ key: p.id, label: p.label, type: "number" }))];
  async function exportExcel() {
    const { buildTemplate, downloadBuffer, safeName } = await import("../lib/excel.js");
    await act(async () => {
      const wb = await buildTemplate({ entity: "cost_allocations", fields, t, rtl: document.documentElement.dir !== "ltr",
        rows: employees.map((e) => ({ code: e.code, name: `${e.first_name_ar} ${e.last_name_ar}`, ...rowOf(e.id) })) });
      downloadBuffer(await wb.xlsx.writeBuffer(), `${safeName(t("توزيع الرواتب على المشاريع", "Payroll cost allocation"))} ${from}.xlsx`);
      return true;
    });
  }
  async function importExcel(file) {
    iss.clear();
    if (!file) return;
    const { readWorkbook, convertRow } = await import("../lib/excel.js");
    await act(async () => {
      const wb = await readWorkbook(file, fields);
      const out = []; const next = {};
      if (wb.entity && wb.entity !== "cost_allocations") out.push(t("هذا الملف لقسم آخر — صدّر ملف هذه الشاشة وعدّل عليه.", "This file is for another screen — export this screen's file and edit it."));
      else if (!wb.rows.length) out.push(t("الملف لا يحتوي على بيانات تحت صف العناوين.", "The file has no data under the header row."));
      for (const { line, cells } of wb.rows) {
        const { record, errors } = convertRow(cells, fields.filter((f) => f.key !== "name"), {}, t);
        errors.forEach((m) => out.push(t(`سطر ${line}: ${m}`, `Row ${line}: ${m}`)));
        const e = employees.find((x) => String(x.code).trim().toLowerCase() === String(record.code || "").trim().toLowerCase());
        if (!e) { out.push(t(`سطر ${line}: الموظف «${record.code || ""}» غير موجود`, `Row ${line}: employee "${record.code || ""}" not found`)); continue; }
        const row = Object.fromEntries(cols.map((p) => [p.id, record[p.id] ?? 0]));
        const s = Object.values(row).reduce((n, v) => n + Number(v || 0), 0);
        if (s > 100.0001) out.push(t(`سطر ${line} (${name(e)}): مجموع النسب ${Math.round(s * 100) / 100}% — لا يتجاوز 100%`, `Row ${line} (${name(e)}): the shares add up to more than 100%`));
        if (Object.values(row).some((v) => Number(v) < 0 || Number(v) > 100)) out.push(t(`سطر ${line} (${name(e)}): النسبة بين 0 و100`, `Row ${line} (${name(e)}): shares are between 0 and 100`));
        next[e.id] = row;
      }
      if (fileRef.current) fileRef.current.value = "";
      if (!iss.check(out)) return false;
      setEdits({ ...edits, ...next });
      return true;
    }, t("تمت قراءة الملف — راجع النسب ثم اضغط «حفظ التوزيع» (لن يُحفظ شيء قبل ذلك)", "File read — review the shares, then Save"));
  }

  return (
    <>
      <PageHead title={t("توزيع الرواتب على المشاريع", "Payroll cost allocation")}
        sub={t("نسبة كل موظف على كل مشروع؛ الباقي يُحمَّل على المصروفات العامة. الموظف بلا توزيع يُحمَّل على مشروعه الافتراضي.", "Each employee's share per project; the rest is general expense. Without a split the employee's default project gets 100%.")}>
        <label className="row" style={{ gap: 6 }}>{t("يسري من", "Effective from")}<input type="date" value={from} onChange={(e) => { setFrom(e.target.value || monthStart(today())); setEdits({}); }} /></label>
        <input style={{ width: 180 }} placeholder={t("بحث…", "Search…")} value={q} onChange={(e) => setQ(e.target.value)} />
        <button className="btn" onClick={exportExcel} disabled={busy}>⬇ {t("تصدير Excel", "Export Excel")}</button>
        {manage && <label className="btn">⬆ {t("استيراد Excel", "Import Excel")}<input ref={fileRef} type="file" hidden accept=".xlsx,application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" onChange={(e) => importExcel(e.target.files?.[0])} /></label>}
        {manage && <button className="btn primary" onClick={save} disabled={busy}>{t("حفظ التوزيع", "Save")}{dirty.length > 0 && ` (${dirty.length})`}</button>}
      </PageHead>
      <Issues issues={iss.issues} />
      <Panel pad={false}>
        <div className="tbl-wrap"><table className={`tbl ${manage ? "edit" : ""}`}>
          <thead><tr><th>{t("الموظف", "Employee")}</th>{cols.map((p) => <th key={p.id} className="n" style={{ minWidth: 90 }}>{p.label}{p.status !== "active" && <div className="muted" style={{ fontSize: 11 }}>{t("غير نشط", "inactive")}</div>}</th>)}
            <th className="n">{t("الإجمالي", "Total")}</th><th className="n">{t("مصروفات عامة", "General")}</th></tr></thead>
          <tbody>{shown.map((e) => {
            const s = sum(e.id), has = Object.keys(rowOf(e.id)).length > 0;
            return (
              <tr key={e.id} className={iss.has(e.id) ? "invalid" : changed(e.id) ? "changed" : ""}>
                <td>{name(e)}{!has && <div className="muted" style={{ fontSize: 11 }}>{fallback(e) ? t(`بلا توزيع — 100% على ${fallback(e)}`, `No split — 100% to ${fallback(e)}`) : t("بلا توزيع", "No split")}</div>}</td>
                {cols.map((p) => <td key={p.id} className="n">{manage
                  ? <input className="num" type="number" step="0.01" min="0" max="100" style={{ width: 70 }} value={cell(e.id, p.id)} onChange={(ev) => setCell(e.id, p.id, ev.target.value)} />
                  : (cell(e.id, p.id) !== "" ? pctText(cell(e.id, p.id)) : "")}</td>)}
                <td className={`n ${s > 100.0001 ? "neg" : ""}`}>{has ? pctText(s) : "—"}</td>
                <td className="n muted">{has ? pctText(Math.max(0, 100 - s)) : "—"}</td>
              </tr>);
          })}</tbody>
        </table></div>
      </Panel>
    </>
  );
}

/* ── a payroll run: split per project, re-distribution ─────────────── */
export function RunAllocation({ run: r, onChange }) {
  const { t, can, notify } = useApp();
  const [act, busy] = useAction();
  const d = useData(async () => ({
    rows: await rpc("payroll_run_allocation", { p_run: r.id }),
    snaps: r.status === "posted" ? await run(supabase.from("payroll_allocation_snapshots").select("*").eq("run_id", r.id).order("version")) : [],
    basis: await rpc("payroll_run_basis", { p_run: r.id }).catch(() => []),     // 0046: timesheet hours / % table / default project
    detail: await rpc("payroll_run_allocation_detail", { p_run: r.id }).catch(() => []),   // 0057: the formula per employee
  }), [r.id, r.status]);
  const [formulaOpen, setShowFormula] = useState(null);     // null: open for small runs (≤ 50 rows)
  if (!d.data) return <Loading />;
  const rows = d.data.rows || [];
  const source = rows[0]?.source;
  const total = (k) => rows.reduce((n, x) => n + Number(x[k] || 0), 0);
  const adjustments = d.data.snaps.filter((s) => s.kind === "redistribution");
  const showFormula = formulaOpen ?? (d.data.detail || []).length <= 50;

  async function redistribute() {
    if (!await confirmDialog(t("إعادة توزيع تكلفة هذا المسيّر على المشاريع حسب جدول التوزيع الحالي؟\nيُرحَّل قيد تسوية واحد بالفرق بين المرحّل والتوزيع الجديد، ولا تتغير مبالغ الرواتب.",
      "Redistribute this run's cost with the current allocation table? One adjusting journal posts the difference; pay amounts do not change."))) return;
    const je = await act(() => rpc("redistribute_payroll_run", { p_run: r.id }));
    if (je === undefined) return;
    if (je) { notify(t("تمت إعادة التوزيع\nرُحّل قيد التسوية — افتحه من «قيود إعادة التوزيع».", "Redistributed — adjusting journal posted"), "ok"); onChange?.(); d.reload(); }
    else notify(t("لا يوجد فرق — التوزيع المرحّل يطابق جدول التوزيع الحالي، فلم يُرحَّل أي قيد.", "No difference — nothing was posted"), "ok");
  }

  return (
    <Panel title={t("التوزيع على المشاريع", "Split by project")} pad={false}
      actions={r.status === "posted" && can("payroll.approve") && <button className="btn sm" onClick={redistribute} disabled={busy}>{t("إعادة التوزيع", "Redistribute")}</button>}>
      <div className="muted" style={{ padding: "8px 12px", fontSize: 12 }}>
        {source === "preview" ? t("معاينة حسب جدول التوزيع الساري في نهاية الشهر — تُعتمد عند الترحيل.", "Preview with the split valid at the period end — fixed when posted.")
          : source === "legacy" ? t("رُحّل قبل تفعيل التوزيع: كل موظف على مشروعه الافتراضي. استخدم «إعادة التوزيع» لتطبيق الجدول الحالي.", "Posted before allocations: each employee on their default project. Use Redistribute to apply the current table.")
          : t("كما رُحّل (لقطة محفوظة مع القيد).", "As posted (snapshot kept with the journal).")}
        {(d.data.basis || []).some((b) => b.basis === "timesheet") && <> {t(`· ${d.data.basis.find((b) => b.basis === "timesheet").employees} موظف موزّعون حسب ساعات جداول الساعات المعتمدة`,
          `· ${d.data.basis.find((b) => b.basis === "timesheet").employees} employee(s) split by approved timesheet hours`)}</>}
      </div>
      <div className="tbl-wrap"><table className="tbl">
        <thead><tr><th>{t("المشروع", "Project")}</th><th className="n">{t("الموظفون", "Employees")}</th><th className="n">{t("الرواتب", "Salaries")}</th>
          <th className="n">{t("تأمينات المنشأة", "Employer GOSI")}</th><th className="n">{t("الإجمالي", "Total")}</th></tr></thead>
        <tbody>{rows.map((x) => (
          <tr key={`${x.project_id}-${x.account_key}`}>
            <td>{x.project_id ? [x.project_code, x.project_name].filter(Boolean).join(" — ") : t("مصروفات عامة (غير موزّعة)", "General expense (unallocated)")}
              {x.project_id && x.account_key === "salaries_expense" && <span className="muted" style={{ fontSize: 11 }}> · {t("رواتب عامة", "general salaries")}</span>}</td>
            <td className="n">{x.employees}</td><td className="n"><Money v={x.amount} currency={null} /></td>
            <td className="n"><Money v={x.gosi_amount} currency={null} /></td><td className="n"><Money v={Number(x.amount) + Number(x.gosi_amount)} currency={null} /></td>
          </tr>))}</tbody>
        <tfoot><tr><td colSpan={2}>{t("الإجمالي", "Total")}</td><td className="n"><Money v={total("amount")} currency={null} /></td>
          <td className="n"><Money v={total("gosi_amount")} currency={null} /></td><td className="n"><Money v={total("amount") + total("gosi_amount")} currency={null} /></td></tr></tfoot>
      </table></div>
      <div style={{ padding: "8px 12px" }}>
        <button className="btn sm ghost" onClick={() => setShowFormula(!showFormula)} data-testid="alloc-formula-toggle">
          {showFormula ? t("إخفاء طريقة الحساب", "Hide the formula") : t("طريقة الحساب لكل موظف", "How each employee is split")}</button>
      </div>
      {showFormula && <AllocationFormula rows={d.data.detail || []} />}
      {adjustments.length > 0 && <div style={{ padding: "8px 12px" }}>
        {t("قيود إعادة التوزيع", "Redistribution journals")}:{" "}
        {adjustments.map((s) => <a key={s.id} className="btn sm" style={{ marginInlineEnd: 6 }} href={`#/accounting/journals/${s.journal_entry_id}`}>
          {t(`النسخة ${s.version}`, `Version ${s.version}`)} · {fmtDate(s.created_at)}</a>)}
      </div>}
    </Panel>
  );
}

/* ── the formula of a run's split (0057): per employee, hours on each project ÷ the base = the share ── */
const hrs = (n) => (n === null || n === undefined ? "—" : `${Math.round(Number(n) * 100) / 100}`);
function AllocationFormula({ rows }) {
  const { t } = useApp();
  const BASIS = { timesheet: t("جداول الساعات المعتمدة", "Approved timesheets"), allocation: t("جدول التوزيع (النسب)", "Allocation table (%)"),
                  default: t("مشروع الموظف الافتراضي", "Employee's default project") };
  const groups = [];
  for (const x of rows) {
    let g = groups.find((y) => y.id === x.employee_id);
    if (!g) groups.push((g = { id: x.employee_id, code: x.employee_code, name: x.employee_name, basis: x.basis, logged: x.logged_hours,
                                attended: x.attended_hours, base: x.base_hours, rows: [] }));
    g.rows.push(x);
  }
  if (!groups.length) return <div className="muted" style={{ padding: 12 }}>{t("لا توجد أسطر", "No lines")}</div>;
  return (
    <div style={{ padding: "0 12px 12px" }} data-testid="alloc-formula">
      <div className="muted" style={{ fontSize: 12, marginBottom: 8 }}>
        {t("حصة المشروع = ساعاته المعتمدة ÷ الأساس × 100. الأساس = مجموع الساعات المعتمدة في الشهر، أو صافي ساعات الحضور إن فُعّل «الساعات غير المسجّلة على المصروفات العامة» (إعدادات الحضور) — والفرق مصروفات عامة بلا مشروع. المبلغ = (الإجمالي − الخصومات الأخرى) × الحصة، وتأمينات المنشأة بنفس الحصة؛ فرق الهللة لأكبر حصة.",
           "A project's share = its approved hours ÷ the base × 100. The base = the month's approved hours, or the net attendance hours when “hours not on a timesheet go to general expense” is on (attendance settings) — the difference is general expense with no project. Amount = (gross − other deductions) × share; employer GOSI by the same share; the halala difference to the largest share.")}
      </div>
      <div className="tbl-wrap"><table className="tbl">
        <thead><tr><th>{t("الموظف", "Employee")}</th><th>{t("الأساس", "Basis")}</th><th>{t("المشروع", "Project")}</th>
          <th className="n">{t("الساعات", "Hours")}</th><th className="n">{t("÷ الأساس (ساعات)", "÷ base (hours)")}</th><th className="n">{t("= الحصة", "= share")}</th>
          <th className="n">{t("الرواتب", "Salaries")}</th><th className="n">{t("تأمينات المنشأة", "Employer GOSI")}</th></tr></thead>
        <tbody>{groups.map((g) => g.rows.map((x, i) => (
          <tr key={`${g.id}-${x.project_id}`}>
            {i === 0 && <td rowSpan={g.rows.length}>{g.code} — {g.name}
              {g.basis === "timesheet" && <div className="muted" style={{ fontSize: 11 }}>{t(`معتمد ${hrs(g.logged)} س · حضور ${hrs(g.attended)} س`, `approved ${hrs(g.logged)} h · attended ${hrs(g.attended)} h`)}</div>}</td>}
            {i === 0 && <td rowSpan={g.rows.length}>{BASIS[g.basis] || g.basis}</td>}
            <td>{x.project_id ? [x.project_code, x.project_name].filter(Boolean).join(" — ") : <span className="muted">{t("مصروفات عامة (بلا مشروع)", "General expense (no project)")}</span>}</td>
            <td className="n">{g.basis === "timesheet" ? hrs(x.hours) : "—"}</td>
            <td className="n">{g.basis === "timesheet" ? hrs(x.base_hours) : "—"}</td>
            <td className="n"><b>{pctText(x.pct)}</b></td>
            <td className="n"><Money v={x.amount} currency={null} /></td><td className="n"><Money v={x.gosi_amount} currency={null} /></td>
          </tr>)))}</tbody>
      </table></div>
    </div>
  );
}
