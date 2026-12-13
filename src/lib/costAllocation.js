// Payroll cost allocation (employee_project_allocations). The database is
// authoritative (0033_payroll_cost_allocation.sql: ≤ 100% on any date, no two
// overlapping rows on the same project, new rows only on active projects);
// these mirror the rules for live totals and the «الرجاء إكمال ما يلي» list.

const r2 = (n) => Math.round((Number(n) + Number.EPSILON) * 100) / 100;

/** first day of the month of an ISO date (the default "valid from") */
export const monthStart = (day) => `${String(day).slice(0, 7)}-01`;

/** rows whose validity covers the day */
export const activeOn = (rows, day) =>
  (rows || []).filter((r) => r.valid_from && r.valid_from <= day && (!r.valid_to || r.valid_to >= day));

/** total % active on the day */
export const totalOn = (rows, day) => r2(activeOn(rows, day).reduce((n, r) => n + Number(r.pct || 0), 0));

/** highest total over time ({ day, total }) — the total only changes where a range starts */
export function peakTotal(rows) {
  let best = { day: null, total: 0 };
  for (const d of new Set((rows || []).map((r) => r.valid_from).filter(Boolean))) {
    const total = totalOn(rows, d);
    if (total > best.total) best = { day: d, total };
  }
  return best;
}

const overlaps = (a, b) => a.valid_from <= (b.valid_to || "9999-12-31") && (a.valid_to || "9999-12-31") >= b.valid_from;

/**
 * Problems in one employee's allocation rows, as issues for useIssues().check:
 * { key: row key, msg }. Rows: { key, id?, project_id, pct, valid_from, valid_to, orig_project_id? }.
 * projects: [{ id, label, status }]
 */
export function allocationIssues(rows, projects, t) {
  const out = [];
  const name = (id) => (projects || []).find((p) => p.id === id)?.label || "—";
  (rows || []).forEach((r, i) => {
    const n = i + 1;
    const pct = Number(r.pct);
    if (!r.project_id) out.push({ key: r.key, msg: t(`السطر ${n}: اختر المشروع`, `Row ${n}: choose the project`) });
    if (!(pct > 0 && pct <= 100)) out.push({ key: r.key, msg: t(`السطر ${n}: النسبة بين 0.01 و100`, `Row ${n}: the share is between 0.01 and 100`) });
    if (!r.valid_from) out.push({ key: r.key, msg: t(`السطر ${n}: أدخل تاريخ البداية`, `Row ${n}: enter the start date`) });
    if (r.valid_from && r.valid_to && r.valid_to < r.valid_from) out.push({ key: r.key, msg: t(`السطر ${n}: تاريخ النهاية قبل تاريخ البداية`, `Row ${n}: the end date is before the start date`) });
    const p = (projects || []).find((x) => x.id === r.project_id);
    const isNew = !r.id || r.project_id !== r.orig_project_id;
    if (p && isNew && p.status !== "active") out.push({ key: r.key, msg: t(`السطر ${n}: المشروع «${p.label}» غير نشط — اختر مشروعاً نشطاً`, `Row ${n}: project "${p.label}" is not active — choose an active project`) });
  });
  const valid = (rows || []).filter((r) => r.project_id && r.valid_from && Number(r.pct) > 0);
  valid.forEach((a, i) => valid.slice(i + 1).forEach((b) => {
    if (a.project_id === b.project_id && overlaps(a, b)) {
      out.push({ key: b.key, msg: t(`فترتان متداخلتان على المشروع «${name(a.project_id)}» — اجعل نهاية الأولى قبل بداية الثانية`, `Two overlapping ranges on project "${name(a.project_id)}" — end the first before the second starts`) });
    }
  }));
  const peak = peakTotal(valid);
  if (peak.total > 100) out.push(t(`مجموع النسب ${peak.total}% في ${peak.day} — لا يتجاوز 100%`, `The shares add up to ${peak.total}% on ${peak.day} — at most 100%`));
  return out;
}

/** «يُحمَّل على المصروفات العامة: 20%» — what is left over on the day (null when nothing is allocated) */
export function remainderOn(rows, day) {
  if (!activeOn(rows, day).length) return null;
  return r2(Math.max(0, 100 - totalOn(rows, day)));
}
