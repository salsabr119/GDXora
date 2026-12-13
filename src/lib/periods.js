// Date ranges for the dashboard period selector (pure, UTC-safe, ISO "YYYY-MM-DD" strings).

const pad = (n) => String(n).padStart(2, "0");
const ymd = (y, m, d) => `${y}-${pad(m)}-${pad(d)}`;
const parts = (s) => String(s).slice(0, 10).split("-").map(Number);       // [y, m, d]
/** last day of month m (1..12) in year y */
export const lastDay = (y, m) => new Date(Date.UTC(y, m, 0)).getUTCDate();
/** shift a (year, month) pair by n months → [y, m] */
function shift(y, m, n) {
  const k = y * 12 + (m - 1) + n;
  return [Math.floor(k / 12), (k % 12) + 1];
}

export const MONTHS_AR = ["يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"];
export const MONTHS_EN = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
/** "2026-09" → «سبتمبر 2026» / "September 2026" */
export function monthLabel(ym, lang = "ar") {
  const [y, m] = parts(`${ym}-01`);
  return `${(lang === "en" ? MONTHS_EN : MONTHS_AR)[m - 1]} ${y}`;
}

/** the n months up to and including today's month, newest first: ["2026-12", "2026-11", …] */
export function recentMonths(today, n = 24) {
  const [y, m] = parts(today);
  return Array.from({ length: n }, (_, i) => { const [a, b] = shift(y, m, -i); return `${a}-${pad(b)}`; });
}

/**
 * Month (1..12) the fiscal year starts in, read from the company's fiscal periods
 * (monthly rows added a year at a time): the month of the earliest period. No periods → January.
 */
export function fiscalStartMonth(periods) {
  const starts = (periods || []).map((p) => p?.start_date).filter(Boolean).sort();
  return starts.length ? parts(starts[0])[1] : 1;
}

/** first day of the fiscal year that contains `today` */
export function fiscalYearStart(today, startMonth = 1) {
  const [y, m] = parts(today);
  return ymd(m >= startMonth ? y : y - 1, startMonth, 1);
}

/** first day of the fiscal quarter (3-month block from the fiscal year start) that contains `today` */
export function fiscalQuarterStart(today, startMonth = 1) {
  const [y, m] = parts(today);
  const into = (m - startMonth + 12) % 12;                 // months since the fiscal year began
  const [qy, qm] = shift(y, m, -(into % 3));
  return ymd(qy, qm, 1);
}

export const PERIOD_KINDS = ["month", "pick", "quarter", "year"];

/** a stored/user selection made safe: { kind, month } with month "YYYY-MM" for kind "pick" */
export function normalizeSelection(sel, today) {
  const kind = PERIOD_KINDS.includes(sel?.kind) ? sel.kind : "month";
  if (kind !== "pick") return { kind };
  const month = /^\d{4}-(0[1-9]|1[0-2])$/.test(sel?.month || "") ? sel.month : null;
  if (!month || month > String(today).slice(0, 7)) return { kind: "month" };   // invalid or in the future
  return { kind, month };
}

/**
 * Period → { from, to } (inclusive). "Current" periods run to today (to date);
 * a picked past month runs to its last day.
 *   month   — 1st of the current month … today
 *   pick    — the whole chosen month (capped at today)
 *   quarter — current fiscal quarter … today
 *   year    — current fiscal year … today
 */
export function periodRange(sel, today, startMonth = 1) {
  const s = normalizeSelection(sel, today);
  const t = String(today).slice(0, 10);
  if (s.kind === "pick") {
    const [y, m] = parts(`${s.month}-01`);
    const end = ymd(y, m, lastDay(y, m));
    return { from: ymd(y, m, 1), to: end < t ? end : t };
  }
  if (s.kind === "quarter") return { from: fiscalQuarterStart(t, startMonth), to: t };
  if (s.kind === "year") return { from: fiscalYearStart(t, startMonth), to: t };
  return { from: `${t.slice(0, 8)}01`, to: t };
}

/** whole days from date a to date b (b − a) */
export function daysBetween(a, b) {
  const [ay, am, ad] = parts(a); const [by, bm, bd] = parts(b);
  return Math.round((Date.UTC(by, bm - 1, bd) - Date.UTC(ay, am - 1, ad)) / 86400000);
}

/** days an invoice is past due as of `today` (0 when settled, not issued, a credit note, or not yet due) */
export function daysOverdue(inv, today) {
  if (!inv || inv.status !== "issued" || inv.doc_type === "credit_note") return 0;
  if (Number(inv.net_payable) - Number(inv.amount_paid) <= 0) return 0;
  return Math.max(0, daysBetween(inv.due_date || inv.issue_date, today));
}

/**
 * Open receivables from issued invoices (net payable − paid; credit notes excluded, as in ar_aging):
 * { total, overdue, over60, count } — overdue = past due date, over60 = more than 60 days past due.
 */
export function arSummary(invoices, today) {
  const r = { total: 0, overdue: 0, over60: 0, count: 0 };
  for (const i of invoices || []) {
    if (i.status && i.status !== "issued") continue;
    if (i.doc_type === "credit_note") continue;
    const bal = Number(i.net_payable) - Number(i.amount_paid);
    if (!(bal > 0)) continue;
    const late = daysBetween(i.due_date || i.issue_date, today);
    r.total += bal; r.count += 1;
    if (late > 0) r.overdue += bal;
    if (late > 60) r.over60 += bal;
  }
  for (const k of ["total", "overdue", "over60"]) r[k] = Math.round(r[k] * 100) / 100;
  return r;
}
