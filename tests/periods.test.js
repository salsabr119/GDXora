import { describe, it, expect } from "vitest";
import {
  periodRange, fiscalStartMonth, fiscalYearStart, fiscalQuarterStart, normalizeSelection,
  recentMonths, monthLabel, lastDay, daysBetween, daysOverdue, arSummary,
} from "../src/lib/periods.js";

describe("month boundaries", () => {
  it("this month runs from the 1st to today", () => {
    expect(periodRange({ kind: "month" }, "2026-12-13")).toEqual({ from: "2026-12-01", to: "2026-12-13" });
    expect(periodRange({ kind: "month" }, "2026-03-01")).toEqual({ from: "2026-03-01", to: "2026-03-01" });
  });
  it("a picked past month is the whole month (incl. leap February)", () => {
    expect(periodRange({ kind: "pick", month: "2026-09" }, "2026-12-13")).toEqual({ from: "2026-09-01", to: "2026-09-30" });
    expect(periodRange({ kind: "pick", month: "2028-02" }, "2028-06-01")).toEqual({ from: "2028-02-01", to: "2028-02-29" });
    expect(periodRange({ kind: "pick", month: "2026-02" }, "2026-06-01")).toEqual({ from: "2026-02-01", to: "2026-02-28" });
  });
  it("picking the current month is capped at today", () => {
    expect(periodRange({ kind: "pick", month: "2026-12" }, "2026-12-13")).toEqual({ from: "2026-12-01", to: "2026-12-13" });
  });
  it("lastDay", () => {
    expect([lastDay(2026, 1), lastDay(2026, 4), lastDay(2024, 2), lastDay(2100, 2), lastDay(2000, 2)]).toEqual([31, 30, 29, 28, 29]);
  });
});

describe("quarter & year (calendar fiscal year)", () => {
  it.each([
    ["2026-01-01", "2026-01-01"], ["2026-03-31", "2026-01-01"], ["2026-04-01", "2026-04-01"],
    ["2026-08-15", "2026-07-01"], ["2026-12-13", "2026-10-01"],
  ])("quarter containing %s starts %s", (d, q) => {
    expect(periodRange({ kind: "quarter" }, d)).toEqual({ from: q, to: d });
  });
  it("year to date", () => {
    expect(periodRange({ kind: "year" }, "2026-12-13")).toEqual({ from: "2026-01-01", to: "2026-12-13" });
    expect(periodRange({ kind: "year" }, "2026-01-01")).toEqual({ from: "2026-01-01", to: "2026-01-01" });
  });
});

describe("fiscal year start", () => {
  it("is read from the earliest fiscal period, January when none", () => {
    expect(fiscalStartMonth(null)).toBe(1);
    expect(fiscalStartMonth([])).toBe(1);
    expect(fiscalStartMonth([{ start_date: "2026-02-01" }, { start_date: "2026-01-01" }])).toBe(1);
    expect(fiscalStartMonth([{ start_date: "2026-05-01" }, { start_date: "2025-04-01" }, { start_date: "2025-12-01" }])).toBe(4);
  });
  it("April fiscal year", () => {
    expect(fiscalYearStart("2026-12-13", 4)).toBe("2026-04-01");
    expect(fiscalYearStart("2026-04-01", 4)).toBe("2026-04-01");
    expect(fiscalYearStart("2026-03-31", 4)).toBe("2025-04-01");
    expect(periodRange({ kind: "year" }, "2026-02-10", 4)).toEqual({ from: "2025-04-01", to: "2026-02-10" });
  });
  it("April fiscal quarters (Apr–Jun, Jul–Sep, Oct–Dec, Jan–Mar)", () => {
    expect(fiscalQuarterStart("2026-12-13", 4)).toBe("2026-10-01");
    expect(fiscalQuarterStart("2026-05-20", 4)).toBe("2026-04-01");
    expect(fiscalQuarterStart("2026-02-10", 4)).toBe("2026-01-01");
    expect(fiscalQuarterStart("2026-03-31", 4)).toBe("2026-01-01");
  });
  it("July fiscal year with a quarter crossing the calendar year", () => {
    expect(fiscalYearStart("2027-01-05", 7)).toBe("2026-07-01");
    expect(fiscalQuarterStart("2027-01-05", 7)).toBe("2027-01-01");
    expect(fiscalQuarterStart("2026-12-31", 7)).toBe("2026-10-01");
    // November start: Nov–Jan quarter spans the year end
    expect(fiscalQuarterStart("2027-01-15", 11)).toBe("2026-11-01");
    expect(fiscalYearStart("2027-01-15", 11)).toBe("2026-11-01");
  });
});

describe("selection", () => {
  it("normalizes stored values", () => {
    expect(normalizeSelection(null, "2026-12-13")).toEqual({ kind: "month" });
    expect(normalizeSelection({ kind: "bogus" }, "2026-12-13")).toEqual({ kind: "month" });
    expect(normalizeSelection({ kind: "year", month: "x" }, "2026-12-13")).toEqual({ kind: "year" });
    expect(normalizeSelection({ kind: "pick", month: "2026-09" }, "2026-12-13")).toEqual({ kind: "pick", month: "2026-09" });
    expect(normalizeSelection({ kind: "pick", month: "2027-01" }, "2026-12-13")).toEqual({ kind: "month" });
    expect(normalizeSelection({ kind: "pick", month: "2026-13" }, "2026-12-13")).toEqual({ kind: "month" });
  });
  it("recent months and labels", () => {
    expect(recentMonths("2026-02-10", 4)).toEqual(["2026-02", "2026-01", "2025-12", "2025-11"]);
    expect(monthLabel("2026-09")).toBe("سبتمبر 2026");
    expect(monthLabel("2026-09", "en")).toBe("September 2026");
  });
});

describe("receivables", () => {
  const inv = (o) => ({ status: "issued", doc_type: "invoice", net_payable: 100, amount_paid: 0, issue_date: "2026-09-01", due_date: null, ...o });
  it("days overdue", () => {
    expect(daysBetween("2026-12-01", "2026-12-13")).toBe(12);
    expect(daysOverdue(inv({ due_date: "2026-12-01" }), "2026-12-13")).toBe(12);
    expect(daysOverdue(inv({ due_date: "2026-12-20" }), "2026-12-13")).toBe(0);
    expect(daysOverdue(inv({ amount_paid: 100 }), "2026-12-13")).toBe(0);
    expect(daysOverdue(inv({ status: "draft" }), "2026-12-13")).toBe(0);
    expect(daysOverdue(inv({ doc_type: "credit_note" }), "2026-12-13")).toBe(0);
  });
  it("open AR with the part over 60 days", () => {
    const r = arSummary([
      inv({ due_date: "2026-09-30", net_payable: 300, amount_paid: 100 }),  // 74 days late, 200 open
      inv({ due_date: "2026-12-01" }),                                        // 12 days late
      inv({ due_date: "2026-12-31" }),                                        // not due
      inv({ amount_paid: 100 }),                                              // settled
      inv({ doc_type: "credit_note" }),
    ], "2026-12-13");
    expect(r).toEqual({ total: 400, overdue: 300, over60: 200, count: 3 });
  });
});
