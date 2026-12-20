import { describe, it, expect } from "vitest";
import { eosb, serviceLength, resignationFactor } from "../src/lib/payroll.js";

// Same cases as supabase/tests/99ze_eosb_service_test.sql (0052) — JS and SQL must agree.
const svc = (a, b) => { const s = serviceLength(a, b); return [s.years, s.months, s.days]; };
const r2 = (n) => Math.round((n + Number.EPSILON) * 100) / 100;

describe("service length (calendar, last working day counts)", () => {
  it("the analyst's case: 2021-12-14 → 2026-12-14 is 5 years 1 day, → 2026-12-13 exactly 5 years", () => {
    expect(svc("2021-12-14", "2026-12-13")).toEqual([5, 0, 0]);
    expect(svc("2021-12-14", "2026-12-14")).toEqual([5, 0, 1]);
    expect(svc("2021-12-14", "2026-12-12")).toEqual([4, 11, 29]);
  });
  it("a leap-year span counts calendar years, not days / 365", () => {
    expect(svc("2020-01-01", "2023-12-31")).toEqual([4, 0, 0]);
    expect(serviceLength("2020-01-01", "2023-12-31").totalDays).toBe(1461);
    expect(svc("2020-02-29", "2021-02-27")).toEqual([1, 0, 0]);
  });
  it("month-end anniversaries clamp to the month's last day", () => {
    expect(svc("2021-01-31", "2021-02-27")).toEqual([0, 1, 0]);
    expect(svc("2021-01-31", "2021-02-28")).toEqual([0, 1, 1]);
  });
  it("7.5 years", () => expect(svc("2017-01-01", "2024-06-30")).toEqual([7, 6, 0]));
  it("nothing when the last day is before the start, or dates are missing", () => {
    expect(serviceLength("2024-01-10", "2024-01-01").fraction).toBe(0);
    expect(serviceLength("", "2024-01-01").fraction).toBe(0);
    expect(eosb(6000, "2024-01-10", "2024-01-01", "employer_termination").amount).toBe(0);
  });
  it("a single day", () => expect(svc("2024-03-01", "2024-03-01")).toEqual([0, 0, 1]));
});

describe("award (art. 84) — wage 6,000, employer termination", () => {
  const amt = (a, b, reason = "employer_termination") => eosb(6000, a, b, reason).amount;
  it("analyst case: exactly five years = 15,000; one day more = 15,016.44", () => {
    expect(amt("2021-12-14", "2026-12-13")).toBe(15000);
    const r = eosb(6000, "2021-12-14", "2026-12-14", "employer_termination");
    expect(r.amount).toBe(15016.44);
    expect(r.service).toEqual({ years: 5, months: 0, days: 1 });
    expect(r.years).toBe(5.003);
  });
  it("a day before five years", () => expect(amt("2021-12-14", "2026-12-12")).toBe(r2((4 + 11 / 12 + 29 / 365) * 3000)));
  it("leap-year span (4 years) = 12,000", () => expect(amt("2020-01-01", "2023-12-31")).toBe(12000));
  it("7.5 years = 2.5 months + 2.5 months = 30,000", () => expect(amt("2016-12-14", "2024-06-13")).toBe(30000));
  it("article 80 forfeits the award", () => expect(amt("2005-01-01", "2016-12-31", "article_80")).toBe(0));
});

describe("resignation (art. 85) boundaries — wage 6,000", () => {
  const amt = (a, b) => eosb(6000, a, b, "resignation").amount;
  it("factor table", () => {
    expect([1.99, 2, 4.99, 5, 9.99, 10, 12].map(resignationFactor)).toEqual([0, 1 / 3, 1 / 3, 2 / 3, 2 / 3, 1, 1]);
  });
  it("2 years: day before / on / after", () => {
    expect(amt("2020-01-01", "2021-12-30")).toBe(0);
    expect(amt("2020-01-01", "2021-12-31")).toBe(2000);
    expect(amt("2020-01-01", "2022-01-01")).toBe(r2((2 + 1 / 365) * 3000 / 3));
  });
  it("5 years: day before / on / after", () => {
    expect(amt("2020-01-01", "2024-12-30")).toBe(r2((4 + 11 / 12 + 30 / 365) * 3000 / 3));
    expect(amt("2020-01-01", "2024-12-31")).toBe(10000);
    expect(amt("2020-01-01", "2025-01-01")).toBe(r2((15000 + 6000 / 365) * 2 / 3));
  });
  it("10 years: day before / on / after", () => {
    expect(amt("2010-01-01", "2019-12-30")).toBe(r2((15000 + (4 + 11 / 12 + 30 / 365) * 6000) * 2 / 3));
    expect(amt("2010-01-01", "2019-12-31")).toBe(45000);
    expect(amt("2010-01-01", "2020-01-01")).toBe(r2(45000 + 6000 / 365));
  });
  it("1.9, 3 and 12 years", () => {
    expect(amt("2015-01-01", "2016-11-25")).toBe(0);
    expect(amt("2015-01-01", "2017-12-31")).toBe(3000);
    expect(amt("2005-01-01", "2016-12-31")).toBe(57000);
  });
});
