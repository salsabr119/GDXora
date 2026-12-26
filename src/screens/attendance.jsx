// Attendance (الحضور والانصراف) and timesheets (جداول الساعات). Rules and statuses live in 0046_attendance.sql
// (_attendance_days); these screens enter punches, show the computed days and call the functions.
import { useEffect, useMemo, useRef, useState } from "react";
import { supabase, rpc, run } from "../supabase.js";
import { Resource } from "../crud.jsx";
import { useApp, useData, useAction, Issues, useIssues, PageHead, Panel, Table, Badge, Tabs, Select, Field, Modal, Loading, confirmDialog, useNarrow } from "../ui.jsx";
import * as L from "../lookups.js";
import { today, fmtDate, fmtDateTime } from "../lib/format.js";
import { fmtMinutes, monthDays, weekStart, addDays, STATUS_LEGEND, timesheetIssues, importRowsToPunches, boqItemLabel, dayHoursText } from "../lib/attendance.js";
import { NO_WORKFLOW } from "./approvals.jsx";

const STATUS_KIND = { P: "ok", L: "warn", E: "warn", A: "bad", X: "info", I: "warn", V: "info", H: "", W: "" };
const hhmm = (ts) => (ts ? new Date(ts).toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit", timeZone: "Asia/Riyadh" }) : "");
const thisMonth = () => today().slice(0, 7);
const empLabel = (e) => `${e.code} — ${e.first_name_ar} ${e.last_name_ar}`;
const hours = (m) => Math.round((Number(m) || 0) / 6) / 10;

function StatusText({ s, t }) {
  const [code, label] = (STATUS_LEGEND(t).find(([c]) => c === s.code) || [s.code, s.status]);
  return s.code ? <Badge kind={STATUS_KIND[code]}>{label}</Badge> : <span className="muted">—</span>;
}

/** the grid legend */
function Legend({ title }) {
  const { t } = useApp();
  return (
    <div className="attd-legend">
      {title && <b>{title}</b>}
      {STATUS_LEGEND(t).map(([c, label]) => <span key={c}><b className={`attd-code k-${c}`}>{c}</b>{label}</span>)}
      <span><b className="attd-code k-P">P<sup>+</sup></b>{t("مع عمل إضافي", "with overtime")}</span>
    </div>
  );
}

/* ── daily entry grid ─────────────────────────────────────────────────── */
export function AttendanceDaily() {
  const { t, can } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [day, setDay] = useState(today());
  const [unit, setUnit] = useState(null);
  const [edits, setEdits] = useState({});
  const [importing, setImporting] = useState(false);
  const manage = can("attendance.manage");
  const d = useData(async () => {
    const [rows, units] = await Promise.all([rpc("attendance_sheet", { p_from: day, p_to: day }), L.departments().catch(() => [])]);
    return { rows: rows || [], units };
  }, [day]);
  const rows = (d.data?.rows || []).filter((r) => !unit || r.department_id === unit);
  const val = (r, k) => edits[r.employee_id]?.[k] ?? (k === "check_in" ? hhmm(r.first_in) : k === "check_out" ? hhmm(r.last_out) : k === "excused" ? r.excused : "");
  const set = (r, k, v) => setEdits({ ...edits, [r.employee_id]: { ...edits[r.employee_id], [k]: v } });
  const dirty = Object.keys(edits);

  async function save() {
    if (!dirty.length) { iss.check([t("لا توجد تغييرات للحفظ", "Nothing changed")]); return; }
    const out = [];
    const payload = dirty.map((id) => {
      const r = rows.find((x) => x.employee_id === id) || (d.data.rows || []).find((x) => x.employee_id === id);
      const e = edits[id];
      const row = { employee_id: id, work_date: day, check_in: val(r, "check_in") || null, check_out: val(r, "check_out") || null };
      if ("excused" in e) row.excused = !!e.excused;
      if ("note" in e) row.note = e.note;
      if (row.check_out && !row.check_in) out.push({ key: id, msg: t(`${r.employee_code}: أدخل وقت الدخول مع وقت الخروج`, `${r.employee_code}: enter the check-in with the check-out`) });
      return row;
    });
    if (!iss.check(out)) return;
    if (await act(async () => { await rpc("save_attendance_day", { p_rows: payload }); return true; }, t("تم حفظ الحضور", "Attendance saved"))) { setEdits({}); d.reload(); }
  }

  return (
    <>
      <PageHead title={t("الحضور اليومي", "Daily attendance")}
        sub={t("أدخل الدخول والخروج لكل موظف، أو استورد ملف أجهزة البصمة. الحالة والتأخير والإضافي تُحسب تلقائياً حسب الوردية والتقويم.",
               "Enter check-in / out per employee or import the terminal file. Status, lateness and overtime are computed from the shift and calendar.")}>
        <input type="date" value={day} max={today()} onChange={(e) => { setDay(e.target.value || today()); setEdits({}); }} style={{ width: 160 }} />
        <span style={{ minWidth: 180 }}><Select value={unit} onChange={setUnit} placeholder={t("كل الوحدات", "All units")} options={d.data?.units || []} /></span>
        {manage && <button className="btn" onClick={() => setImporting(true)}>⬆ {t("استيراد البصمات (Excel)", "Import punches (Excel)")}</button>}
        {manage && <button className="btn primary" onClick={save} disabled={busy}>{t("حفظ", "Save")}{dirty.length > 0 && ` (${dirty.length})`}</button>}
      </PageHead>
      <Issues issues={iss.issues} />
      {importing && <PunchImport onClose={() => setImporting(false)} onDone={() => { setImporting(false); d.reload(); }} />}
      <Panel pad={false}>
        {!d.data ? <Loading /> : !rows.length ? <div className="empty">{t("لا يوجد موظفون في الخدمة في هذا اليوم", "No employees in service on this day")}</div> : (
          <div className="tbl-wrap"><table className={`tbl ${manage ? "edit" : ""} attd-daily`}>
            <thead><tr><th>{t("الموظف", "Employee")}</th><th>{t("الدخول", "In")}</th><th>{t("الخروج", "Out")}</th>
              <th className="n" title={t("الخروج − الدخول − الاستراحة غير المحتسبة", "Out − in − unpaid break")}>{t("صافي الساعات", "Net hours")}</th>
              <th>{t("الحالة", "Status")}</th><th className="n">{t("تأخير", "Late")}</th><th className="n">{t("إضافي", "Overtime")}</th>
              <th>{t("بعذر", "Excused")}</th></tr></thead>
            <tbody>{rows.map((r) => (
              <tr key={r.employee_id} className={iss.has(r.employee_id) ? "invalid" : edits[r.employee_id] ? "changed" : ""}>
                <td data-label={t("الموظف", "Employee")}>{r.employee_code} — {r.employee_name}</td>
                <td data-label={t("الدخول", "In")}>{manage ? <input type="time" value={val(r, "check_in")} onChange={(e) => set(r, "check_in", e.target.value)} /> : hhmm(r.first_in) || "—"}</td>
                <td data-label={t("الخروج", "Out")}>{manage ? <input type="time" value={val(r, "check_out")} onChange={(e) => set(r, "check_out", e.target.value)} /> : hhmm(r.last_out) || "—"}</td>
                <td className="n" data-label={t("صافي الساعات", "Net hours")}>{edits[r.employee_id] && ("check_in" in edits[r.employee_id] || "check_out" in edits[r.employee_id])
                  ? <span className="muted" title={t("تُحسب بعد الحفظ", "Computed after saving")}>…</span>
                  : r.worked_minutes ? <b>{fmtMinutes(r.worked_minutes)}</b> : ""}</td>
                <td data-label={t("الحالة", "Status")}><StatusText s={r} t={t} />{r.holiday_name && <div className="muted" style={{ fontSize: 11 }}>{r.holiday_name}</div>}</td>
                <td className="n" data-label={t("تأخير", "Late")}>{r.late_minutes ? fmtMinutes(r.late_minutes) : ""}</td>
                <td className="n" data-label={t("إضافي", "Overtime")}>{r.overtime_minutes ? fmtMinutes(r.overtime_minutes) : ""}</td>
                <td data-label={t("بعذر", "Excused")}>{r.day_type === "workday" && !r.punches
                  ? <input type="checkbox" style={{ width: "auto" }} disabled={!manage} checked={!!val(r, "excused")} onChange={(e) => set(r, "excused", e.target.checked)} /> : ""}</td>
              </tr>))}</tbody>
          </table></div>)}
        {d.data && rows.length > 0 && <div className="muted" style={{ fontSize: 12, padding: "6px 12px" }}>{t("صافي الساعات = الخروج − الدخول − الاستراحة غير المحتسبة في الوردية؛ ما زاد على ساعات اليوم إضافي.",
          "Net hours = out − in − the shift's unpaid break; anything above the day's hours is overtime.")}</div>}
      </Panel>
    </>
  );
}

/** Excel import: employee number, date, in, out (one row per employee per day) → record_punches (all or nothing; idempotent) */
function PunchImport({ onClose, onDone }) {
  const { t } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const [res, setRes] = useState(null);
  const fields = [{ key: "code", label: t("رقم الموظف", "Employee no."), required: true, ltr: true },
    { key: "date", label: t("التاريخ", "Date"), type: "date", required: true },
    { key: "check_in", label: t("الدخول (HH:MM)", "In (HH:MM)"), ltr: true }, { key: "check_out", label: t("الخروج (HH:MM)", "Out (HH:MM)"), ltr: true }];
  const asTime = (v) => (v instanceof Date ? v.toISOString().slice(11, 16) : typeof v === "number" ? `${String(Math.floor(v * 24)).padStart(2, "0")}:${String(Math.round(v * 1440) % 60).padStart(2, "0")}` : String(v ?? "").trim());
  async function template() {
    const { buildTemplate, downloadBuffer } = await import("../lib/excel.js");
    await act(async () => {
      const wb = await buildTemplate({ entity: "attendance_punches", fields, t, rtl: document.documentElement.dir !== "ltr", rows: [] });
      downloadBuffer(await wb.xlsx.writeBuffer(), `${t("قالب البصمات", "Punch template")}.xlsx`);
      return true;
    });
  }
  async function read(file) {
    iss.clear(); setRes(null);
    if (!file) return;
    const { readWorkbook, convertRow } = await import("../lib/excel.js");
    await act(async () => {
      const wb = await readWorkbook(file, fields);
      const out = [];
      const rows = wb.rows.map(({ line, cells }) => {
        const { record, errors } = convertRow(cells, fields.filter((f) => f.key === "code" || f.key === "date"), {}, t);
        errors.forEach((m) => out.push(t(`سطر ${line}: ${m}`, `Row ${line}: ${m}`)));
        const raw = Object.fromEntries(fields.map((f, i) => [f.key, cells[i]]));
        return { line, code: record.code, date: record.date, check_in: asTime(raw.check_in), check_out: asTime(raw.check_out) };
      });
      const r = importRowsToPunches(rows, t);
      setRes(r);
      return iss.check([...out, ...r.errors]);
    });
  }
  async function commit() {
    if (!res) { iss.check([t("اختر الملف أولاً", "Choose the file first")]); return; }
    if (!iss.check(res.errors)) return;
    const r = await act(() => rpc("record_punches", { p_rows: res.punches, p_source: "import", p_strict: true }));
    if (r) { onDone(); window.dispatchEvent(new CustomEvent("gdx-toast", { detail: r })); }
  }
  return (
    <Modal title={t("استيراد البصمات من Excel", "Import punches from Excel")} onClose={onClose}
      footer={<><button className="btn ghost" onClick={template}>{t("تنزيل القالب", "Download template")}</button><span style={{ flex: 1 }} />
        <button className="btn" onClick={onClose}>{t("إلغاء", "Cancel")}</button>
        <button className="btn primary" onClick={commit} disabled={busy}>{t("استيراد", "Import")}</button></>}>
      <p className="muted">{t("سطر لكل موظف في كل يوم: رقم الموظف، التاريخ، وقت الدخول، وقت الخروج. الخروج قبل الدخول يعني اليوم التالي (الوردية الليلية). إعادة استيراد الملف نفسه لا تكرر شيئاً.",
        "One row per employee per day. An out before the in is the next day. Importing the same file again changes nothing.")}</p>
      <Issues issues={iss.issues} />
      <input type="file" accept=".xlsx" onChange={(e) => read(e.target.files?.[0])} />
      {res && <p>{t(`جاهز: ${res.punches.length} بصمة`, `Ready: ${res.punches.length} punches`)}</p>}
    </Modal>
  );
}

/* ── monthly sheet: employees × days ─────────────────────────────────── */
export function AttendanceMonthly() {
  const { t, can } = useApp();
  const [act, busy] = useAction();
  const [month, setMonth] = useState(thisMonth());
  const [unit, setUnit] = useState(null);
  const [q, setQ] = useState("");
  const days = useMemo(() => monthDays(month), [month]);
  const d = useData(async () => {
    const [rows, units] = await Promise.all([rpc("attendance_sheet", { p_from: days[0], p_to: days[days.length - 1] }), L.departments().catch(() => [])]);
    return { rows: rows || [], units };
  }, [month]);
  const people = useMemo(() => {
    const m = new Map();
    for (const r of d.data?.rows || []) {
      if (unit && r.department_id !== unit) continue;
      if (q.trim() && !`${r.employee_code} ${r.employee_name}`.toLowerCase().includes(q.trim().toLowerCase())) continue;
      if (!m.has(r.employee_id)) m.set(r.employee_id, { id: r.employee_id, code: r.employee_code, name: r.employee_name, days: {}, a: 0, late: 0, ot: 0, ota: 0, p: 0 });
      const p = m.get(r.employee_id);
      p.days[r.work_date] = r;
      if (r.code === "A") p.a += 1;
      if (["P", "L", "E", "I"].includes(r.code)) p.p += 1;
      p.late += r.late_minutes; p.ot += r.overtime_minutes; p.ota += r.ot_approved_minutes;
    }
    return [...m.values()];
  }, [d.data, unit, q]);
  const pending = people.flatMap((p) => Object.values(p.days).filter((r) => r.overtime_minutes > r.ot_approved_minutes).map((r) => ({ employee_id: p.id, work_date: r.work_date })));

  async function exportExcel() {
    const { exportXlsx } = await import("../lib/excel.js");
    await act(() => exportXlsx({ filename: `${t("كشف الحضور", "Attendance sheet")} ${month}`, sheet: month, rtl: document.documentElement.dir !== "ltr",
      title: `${t("كشف الحضور الشهري", "Monthly attendance sheet")} — ${month}`,
      columns: [{ label: t("الرقم", "No."), value: (p) => p.code }, { label: t("الموظف", "Employee"), value: (p) => p.name },
        ...days.map((x) => ({ label: x.slice(8), value: (p) => (p.days[x]?.code || "") + (p.days[x]?.overtime_minutes ? "+" : "") })),
        { label: t("حضور", "Present"), type: "num", value: (p) => p.p }, { label: t("غياب", "Absent"), type: "num", value: (p) => p.a },
        { label: t("تأخير (د)", "Late (min)"), type: "num", value: (p) => p.late }, { label: t("إضافي (س)", "OT (h)"), type: "num", value: (p) => hours(p.ot) },
        { label: t("إضافي معتمد (س)", "Approved OT (h)"), type: "num", value: (p) => hours(p.ota) }],
      rows: people }));
  }
  async function approveAll() {
    if (!await confirmDialog(t(`اعتماد العمل الإضافي المسجّل (${pending.length} يوم) كما هو؟\nيُحتسب في مسيّر الرواتب إذا كان «احتساب الحضور في الرواتب» مفعّلاً.`,
      `Approve the recorded overtime (${pending.length} days) as is?`))) return;
    if (await act(async () => { await rpc("approve_overtime", { p_rows: pending }); return true; }, t("تم اعتماد العمل الإضافي", "Overtime approved"))) d.reload();
  }
  const dow = (x) => new Date(`${x}T00:00:00Z`).getUTCDay();

  return (
    <>
      <PageHead title={t("كشف الحضور الشهري", "Monthly attendance sheet")} sub={t("رمز لكل موظف في كل يوم؛ مرّر على الخانة لرؤية الأوقات.", "One code per employee per day; hover a cell for the times.")}>
        <input type="month" value={month} onChange={(e) => setMonth(e.target.value || thisMonth())} style={{ width: 160 }} />
        <span style={{ minWidth: 160 }}><Select value={unit} onChange={setUnit} placeholder={t("كل الوحدات", "All units")} options={d.data?.units || []} /></span>
        <input style={{ width: 160 }} placeholder={t("بحث…", "Search…")} value={q} onChange={(e) => setQ(e.target.value)} />
        <button className="btn" onClick={exportExcel} disabled={busy || !people.length}>⬇ {t("تصدير Excel", "Export Excel")}</button>
        {can("attendance.manage") && pending.length > 0 && <button className="btn primary" onClick={approveAll} disabled={busy}>{t(`اعتماد الإضافي (${pending.length})`, `Approve overtime (${pending.length})`)}</button>}
      </PageHead>
      <Legend />
      <Panel pad={false}>
        {!d.data ? <Loading /> : !people.length ? <div className="empty">{t("لا توجد بيانات لهذا الشهر", "No data for this month")}</div> : (
          <div className="tbl-wrap attd-grid-wrap"><table className="tbl attd-grid">
            <thead><tr><th className="attd-name">{t("الموظف", "Employee")}</th>
              {days.map((x) => <th key={x} className={`attd-day ${dow(x) >= 5 ? "we" : ""}`}>{Number(x.slice(8))}</th>)}
              <th className="n">{t("حضور", "Pres.")}</th><th className="n">{t("غياب", "Abs.")}</th><th className="n">{t("تأخير", "Late")}</th><th className="n">{t("إضافي", "OT")}</th></tr></thead>
            <tbody>{people.map((p) => (
              <tr key={p.id}>
                <td className="attd-name" title={p.name}><span className="mono">{p.code}</span> {p.name}</td>
                {days.map((x) => {
                  const r = p.days[x];
                  if (!r) return <td key={x} className="attd-cell off" />;
                  const tip = [r.first_in && `${hhmm(r.first_in)}–${hhmm(r.last_out) || "?"}`, r.late_minutes && `${t("تأخير", "late")} ${r.late_minutes}`,
                    r.overtime_minutes && `${t("إضافي", "OT")} ${fmtMinutes(r.overtime_minutes)}`, r.holiday_name, r.leave_type].filter(Boolean).join(" · ");
                  return <td key={x} className={`attd-cell k-${r.code || "none"}`} title={tip}>{r.code}{r.overtime_minutes > 0 && <sup>+</sup>}</td>;
                })}
                <td className="n">{p.p}</td><td className={`n ${p.a ? "neg" : ""}`}>{p.a}</td>
                <td className="n">{p.late ? fmtMinutes(p.late) : ""}</td><td className="n">{p.ot ? fmtMinutes(p.ot) : ""}</td>
              </tr>))}</tbody>
          </table></div>)}
      </Panel>
    </>
  );
}

/* ── weekly timesheet ─────────────────────────────────────────────────── */
const wday = (x) => new Date(`${x}T00:00:00Z`).toLocaleDateString(document.documentElement.lang === "en" ? "en-GB" : "ar-SA-u-ca-gregory-nu-latn", { weekday: "short", timeZone: "UTC" });

/** phones: one card per project line, the seven days as a grid of small inputs */
function TimesheetCards({ lines, days, worked, inout, dayTotal, setLine, setLines, proj, projectOpts, boq, canEdit, iss, t }) {
  return (
    <div className="attd-tscards">
      {lines.map((l) => {
        const ro = !(canEdit && l.editable !== false);
        return (
          <div key={l.key} className={`attd-tscard ${iss.has(l.key) ? "invalid" : ""}`}>
            <div className="row" style={{ gap: 6 }}>
              <span style={{ flex: 1 }}>{ro ? <b>{proj(l.project_id)?.label}</b> : <Select value={l.project_id} onChange={(v) => setLine(l.key, { project_id: v, boq_item_id: null })} options={projectOpts} />}</span>
              {!ro && <button className="btn ghost sm" title={t("حذف السطر", "Remove")} onClick={() => setLines(lines.filter((x) => x.key !== l.key))}>✕</button>}
            </div>
            {!ro && <div className="row" style={{ gap: 6, marginTop: 6 }}>
              <span style={{ flex: 1 }}><Select value={l.boq_item_id} onChange={(v) => setLine(l.key, { boq_item_id: v })} placeholder={t("بدون بند", "No item")} options={boq?.[l.project_id] || []} /></span>
              <input style={{ width: 110 }} placeholder={t("رمز التكلفة", "Cost code")} value={l.cost_code} onChange={(e) => setLine(l.key, { cost_code: e.target.value })} /></div>}
            <div className="attd-week7">{days.map((x) => <label key={x}><span>{wday(x)}</span>
              {ro ? <b>{l.hours[x] || "—"}</b> : <input className="num" type="number" min="0" max="24" step="0.25" inputMode="decimal" value={l.hours[x] ?? ""} onChange={(e) => setLine(l.key, { hours: { ...l.hours, [x]: e.target.value } })} />}</label>)}</div>
          </div>);
      })}
      {!lines.length && <div className="muted" style={{ padding: 12 }}>{t("لا توجد ساعات لهذا الأسبوع بعد", "No hours this week yet")}</div>}
      <div className="attd-week7 attd-tstotal">{days.map((x) => { const over = dayTotal(x) * 60 > (worked[x] || 0) + 1e-9;
        return <label key={x}><span>{wday(x)}</span><b className={over ? "neg" : ""}>{dayTotal(x) || 0}</b><small className="muted">{t(`من ${hours(worked[x] || 0)}`, `of ${hours(worked[x] || 0)}`)}</small>
          {inout?.[x] && <small className="muted attd-inout">{inout[x]}</small>}</label>; })}</div>
      <div className="muted" style={{ fontSize: 11, padding: "0 12px 8px" }}>{t("مجموع اليوم / ساعات العمل المسجّلة بالحضور", "Day total / worked hours recorded by attendance")}</div>
    </div>
  );
}
let seq = 0;
const newKey = () => `n${++seq}`;

export function Timesheets() {
  const { t, can } = useApp();
  const [act, busy] = useAction();
  const iss = useIssues();
  const qs = new URLSearchParams(window.location.hash.split("?")[1] || "");
  const [emp, setEmp] = useState(qs.get("employee"));
  const [week, setWeek] = useState(qs.get("week") || weekStart(today()));
  const [lines, setLines] = useState(null);      // [{ key, project_id, boq_item_id, cost_code, hours: {date: h}, editable }]
  const narrow = useNarrow();
  const base = useData(async () => {
    const [employees, projects] = await Promise.all([rpc("timesheet_employees"), L.projects()]);
    return { employees: (employees || []).map((e) => ({ ...e, label: empLabel(e) })), projects };
  }, []);
  const list = useData(() => rpc("timesheet_list", { p_from: addDays(week, -28), p_to: addDays(week, 6) }), [week]);
  const wk = useData(async () => {
    if (!emp) return null;
    const w = await rpc("timesheet_week", { p_employee: emp, p_week: week });
    const by = new Map();
    for (const e of w.entries) {
      const k = `${e.project_id}|${e.boq_item_id || ""}|${e.cost_code || ""}`;
      if (!by.has(k)) by.set(k, { key: newKey(), project_id: e.project_id, boq_item_id: e.boq_item_id, cost_code: e.cost_code || "", hours: {}, editable: e.editable });
      by.get(k).hours[e.work_date] = e.hours;
    }
    setLines([...by.values()]);
    return w;
  }, [emp, week]);
  const days = Array.from({ length: 7 }, (_, i) => addDays(week, i));
  const ts = wk.data?.timesheet;
  const editable = !ts || ["draft", "rejected"].includes(ts.status);
  const canEdit = can("attendance.manage") || can("projects.manage");
  const scope = wk.data?.scope;
  const projectOpts = (base.data?.projects || []).filter((p) => p.status !== "closed" && (!scope || scope.includes(p.id)));
  const worked = Object.fromEntries((wk.data?.days || []).map((x) => [x.work_date, x.worked_minutes]));
  const inout = Object.fromEntries((wk.data?.days || []).filter((x) => x.punches).map((x) => [x.work_date, dayHoursText(hhmm(x.first_in), hhmm(x.last_out), x.worked_minutes)]));
  const dayTotal = (x) => (lines || []).reduce((n, l) => n + Number(l.hours[x] || 0), 0);
  const setLine = (k, patch) => setLines(lines.map((l) => (l.key === k ? { ...l, ...patch } : l)));
  const boq = useData(async () => {
    const ids = [...new Set((lines || []).map((l) => l.project_id).filter(Boolean))];
    if (!ids.length) return {};
    const rows = await run(supabase.from("project_boq_items").select("id, project_id, item_no, description, is_group").in("project_id", ids).order("sort")).catch(() => []);
    const out = {};
    for (const r of rows || []) if (!r.is_group) (out[r.project_id] ||= []).push({ id: r.id, label: boqItemLabel(r, t) });
    return out;
  }, [JSON.stringify((lines || []).map((l) => l.project_id))]);

  const entries = () => (lines || []).filter((l) => l.editable !== false).flatMap((l) => days.filter((x) => Number(l.hours[x]) > 0)
    .map((x) => ({ key: l.key, work_date: x, project_id: l.project_id, boq_item_id: l.boq_item_id || null, cost_code: l.cost_code || null, hours: Number(l.hours[x]) })));
  // the problems of the week as entered (the server checks the same: _timesheet_cap_check)
  function problems(submit) {
    const all = (lines || []).flatMap((l) => days.filter((x) => Number(l.hours[x]) > 0).map((x) => ({ key: l.key, work_date: x, project_id: l.project_id, hours: Number(l.hours[x]) })));
    const out = [...(lines || []).filter((l) => !l.project_id).map((l) => ({ key: l.key, msg: t("اختر المشروع لكل سطر", "Choose the project of every line") })),
      ...timesheetIssues(all.filter((x) => x.project_id), worked, t)];
    if (submit && !all.length) out.push(t("لا توجد ساعات في هذا الأسبوع", "There are no hours this week"));
    return out;
  }
  // a shown error clears (or updates) as soon as the hours are corrected — not only on the next save
  const shown = iss.issues.length > 0;
  useEffect(() => { if (shown) iss.check(problems(false)); }, [lines]);   // eslint-disable-line react-hooks/exhaustive-deps
  async function save(submit) {
    const e = entries();
    if (!iss.check(problems(submit))) return;
    const ok = await act(async () => {
      const id = await rpc("save_timesheet", { p_employee: emp, p_week: week, p_entries: e });
      if (submit) {
        if (!await confirmDialog(t("رفع جدول الساعات للاعتماد؟\nلا يمكن تعديله حتى يُعتمد أو يُرفض.", "Submit the timesheet for approval?"))) return false;
        const st = await rpc("submit_timesheet", { p_id: id, p_note: null });
        return st;
      }
      return true;
    }, submit ? t("رُفع جدول الساعات", "Timesheet submitted") : t("تم حفظ جدول الساعات", "Timesheet saved"));
    if (ok) { wk.reload(); list.reload(); }
  }

  if (!base.data) return <Loading />;
  const proj = (id) => base.data.projects.find((p) => p.id === id);
  return (
    <>
      <PageHead title={t("جداول الساعات", "Timesheets")}
        sub={t("ساعات كل موظف في الأسبوع موزعة على المشاريع (وبند جدول الكميات أو رمز التكلفة اختيارياً). مجموع اليوم لا يتجاوز ساعات العمل المسجّلة بالحضور، والمعتمدة منها توزّع تكلفة الرواتب على المشاريع.",
               "Each employee's weekly hours by project (optional BOQ item / cost code). A day cannot exceed the worked hours recorded by attendance; approved hours split payroll cost by project.")}>
        <span style={{ minWidth: 220 }}><Select value={emp} onChange={(v) => { setEmp(v); iss.clear(); }} placeholder={t("اختر الموظف", "Choose the employee")} options={base.data.employees} /></span>
        <span className="row attd-weeknav">
          <button className="btn ghost" onClick={() => setWeek(addDays(week, -7))} aria-label={t("الأسبوع السابق", "Previous week")}>{t("›", "‹")}</button>
          <input type="date" value={week} onChange={(e) => setWeek(weekStart(e.target.value || today()))} />
          <button className="btn ghost" onClick={() => setWeek(addDays(week, 7))} aria-label={t("الأسبوع التالي", "Next week")}>{t("‹", "›")}</button></span>
      </PageHead>
      <Issues issues={iss.issues} />
      {emp && (!wk.data || !lines ? <Loading /> : (
        <Panel pad={false} title={<span className="row" style={{ gap: 8 }}>{t(`أسبوع ${fmtDate(week)}`, `Week of ${fmtDate(week)}`)}
          <Badge kind={{ approved: "ok", submitted: "warn", rejected: "bad" }[ts?.status] || ""}>{{ approved: t("معتمد", "Approved"), submitted: t("بانتظار الاعتماد", "Awaiting approval"), rejected: t("مرفوض", "Rejected") }[ts?.status] || t("مسودة", "Draft")}</Badge></span>}
          actions={canEdit && editable && <span className="row" style={{ gap: 6 }}>
            <button className="btn sm" onClick={() => save(false)} disabled={busy}>{t("حفظ", "Save")}</button>
            <button className="btn sm primary" onClick={() => save(true)} disabled={busy}>{t("حفظ ورفع للاعتماد", "Save & submit")}</button></span>}>
          {ts?.status === "rejected" && ts.decision_note && <div className="alert bad" style={{ margin: 12 }}>{t("سبب الرفض:", "Rejected:")} {ts.decision_note}</div>}
          {canEdit && editable && <div className="alert" style={{ margin: 12, fontSize: 13 }} data-testid="ts-workflow">{wk.data.workflow
            ? t("مسار الاعتماد مفعّل: «حفظ ورفع» يرسله لمدير كل مشروع (وإلا رئيس وحدة الموظف، وإلا صاحب صلاحية «اعتماد جداول الساعات»)، ولا يعتمد أحد ما رفعه بنفسه.",
                "Approval workflow on: “Save & submit” sends it to each project's manager (else the employee's unit head, else holders of “Approve timesheets”); nobody approves their own submission.")
            : NO_WORKFLOW(t).timesheet}</div>}
          {narrow ? <TimesheetCards {...{ lines, days, worked, inout, dayTotal, setLine, setLines, proj, projectOpts, boq: boq.data, canEdit: canEdit && editable, iss, t }} /> :
          <div className="tbl-wrap"><table className={`tbl attd-ts ${canEdit && editable ? "edit" : ""}`}>
            <thead><tr><th>{t("المشروع", "Project")}</th><th>{t("البند / رمز التكلفة", "BOQ item / cost code")}</th>
              {days.map((x) => { const a = wk.data.days.find((y) => y.work_date === x);
                return <th key={x} className="n attd-tsd">{wday(x)}<div className="muted">{x.slice(8)}/{x.slice(5, 7)}</div>
                  {a?.code && a.code !== "P" && <div className={`attd-cap k-${a.code}`}>{a.code}</div>}</th>; })}
              <th className="n">{t("المجموع", "Total")}</th>{canEdit && editable && <th />}</tr></thead>
            <tbody>{lines.map((l) => {
              const ro = !(canEdit && editable && l.editable !== false);
              return (
                <tr key={l.key} className={iss.has(l.key) ? "invalid" : ""}>
                  <td style={{ minWidth: 180 }}>{ro ? proj(l.project_id)?.label : <Select value={l.project_id} onChange={(v) => setLine(l.key, { project_id: v, boq_item_id: null })} options={projectOpts} />}</td>
                  <td style={{ minWidth: 160 }}>{ro ? [boq.data?.[l.project_id]?.find((b) => b.id === l.boq_item_id)?.label, l.cost_code].filter(Boolean).join(" · ") || "—" : <>
                    <Select value={l.boq_item_id} onChange={(v) => setLine(l.key, { boq_item_id: v })} placeholder={t("بدون بند", "No item")} options={boq.data?.[l.project_id] || []} />
                    <input placeholder={t("رمز التكلفة", "Cost code")} value={l.cost_code} onChange={(e) => setLine(l.key, { cost_code: e.target.value })} style={{ marginTop: 4 }} /></>}</td>
                  {days.map((x) => <td key={x} className="n">{ro ? (l.hours[x] || "") :
                    <input className="num" type="number" min="0" max="24" step="0.25" style={{ width: 62 }} value={l.hours[x] ?? ""} onChange={(e) => setLine(l.key, { hours: { ...l.hours, [x]: e.target.value } })} />}</td>)}
                  <td className="n"><b>{days.reduce((n, x) => n + Number(l.hours[x] || 0), 0)}</b></td>
                  {canEdit && editable && <td>{!ro && <button className="btn ghost sm" title={t("حذف السطر", "Remove")} onClick={() => setLines(lines.filter((x) => x.key !== l.key))}>✕</button>}</td>}
                </tr>);
            })}
              {!lines.length && <tr><td colSpan={11} className="muted">{t("لا توجد ساعات لهذا الأسبوع بعد", "No hours this week yet")}</td></tr>}
            </tbody>
            <tfoot><tr><td colSpan={2}>{t("مجموع اليوم", "Day total")}</td>
              {days.map((x) => { const over = dayTotal(x) * 60 > (worked[x] || 0) + 1e-9; return <td key={x} className={`n ${over ? "neg" : ""}`}>{dayTotal(x) || ""}</td>; })}
              <td className="n"><b>{days.reduce((n, x) => n + dayTotal(x), 0)}</b></td>{canEdit && editable && <td />}</tr>
              <tr className="muted"><td colSpan={2}>{t("الدخول – الخروج (الحضور)", "In – out (attendance)")}</td>
                {days.map((x) => { const a = wk.data.days.find((y) => y.work_date === x);
                  return <td key={x} className="n attd-inout">{a?.punches ? `${hhmm(a.first_in) || "?"}–${hhmm(a.last_out) || "?"}` : ""}</td>; })}<td />{canEdit && editable && <td />}</tr>
              <tr className="muted"><td colSpan={2}>{t("صافي ساعات الحضور (الحد الأقصى لليوم)", "Net attendance hours (the day's cap)")}</td>
                {days.map((x) => <td key={x} className="n"><b>{hours(worked[x] || 0)}</b></td>)}
                <td className="n">{hours(days.reduce((n, x) => n + (worked[x] || 0), 0))}</td>{canEdit && editable && <td />}</tr></tfoot>
          </table></div>}
          <div style={{ padding: "4px 12px" }}><Legend title={t("رموز الحضور فوق كل يوم:", "Attendance codes above each day:")} /></div>
          {canEdit && editable && <div style={{ padding: 10 }}><button className="btn sm" onClick={() => setLines([...lines, { key: newKey(), project_id: scope?.length === 1 ? scope[0] : null, boq_item_id: null, cost_code: "", hours: {} }])}>{t("+ مشروع", "+ Project")}</button></div>}
        </Panel>))}
      <Panel title={t("جداول الساعات الأخيرة", "Recent timesheets")} pad={false}>
        <Table rows={list.data} loading={list.loading} onRow={(r) => { setEmp(r.employee_id); setWeek(r.week_start); }}
          empty={t("لا توجد جداول ساعات في هذه الفترة", "No timesheets in this period")} columns={[
            { key: "week_start", label: t("الأسبوع", "Week"), type: "date" },
            { key: "employee_name", label: t("الموظف", "Employee"), primary: true, render: (r) => `${r.employee_code} — ${r.employee_name}` },
            { key: "total_hours", label: t("الساعات", "Hours"), type: "num" },
            { key: "status", label: t("الحالة", "Status"), render: (r) => <Badge kind={{ approved: "ok", submitted: "warn", rejected: "bad" }[r.status] || ""}>{{ approved: t("معتمد", "Approved"), submitted: t("بانتظار الاعتماد", "Awaiting approval"), rejected: t("مرفوض", "Rejected"), draft: t("مسودة", "Draft") }[r.status]}</Badge> },
            { key: "approved_name", label: t("اعتمده", "Approved by") }]} />
      </Panel>
    </>
  );
}

/* ── reports ──────────────────────────────────────────────────────────── */
export function AttendanceReports() {
  const { t } = useApp();
  const qs = new URLSearchParams(window.location.hash.split("?")[1] || "");
  const [tab, setTab] = useState(qs.get("tab") || "absence");
  const [month, setMonth] = useState(thisMonth());
  const days = monthDays(month);
  const from = days[0], to = days[days.length - 1];
  const sum = useData(() => (tab === "hours" ? Promise.resolve(null) : rpc("attendance_summary", { p_from: from, p_to: to })), [month, tab]);
  const hrs = useData(() => (tab === "hours" ? rpc("timesheet_hours_by_project", { p_from: from, p_to: to }) : Promise.resolve(null)), [month, tab]);
  const emp = { key: "employee_name", label: t("الموظف", "Employee"), primary: true, render: (r) => `${r.employee_code} — ${r.employee_name}`, exportValue: (r) => `${r.employee_code} — ${r.employee_name}` };
  const mins = (k, label) => ({ key: k, label, n: true, render: (r) => (r[k] ? fmtMinutes(r[k]) : ""), exportValue: (r) => r[k] });
  return (
    <>
      <PageHead title={t("تقارير الحضور", "Attendance reports")}>
        <input type="month" value={month} onChange={(e) => setMonth(e.target.value || thisMonth())} style={{ width: 160 }} />
      </PageHead>
      <Tabs value={tab} onChange={setTab} tabs={[["absence", t("الغياب والتأخير", "Absence & lateness")], ["overtime", t("العمل الإضافي", "Overtime")], ["hours", t("الساعات حسب المشروع", "Hours by project")]]} />
      <Panel pad={false}>
        {tab === "absence" && <Table rows={(sum.data || []).filter((r) => r.absent_days || r.late_days || r.early_days || r.incomplete_days || r.excused_days)} loading={sum.loading}
          exportName={`${t("الغياب والتأخير", "Absence and lateness")} ${month}`} empty={t("لا غياب ولا تأخير في هذا الشهر ✓", "No absence or lateness this month ✓")} columns={[emp,
            { key: "workdays", label: t("أيام العمل", "Workdays"), type: "num" }, { key: "present_days", label: t("حضور", "Present"), type: "num" },
            { key: "absent_days", label: t("غياب بدون عذر", "Unexcused absence"), type: "num" }, { key: "excused_days", label: t("غياب بعذر", "Excused"), type: "num" },
            { key: "late_days", label: t("أيام التأخير", "Late days"), type: "num" }, mins("late_minutes", t("دقائق التأخير", "Late (h:mm)")),
            { key: "early_days", label: t("انصراف مبكر", "Early leave"), type: "num" }, { key: "incomplete_days", label: t("بصمة ناقصة", "Missing punch"), type: "num" }]} />}
        {tab === "overtime" && <Table rows={(sum.data || []).filter((r) => r.overtime_minutes)} loading={sum.loading}
          exportName={`${t("العمل الإضافي", "Overtime")} ${month}`} empty={t("لا عمل إضافي في هذا الشهر", "No overtime this month")} columns={[emp,
            mins("worked_minutes", t("ساعات العمل", "Worked")), mins("overtime_minutes", t("الإضافي المسجّل", "Recorded overtime")),
            mins("ot_approved_minutes", t("الإضافي المعتمد", "Approved overtime")),
            { key: "pending", label: t("بانتظار الاعتماد", "Not approved"), n: true, render: (r) => fmtMinutes(r.overtime_minutes - r.ot_approved_minutes), exportValue: (r) => r.overtime_minutes - r.ot_approved_minutes }]} />}
        {tab === "hours" && <Table rows={hrs.data} loading={hrs.loading} exportName={`${t("الساعات حسب المشروع", "Hours by project")} ${month}`}
          empty={t("لا توجد ساعات معتمدة في هذا الشهر", "No approved hours this month")} columns={[
            { key: "project_name", label: t("المشروع", "Project"), primary: true, render: (r) => [r.project_code, r.project_name].filter(Boolean).join(" — ") },
            emp, { key: "cost_code", label: t("رمز التكلفة", "Cost code") }, { key: "hours", label: t("الساعات", "Hours"), type: "num" }]} />}
      </Panel>
    </>
  );
}

/* ── setup: settings, calendars, shifts, holidays, Ramadan ───────────── */
export function AttendanceSetup() {
  const { t } = useApp();
  const [tab, setTab] = useState("settings");
  return (
    <>
      <Tabs value={tab} onChange={setTab} tabs={[["settings", t("الإعدادات", "Settings")], ["shifts", t("الورديات", "Shifts")], ["calendars", t("أيام العمل", "Work week")],
        ["holidays", t("العطل الرسمية", "Public holidays")], ["ramadan", t("ساعات رمضان", "Ramadan hours")]]} />
      {tab === "settings" && <AttendanceSettings />}
      {tab === "shifts" && <Resource cfg={{ table: "work_shifts", title: t("الورديات", "Shifts"), order: "code.asc", managePerm: "attendance.manage", canDelete: true,
        sub: t("وقت البداية والنهاية (النهاية قبل البداية = تنتهي اليوم التالي)، الاستراحة غير المحتسبة، ومهلة التأخير", "Start / end (an end before the start ends next day), unpaid break and grace minutes"),
        defaults: { start_time: "07:00", end_time: "16:00", break_minutes: 60, grace_minutes: 15, active: true },
        columns: [{ key: "code", label: t("الرمز", "Code") }, { key: "name_ar", label: t("الوردية", "Shift") },
          { key: "time", label: t("الوقت", "Time"), render: (r) => <span className="mono">{r.start_time?.slice(0, 5)}–{r.end_time?.slice(0, 5)}</span> },
          { key: "break_minutes", label: t("الاستراحة (د)", "Break (min)"), type: "num" }, { key: "grace_minutes", label: t("مهلة التأخير (د)", "Grace (min)"), type: "num" }],
        fields: [{ key: "code", label: t("الرمز", "Code"), required: true, ltr: true }, { key: "name_ar", label: t("الاسم", "Name"), required: true },
          { key: "name_en", label: t("الاسم (إنجليزي)", "Name (English)"), ltr: true },
          { key: "start_time", label: t("البداية", "Start"), type: "time", required: true }, { key: "end_time", label: t("النهاية", "End"), type: "time", required: true },
          { key: "break_minutes", label: t("الاستراحة بالدقائق", "Break minutes"), type: "number" }, { key: "grace_minutes", label: t("مهلة التأخير بالدقائق", "Grace minutes"), type: "number" },
          { key: "active", label: t("نشطة", "Active"), type: "checkbox" }] }} />}
      {tab === "calendars" && <Calendars />}
      {tab === "holidays" && <Resource cfg={{ table: "public_holidays", title: t("العطل الرسمية", "Public holidays"), order: "start_date.desc", managePerm: "attendance.manage", canDelete: true,
        sub: t("أدخل عيدي الفطر والأضحى كل سنة حسب التقويم الهجري. يوم التأسيس (22 فبراير) واليوم الوطني (23 سبتمبر) يُضافان تلقائياً للسنة الحالية فقط.",
               "Enter Eid al-Fitr and Eid al-Adha each year (Hijri calendar). Founding Day and National Day are added automatically for the current year only."),
        search: ["name_ar", "name_en"],
        columns: [{ key: "name_ar", label: t("العطلة", "Holiday") }, { key: "start_date", label: t("من", "From"), type: "date" }, { key: "end_date", label: t("إلى", "To"), type: "date" }],
        fields: [{ key: "name_ar", label: t("الاسم", "Name"), required: true }, { key: "name_en", label: t("الاسم (إنجليزي)", "Name (English)"), ltr: true },
          { key: "start_date", label: t("من", "From"), type: "date", required: true },
          { key: "end_date", label: t("إلى", "To"), type: "date", required: true, validate: (v, r) => (r.start_date && v < r.start_date ? t("النهاية قبل البداية", "End before start") : null) }] }} />}
      {tab === "ramadan" && <Resource cfg={{ table: "ramadan_periods", title: t("ساعات رمضان", "Ramadan hours"), order: "start_date.desc", managePerm: "attendance.manage", canDelete: true, importable: false,
        sub: t("المادة 98 من نظام العمل: لا تزيد ساعات العمل للمسلمين في رمضان عن 6 ساعات يومياً. أدخل تاريخ رمضان كل سنة؛ ويمكن استثناء موظف من بطاقته.",
               "Labour Law art. 98: at most 6 hours a day for Muslim employees in Ramadan. Enter the dates each year; an employee can be opted out on their record."),
        defaults: { hours: 6 },
        columns: [{ key: "start_date", label: t("من", "From"), type: "date" }, { key: "end_date", label: t("إلى", "To"), type: "date" }, { key: "hours", label: t("الساعات اليومية", "Daily hours"), type: "num" }],
        fields: [{ key: "start_date", label: t("من", "From"), type: "date", required: true }, { key: "end_date", label: t("إلى", "To"), type: "date", required: true },
          { key: "hours", label: t("الساعات اليومية", "Daily hours"), type: "number", required: true }] }} />}
    </>
  );
}

const WEEKDAYS = (t) => [t("الأحد", "Sun"), t("الاثنين", "Mon"), t("الثلاثاء", "Tue"), t("الأربعاء", "Wed"), t("الخميس", "Thu"), t("الجمعة", "Fri"), t("السبت", "Sat")];
function Calendars() {
  const { t, can, branches, lang } = useApp();
  const [act, busy] = useAction();
  const d = useData(async () => ({
    cals: await run(supabase.from("work_calendars").select("*")), shifts: await run(supabase.from("work_shifts").select("id, code, name_ar").eq("active", true).order("code")),
  }), []);
  const [edit, setEdit] = useState({});
  if (!d.data) return <Loading />;
  const rows = [{ branch_id: null, label: t("الشركة (الافتراضي)", "Company (default)") },
    ...(branches || []).filter((b) => b.active).map((b) => ({ branch_id: b.id, label: lang === "en" && b.name_en ? b.name_en : b.name_ar }))];
  const cur = (b) => edit[b ?? "co"] || d.data.cals.find((c) => (c.branch_id ?? null) === b) || { week_days: [0, 1, 2, 3, 4], daily_hours: 8, default_shift_id: null, branch_id: b };
  const set = (b, patch) => setEdit({ ...edit, [b ?? "co"]: { ...cur(b), ...patch } });
  async function save(b) {
    const c = cur(b);
    const rec = { branch_id: b, week_days: c.week_days, daily_hours: Number(c.daily_hours), default_shift_id: c.default_shift_id || null };
    if (await act(async () => { if (c.id) await run(supabase.from("work_calendars").update(rec).eq("id", c.id)); else await run(supabase.from("work_calendars").insert(rec)); return true; }, t("تم الحفظ", "Saved"))) { setEdit({}); d.reload(); }
  }
  const manage = can("attendance.manage");
  return (
    <Panel title={t("أسبوع العمل", "Work week")} pad={false}>
      <div className="muted" style={{ padding: "8px 12px", fontSize: 12 }}>{t("الافتراضي في المملكة: الأحد–الخميس، وراحة الجمعة والسبت، 8 ساعات يومياً. الفرع بلا إعداد يتبع إعداد الشركة.", "Saudi default: Sunday–Thursday, 8 hours. A branch without its own setting follows the company.")}</div>
      <div className="tbl-wrap"><table className="tbl edit">
        <thead><tr><th>{t("النطاق", "Scope")}</th><th>{t("أيام العمل", "Working days")}</th><th className="n">{t("الساعات", "Hours")}</th><th>{t("الوردية الافتراضية", "Default shift")}</th><th /></tr></thead>
        <tbody>{rows.map((r) => { const c = cur(r.branch_id); return (
          <tr key={r.branch_id || "co"}><td>{r.label}</td>
            <td><div className="row" style={{ gap: 6, flexWrap: "wrap" }}>{WEEKDAYS(t).map((w, i) => <label key={i} className="row" style={{ gap: 2 }}>
              <input type="checkbox" style={{ width: "auto" }} disabled={!manage} checked={c.week_days.includes(i)}
                onChange={(e) => set(r.branch_id, { week_days: e.target.checked ? [...c.week_days, i].sort() : c.week_days.filter((x) => x !== i) })} />{w}</label>)}</div></td>
            <td className="n"><input className="num" type="number" min="1" max="24" step="0.5" style={{ width: 70 }} disabled={!manage} value={c.daily_hours} onChange={(e) => set(r.branch_id, { daily_hours: e.target.value })} /></td>
            <td style={{ minWidth: 160 }}><Select value={c.default_shift_id} disabled={!manage} onChange={(v) => set(r.branch_id, { default_shift_id: v })} options={d.data.shifts.map((s) => ({ id: s.id, label: `${s.code} — ${s.name_ar}` }))} /></td>
            <td>{manage && <button className="btn sm" disabled={busy} onClick={() => save(r.branch_id)}>{t("حفظ", "Save")}</button>}</td></tr>); })}</tbody>
      </table></div>
    </Panel>
  );
}

function AttendanceSettings() {
  const { t, can } = useApp();
  const [act, busy] = useAction();
  const d = useData(() => run(supabase.from("attendance_settings").select("*").maybeSingle()), []);
  const [v, setV] = useState(null);
  const s = v || d.data;
  if (!s) return <Loading />;
  const set = (k, x) => setV({ ...s, [k]: x });
  async function save() {
    const { org_id: _o, updated_at: _u, ...p } = s;
    for (const k of ["overtime_rate", "hourly_month_days", "hourly_day_hours", "geo_max_accuracy_m", "punch_dedupe_minutes", "location_retention_months"]) p[k] = Number(p[k]);
    if (!can("payroll.manage")) for (const k of ["payroll_enabled", "overtime_rate", "hourly_month_days", "hourly_day_hours", "late_deduction", "timesheet_unlogged_overhead"]) delete p[k];
    if (!can("attendance.devices")) for (const k of ["device_approval", "geo_max_accuracy_m", "mock_location", "location_retention_months", "allow_web_punch"]) delete p[k];
    if (await act(async () => { await rpc("set_attendance_settings", { p }); return true; }, t("تم حفظ الإعدادات", "Settings saved"))) { setV(null); d.reload(); }
  }
  const chk = (k, label, hint, dis) => <label className="row" style={{ gap: 10, alignItems: "flex-start" }}>
    <input type="checkbox" style={{ width: "auto", marginTop: 4 }} checked={!!s[k]} disabled={dis} onChange={(e) => set(k, e.target.checked)} />
    <span><b>{label}</b>{hint && <> — <span className="muted">{hint}</span></>}</span></label>;
  const num = (k, label, step = 1) => <Field label={label}><input className="num" type="number" step={step} value={s[k] ?? ""} onChange={(e) => set(k, e.target.value)} /></Field>;
  const pay = can("payroll.manage"), dev = can("attendance.devices");
  return (
    <Panel title={t("إعدادات الحضور", "Attendance settings")} actions={can("attendance.manage") && <button className="btn sm primary" onClick={save} disabled={busy}>{t("حفظ", "Save")}</button>}>
      <div className="grid" style={{ gap: 12 }}>
        {chk("payroll_enabled", t("احتساب الحضور في الرواتب", "Count attendance in payroll"), t("الغياب بدون عذر يُخصم أياماً بدون راتب، والعمل الإضافي المعتمد يُصرف في مسيّر الشهر", "Unexcused absence becomes unpaid days; approved overtime is paid in the month's run"), !pay)}
        {chk("late_deduction", t("خصم التأخير", "Deduct lateness"), t("دقائق التأخير × الأجر الأساسي للساعة (معطّل افتراضياً)", "Late minutes × basic hourly wage (off by default)"), !pay)}
        {chk("timesheet_unlogged_overhead", t("الساعات غير المسجّلة في جداول الساعات على المصروفات العامة", "Hours not on a timesheet go to general expense"),
          t("عند التفعيل: حصة المشروع = ساعاته المعتمدة ÷ صافي ساعات حضور الشهر، والباقي مصروفات عامة. بدونه (الافتراضي): حصة المشروع = ساعاته ÷ مجموع الساعات المعتمدة فقط، فـ4 ساعات معتمدة على مشروع واحد تحمّله الراتب كاملاً",
            "On: a project's share = its approved hours ÷ the month's net attendance hours, the rest general expense. Off (default): its hours ÷ the approved hours only — 4 approved hours on one project carry the whole salary"), !pay)}
        {chk("overtime_auto_approve", t("اعتماد العمل الإضافي تلقائياً", "Approve overtime automatically"), t("بدونه يعتمده مسؤول الحضور من كشف الحضور", "Otherwise HR approves it from the monthly sheet"))}
        <div className="form">
          {num("overtime_rate", t("معامل الإضافي (المادة 107)", "Overtime rate (art. 107)"), 0.05)}
          {num("hourly_month_days", t("أيام الشهر لأجر الساعة", "Month days (hourly wage)"))}
          {num("hourly_day_hours", t("ساعات اليوم لأجر الساعة", "Day hours (hourly wage)"), 0.5)}
        </div>
        <div className="muted" style={{ fontSize: 12 }}>{t("أجر الساعة = الأساسي ÷ أيام الشهر ÷ ساعات اليوم؛ أجر الإضافي = الساعات × أجر الساعة × المعامل.", "Hourly wage = basic ÷ month days ÷ day hours; overtime pay = hours × hourly × rate.")}</div>
        <div className="section-title">{t("البصمة من الجوال", "Mobile punches")}</div>
        {chk("device_approval", t("اعتماد كل جهاز جديد من الإدارة", "Every new device needs approval"), null, !dev)}
        {chk("allow_web_punch", t("السماح بالبصمة من المتصفح (للاختبار فقط)", "Allow punches from the browser (testing only)"), t("البصمة من تطبيق الجوال فقط", "Punches come from the mobile app"), !dev)}
        <div className="form">
          {num("geo_max_accuracy_m", t("أقصى دقة موقع مقبولة (م)", "Max location accuracy (m)"))}
          {num("punch_dedupe_minutes", t("منع التكرار خلال (دقيقة)", "Duplicate window (min)"))}
          {num("location_retention_months", t("مدة حفظ المواقع (شهر)", "Keep locations (months)"))}
          <Field label={t("الموقع الوهمي", "Mock location")}><select value={s.mock_location} disabled={!dev} onChange={(e) => set("mock_location", e.target.value)}>
            <option value="reject">{t("رفض البصمة", "Reject")}</option><option value="flag">{t("قبولها للمراجعة", "Flag for review")}</option></select></Field>
        </div>
      </div>
    </Panel>
  );
}

/* ── mobile punches: sites, devices, review queue ─────────────────────── */
export function MobileAttendance() {
  const { t, can } = useApp();
  const [tab, setTab] = useState(can("attendance.devices") ? "sites" : "review");
  return (
    <>
      <Tabs value={tab} onChange={setTab} tabs={[...(can("attendance.devices") ? [["sites", t("مواقع الحضور", "Work sites")], ["devices", t("أجهزة الموظفين", "Employee devices")]] : []),
        ...(can("attendance.manage") ? [["review", t("بصمات تحتاج مراجعة", "Punches to review")]] : [])]} />
      {tab === "sites" && <Sites />}
      {tab === "devices" && <Devices />}
      {tab === "review" && <ReviewQueue />}
    </>
  );
}

const mapLink = (lat, lng) => `https://www.openstreetmap.org/?mlat=${lat}&mlon=${lng}#map=17/${lat}/${lng}`;
function Sites() {
  const { t, branches, lang } = useApp();
  return <Resource cfg={{ table: "attendance_sites", title: t("مواقع الحضور", "Work sites"), order: "name.asc", managePerm: "attendance.devices", canDelete: true, importable: false,
    sub: t("تُقبل البصمة داخل دائرة الموقع فقط (نصف القطر + دقة القراءة حتى 50 م). الموظف بلا مواقع محددة يبصم في أي موقع لفرعه.", "A punch is accepted only inside a site (radius + reading accuracy up to 50 m)."),
    search: ["name"], defaults: { radius_m: 150, active: true },
    loadLookups: async () => ({ projects: await L.projects() }),
    columns: [{ key: "name", label: t("الموقع", "Site") }, { key: "radius_m", label: t("نصف القطر (م)", "Radius (m)"), type: "num" },
      { key: "map", label: t("الخريطة", "Map"), render: (r) => <a href={mapLink(r.lat, r.lng)} target="_blank" rel="noreferrer" onClick={(e) => e.stopPropagation()}>{t("فتح", "Open")} ↗</a> },
      { key: "active", label: t("الحالة", "Status"), render: (r) => (r.active ? <Badge kind="ok">{t("نشط", "Active")}</Badge> : <Badge>{t("موقوف", "Inactive")}</Badge>) }],
    fields: [{ key: "name", label: t("اسم الموقع", "Site name"), required: true },
      { key: "branch_id", label: t("الفرع", "Branch"), type: "select", options: () => (branches || []).map((b) => ({ id: b.id, label: lang === "en" && b.name_en ? b.name_en : b.name_ar })) },
      { key: "project_id", label: t("المشروع (اختياري)", "Project (optional)"), type: "select", options: (lk) => lk.projects || [] },
      { key: "lat", label: t("خط العرض", "Latitude"), type: "number", required: true, validate: (v) => (v < -90 || v > 90 ? t("بين -90 و 90", "Between -90 and 90") : null) },
      { key: "lng", label: t("خط الطول", "Longitude"), type: "number", required: true, validate: (v) => (v < -180 || v > 180 ? t("بين -180 و 180", "Between -180 and 180") : null) },
      { key: "radius_m", label: t("نصف القطر بالمتر", "Radius (m)"), type: "number", required: true },
      { key: "active", label: t("نشط", "Active"), type: "checkbox" }],
    formExtra: (r) => <UseMyLocation value={r} />,
  }} />;
}

/** «استخدم موقعي الحالي»: fills the coordinates of the form being edited */
function UseMyLocation({ value }) {
  const { t, notify, notifyError } = useApp();
  const ref = useRef(null);
  function locate() {
    if (!navigator.geolocation) { notify(t("المتصفح لا يدعم تحديد الموقع", "Location is not available"), "bad"); return; }
    navigator.geolocation.getCurrentPosition((p) => {
      const set = (name, v) => { const el = ref.current?.closest(".modal")?.querySelectorAll("input[type=number]")[name]; if (el) { Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(el, String(v)); el.dispatchEvent(new Event("input", { bubbles: true })); } };
      set(0, p.coords.latitude.toFixed(6)); set(1, p.coords.longitude.toFixed(6));
      notify(t(`تم تحديد موقعك (دقة ${Math.round(p.coords.accuracy)} م)`, `Location set (±${Math.round(p.coords.accuracy)} m)`), "ok");
    }, (e) => notifyError(e), { enableHighAccuracy: true, timeout: 15000 });
  }
  return <div ref={ref} className="row" style={{ gap: 8, marginTop: 8 }}>
    <button type="button" className="btn sm" onClick={locate}>📍 {t("استخدم موقعي الحالي", "Use my current location")}</button>
    {value?.lat != null && value?.lng != null && <a className="btn sm ghost" href={mapLink(value.lat, value.lng)} target="_blank" rel="noreferrer">{t("عرض على الخريطة", "Show on map")} ↗</a>}
  </div>;
}

function Devices() {
  const { t } = useApp();
  const [act, busy] = useAction();
  const d = useData(async () => {
    const [rows, emps] = await Promise.all([run(supabase.from("attendance_devices").select("*").order("registered_at", { ascending: false })), L.employees().catch(() => [])]);
    return rows.map((r) => ({ ...r, employee: emps.find((e) => e.id === r.employee_id)?.label || "—" }));
  }, []);
  async function revoke(r) {
    const reason = window.prompt(t("سبب فك الربط (يُحفظ في سجل التدقيق):", "Reason for unbinding (kept in the audit log):"));
    if (!reason?.trim()) return;
    if (await act(async () => { await rpc("revoke_attendance_device", { p_id: r.id, p_reason: reason }); return true; }, t("تم فك ربط الجهاز — يمكن للموظف ربط جهاز جديد", "Device unbound"))) d.reload();
  }
  async function decide(r, ok) {
    if (await act(async () => { await rpc("decide_attendance_device", { p_id: r.id, p_approve: ok, p_reason: null }); return true; }, ok ? t("تم اعتماد الجهاز", "Device approved") : t("رُفض الجهاز", "Device rejected"))) d.reload();
  }
  // platform attestation at binding (0049; only when the server runs ATTEST_MODE=log|enforce)
  const ATTEST = { verified: ["ok", t("تطبيق موثّق", "Attested app")], failed: ["bad", t("فشل التحقق من التطبيق", "Attestation failed")],
    missing: ["warn", t("بلا توثيق", "Not attested")], unverified: ["", t("توثيق غير مفحوص", "Attestation not checked")] };
  const KIND = { active: ["ok", t("مرتبط", "Bound")], pending: ["warn", t("بانتظار الاعتماد", "Awaiting approval")], revoked: ["", t("فُك ربطه", "Unbound")], rejected: ["bad", t("مرفوض", "Rejected")] };
  return (
    <Panel pad={false} title={t("أجهزة الموظفين", "Employee devices")}>
      <div className="muted" style={{ padding: "8px 12px", fontSize: 12 }}>{t("لكل موظف جهاز واحد مرتبط. لتغيير الهاتف: «فك الربط» ثم يربط الموظف هاتفه الجديد من التطبيق.", "One bound device per employee. To change phones: unbind, then the employee binds the new phone in the app.")}</div>
      <Table rows={d.data} loading={d.loading} empty={t("لم يربط أي موظف جهازاً بعد", "No devices yet")} columns={[
        { key: "employee", label: t("الموظف", "Employee"), primary: true },
        { key: "label", label: t("الجهاز", "Device"), render: (r) => <>{r.label || "—"} <span className="muted mono" style={{ fontSize: 11 }}>{r.platform}</span></> },
        { key: "registered_at", label: t("تاريخ الربط", "Bound on"), render: (r) => fmtDateTime(r.registered_at) },
        { key: "last_used_at", label: t("آخر بصمة", "Last punch"), render: (r) => (r.last_used_at ? fmtDateTime(r.last_used_at) : "—") },
        { key: "status", label: t("الحالة", "Status"), render: (r) => <><Badge kind={KIND[r.status]?.[0]}>{KIND[r.status]?.[1]}</Badge>{r.revoke_reason && <div className="muted" style={{ fontSize: 11 }}>{r.revoke_reason}</div>}
          {r.attestation_status && <div title={(r.attestation?.reasons || []).join(" · ")}><Badge kind={ATTEST[r.attestation_status]?.[0]}>{ATTEST[r.attestation_status]?.[1]}</Badge></div>}</> },
        { key: "act", label: "", render: (r) => <span className="row" style={{ gap: 4 }}>
          {r.status === "pending" && <><button className="btn sm primary" disabled={busy} onClick={() => decide(r, true)}>{t("اعتماد", "Approve")}</button>
            <button className="btn sm" disabled={busy} onClick={() => decide(r, false)}>{t("رفض", "Reject")}</button></>}
          {["active", "pending"].includes(r.status) && <button className="btn sm danger" disabled={busy} onClick={() => revoke(r)}>{t("فك الربط", "Unbind")}</button>}</span> }]} />
    </Panel>
  );
}

const FLAG = (t) => ({ impossible_travel: t("تنقل غير ممكن", "Impossible travel"), clock_skew: t("ساعة الجهاز غير مضبوطة", "Device clock skew"), mock_location: t("موقع وهمي", "Mock location") });
function ReviewQueue() {
  const { t } = useApp();
  const [act, busy] = useAction();
  const d = useData(() => rpc("attendance_review_queue"), []);
  async function decide(r, ok) {
    const note = ok ? null : window.prompt(t("سبب رفض البصمة:", "Reason for rejecting the punch:"));
    if (!ok && !note?.trim()) return;
    if (await act(async () => { await rpc("review_attendance_punch", { p_id: r.id, p_accept: ok, p_note: note }); return true; }, ok ? t("قُبلت البصمة", "Punch accepted") : t("رُفضت البصمة", "Punch rejected"))) d.reload();
  }
  return (
    <Panel pad={false} title={t("بصمات تحتاج مراجعة", "Punches to review")}>
      <div className="muted" style={{ padding: "8px 12px", fontSize: 12 }}>{t("بصمات قُبلت من داخل الموقع لكن فيها ما يستدعي التحقق. لا تُحتسب في الحضور حتى تُقبل.", "Punches from inside a site with something to check. They do not count until accepted.")}</div>
      <Table rows={d.data} loading={d.loading} empty={t("لا توجد بصمات تحتاج مراجعة ✓", "Nothing to review ✓")} columns={[
        { key: "employee_name", label: t("الموظف", "Employee"), primary: true, render: (r) => `${r.employee_code} — ${r.employee_name}` },
        { key: "punched_at", label: t("الوقت", "Time"), render: (r) => <>{fmtDateTime(r.punched_at)} · {r.punch_type === "in" ? t("دخول", "In") : t("خروج", "Out")}</> },
        { key: "site_name", label: t("الموقع", "Site"), render: (r) => <>{r.site_name} <span className="muted">({Math.round(r.distance_m)} م ±{Math.round(r.accuracy_m)})</span>{r.lat != null && <> · <a href={mapLink(r.lat, r.lng)} target="_blank" rel="noreferrer">↗</a></>}</> },
        { key: "flags", label: t("السبب", "Reason"), render: (r) => r.flags.map((f) => <Badge key={f} kind="warn">{FLAG(t)[f] || f}</Badge>) },
        { key: "act", label: "", render: (r) => <span className="row" style={{ gap: 4 }}><button className="btn sm primary" disabled={busy} onClick={() => decide(r, true)}>{t("قبول", "Accept")}</button>
          <button className="btn sm danger" disabled={busy} onClick={() => decide(r, false)}>{t("رفض", "Reject")}</button></span> }]} />
    </Panel>
  );
}

/** HR dashboard card: today's attendance (null when the user lacks attendance.view or nothing is tracked) */
export function useAttendanceToday(orgId) {
  return useData(() => rpc("attendance_today").catch(() => null), [orgId]);
}

