// Fixed assets (الأصول الثابتة): the depreciation schedule, the same rules as
// asset_dep_schedule() / _asset_accum_at() in supabase/migrations/0047_fixed_assets.sql
// (the database is authoritative — tests/assets.test.js checks both give the same figures).
//   proration: next_month (from the month after the in-service month, full months),
//              same_month (from the in-service month), daily (the first month by days)
//   straight line: M = round((cost − residual − base) / remaining months, 2) per month,
//                  the month reaching the end of the life takes the rest
//   declining balance: max(NBV × factor / life, rest / remaining months) — never below the residual

/** round half away from zero to 2 decimals (as Postgres round(numeric, 2)) */
export function round2(x) {
  const n = Number(x) || 0;
  const s = Math.sign(n) || 1;
  return (s * Math.round(Math.abs(n) * 100 + 1e-7)) / 100;
}

const pad = (n) => String(n).padStart(2, "0");
const ym = (d) => { const [y, m] = String(d).slice(0, 10).split("-").map(Number); return { y, m, day: Number(String(d).slice(8, 10)) || 1 }; };
const monthIndex = (d) => { const { y, m } = ym(d); return y * 12 + (m - 1); };
const fromIndex = (i) => `${Math.floor(i / 12)}-${pad((i % 12) + 1)}-01`;
const daysIn = (i) => new Date(Date.UTC(Math.floor(i / 12), (i % 12) + 1, 0)).getUTCDate();

/** first day of the month of a YYYY-MM-DD date */
export const monthOf = (d) => fromIndex(monthIndex(d));
/** last day of the month of a YYYY-MM-DD date */
export const monthEnd = (d) => { const i = monthIndex(d); return `${fromIndex(i).slice(0, 8)}${pad(daysIn(i))}`; };
/** the month before / after (first days) */
export const addMonths = (d, n) => fromIndex(monthIndex(d) + n);

/**
 * The schedule: [{ period: "YYYY-MM-01", amount, accumulated }] (accumulated includes the base).
 * a: { cost, residual, life, method, dbFactor, inService, proration, baseDate, baseAccum }, until: last period wanted
 */
export function assetSchedule(a, until = null) {
  const cost = Number(a.cost) || 0, life = Number(a.life) || 0;
  const total = round2(cost - (Number(a.residual) || 0));
  const method = a.method || "straight_line";
  if (method === "none" || life <= 0 || !a.inService || total <= 0) return [];
  let start = monthIndex(a.inService), f = 1;
  if (a.proration === "next_month") start += 1;
  else if (a.proration === "daily") { const dim = daysIn(start); f = (dim - ym(a.inService).day + 1) / dim; }
  let acc = 0, k0 = 0, ub = 0;
  if (a.baseDate) {
    acc = round2(a.baseAccum || 0);
    const k = monthIndex(a.baseDate) - start;
    if (k >= 0) { k0 = k + 1; ub = Math.min(life, f + k); }
  }
  if (acc >= total) return [];
  const rem = life - ub;
  const m = rem > 0 ? round2((total - acc) / rem) : round2(total - acc);
  const untilIdx = until ? monthIndex(until) : Infinity;
  const out = [];
  let uprev = ub;
  for (let k = k0; ; k++) {
    const idx = start + k;
    if (idx > untilIdx) break;
    const frac = k === 0 ? f : 1;
    const u = Math.min(life, f + k);
    let amt;
    if (method === "declining_balance") {
      const db = round2(((cost - acc) * (Number(a.dbFactor) || 2) / life) * frac);
      const sl = life - uprev > 0 ? round2(((total - acc) / (life - uprev)) * frac) : round2(total - acc);
      amt = Math.max(db, sl);
    } else {
      amt = round2(m * frac);
    }
    if (u >= life || rem <= 0 || amt > round2(total - acc)) amt = round2(total - acc);
    acc = round2(acc + amt);
    out.push({ period: fromIndex(idx), amount: amt, accumulated: acc });
    if (acc >= total) break;
    uprev = u;
    if (out.length > 2400) break;     // safety
  }
  return out;
}

/** expected accumulated depreciation at the end of a month */
export function accumAtMonthEnd(a, period) {
  const s = assetSchedule(a, period);
  if (s.length) return s[s.length - 1].accumulated;
  return a.baseDate ? round2(a.baseAccum || 0) : 0;
}

/** expected accumulated depreciation on a disposal date (next_month charges the month, same_month does not, daily by days) */
export function accumAtDate(a, date) {
  const p = monthOf(date);
  if (a.proration === "next_month") return accumAtMonthEnd(a, p);
  const prev = accumAtMonthEnd(a, addMonths(p, -1));
  if (a.proration === "same_month") return prev;
  const row = assetSchedule(a, p).find((r) => r.period === p);
  if (!row) return prev;
  const dim = daysIn(monthIndex(p));
  const first = monthOf(a.inService) === p ? ym(a.inService).day : 1;
  const day = ym(date).day;
  return round2(prev + round2(row.amount * ((day - first + 1) / (dim - first + 1))));
}

/** disposal figures: true-up, accumulated removed, NBV and gain (+) / loss (−) */
export function disposalFigures(a, date, proceeds = 0, booked = 0) {
  const expected = a.method === "none" ? booked : Math.min(accumAtDate(a, date), round2(a.cost - (a.residual || 0)));
  const accum = round2(expected);
  const nbv = round2(a.cost - accum);
  return { adjustment: round2(accum - booked), accum, nbv, gainLoss: round2((Number(proceeds) || 0) - nbv) };
}

/** a register row (asset_register / asset_detail) → the calculator's input */
export const toCalc = (r, proration) => ({
  cost: Number(r.cost) || 0, residual: Number(r.residual_value) || 0, life: Number(r.life_months) || 0, method: r.method,
  dbFactor: Number(r.db_factor) || 2, inService: r.in_service_date, proration: r.proration || proration || "next_month",
  baseDate: r.base_date || null, baseAccum: Number(r.base_accum) || 0,
});

export const STATUSES = ["draft", "in_service", "fully_depreciated", "disposed", "written_off"];
export const METHODS = ["straight_line", "declining_balance", "none"];
export const PRORATIONS = ["next_month", "same_month", "daily"];

/** totals of register rows held on the date */
export function registerTotals(rows) {
  const held = (rows || []).filter((r) => r.held);
  const sum = (k) => round2(held.reduce((n, r) => n + Number(r[k] || 0), 0));
  return { count: held.length, cost: sum("cost"), accum: sum("accum"), nbv: sum("nbv") };
}

/** movement report rows → their totals and whether each row adds up */
export function movementTotals(rows) {
  const keys = ["cost_open", "additions", "disposals", "cost_close", "accum_open", "charge", "accum_disposals", "accum_close", "nbv_open", "nbv_close"];
  const total = Object.fromEntries(keys.map((k) => [k, round2((rows || []).reduce((n, r) => n + Number(r[k] || 0), 0))]));
  const ok = (r) => round2(Number(r.cost_open) + Number(r.additions) - Number(r.disposals)) === round2(r.cost_close)
    && round2(Number(r.accum_open) + Number(r.charge) - Number(r.accum_disposals)) === round2(r.accum_close);
  return { total, balanced: (rows || []).every(ok) };
}
