// Quotation revisions (0041_quotation_revisions.sql): QUO-00012 → QUO-00012-R01 → -R02 …
// and the comparison of two revisions shown in the «المراجعات» panel.

/** the number of revision n of base: two digits, more when needed (mirrors quotation_revision_number) */
export function revisionNumber(base, n) {
  const k = Math.max(0, Math.floor(Number(n) || 0));
  return k ? `${base}-R${k < 100 ? String(k).padStart(2, "0") : k}` : String(base);
}

/** "QUO-RYD-00012-R03" → { base: "QUO-RYD-00012", revision: 3 } */
export function splitRevision(number) {
  const m = /^(.*)-R(\d{2,})$/.exec(String(number || ""));
  return m ? { base: m[1], revision: Number(m[2]) } : { base: String(number || ""), revision: 0 };
}

/** a superseded quotation is replaced by a newer revision; everything else is the latest of its chain */
export const isLatestRevision = (q) => q?.status !== "superseded";

const r2 = (n) => Math.round(n * 100) / 100;
const net = (l) => r2(Number(l.quantity || 0) * Number(l.unit_price || 0));
const norm = (s) => String(s ?? "").trim().replace(/\s+/g, " ").toLowerCase();
const FIELDS = ["description", "unit", "quantity", "unit_price", "vat_rate"];
const same = (k, a, b) => (["quantity", "unit_price", "vat_rate"].includes(k) ? Number(a ?? 0) === Number(b ?? 0) : norm(a) === norm(b));

/**
 * lines of an earlier revision vs a later one. Lines are paired by item number (when both have one),
 * then by description. → { added, removed, changed: [{ before, after, fields, delta }], unchanged }
 */
export function diffLines(before = [], after = []) {
  const left = before.map((l) => ({ l, used: false }));
  const pairs = [], added = [];
  const take = (pred) => { const x = left.find((c) => !c.used && pred(c.l)); if (x) x.used = true; return x?.l; };
  const pending = [];
  for (const a of after) {
    const b = norm(a.item_no) ? take((l) => norm(l.item_no) === norm(a.item_no)) : null;
    if (b) pairs.push([b, a]); else pending.push(a);
  }
  for (const a of pending) {
    const b = take((l) => norm(l.description) === norm(a.description) && !(norm(l.item_no) && norm(a.item_no)));
    if (b) pairs.push([b, a]); else added.push(a);
  }
  const removed = left.filter((c) => !c.used).map((c) => c.l);
  const changed = [];
  let unchanged = 0;
  for (const [b, a] of pairs) {
    const fields = FIELDS.filter((k) => !same(k, b[k], a[k]));
    if (fields.length) changed.push({ before: b, after: a, fields, delta: r2(net(a) - net(b)) });
    else unchanged++;
  }
  return { added, removed, changed, unchanged };
}

/** subtotal / VAT / total of two revisions with the difference */
export function diffTotals(before = {}, after = {}) {
  const out = {};
  for (const k of ["subtotal", "vat_amount", "total"]) {
    const b = Number(before[k] || 0), a = Number(after[k] || 0);
    out[k] = { before: b, after: a, delta: r2(a - b) };
  }
  return out;
}
