// QA retest 2026-12-26 — finance: live three-way match, payment account defaults, paid state, audit log words
import { describe, it, expect } from "vitest";
import { matchVariances, varianceCovered, liveBillMatch, matchErrorText } from "../src/lib/purchasing.js";
import { methodKind, accountKind, defaultAccountFor, methodAccountMismatch, followMethod, payState, paymentSummary } from "../src/lib/payments.js";
import { actionLabel, entityLabel, entryLink, entryNumber, idsToResolve, detailRows, auditMatches } from "../src/lib/audit.js";
import { friendlyError } from "../src/errors.js";

const POL = "eeeeeeee-0000-0000-0000-000000000001";
const check = (over = {}) => ({
  price_tolerance_pct: 0, override: null,
  po_lines: [{ po_line_id: POL, order_number: "PO-00001", line_no: 1, description: "أسمنت", ordered_qty: 2, received_qty: 1, billed_qty: 0, unit_price: 125 }],
  ...over,
});

describe("live three-way match (mirror of _bill_po_variances)", () => {
  it("is matched while the bill stays within what was received, at the order price", () => {
    const m = liveBillMatch([{ po_line_id: POL, quantity: 1, unit_price: 125 }], check());
    expect(m.open).toEqual([]);
    expect(m.linked).toBe(1);
    expect(m.perLine[0]).toMatchObject({ billed: 1, po: { received_qty: 1, ordered_qty: 2 } });
  });
  it("flags quantity 1 → 2 against 1 received on the keystroke (QA case)", () => {
    const m = liveBillMatch([{ po_line_id: POL, quantity: "2", unit_price: 125 }], check());
    expect(m.open).toEqual([expect.objectContaining({ kind: "qty", bill_qty: 2, received_qty: 1, excess: 1, order_number: "PO-00001" })]);
    expect(m.perLine[0].open).toHaveLength(1);
  });
  it("flags a price of 130 against the order's 125 at 0% tolerance, not within 5%", () => {
    expect(liveBillMatch([{ po_line_id: POL, quantity: 1, unit_price: 130 }], check()).open)
      .toEqual([expect.objectContaining({ kind: "price", bill_price: 130, po_price: 125, tolerance_pct: 0 })]);
    expect(liveBillMatch([{ po_line_id: POL, quantity: 1, unit_price: 130 }], check({ price_tolerance_pct: 5 })).open).toEqual([]);
  });
  it("sums the quantities of an order line over the bill and takes the higher price on a tie (as the server)", () => {
    const po = { [POL]: { line_no: 1, received_qty: 5, billed_qty: 0, unit_price: 100 } };
    const v = matchVariances([{ po_line_id: POL, quantity: 3, unit_price: 90 }, { po_line_id: POL, quantity: 3, unit_price: 110 }], po);
    expect(v.map((x) => x.kind)).toEqual(["price", "qty"]);
    expect(v[0].bill_price).toBe(110);
    expect(v[1]).toMatchObject({ bill_qty: 6, excess: 1 });
  });
  it("counts what was billed before", () => {
    const m = liveBillMatch([{ po_line_id: POL, quantity: 1, unit_price: 125 }], check({ po_lines: [{ ...check().po_lines[0], received_qty: 2, billed_qty: 1.5 }] }));
    expect(m.open[0]).toMatchObject({ kind: "qty", excess: 0.5 });
  });
  it("an approved override covers the same variance, not a bigger one or another price", () => {
    const approved = [{ po_line_id: POL, kind: "qty", bill_qty: 2, billed_before: 0, received_qty: 1 }, { po_line_id: POL, kind: "price", bill_price: 130 }];
    const m = liveBillMatch([{ po_line_id: POL, quantity: 2, unit_price: 130 }], check({ override: { variances: approved } }));
    expect(m.variances.every((v) => v.approved)).toBe(true);
    expect(m.open).toEqual([]);
    expect(liveBillMatch([{ po_line_id: POL, quantity: 3, unit_price: 131 }], check({ override: { variances: approved } })).open.map((v) => v.kind)).toEqual(["price", "qty"]);
    expect(varianceCovered(approved, { po_line_id: POL, kind: "qty", excess: 1 })).toBe(true);
    expect(varianceCovered(approved, { po_line_id: POL, kind: "qty", excess: 1.5 })).toBe(false);
  });
  it("ignores lines without an order line, and a bill without a check", () => {
    expect(liveBillMatch([{ quantity: 5, unit_price: 1 }], check())).toMatchObject({ linked: 0, open: [] });
    expect(liveBillMatch([{ po_line_id: POL, quantity: 5, unit_price: 1 }], null)).toMatchObject({ linked: 0, open: [] });
  });
});

describe("the server's match refusals in Arabic and English", () => {
  const server = "three-way match failed — PO-00001 line 1: unit price 130 differs from the order price 125; PO-00001 line 1: billing 2 (+0 billed before) exceeds the 1 received";
  it("words each variance", () => {
    const ar = matchErrorText(server, "ar");
    expect(ar).toMatch(/لم تتطابق الفاتورة/);
    expect(ar).toMatch(/PO-00001 بند 1: الكمية المفوترة 2 \(\+0 فوترت سابقاً\) تتجاوز المستلم 1/);
    expect(ar).toMatch(/سعر الفاتورة 130 يختلف عن سعر أمر الشراء 125/);
    expect(matchErrorText(server, "en")).toMatch(/^Three-way match failed — PO-00001 line 1: unit price 130 differs from the order price 125; PO-00001 line 1: billing 2/);
  });
  it("friendlyError uses it (no English text left on the Arabic screen)", () => {
    expect(friendlyError({ message: server }, "ar")).not.toMatch(/three-way|billing/);
    expect(friendlyError({ message: "the bill vendor differs from the vendor of purchase order PO-00007" }, "ar")).toBe("مورد الفاتورة يختلف عن مورد أمر الشراء PO-00007");
    expect(friendlyError({ message: "the bill has no three-way match variance to approve" }, "ar")).toMatch(/احفظ الفاتورة أولاً/);
    expect(matchErrorText("something else")).toBeNull();
  });
});

describe("voucher account follows the payment method", () => {
  const cash = [
    { id: "box", code: "1101", name_ar: "الصندوق", system_key: "cash", cash_kind: "cash" },
    { id: "bank", code: "1102", name_ar: "البنك", system_key: "bank", cash_kind: "bank" },
    { id: "rajhi", code: "110201", name_ar: "بنك الراجحي", system_key: null },
    { id: "petty", code: "110101", name_ar: "عهدة الموقع", system_key: null },
    { id: "x", code: "1199", name_ar: "حساب وسيط", system_key: null },
  ];
  it("tells the method's side and the account's kind", () => {
    expect(["bank_transfer", "cheque", "card", "sadad", "cash", null].map(methodKind)).toEqual(["bank", "bank", "bank", "bank", "cash", null]);
    expect(cash.map(accountKind)).toEqual(["cash", "bank", "bank", "cash", null]);
    expect(accountKind({ cash_kind: "bank", name_ar: "الصندوق" })).toBe("bank");       // set by hand wins
  });
  it("picks the bank for a transfer / cheque / card and the cash box for cash (QA: «تحويل بنكي» with «الصندوق»)", () => {
    expect(defaultAccountFor("bank_transfer", cash)).toBe("bank");
    expect(defaultAccountFor("cheque", cash)).toBe("bank");
    expect(defaultAccountFor("cash", cash)).toBe("box");
    expect(defaultAccountFor("bank_transfer", cash, { preferredId: "rajhi" })).toBe("rajhi");
    expect(defaultAccountFor("cash", cash, { preferredId: "rajhi" })).toBe("box");        // a preference of the other kind is ignored
    expect(defaultAccountFor("bank_transfer", [cash[0]])).toBe("box");                   // no bank account: the first one
    expect(defaultAccountFor("cash", [])).toBeNull();
  });
  it("warns on a cash box with a bank method and a bank with cash; never on unknown kinds", () => {
    expect(methodAccountMismatch("bank_transfer", cash[0])).toBe(true);
    expect(methodAccountMismatch("cash", cash[2])).toBe(true);
    expect(methodAccountMismatch("cash", cash[0])).toBe(false);
    expect(methodAccountMismatch("bank_transfer", cash[4])).toBe(false);
    expect(methodAccountMismatch(null, cash[0])).toBe(false);
  });
  it("moves only an automatically chosen account when the method changes", () => {
    expect(followMethod("bank", "bank")).toBe(true);
    expect(followMethod(null, "bank")).toBe(true);
    expect(followMethod("rajhi", "bank")).toBe(false);
  });
});

describe("paid state of invoices and bills", () => {
  it("unpaid / partially / fully paid — only for issued invoices and posted bills", () => {
    expect(payState({ status: "posted", net_payable: 143.75, amount_paid: 0 })).toBe("unpaid");
    expect(payState({ status: "posted", net_payable: 143.75, amount_paid: 100 })).toBe("partial");
    expect(payState({ status: "posted", net_payable: 143.75, amount_paid: 143.75 })).toBe("fully_paid");
    expect(payState({ status: "issued", doc_type: "invoice", net_payable: 10, amount_paid: 10 })).toBe("fully_paid");
    expect(payState({ status: "issued", doc_type: "credit_note", net_payable: 10, amount_paid: 0 })).toBeNull();
    expect(payState({ status: "draft", net_payable: 10, amount_paid: 0 })).toBeNull();
    expect(payState(null)).toBeNull();
  });
  it("lists posted vouchers by date with the total paid and the remaining", () => {
    const s = paymentSummary({ net_payable: 143.75, amount_paid: 100 }, [
      { number: "PV-2", payment_date: "2026-12-27", amount: 60, status: "posted" }, { number: "PV-1", payment_date: "2026-12-26", amount: 40, status: "posted" },
      { number: null, payment_date: "2026-12-28", amount: 43.75, status: "draft" }]);
    expect(s.rows.map((r) => r.number)).toEqual(["PV-1", "PV-2"]);
    expect(s).toMatchObject({ paid: 100, remaining: 43.75 });
  });
});

describe("audit log in words", () => {
  const BILL = "dddddddd-0000-0000-0000-000000000001";
  it("labels actions and entities in Arabic and English, falling back to the key", () => {
    expect(actionLabel("bill.post", "bill", "ar")).toBe("ترحيل — فاتورة مورد");
    expect(actionLabel("bill.post", "bill", "en")).toBe("Post — Vendor bill");
    expect(actionLabel("purchase_order.approve", "purchase_order", "ar")).toBe("اعتماد — أمر شراء");
    expect(actionLabel("ess.data_change.apply", "employee", "ar")).toBe("تطبيق تعديل بيانات موظف");
    expect(actionLabel("weird.thing", "x")).toBe("weird.thing");
    expect(entityLabel("journal_entry", "ar")).toBe("قيد يومية");
    expect(entityLabel("unknown_table")).toBe("unknown_table");
  });
  it("links an entry to its record page and shows its number", () => {
    const r = { entity: "bill", entity_id: BILL, details: { number: "BIL-00002" } };
    expect(entryLink(r)).toBe(`/finance/bills/${BILL}`);
    expect(entryLink({ entity: "bill", entity_id: "not-a-uuid" })).toBeNull();
    expect(entryLink({ entity: "api_key", entity_id: BILL })).toBeNull();
    expect(entryNumber(r)).toBe("BIL-00002");
    const q = { entity: "purchase_order", entity_id: BILL, details: {} };
    expect(idsToResolve([r, q, { entity: "api_key", entity_id: BILL }])).toEqual({ purchase_order: [BILL] });
    expect(entryNumber(q, { [`purchase_order:${BILL}`]: "PO-00009" })).toBe("PO-00009");
  });
  it("turns details into a before → after list", () => {
    expect(detailRows({ changes: { phone: { from: "0500000001", to: "0500000002" } } })).toEqual([{ field: "phone", before: "0500000001", after: "0500000002" }]);
    expect(detailRows({ number: "X-1", from: "pending", to: "attested" })).toEqual([
      { field: "number", before: null, after: "X-1" }, { field: "from", before: null, after: "pending" }, { field: "to", before: null, after: "attested" }]);
    expect(detailRows({ from: "a@x.sa", to: "b@x.sa" })).toEqual([{ field: "", before: "a@x.sa", after: "b@x.sa" }]);
    expect(detailRows({ before: { a: 1, b: 2 }, after: { a: 1, b: 3, c: null } })).toEqual([{ field: "b", before: "2", after: "3" }]);
    expect(detailRows(null)).toEqual([]);
  });
  it("searches the words, the number and the details", () => {
    const r = { action: "bill.post", entity: "bill", entity_id: BILL, actor_name: "مستخدم", details: { number: "BIL-00002", total: 143.75 } };
    expect(auditMatches(r, "ترحيل")).toBe(true);
    expect(auditMatches(r, "vendor bill")).toBe(true);
    expect(auditMatches(r, "bil-00002")).toBe(true);
    expect(auditMatches(r, "143.75")).toBe(true);
    expect(auditMatches(r, "رواتب")).toBe(false);
    expect(auditMatches(r, "")).toBe(true);
  });
});
