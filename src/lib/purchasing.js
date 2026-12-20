// Purchasing (المشتريات) — pure helpers shared by the screens and the tests.
// The rules live in Postgres (0044_purchasing.sql); these mirror them for the screen:
// remaining quantities, receipt / price tolerances, the quote comparison grid and the award plan.

const r2 = (v) => Math.round(Number(v || 0) * 100) / 100;
const r3 = (v) => Math.round(Number(v || 0) * 1000) / 1000;
const EPS = 0.0005;

export const BUDGET_CATEGORIES = ["materials", "labour", "subcontract", "equipment", "overhead", "other"];

/** a line's net amount (quantity × price, rounded to halalas) and VAT */
export const lineNet = (qty, price) => r2(Number(qty || 0) * Number(price || 0));
export const lineVat = (qty, price, rate) => r2(lineNet(qty, price) * Number(rate ?? 15) / 100);

/** document totals from lines [{ quantity, unit_price, vat_rate }] */
export function docTotals(lines) {
  let net = 0, vat = 0;
  for (const l of lines || []) { net += lineNet(l.quantity, l.unit_price); vat += lineVat(l.quantity, l.unit_price, l.vat_rate); }
  return { net: r2(net), vat: r2(vat), total: r2(net + vat) };
}

/* ── remaining quantities ─────────────────────────────────────────────── */
/** request line: still to order */
export const remainingToOrder = (l) => Math.max(r3(Number(l.quantity) - Number(l.ordered_qty || 0)), 0);
/** order line: still to receive */
export const remainingToReceive = (l) => Math.max(r3(Number(l.quantity) - Number(l.received_qty || 0)), 0);
/** order line: the most that may still be received with a tolerance (% above the ordered quantity) */
export const maxReceivable = (l, tolPct = 0) =>
  Math.max(r3(Number(l.quantity) * (1 + Number(tolPct || 0) / 100) - Number(l.received_qty || 0)), 0);
/** order line: received and not billed yet */
export const billableQty = (l) => Math.max(r3(Number(l.received_qty || 0) - Number(l.billed_qty || 0)), 0);
/** order line: committed cost = not yet billed × the order price (net of VAT) */
export const committedOf = (l) => r2(Math.max(Number(l.quantity) - Number(l.billed_qty || 0), 0) * Number(l.unit_price || 0));

/** would receiving qty more on this line go beyond the ordered quantity + tolerance? */
export const isOverReceipt = (l, qty, tolPct = 0) =>
  Number(l.received_qty || 0) + Number(qty || 0) > Number(l.quantity) * (1 + Number(tolPct || 0) / 100) + EPS;

/** is a billed unit price within the tolerance of the order price? (same rule as _bill_po_variances) */
export const priceWithinTolerance = (billPrice, poPrice, tolPct = 0) =>
  Math.abs(Number(billPrice) - Number(poPrice)) <= r2(Number(poPrice) * Number(tolPct || 0) / 100) + 0.004;

/**
 * three-way match preview of a bill: lines [{ po_line_id, quantity, unit_price }], order lines by id
 * { id → { received_qty, billed_qty, unit_price, line_no, description } } → variances
 * [{ po_line_id, kind: 'qty' | 'price', ... }] (one per order line and kind, as the server checks them)
 */
export function matchVariances(billLines, poLines, tolPct = 0) {
  const by = new Map();
  for (const l of billLines || []) {
    if (!l.po_line_id) continue;
    const a = by.get(l.po_line_id) || { qty: 0, prices: [] };
    a.qty += Number(l.quantity || 0);
    a.prices.push(Number(l.unit_price || 0));
    by.set(l.po_line_id, a);
  }
  const out = [];
  for (const [id, a] of by) {
    const p = poLines?.[id];
    if (!p) continue;
    const received = Number(p.received_qty || 0), before = Number(p.billed_qty || 0), price = Number(p.unit_price || 0);
    if (before + a.qty > received + EPS) out.push({ po_line_id: id, kind: "qty", line_no: p.line_no, description: p.description, bill_qty: r3(a.qty), received_qty: received, billed_before: before, excess: r3(before + a.qty - received) });
    const worst = a.prices.reduce((w, x) => (Math.abs(x - price) > Math.abs(w - price) ? x : w), a.prices[0]);
    if (!priceWithinTolerance(worst, price, tolPct)) out.push({ po_line_id: id, kind: "price", line_no: p.line_no, description: p.description, bill_price: worst, po_price: price, tolerance_pct: Number(tolPct || 0) });
  }
  return out.sort((x, y) => (x.line_no || 0) - (y.line_no || 0) || x.kind.localeCompare(y.kind));
}

/* ── RFQ comparison grid ──────────────────────────────────────────────── */
/**
 * lines [{ id, line_no, description, unit, quantity }], quotes [{ id, vendor_id, vat_rate, status, delivery_days,
 * lines: [{ rfq_line_id, unit_price, available }] }] →
 * { rows: [{ line, cells: { [quoteId]: { price, amount, cheapest } | null }, best }],
 *   totals: { [quoteId]: { net, vat, total, quoted, complete } }, cheapestTotal, cheapestComplete }
 *   best: the quote with the lowest price on the line (ties → the earlier quote); cheapestComplete: lowest
 *   total among vendors who quoted every line; cheapestTotal: lowest total among all received quotes
 */
export function comparisonGrid(lines, quotes) {
  const qs = (quotes || []).filter((q) => q.status !== "invited" && q.status !== "cancelled");
  const rows = (lines || []).map((line) => {
    const cells = {};
    let best = null, bestPrice = Infinity;
    for (const q of qs) {
      const ql = (q.lines || []).find((x) => x.rfq_line_id === line.id && x.available !== false);
      if (!ql) { cells[q.id] = null; continue; }
      const price = Number(ql.unit_price);
      cells[q.id] = { price, amount: lineNet(line.quantity, price), cheapest: false };
      if (price < bestPrice - 1e-9) { bestPrice = price; best = q.id; }
    }
    if (best) for (const q of qs) if (cells[q.id] && Math.abs(cells[q.id].price - bestPrice) < 1e-9) cells[q.id].cheapest = true;
    return { line, cells, best };
  });
  const totals = {};
  for (const q of qs) {
    let net = 0, vat = 0, quoted = 0;
    for (const r of rows) {
      const c = r.cells[q.id];
      if (!c) continue;
      quoted += 1; net += c.amount; vat += r2(c.amount * Number(q.vat_rate ?? 15) / 100);
    }
    totals[q.id] = { net: r2(net), vat: r2(vat), total: r2(net + vat), quoted, complete: quoted === rows.length && rows.length > 0 };
  }
  const pick = (pred) => qs.filter((q) => pred(totals[q.id])).sort((a, b) => totals[a.id].total - totals[b.id].total)[0]?.id || null;
  return { rows, quotes: qs, totals, cheapestTotal: pick((x) => x.quoted > 0), cheapestComplete: pick((x) => x.complete) };
}

/**
 * the award to send to award_rfq(): per line { [rfqLineId]: quoteId } (empty = not awarded), or a whole
 * vendor (every line that vendor quoted) → [{ rfq_line_id, quote_id }]
 */
export function awardPlan(grid, { perLine, vendorQuoteId } = {}) {
  if (vendorQuoteId) return grid.rows.filter((r) => r.cells[vendorQuoteId]).map((r) => ({ rfq_line_id: r.line.id, quote_id: vendorQuoteId }));
  return grid.rows.filter((r) => perLine?.[r.line.id] && r.cells[perLine[r.line.id]]).map((r) => ({ rfq_line_id: r.line.id, quote_id: perLine[r.line.id] }));
}

/** the cheapest vendor on every line: { [rfqLineId]: quoteId } */
export const cheapestPerLine = (grid) => Object.fromEntries(grid.rows.filter((r) => r.best).map((r) => [r.line.id, r.best]));

/** the awarded value per quote of a plan (net of VAT) → { [quoteId]: net } */
export function awardTotals(grid, plan) {
  const out = {};
  for (const a of plan) {
    const c = grid.rows.find((r) => r.line.id === a.rfq_line_id)?.cells[a.quote_id];
    if (c) out[a.quote_id] = r2((out[a.quote_id] || 0) + c.amount);
  }
  return out;
}

/* ── «إنشاء من جدول الكميات» ──────────────────────────────────────────── */
/**
 * BOQ leaf items → request lines: the contract quantity less what earlier requests (not cancelled) asked for
 * items [{ id, item_no, description, unit, quantity, is_group }], requested { [boqItemId]: qty }
 */
export function boqToRequestLines(items, requested = {}, { category = "materials" } = {}) {
  return (items || []).filter((i) => !i.is_group).map((i) => ({
    boq_item_id: i.id, description: [i.item_no, i.description].filter(Boolean).join(" — "), unit: i.unit || "",
    quantity: Math.max(r3(Number(i.quantity || 0) - Number(requested[i.id] || 0)), 0), budget_category: category, est_unit_price: 0,
  })).filter((l) => l.quantity > 0);
}

/* ── list states ──────────────────────────────────────────────────────── */
export const OPEN_PO = ["approved", "sent", "partially_received"];
/** an order past its delivery date and not fully received */
export const isPoOverdue = (o, today) => OPEN_PO.includes(o.status) && !!o.delivery_date && o.delivery_date < today;

/** a request an RFQ or an order can still be made from: approved, not fully ordered */
export const ORDERABLE_PR = ["approved", "partially_ordered"];
export const isOrderableRequest = (r) => ORDERABLE_PR.includes(r?.status);
/** an order that can still be received against: approved / sent / partially received */
export const isReceivableOrder = (o) => OPEN_PO.includes(o?.status);
