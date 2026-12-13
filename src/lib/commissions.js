// Referral commissions (عمولات الوسطاء): pure helpers for the screens. The rules that count — accrual,
// validity, idempotency, ledger, approval, payout — live in Postgres (0042_commissions.sql); these mirror
// them only to preview and to validate a form before it is sent.

/** when the commission is due → what it is a percentage of */
export const TRIGGERS = ["on_award", "on_advance", "milestones", "per_invoice", "per_collection"];
export const MILESTONE_ON = ["award", "advance", "completion", "manual"];

export const basisFor = (trigger) => (trigger === "per_invoice" ? "invoiced" : trigger === "per_collection" ? "collected" : "contract_value");

/** round to halalas, half away from zero (as Postgres round(numeric, 2)) */
export function round2(n) {
  const v = Number(n) || 0;
  return (Math.sign(v) * Math.round(Math.abs(v) * 100 + 1e-7)) / 100;
}

/**
 * The commission on a base and its split (as commission_split() in SQL):
 * total = base × rate %, second = total × share %, the agent takes the rest (and the rounding).
 */
export function splitCommission(base, rate, share = 0) {
  const total = round2((Number(base) || 0) * (Number(rate) || 0) / 100);
  const second = round2(total * (Number(share) || 0) / 100);
  return { total, second, agent: round2(total - second) };
}

/** each party's effective rate: 5 % split 50 → 2.5 % + 2.5 % */
export function partyRates(rate, share = 0) {
  const r = Number(rate) || 0, s = Number(share) || 0;
  return { agent: Math.round(r * (100 - s) * 100) / 10000, second: Math.round(r * s * 100) / 10000 };
}

export const milestoneTotal = (list) => Math.round((list || []).reduce((n, m) => n + (Number(m?.pct) || 0), 0) * 100) / 100;

/** active → expired once valid_to has passed (as commission_agreement_state() in SQL) */
export function agreementState(a, today) {
  if (!a) return "";
  if (a.status === "active" && a.valid_to && a.valid_to < today) return "expired";
  return a.status;
}

/** days until valid_to (null for open-ended) */
export function daysLeft(a, today) {
  if (!a?.valid_to || !today) return null;
  return Math.round((Date.parse(`${a.valid_to}T00:00:00Z`) - Date.parse(`${today}T00:00:00Z`)) / 86400000);
}

/** does a document of this date fall inside the agreement? */
export function inWindow(a, date) {
  if (!a || !date || a.status === "draft") return false;
  return date >= a.valid_from && (!a.valid_to || date <= a.valid_to) && (!a.terminated_on || date <= a.terminated_on);
}

/**
 * Problems in an agreement form → [{ key, msg }] (the same rules save_commission_agreement() enforces).
 * t(ar, en) gives the message in the user's language.
 */
export function agreementProblems(a, t = (ar) => ar) {
  const out = [];
  const add = (key, ar, en) => out.push({ key, msg: t(ar, en) });
  if (!String(a?.title || "").trim()) add("title", "أدخل عنوان الاتفاقية", "Enter the agreement title");
  if (!a?.agent_id) add("agent_id", "اختر الوسيط", "Choose the agent");
  if (a?.second_party_id) {
    if (a.second_party_id === a.agent_id) add("second_party_id", "الطرف الثاني يجب أن يختلف عن الوسيط", "The second party must differ from the agent");
    const s = Number(a.second_party_share);
    if (!(s > 0 && s < 100)) add("second_party_share", "حصة الطرف الثاني بين 0 و 100%", "The second party's share must be between 0 and 100%");
  }
  if (!TRIGGERS.includes(a?.trigger_type)) add("trigger_type", "اختر متى تستحق العمولة", "Choose when the commission is due");
  const r = Number(a?.rate);
  if (!(r > 0 && r <= 100)) add("rate", "نسبة العمولة بين 0 و 100%", "The commission rate must be between 0 and 100%");
  if (!a?.valid_from) add("valid_from", "أدخل تاريخ بداية الاتفاقية", "Enter the start date");
  if (a?.valid_from && a?.valid_to && a.valid_to < a.valid_from) add("valid_to", "تاريخ الانتهاء قبل تاريخ البداية", "The end date is before the start date");
  if (!a?.customer_id && !(a?.project_ids || []).length) add("scope", "اختر العميل أو المشاريع التي تشملها الاتفاقية", "Choose the customer or the projects covered");
  if (a?.trigger_type === "milestones") {
    const ms = a.milestones || [];
    if (!ms.length) add("milestones", "أضف دفعات العمولة", "Add the milestones");
    ms.forEach((m, i) => {
      if (!String(m?.label || "").trim()) add(`ms${i}`, `الدفعة ${i + 1}: أدخل اسمها`, `Milestone ${i + 1}: enter its name`);
      if (!(Number(m?.pct) > 0)) add(`ms${i}`, `الدفعة ${i + 1}: النسبة أكبر من صفر`, `Milestone ${i + 1}: percentage above zero`);
      if (!MILESTONE_ON.includes(m?.on)) add(`ms${i}`, `الدفعة ${i + 1}: اختر متى تستحق`, `Milestone ${i + 1}: choose when it is due`);
    });
    if (ms.length && milestoneTotal(ms) !== 100) add("milestones", `مجموع نسب الدفعات يجب أن يكون 100% (الآن ${milestoneTotal(ms)}%)`, `Milestones must add up to 100% (now ${milestoneTotal(ms)}%)`);
  }
  const d = Number(a?.payment_days ?? 0);
  if (!(Number.isInteger(d) && d >= 0 && d <= 365)) add("payment_days", "مدة السداد بين 0 و 365 يوماً", "Payment days between 0 and 365");
  return out;
}

/** totals of a list of entries: accrued (awaiting approval), approved, paid, balance still owed */
export function summarize(entries) {
  const s = { accrued: 0, approved: 0, paid: 0, cancelled: 0, balance: 0 };
  for (const e of entries || []) {
    const v = Number(e.amount) || 0;
    if (e.status in s) s[e.status] += v;
  }
  for (const k of Object.keys(s)) s[k] = round2(s[k]);
  s.balance = round2(s.accrued + s.approved);
  return s;
}

/**
 * Entries chosen for one payout → { payee, total, problems } (as the server checks:
 * approved, not already on a payout, one agent, a positive total).
 */
export function payoutSelection(entries, t = (ar) => ar) {
  const list = entries || [];
  const problems = [];
  if (!list.length) problems.push(t("اختر العمولات المراد صرفها", "Choose the commissions to pay"));
  if (list.some((e) => e.status !== "approved")) problems.push(t("تُصرف العمولات المعتمدة فقط", "Only approved commissions can be paid"));
  if (list.some((e) => e.payment_id || e.bill_id)) problems.push(t("بعض العمولات على سند أو فاتورة صرف أخرى", "Some commissions are already on another payout"));
  const payees = [...new Set(list.map((e) => e.payee_id))];
  if (payees.length > 1) problems.push(t("الصرف لوسيط واحد في كل مرة", "One payout pays one agent"));
  const total = round2(list.reduce((n, e) => n + (Number(e.amount) || 0), 0));
  if (list.length && total <= 0) problems.push(t("إجمالي الصرف يجب أن يكون أكبر من صفر", "The payout total must be above zero"));
  return { payee: payees.length === 1 ? payees[0] : null, total, problems };
}

/** the agreement's scope in words-ready parts: listed projects, or all projects of the customer */
export function coversProject(a, project) {
  if (!a || !project) return false;
  if ((a.project_ids || []).length) return a.project_ids.includes(project.id);
  return Boolean(a.customer_id) && a.customer_id === project.customer_id;
}
