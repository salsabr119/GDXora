import { describe, it, expect } from "vitest";
import {
  lineNet, docTotals, remainingToOrder, remainingToReceive, maxReceivable, billableQty, committedOf, isOverReceipt,
  priceWithinTolerance, matchVariances, comparisonGrid, awardPlan, cheapestPerLine, awardTotals, boqToRequestLines, isPoOverdue,
} from "../src/lib/purchasing.js";

describe("purchasing: amounts", () => {
  it("rounds line amounts and totals to halalas", () => {
    expect(lineNet(3, 33.333)).toBe(100);
    expect(docTotals([{ quantity: 100, unit_price: 90, vat_rate: 15 }, { quantity: 10, unit_price: 50, vat_rate: 0 }]))
      .toEqual({ net: 9500, vat: 1350, total: 10850 });
    expect(docTotals([])).toEqual({ net: 0, vat: 0, total: 0 });
  });
});

describe("purchasing: remaining quantities", () => {
  const l = { quantity: 100, ordered_qty: 40, received_qty: 60, billed_qty: 45, unit_price: 90 };
  it("to order, to receive, to bill", () => {
    expect(remainingToOrder(l)).toBe(60);
    expect(remainingToReceive(l)).toBe(40);
    expect(billableQty(l)).toBe(15);
    expect(remainingToOrder({ quantity: 5, ordered_qty: 7 })).toBe(0);
    expect(billableQty({ received_qty: 1, billed_qty: 2 })).toBe(0);
  });
  it("receivable with a tolerance, over-receipt", () => {
    expect(maxReceivable(l)).toBe(40);
    expect(maxReceivable(l, 5)).toBe(45);
    expect(isOverReceipt(l, 40)).toBe(false);
    expect(isOverReceipt(l, 41)).toBe(true);
    expect(isOverReceipt(l, 45, 5)).toBe(false);
    expect(isOverReceipt(l, 46, 5)).toBe(true);
    expect(maxReceivable({ quantity: 0.3, received_qty: 0.1 })).toBe(0.2);    // no floating-point dust
  });
  it("committed cost = not yet billed × order price", () => {
    expect(committedOf(l)).toBe(4950);
    expect(committedOf({ quantity: 10, billed_qty: 12, unit_price: 50 })).toBe(0);
  });
});

describe("purchasing: tolerance and three-way match", () => {
  it("price tolerance in percent of the order price", () => {
    expect(priceWithinTolerance(90, 90)).toBe(true);
    expect(priceWithinTolerance(90.01, 90)).toBe(false);
    expect(priceWithinTolerance(94, 90, 5)).toBe(true);
    expect(priceWithinTolerance(94.51, 90, 5)).toBe(false);
    expect(priceWithinTolerance(85.5, 90, 5)).toBe(true);     // below the order price too
  });
  const po = { a: { line_no: 1, received_qty: 60, billed_qty: 60, unit_price: 90 }, b: { line_no: 2, received_qty: 10, billed_qty: 0, unit_price: 50 } };
  it("passes when billed ≤ received at the order price", () => {
    expect(matchVariances([{ po_line_id: "b", quantity: 10, unit_price: 50 }, { description: "freight", quantity: 1, unit_price: 99 }], po)).toEqual([]);
  });
  it("flags billing beyond receipts and price differences (worst price of the line)", () => {
    const v = matchVariances([{ po_line_id: "a", quantity: 10, unit_price: 90 }, { po_line_id: "b", quantity: 4, unit_price: 50 },
                              { po_line_id: "b", quantity: 4, unit_price: 53 }], po);
    expect(v).toEqual([
      expect.objectContaining({ po_line_id: "a", kind: "qty", bill_qty: 10, excess: 10 }),
      expect.objectContaining({ po_line_id: "b", kind: "price", bill_price: 53, po_price: 50 }),
    ]);
    expect(matchVariances([{ po_line_id: "b", quantity: 4, unit_price: 52 }], po, 5)).toEqual([]);
  });
});

describe("purchasing: comparison grid and award", () => {
  const lines = [{ id: "l1", line_no: 1, quantity: 100 }, { id: "l2", line_no: 2, quantity: 10 }];
  const quotes = [
    { id: "q1", vendor_id: "v1", status: "received", vat_rate: 15, lines: [{ rfq_line_id: "l1", unit_price: 100 }, { rfq_line_id: "l2", unit_price: 50 }] },
    { id: "q2", vendor_id: "v2", status: "received", vat_rate: 15, lines: [{ rfq_line_id: "l1", unit_price: 90 }, { rfq_line_id: "l2", unit_price: 60 }] },
    { id: "q3", vendor_id: "v3", status: "received", vat_rate: 0, lines: [{ rfq_line_id: "l1", unit_price: 95 }, { rfq_line_id: "l2", unit_price: 0, available: false }] },
    { id: "q4", vendor_id: "v4", status: "invited", lines: [] },
  ];
  const g = comparisonGrid(lines, quotes);
  it("marks the cheapest vendor per line and skips vendors who have not answered", () => {
    expect(g.quotes.map((q) => q.id)).toEqual(["q1", "q2", "q3"]);
    expect(g.rows.map((r) => r.best)).toEqual(["q2", "q1"]);
    expect(g.rows[0].cells.q2).toEqual({ price: 90, amount: 9000, cheapest: true });
    expect(g.rows[1].cells.q3).toBeNull();
  });
  it("totals per vendor incl. VAT; cheapest complete vs cheapest overall", () => {
    expect(g.totals.q1).toEqual({ net: 10500, vat: 1575, total: 12075, quoted: 2, complete: true });
    expect(g.totals.q2).toEqual({ net: 9600, vat: 1440, total: 11040, quoted: 2, complete: true });
    expect(g.totals.q3).toEqual({ net: 9500, vat: 0, total: 9500, quoted: 1, complete: false });
    expect(g.cheapestComplete).toBe("q2");
    expect(g.cheapestTotal).toBe("q3");
  });
  it("ties highlight every cheapest vendor", () => {
    const t = comparisonGrid([lines[0]], [quotes[0], { ...quotes[1], lines: [{ rfq_line_id: "l1", unit_price: 100 }] }]);
    expect(t.rows[0].best).toBe("q1");
    expect([t.rows[0].cells.q1.cheapest, t.rows[0].cells.q2.cheapest]).toEqual([true, true]);
  });
  it("builds the award per line or for a whole vendor", () => {
    const best = cheapestPerLine(g);
    expect(best).toEqual({ l1: "q2", l2: "q1" });
    const plan = awardPlan(g, { perLine: best });
    expect(plan).toEqual([{ rfq_line_id: "l1", quote_id: "q2" }, { rfq_line_id: "l2", quote_id: "q1" }]);
    expect(awardTotals(g, plan)).toEqual({ q2: 9000, q1: 500 });
    expect(awardPlan(g, { vendorQuoteId: "q3" })).toEqual([{ rfq_line_id: "l1", quote_id: "q3" }]);
    expect(awardPlan(g, { perLine: { l1: "q2", l2: "q3" } })).toEqual([{ rfq_line_id: "l1", quote_id: "q2" }]);   // q3 did not quote l2
  });
});

describe("purchasing: request lines from the BOQ, list states", () => {
  it("leaf items less what was already requested", () => {
    const items = [{ id: "g", is_group: true, description: "الهيكل" }, { id: "a", item_no: "1.1", description: "حديد", unit: "طن", quantity: 120 },
                   { id: "b", item_no: "1.2", description: "خرسانة", unit: "م3", quantity: 50 }];
    expect(boqToRequestLines(items, { a: 100, b: 50 })).toEqual([
      { boq_item_id: "a", description: "1.1 — حديد", unit: "طن", quantity: 20, budget_category: "materials", est_unit_price: 0 }]);
    expect(boqToRequestLines(items).length).toBe(2);
  });
  it("an open order past its delivery date is overdue", () => {
    expect(isPoOverdue({ status: "sent", delivery_date: "2026-12-01" }, "2026-12-14")).toBe(true);
    expect(isPoOverdue({ status: "received", delivery_date: "2026-12-01" }, "2026-12-14")).toBe(false);
    expect(isPoOverdue({ status: "approved", delivery_date: null }, "2026-12-14")).toBe(false);
  });
});
