// Attendance helpers for the UI: time math, day status and overtime pay. The database is authoritative
// (_attendance_days / _payroll_add_line in 0046); these mirror it exactly and are tested on the same numbers.

/** "HH:MM" (or "HH:MM:SS") → minutes after midnight; null when empty / invalid */
export function toMinutes(hhmm) {
  const m = /^(\d{1,2}):(\d{2})(?::\d{2})?$/.exec(String(hhmm ?? "").trim());
  if (!m) return null;
  const h = Number(m[1]), mi = Number(m[2]);
  return h < 24 && mi < 60 ? h * 60 + mi : null;
}
/** minutes → "H:MM" (durations; negative shown with a minus) */
export function fmtMinutes(n) {
  const v = Math.round(Number(n) || 0), a = Math.abs(v);
  return `${v < 0 ? "-" : ""}${Math.floor(a / 60)}:${String(a % 60).padStart(2, "0")}`;
}
/** span between two clock times; an end at or before the start is the next day */
export function spanMinutes(start, end) {
  const s = toMinutes(start), e = toMinutes(end);
  if (s === null || e === null) return null;
  return e > s ? e - s : e + 1440 - s;
}

/** the expected minutes of a working day: shift length − break (no shift: daily hours), at most the Ramadan hours */
export function expectedMinutes({ shift, dailyHours = 8, ramadanHours = null, ramadanReduced = true }) {
  const normal = shift ? spanMinutes(shift.start, shift.end) - (shift.breakMinutes || 0) : Math.round(dailyHours * 60);
  return ramadanHours && ramadanReduced ? Math.min(normal, Math.round(ramadanHours * 60)) : normal;
}

/**
 * One day, as _attendance_days computes it. Times are minutes after the shift day's midnight (an out on
 * the next day is > 1440). dayType: workday | weekend | holiday; onLeave: approved leave; past: the day is over.
 */
export function computeDay({ dayType = "workday", onLeave = false, excused = false, past = true, shift = null,
  dailyHours = 8, ramadanHours = null, ramadanReduced = true, firstIn = null, lastOut = null, punches = 0 }) {
  const workday = dayType === "workday";
  const brk = shift?.breakMinutes || 0, grace = shift?.graceMinutes || 0;
  const expected = !workday || onLeave ? 0 : expectedMinutes({ shift, dailyHours, ramadanHours, ramadanReduced });
  const worked = punches >= 2 ? Math.max(0, lastOut - firstIn - brk) : 0;
  const start = shift ? toMinutes(shift.start) : null;
  const counts = workday && !onLeave && start !== null;
  const late = counts && punches >= 1 && firstIn > start + grace ? firstIn - start : 0;
  const end = start !== null ? start + expected + brk : null;
  const early = counts && punches >= 2 && lastOut < end ? end - lastOut : 0;
  const overtime = punches < 2 || onLeave ? 0 : !workday ? worked : Math.max(0, worked - expected);
  const status = onLeave ? "on_leave" : dayType === "holiday" ? "holiday" : dayType === "weekend" ? "weekend"
    : punches === 0 ? (excused ? "excused" : past ? "absent" : "none")
      : punches === 1 ? "incomplete" : late > 0 ? "late" : early > 0 ? "early_leave" : "present";
  return { expected, worked, late, early, overtime, status, code: STATUS_CODE[status] };
}

export const STATUS_CODE = { on_leave: "V", holiday: "H", weekend: "W", excused: "X", absent: "A", incomplete: "I",
  late: "L", early_leave: "E", present: "P", none: "" };

/** the grid legend */
export const STATUS_LEGEND = (t) => [
  ["P", t("حاضر", "Present"), "ok"], ["L", t("متأخر", "Late"), "warn"], ["E", t("انصراف مبكر", "Early leave"), "warn"],
  ["A", t("غائب", "Absent"), "bad"], ["X", t("غياب بعذر", "Excused"), "info"], ["I", t("بصمة ناقصة", "Missing punch"), "warn"],
  ["V", t("إجازة", "Leave"), "info"], ["H", t("عطلة رسمية", "Holiday"), ""], ["W", t("راحة أسبوعية", "Weekend"), ""],
];

/** overtime pay (art. 107): minutes × basic ÷ (month days × day hours × 60) × rate, to the halala */
export function overtimePay(minutes, basic, { rate = 1.5, monthDays = 30, dayHours = 8 } = {}) {
  return Math.round((Number(minutes) * Number(basic) * rate / (monthDays * dayHours * 60) + Number.EPSILON) * 100) / 100;
}
/** the optional late deduction: minutes × basic ÷ (month days × day hours × 60) */
export function lateDeduction(minutes, basic, { monthDays = 30, dayHours = 8 } = {}) {
  return overtimePay(minutes, basic, { rate: 1, monthDays, dayHours });
}

/** the Sunday that starts the (Saudi) week of a YYYY-MM-DD date */
export function weekStart(ymd) {
  const d = new Date(`${ymd}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() - d.getUTCDay());
  return d.toISOString().slice(0, 10);
}
/** YYYY-MM-DD plus n days */
export function addDays(ymd, n) {
  const d = new Date(`${ymd}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}
/** every day of a YYYY-MM month */
export function monthDays(month) {
  const [y, m] = month.split("-").map(Number);
  const n = new Date(Date.UTC(y, m, 0)).getUTCDate();
  return Array.from({ length: n }, (_, i) => `${month}-${String(i + 1).padStart(2, "0")}`);
}

/**
 * Timesheet checks before saving: hours per day must be > 0 and the day's total ≤ the worked minutes.
 * entries: [{ key, work_date, project_id, hours }]; worked: { [date]: minutes }
 * @returns issues [{ key, msg }]
 */
export function timesheetIssues(entries, worked, t) {
  const out = [];
  const perDay = {};
  for (const e of entries) {
    if (!e.project_id) out.push({ key: e.key, msg: t("اختر المشروع لكل سطر", "Choose the project of every line") });
    const h = Number(e.hours);
    if (!(h > 0) || h > 24) out.push({ key: e.key, msg: t(`عدد الساعات في ${e.work_date} بين 0 و 24`, `Hours on ${e.work_date} are between 0 and 24`) });
    perDay[e.work_date] = (perDay[e.work_date] || 0) + (h > 0 ? h : 0);
  }
  for (const [d, h] of Object.entries(perDay)) {
    const cap = (worked[d] || 0) / 60;
    if (h > cap + 1e-9) out.push(t(`ساعات ${d} (${h}) أكثر من ساعات العمل المسجّلة بالحضور (${Math.round(cap * 100) / 100})`,
      `Hours on ${d} (${h}) exceed the worked hours recorded by attendance (${Math.round(cap * 100) / 100})`));
  }
  return out;
}

/**
 * The punch-import rows from an Excel sheet (employee code, date, in, out) → punches for record_punches:
 * out at or before in = the next day (work_date stays the row's date). Returns { punches, errors }.
 */
export function importRowsToPunches(rows, t) {
  const punches = [], errors = [];
  for (const { line, code, date, check_in, check_out } of rows) {
    if (!code) { errors.push(t(`سطر ${line}: رقم الموظف مطلوب`, `Row ${line}: the employee number is required`)); continue; }
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date || "")) { errors.push(t(`سطر ${line}: التاريخ غير صحيح`, `Row ${line}: invalid date`)); continue; }
    const i = toMinutes(check_in), o = toMinutes(check_out);
    if (check_in && i === null) errors.push(t(`سطر ${line}: وقت الدخول غير صحيح`, `Row ${line}: invalid check-in time`));
    if (check_out && o === null) errors.push(t(`سطر ${line}: وقت الخروج غير صحيح`, `Row ${line}: invalid check-out time`));
    if (i === null && o === null) continue;
    if (i !== null) punches.push({ employee_code: code, date, time: check_in, work_date: date, type: "in" });
    if (o !== null) punches.push({ employee_code: code, date: i !== null && o <= i ? addDays(date, 1) : date, time: check_out, work_date: date, type: "out" });
  }
  return { punches, errors };
}

/**
 * A BOQ item's label for the timesheet picker: «1.1 — حديد تسليح». An item without a number shows its
 * description only, and one without either a clear placeholder — never «null — …» (QA 2026-12-26).
 */
export function boqItemLabel(item, t) {
  const no = String(item?.item_no ?? "").trim();
  const desc = String(item?.description ?? "").trim();
  if (no && desc) return `${no} — ${desc}`;
  return no || desc || t("بند بلا رقم أو وصف", "Item without a number or description");
}

/** net worked minutes of a day as «H:MM» with the in / out times: «08:00–16:00 · 8:00»; "" when not worked */
export function dayHoursText(inTime, outTime, workedMinutes) {
  const span = inTime && outTime ? `${inTime}–${outTime}` : inTime || outTime || "";
  const net = Number(workedMinutes) > 0 ? fmtMinutes(workedMinutes) : "";
  return [span, net].filter(Boolean).join(" · ");
}
