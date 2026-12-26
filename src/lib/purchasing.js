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
 * { id → { received_qty, billed_qty, unit_price, line_no, description, order_number? } } → variances
 * [{ po_line_id, kind: 'qty' | 'price', ... }] (one per order line and kind, as the server checks them —
 * _bill_po_variances in 0044: the quantities of the order line summed over the bill, and the unit price
 * furthest from the order price, the higher one on a tie)
 */
export function matchVariances(billLines, poLines, tolPct = 0) {
  const by = new Map();
  for (const l of billLines || []) {
    if (!l.po_line_id) continue;
    const a = by.get(l.po_line_id) || { qty: 0, hi: -Infinity, lo: Infinity };
    const price = Number(l.unit_price || 0);
    a.qty += Number(l.quantity || 0);
    a.hi = Math.max(a.hi, price); a.lo = Math.min(a.lo, price);
    by.set(l.po_line_id, a);
  }
  const out = [];
  for (const [id, a] of by) {
    const p = poLines?.[id];
    if (!p) continue;
    const received = Number(p.received_qty || 0), before = Number(p.billed_qty || 0), price = Number(p.unit_price || 0);
    const base = { po_line_id: id, order_number: p.order_number, line_no: p.line_no, description: p.description };
    if (before + a.qty > received + EPS) out.push({ ...base, kind: "qty", bill_qty: r3(a.qty), received_qty: received, billed_before: before, excess: r3(before + a.qty - received) });
    const worst = Math.abs(a.hi - price) >= Math.abs(a.lo - price) ? a.hi : a.lo;
    if (!priceWithinTolerance(worst, price, tolPct)) out.push({ ...base, kind: "price", bill_price: worst, po_price: price, tolerance_pct: Number(tolPct || 0) });
  }
  return out.sort((x, y) => (x.line_no || 0) - (y.line_no || 0) || x.kind.localeCompare(y.kind));
}

/**
 * is a variance covered by the approved override's variances (bill_match_overrides.variances)?
 * same rule as _bill_variance_covered (0044): a quantity excess up to the approved one; the same unit price.
 */
export function varianceCovered(approved, v) {
  return (approved || []).some((a) => a.po_line_id === v.po_line_id && a.kind === v.kind && (v.kind === "qty"
    ? Number(a.bill_qty) + Number(a.billed_before) - Number(a.received_qty) >= Number(v.excess) - EPS
    : Number(a.bill_price) === Number(v.bill_price)));
}

/**
 * the live three-way match of a bill being edited — recomputed on every line change.
 *   lines   the form's lines [{ po_line_id, quantity, unit_price }]
 *   check   bill_match_check() of the saved bill: { price_tolerance_pct, override: { variances }, po_lines: [...] }
 * → { linked, variances (each with .approved), open (not approved), perLine: { [index]: { po, billed, open } } }
 *   perLine: for each form line from an order: the order line (ordered / received / billed before / price),
 *   the quantity this bill bills on that order line, and the open variances that touch it.
 */
export function liveBillMatch(lines, check) {
  const po = Object.fromEntries((check?.po_lines || []).map((l) => [l.po_line_id, l]));
  const variances = matchVariances(lines, po, check?.price_tolerance_pct || 0)
    .map((v) => ({ ...v, approved: varianceCovered(check?.override?.variances, v) }));
  const open = variances.filter((v) => !v.approved);
  const billed = {};
  for (const l of lines || []) if (l.po_line_id) billed[l.po_line_id] = r3((billed[l.po_line_id] || 0) + Number(l.quantity || 0));
  const perLine = {};
  (lines || []).forEach((l, i) => {
    if (!l.po_line_id || !po[l.po_line_id]) return;
    perLine[i] = { po: po[l.po_line_id], billed: billed[l.po_line_id], open: open.filter((v) => v.po_line_id === l.po_line_id) };
  });
  return { linked: Object.keys(perLine).length, variances, open, perLine };
}

/**
 * the server's three-way-match refusals (post_bill → _bill_po_match, approve_bill_variance, bill_from_po in 0044)
 * in Arabic or English; null when the message is not one of them. The server stays authoritative — this only
 * words its message.
 */
export function matchErrorText(message, lang = "ar") {
  const msg = String(message || "");
  const ar = lang === "ar";
  const m = /three-way match failed — (.*)$/s.exec(msg);
  if (m) {
    const parts = m[1].split("; ").map((p) => {
      let x = /^(\S+) line (\d+): billing ([\d.]+) \(\+([\d.]+) billed before\) exceeds the ([\d.]+) received$/.exec(p);
      if (x) return ar ? `${x[1]} بند ${x[2]}: الكمية المفوترة ${x[3]} (+${x[4]} فوترت سابقاً) تتجاوز المستلم ${x[5]}`
                       : `${x[1]} line ${x[2]}: billing ${x[3]} (+${x[4]} billed before) exceeds the ${x[5]} received`;
      x = /^(\S+) line (\d+): unit price ([\d.]+) differs from the order price ([\d.]+)$/.exec(p);
      if (x) return ar ? `${x[1]} بند ${x[2]}: سعر الفاتورة ${x[3]} يختلف عن سعر أمر الشراء ${x[4]}`
                       : `${x[1]} line ${x[2]}: unit price ${x[3]} differs from the order price ${x[4]}`;
      return p;
    });
    return ar ? `لم تتطابق الفاتورة مع أمر الشراء والاستلام — ${parts.join("؛ ")}.\nصحّح الكمية أو السعر، أو يعتمد الفرق صاحب صلاحية «تجاوز فروقات المطابقة الثلاثية».`
              : `Three-way match failed — ${parts.join("; ")}.\nCorrect the quantity or price, or a holder of the override permission approves the variance.`;
  }
  const rules = [
    [/the bill vendor differs from the vendor of purchase order (\S+)/, (x) => [`مورد الفاتورة يختلف عن مورد أمر الشراء ${x[1]}`, `The bill vendor differs from the vendor of purchase order ${x[1]}`]],
    [/the bill branch differs from the branch of purchase order (\S+)/, (x) => [`فرع الفاتورة يختلف عن فرع أمر الشراء ${x[1]}`, `The bill branch differs from the branch of purchase order ${x[1]}`]],
    [/purchase order (\S+) is not open for billing/, (x) => [`أمر الشراء ${x[1]} غير مفتوح للفوترة (ملغى أو مغلق أو غير معتمد)`, `Purchase order ${x[1]} is not open for billing`]],
    [/the purchase order is not open for billing/, () => ["أمر الشراء غير مفتوح للفوترة (ملغى أو مغلق أو غير معتمد)", "The purchase order is not open for billing"]],
    [/nothing was received on this purchase order that is not billed yet/, () => ["لا توجد كميات مستلمة غير مفوترة على أمر الشراء", "Nothing received on this order is left to bill"]],
    [/a reason for approving the variance is required/, () => ["اكتب سبب اعتماد الفرق", "Give the reason for approving the variance"]],
    [/the bill has no three-way match variance to approve/, () => ["لا توجد فروقات مطابقة محفوظة لاعتمادها — احفظ الفاتورة أولاً إن غيّرت البنود", "The saved bill has no variance to approve — save the bill first if you changed the lines"]],
    [/draft bill not found/, () => ["فاتورة المورد ليست مسودة (رُحّلت أو حُذفت) — حدّث الصفحة", "The bill is no longer a draft — reload the page"]],
  ];
  for (const [re, f] of rules) { const x = re.exec(msg); if (x) return f(x)[ar ? 0 : 1]; }
  return null;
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
