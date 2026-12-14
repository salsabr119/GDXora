import { describe, it, expect } from "vitest";
import { round2, assetSchedule, accumAtMonthEnd, accumAtDate, disposalFigures, monthOf, monthEnd, addMonths,
         registerTotals, movementTotals } from "../src/lib/assets.js";

// The expected arrays are the output of asset_dep_schedule() in Postgres (0047) for the same inputs —
// supabase/tests/99z_fixed_assets_test.sql asserts the very same arrays.
const amounts = (a, until) => assetSchedule(a, until).map((r) => r.amount);

describe("dates", () => {
  it("months", () => {
    expect(monthOf("2025-03-17")).toBe("2025-03-01");
    expect(monthEnd("2024-02-10")).toBe("2024-02-29");
    expect(monthEnd("2025-12-01")).toBe("2025-12-31");
    expect(addMonths("2025-12-01", 1)).toBe("2026-01-01");
    expect(addMonths("2025-01-01", -1)).toBe("2024-12-01");
  });
  it("rounds half away from zero like Postgres", () => {
    expect(round2(1.005)).toBe(1.01);
    expect(round2(2.675)).toBe(2.68);
    expect(round2(-1.005)).toBe(-1.01);
  });
});

describe("straight line", () => {
  const sl = { cost: 10000, residual: 1000, life: 7, method: "straight_line", inService: "2025-01-15", proration: "next_month" };
  it("equal months, the last absorbs the rounding, ends exactly at the residual", () => {
    const s = assetSchedule(sl);
    expect(s.map((r) => r.amount)).toEqual([1285.71, 1285.71, 1285.71, 1285.71, 1285.71, 1285.71, 1285.74]);
    expect(s[0].period).toBe("2025-02-01");                 // the month after the in-service month
    expect(s[s.length - 1].accumulated).toBe(9000);
    expect(s[s.length - 1].period).toBe("2025-08-01");
  });
  it("accumulated at a month end, before and after the life", () => {
    expect(accumAtMonthEnd(sl, "2025-01-01")).toBe(0);
    expect(accumAtMonthEnd(sl, "2025-03-01")).toBe(2571.42);
    expect(accumAtMonthEnd(sl, "2026-06-01")).toBe(9000);
  });
  it("no depreciation for land, a zero life or nothing above the residual", () => {
    expect(assetSchedule({ ...sl, method: "none" })).toEqual([]);
    expect(assetSchedule({ ...sl, residual: 10000 })).toEqual([]);
    expect(assetSchedule({ ...sl, life: 0 })).toEqual([]);
  });
});

describe("proration", () => {
  const a = { cost: 3100, residual: 0, life: 10, method: "straight_line", inService: "2025-03-17" };
  it("daily: the in-service month by days (15 of 31), the month after the life takes the rest", () => {
    const s = assetSchedule({ ...a, proration: "daily" });
    expect(s.map((r) => r.amount)).toEqual([150, 310, 310, 310, 310, 310, 310, 310, 310, 310, 160]);
    expect(s[0].period).toBe("2025-03-01");
    expect(s[10].period).toBe("2026-01-01");
  });
  it("same month: from the in-service month, full months", () => {
    const s = assetSchedule({ ...a, proration: "same_month" });
    expect(s[0].period).toBe("2025-03-01");
    expect(s.map((r) => r.amount)).toEqual(Array(10).fill(310));
  });
  it("next month (default)", () => {
    expect(assetSchedule({ ...a, proration: "next_month" })[0].period).toBe("2025-04-01");
  });
  it("disposal date: next_month charges the month, same_month does not, daily by days", () => {
    expect(accumAtDate({ ...a, proration: "daily" }, "2025-03-20")).toBe(40);       // 150 × 4/15
    expect(accumAtDate({ ...a, proration: "daily" }, "2025-05-10")).toBe(560);      // 150 + 310 + 310 × 10/31
    expect(accumAtDate({ ...a, proration: "next_month" }, "2025-05-10")).toBe(620);
    expect(accumAtDate({ ...a, proration: "same_month" }, "2025-05-10")).toBe(620);
  });
});

describe("declining balance", () => {
  it("double declining, switching to straight line on the remainder", () => {
    expect(amounts({ cost: 12000, residual: 0, life: 12, method: "declining_balance", dbFactor: 2, inService: "2025-01-01", proration: "same_month" }))
      .toEqual([2000, 1666.67, 1388.89, 1157.41, 964.51, 803.75, 669.8, 669.79, 669.8, 669.79, 669.8, 669.79]);
  });
  it("never below the residual", () => {
    const s = assetSchedule({ cost: 10000, residual: 1000, life: 12, method: "declining_balance", dbFactor: 2, inService: "2025-01-20", proration: "next_month" });
    expect(s.map((r) => r.amount)).toEqual([1666.67, 1388.89, 1157.41, 964.51, 803.75, 669.8, 558.16, 465.14, 387.61, 323.01, 307.53, 307.52]);
    expect(s[s.length - 1].accumulated).toBe(9000);
  });
});

describe("opening balances and changes of estimate", () => {
  it("restarts after the base date over the remaining life", () => {
    const op1 = { cost: 96000, residual: 9600, life: 96, method: "straight_line", inService: "2022-01-01", proration: "next_month",
                  baseDate: "2024-12-31", baseAccum: 30000 };
    const s = assetSchedule(op1);
    expect(s.length).toBe(61);                               // 96 − 35 months used (Feb 2022 … Dec 2024)
    expect(s[0]).toEqual({ period: "2025-01-01", amount: 924.59, accumulated: 30924.59 });
    expect(s[s.length - 1].accumulated).toBe(86400);
    expect(accumAtMonthEnd(op1, "2024-06-01")).toBe(30000);  // before the base: the base
  });
});

describe("disposal and reports", () => {
  it("gain and loss", () => {
    const v = { cost: 50000, residual: 5000, life: 60, method: "straight_line", inService: "2025-03-10", proration: "next_month" };
    expect(disposalFigures(v, "2026-01-20", 45000, 6750)).toEqual({ adjustment: 750, accum: 7500, nbv: 42500, gainLoss: 2500 });
    expect(disposalFigures(v, "2025-12-15", 40000, 6000)).toEqual({ adjustment: 750, accum: 6750, nbv: 43250, gainLoss: -3250 });
  });
  it("register and movement totals", () => {
    expect(registerTotals([{ held: true, cost: 100, accum: 40, nbv: 60 }, { held: false, cost: 50, accum: 0, nbv: 0 }]))
      .toEqual({ count: 1, cost: 100, accum: 40, nbv: 60 });
    const r = { cost_open: 100, additions: 50, disposals: 30, cost_close: 120, accum_open: 10, charge: 5, accum_disposals: 3, accum_close: 12, nbv_open: 90, nbv_close: 108 };
    expect(movementTotals([r]).balanced).toBe(true);
    expect(movementTotals([{ ...r, cost_close: 121 }]).balanced).toBe(false);
  });
});
