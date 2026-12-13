// Role dashboards (pure): which views a user gets, the cash-forecast running balance,
// chart scaling and small labels. The figures come from dashboard_finance / dashboard_projects /
// dashboard_hr (Postgres, permission-checked there); this file only shapes them for display.

/** the views, in switcher order; `perms`: any one of them opens the view */
export const DASH_VIEWS = [
  { key: "general",  label: ["نظرة عامة", "Overview"], perms: null },
  { key: "finance",  label: ["المالية", "Finance"], perms: ["accounting.view", "finance.view"] },
  { key: "projects", label: ["المشاريع", "Projects"], perms: ["projects.view"] },
  { key: "hr",       label: ["الموارد البشرية", "HR"], perms: ["hr.view"] },
];

/**
 * Views the user may open, from their permissions (`can(perm)`): always «نظرة عامة», then each
 * role view whose permissions they hold → ["general", "finance", …].
 *   finance  — accounting.view or finance.view (owner, admin, accountant, finance manager)
 *   projects — projects.view (project manager, owner, admin)
 *   hr       — hr.view (HR, owner, admin)
 */
export function dashboardViews(can) {
  const has = typeof can === "function" ? can : () => false;
  return DASH_VIEWS.filter((v) => !v.perms || v.perms.some((p) => has(p))).map((v) => v.key);
}

/**
 * The view to open: the user's remembered choice when still allowed; otherwise the one role view
 * when there is exactly one (the accountant lands on «المالية», the HR officer on «الموارد البشرية»),
 * and «نظرة عامة» for users who qualify for several (owner, admin) or none.
 */
export function pickView(stored, views) {
  const list = views && views.length ? views : ["general"];
  if (stored && list.includes(stored)) return stored;
  const roles = list.filter((v) => v !== "general");
  return roles.length === 1 ? roles[0] : "general";
}

const r2 = (n) => Math.round(Number(n || 0) * 100) / 100;

/**
 * Running balance of the weekly forecast (weeks from dashboard_finance().forecast:
 * { week, start, end, in, out, payroll }), starting from today's cash (null → 0, `hasCash` false).
 * → { rows: [{ …week, net, balance }], totals: { in, out, payroll, net }, end, low: { week, balance }, firstNegative }
 */
export function cashForecast(cash, weeks) {
  let bal = Number(cash || 0);
  const rows = [...(weeks || [])].sort((a, b) => Number(a.week) - Number(b.week)).map((w) => {
    const net = r2(Number(w.in || 0) - Number(w.out || 0) - Number(w.payroll || 0));
    bal = r2(bal + net);
    return { ...w, net, balance: bal };
  });
  const totals = rows.reduce((s, w) => ({ in: r2(s.in + Number(w.in || 0)), out: r2(s.out + Number(w.out || 0)),
    payroll: r2(s.payroll + Number(w.payroll || 0)), net: r2(s.net + w.net) }), { in: 0, out: 0, payroll: 0, net: 0 });
  let low = null;
  for (const w of rows) if (!low || w.balance < low.balance) low = { week: w.week, start: w.start, balance: w.balance };
  const neg = rows.find((w) => w.balance < 0);
  return { rows, totals, start: r2(cash || 0), hasCash: cash !== null && cash !== undefined,
           end: rows.length ? rows[rows.length - 1].balance : r2(cash || 0), low, firstNegative: neg ? neg.week : null };
}

/** a "nice" step (1, 2, 2.5 or 5 × 10ⁿ) for about `count` intervals over `span` */
function niceStep(span, count) {
  const raw = span / Math.max(1, count);
  const mag = 10 ** Math.floor(Math.log10(raw));
  const f = raw / mag;
  return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * mag;
}

/**
 * Value axis for a bar chart: always includes 0 (bars grow from the baseline), rounded outwards
 * to nice ticks. values: numbers (any sign) → { min, max, step, ticks }. All zero / empty → 0…1.
 */
export function niceScale(values, count = 4) {
  const v = (values || []).map(Number).filter((n) => Number.isFinite(n));
  let lo = Math.min(0, ...v), hi = Math.max(0, ...v);
  if (lo === 0 && hi === 0) return { min: 0, max: 1, step: 0.25, ticks: [0, 0.25, 0.5, 0.75, 1] };
  const step = niceStep(hi - lo, count);
  lo = Math.floor(lo / step) * step;
  hi = Math.ceil(hi / step) * step;
  const ticks = [];
  for (let x = lo; x <= hi + step / 2; x += step) ticks.push(Math.round(x * 1e6) / 1e6);
  return { min: lo, max: hi, step, ticks };
}

/**
 * Geometry for a grouped bar chart of `n` categories × `k` series inside a plot `width` × `height`.
 * `rtl`: the first category sits on the right (time reads right-to-left in Arabic).
 * → { x(i, j) → left edge of bar j in category i, bw: bar width, y(v) → pixel, zero: baseline y }
 */
export function barLayout({ n, k = 1, width, height, scale, rtl = false, gap = 2 }) {
  const slot = width / Math.max(1, n);
  const pad = Math.min(slot * 0.2, 12);
  const bw = Math.max(1, (slot - pad * 2 - gap * (k - 1)) / Math.max(1, k));
  const span = scale.max - scale.min || 1;
  const y = (v) => height - ((Number(v || 0) - scale.min) / span) * height;
  const x = (i, j = 0) => {
    const col = rtl ? n - 1 - i : i;
    const jj = rtl ? k - 1 - j : j;
    return col * slot + pad + jj * (bw + gap);
  };
  return { x, bw, y, zero: y(0), slot };
}

/** short axis label: 1250000 → "1.25M", 45000 → "45K", -3000 → "-3K" */
export function shortNum(n) {
  const v = Number(n || 0), a = Math.abs(v);
  const f = (x) => String(Math.round(x * 100) / 100);
  if (a >= 1e6) return `${f(v / 1e6)}M`;
  if (a >= 1e3) return `${f(v / 1e3)}K`;
  return f(v);
}

/** aging buckets in display order (keys of dashboard_finance().ar / .ap) */
export const AGING_BUCKETS = [
  { key: "current", ar: "غير مستحق", en: "Not due" },
  { key: "d30", ar: "1–30 يوماً", en: "1–30 days" },
  { key: "d60", ar: "31–60 يوماً", en: "31–60 days" },
  { key: "d90", ar: "61–90 يوماً", en: "61–90 days" },
  { key: "over90", ar: "أكثر من 90", en: "Over 90" },
];

/** aging object → rows with the share of the total (%) for the bar under each bucket */
export function agingRows(b) {
  const total = Number(b?.total || 0);
  return AGING_BUCKETS.map((x) => {
    const amount = Number(b?.[x.key] || 0);
    return { ...x, amount, share: total > 0 ? Math.round((amount / total) * 1000) / 10 : 0 };
  });
}

export const LEAVE_TYPES = {
  annual: ["سنوية", "Annual"], sick: ["مرضية", "Sick"], unpaid: ["بدون راتب", "Unpaid"], maternity: ["أمومة", "Maternity"],
  hajj: ["حج", "Hajj"], marriage: ["زواج", "Marriage"], bereavement: ["وفاة", "Bereavement"], other: ["أخرى", "Other"],
};
export const DOC_TYPES = { id: ["الهوية / الإقامة", "ID / iqama"], passport: ["جواز السفر", "Passport"], contract: ["عقد العمل", "Employment contract"] };

/** "2026-11" → «11-2026» (payroll periods and chart months, same order as DD-MM-YYYY) */
export const periodLabel = (p) => (/^\d{4}-\d{2}$/.test(p || "") ? `${p.slice(5)}-${p.slice(0, 4)}` : p || "—");
