// Saudi payroll formulas used by the UI (previews, EOSB calculator).
// The database is authoritative (generate_payroll / eosb_amount); these
// mirror it exactly and are covered by the same numbers in tests.
import { today } from "./format.js";

export const GOSI_DEFAULTS = {
  minWage: 1500, maxWage: 45000,
  legacyAnnuity: 9.0, saned: 0.75, hazards: 2.0,
  // annuity % each side for employees under the 2024 Social Insurance Law
  newSchedule: [["2024-07-03", 9.0], ["2025-07-01", 9.5], ["2026-07-01", 10.0], ["2027-07-01", 10.5], ["2028-07-01", 11.0]],
};

const r2 = (n) => Math.round((n + Number.EPSILON) * 100) / 100;

export function annuityRate(scheme, onDate, s = GOSI_DEFAULTS) {
  if (scheme !== "new") return s.legacyAnnuity;
  let rate = s.legacyAnnuity;
  for (const [from, r] of s.newSchedule) if (from <= onDate) rate = r;
  return rate;
}

/** GOSI contributions for one month. */
export function gosi({ basic, housing, isSaudi, registered = true, scheme = "legacy", onDate }, s = GOSI_DEFAULTS) {
  if (!registered) return { wage: 0, employee: 0, employer: 0 };
  const wage = Math.min(Math.max(Number(basic) + Number(housing), s.minWage), s.maxWage);
  const ann = annuityRate(scheme, onDate || today(), s);
  return isSaudi
    ? { wage, employee: r2(wage * (ann + s.saned) / 100), employer: r2(wage * (ann + s.saned + s.hazards) / 100) }
    : { wage, employee: 0, employer: r2(wage * s.hazards / 100) };
}

/* ── end-of-service service length ─────────────────────────────────────────────────────────────
 * Service runs from the start date to the day AFTER the last working day (the last working day counts as
 * worked), measured on the calendar: whole years, then whole months, then the days left after the last
 * monthly anniversary (an anniversary that falls past a month's end — e.g. the 31st — lands on its last day).
 * Fraction of a year = years + months / 12 + days / 365.
 * 2021-12-14 → last day 2026-12-13 = exactly 5 years; → 2026-12-14 = 5 years 0 months 1 day.
 * Mirrored exactly by eosb_service() in the database (0052). The day-count convention is to be confirmed by HR.
 */
const ymd = (s) => String(s).slice(0, 10).split("-").map(Number);
const dayNo = (y, m, d) => Date.UTC(y, m - 1, d) / 86400000;
const monthDays = (y, m) => new Date(Date.UTC(y, m, 0)).getUTCDate();
/** start + n months, clamped to the target month's last day (as Postgres date + interval) */
function addMonths([y, m, d], n) {
  const t = (y * 12 + (m - 1)) + n;
  const ny = Math.floor(t / 12), nm = (t % 12) + 1;
  return [ny, nm, Math.min(d, monthDays(ny, nm))];
}

/** service length between a start date and the last working day (inclusive) */
export function serviceLength(start, lastDay) {
  if (!start || !lastDay) return { years: 0, months: 0, days: 0, totalDays: 0, fraction: 0 };
  const s = ymd(start), l = ymd(lastDay);
  const endNo = dayNo(...l) + 1;                                  // the day after the last working day
  const startNo = dayNo(...s);
  if (endNo <= startNo) return { years: 0, months: 0, days: 0, totalDays: 0, fraction: 0 };
  const e = new Date(endNo * 86400000);
  const ey = e.getUTCFullYear(), em = e.getUTCMonth() + 1;
  let months = (ey - s[0]) * 12 + (em - s[1]);
  while (months > 0 && dayNo(...addMonths(s, months)) > endNo) months -= 1;
  const days = endNo - dayNo(...addMonths(s, months));
  const years = Math.floor(months / 12);
  return { years, months: months % 12, days, totalDays: endNo - startNo, fraction: years + (months % 12) / 12 + days / 365 };
}

/** share of the full award on resignation (art. 85): none under 2 years, ⅓ for 2–5, ⅔ for 5–10, full at 10+ */
export const resignationFactor = (years) => (years < 2 ? 0 : years < 5 ? 1 / 3 : years < 10 ? 2 / 3 : 1);

// round(num / den) half away from zero on integers (num, den > 0)
const roundDiv = (num, den) => Math.floor((2 * num + den) / (2 * den));

/**
 * End-of-service award — Labour Law art. 84/85.
 * Half a month's wage for each of the first five years, a full month's wage for each year after; fractions
 * of a year pro rata (art. 84). Resignation: resignationFactor (art. 85). Article 80 dismissal: nothing.
 * Computed on whole units, exactly like eosb_amount() in the database: u = months × 365 + days × 12
 * (= years × 4380); full award = wage × x / 8760, x = u up to five years, 2u − 21900 beyond; one rounding.
 * @param {number} wage  last monthly wage (basic + fixed allowances)
 * @param {string} start hire date (YYYY-MM-DD)
 * @param {string} end   last working day (counts as worked)
 * @param {string} reason resignation | employer_termination | contract_end | article_80 | …
 */
export function eosb(wage, start, end, reason) {
  const svc = serviceLength(start, end);
  const service = { years: svc.years, months: svc.months, days: svc.days };
  const u = (svc.years * 12 + svc.months) * 365 + svc.days * 12;
  if (svc.totalDays <= 0 || u <= 0) return { years: 0, service, full: 0, factor: 0, amount: 0 };
  const x = u <= 21900 ? u : 2 * u - 21900;
  const [fn, fd] = reason === "article_80" ? [0, 1]
    : reason === "resignation" ? (u < 8760 ? [0, 1] : u < 21900 ? [1, 3] : u < 43800 ? [2, 3] : [1, 1]) : [1, 1];
  const cents = Math.round(Number(wage || 0) * 100);
  const sign = cents < 0 ? -1 : 1;
  const full = sign * roundDiv(Math.abs(cents) * x, 8760) / 100;
  const amount = fn === 0 ? 0 : sign * roundDiv(Math.abs(cents) * x * fn, 8760 * fd) / 100;
  return { years: Math.round(svc.fraction * 1000) / 1000, service, full, factor: fn / fd, amount };
}
