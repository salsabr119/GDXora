// Receipts & payments, and the paid state of invoices and bills — pure helpers for the screens and tests.
// The posting rules live in Postgres (post_payment); these only choose defaults and word warnings.

/** payment methods that move money through a bank account */
export const BANK_METHODS = ["bank_transfer", "cheque", "card", "sadad"];

/** 'cash' | 'bank' | null — the method's side */
export const methodKind = (method) => (method === "cash" ? "cash" : BANK_METHODS.includes(method) ? "bank" : null);

/**
 * 'cash' | 'bank' | null — a cash/bank account's kind: accounts.cash_kind (0056), else the seeded system_key,
 * else the name (same rule as _account_cash_kind in 0056); null when it cannot be told.
 */
export function accountKind(a) {
  if (!a) return null;
  if (a.cash_kind === "cash" || a.cash_kind === "bank") return a.cash_kind;
  if (a.system_key === "cash" || a.system_key === "bank") return a.system_key;
  const ar = String(a.name_ar || ""), en = String(a.name_en || "");
  if (/(بنك|البنك|مصرف|المصرف|حساب جار)/.test(ar) || /(bank|current account)/i.test(en)) return "bank";
  if (/(صندوق|نقد|نقدية|عهد|خزين|خزنة)/.test(ar) || /(cash|petty|till|safe)/i.test(en)) return "cash";
  return null;
}

/**
 * the cash/bank account a voucher starts with for a payment method: the first account of the method's kind
 * (the seeded «البنك» / «الصندوق» first, then by code); `preferredId` (e.g. a branch's bank account) wins when
 * it is of that kind. Falls back to the first account when none is of that kind.
 */
export function defaultAccountFor(method, accounts, { preferredId } = {}) {
  const list = accounts || [];
  const kind = methodKind(method);
  if (!kind) return list[0]?.id ?? null;
  const preferred = preferredId && list.find((a) => a.id === preferredId);
  if (preferred && accountKind(preferred) === kind) return preferred.id;
  const same = list.filter((a) => accountKind(a) === kind)
    .sort((x, y) => (x.system_key === kind ? 0 : 1) - (y.system_key === kind ? 0 : 1) || String(x.code || "").localeCompare(String(y.code || "")));
  return (same[0] || list[0])?.id ?? null;
}

/** does the account contradict the method? (a cash box with a bank transfer, a bank account with cash) — unknown kinds never do */
export function methodAccountMismatch(method, account) {
  const m = methodKind(method), a = accountKind(account);
  return Boolean(m && a && m !== a);
}

/**
 * should the voucher's account follow a new method? Only when the account was chosen automatically
 * (not picked by hand) — `auto` is the id the screen last set itself.
 */
export const followMethod = (accountId, auto) => !accountId || accountId === auto;

/**
 * the paid state of an issued invoice / posted bill: 'unpaid' | 'partial' | 'fully_paid', or null when the
 * document is not open for payment (draft, cancelled, credit note).
 */
export function payState(doc) {
  if (!doc) return null;
  const open = doc.status === "issued" || doc.status === "posted";
  if (!open || doc.doc_type === "credit_note") return null;
  const paid = Number(doc.amount_paid || 0), bal = Number(doc.net_payable || 0) - paid;
  return bal <= 0.004 ? "fully_paid" : paid > 0.004 ? "partial" : "unpaid";
}

/** the posted vouchers of a document and the totals: { rows, paid, remaining } */
export function paymentSummary(doc, pays) {
  const rows = (pays || []).filter((p) => p.status === "posted").sort((a, b) => String(a.payment_date).localeCompare(String(b.payment_date)));
  const paid = Math.round(rows.reduce((n, p) => n + Number(p.amount || 0), 0) * 100) / 100;
  const remaining = Math.round((Number(doc?.net_payable || 0) - Number(doc?.amount_paid || 0)) * 100) / 100;
  return { rows, paid, remaining };
}
