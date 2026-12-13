import { describe, it, expect } from "vitest";
import { dashboardViews, pickView, cashForecast, niceScale, barLayout, shortNum, agingRows, periodLabel } from "../src/lib/roleDashboards.js";

// permissions of the default roles (0014 default_role_permissions)
const ROLE = {
  owner: null,   // everything
  accountant: ["accounting.view", "accounting.manage", "sales.view", "finance.view"],
  finance_manager: ["accounting.view", "sales.view", "finance.view", "payroll.view", "payroll.approve"],
  project_manager: ["projects.view", "projects.manage"],
  hr: ["hr.view", "hr.manage", "payroll.view", "payroll.manage"],
  sales: ["sales.view", "sales.manage"],
  viewer: ["accounting.view", "sales.view", "finance.view", "projects.view", "hr.view", "payroll.view"],
};
const can = (role) => (p) => (ROLE[role] === null ? true : ROLE[role].includes(p));

describe("role detection", () => {
  it("offers the views each role's permissions open", () => {
    expect(dashboardViews(can("owner"))).toEqual(["general", "finance", "projects", "hr"]);
    expect(dashboardViews(can("accountant"))).toEqual(["general", "finance"]);
    expect(dashboardViews(can("finance_manager"))).toEqual(["general", "finance"]);   // payroll.view alone is not HR
    expect(dashboardViews(can("project_manager"))).toEqual(["general", "projects"]);
    expect(dashboardViews(can("hr"))).toEqual(["general", "hr"]);
    expect(dashboardViews(can("sales"))).toEqual(["general"]);
    expect(dashboardViews(can("viewer"))).toEqual(["general", "finance", "projects", "hr"]);
    expect(dashboardViews(() => false)).toEqual(["general"]);
    expect(dashboardViews(undefined)).toEqual(["general"]);
    expect(dashboardViews((p) => p === "finance.view")).toEqual(["general", "finance"]);
  });
  it("opens the one role view, overview for several, and keeps a still-allowed choice", () => {
    expect(pickView(null, dashboardViews(can("accountant")))).toBe("finance");
    expect(pickView(null, dashboardViews(can("project_manager")))).toBe("projects");
    expect(pickView(null, dashboardViews(can("hr")))).toBe("hr");
    expect(pickView(null, dashboardViews(can("owner")))).toBe("general");
    expect(pickView(null, dashboardViews(can("sales")))).toBe("general");
    expect(pickView("general", dashboardViews(can("hr")))).toBe("general");
    expect(pickView("hr", dashboardViews(can("owner")))).toBe("hr");
    expect(pickView("hr", dashboardViews(can("accountant")))).toBe("finance");   // no longer allowed → default
    expect(pickView("nonsense", ["general"])).toBe("general");
    expect(pickView(null, [])).toBe("general");
  });
});

describe("cash forecast", () => {
  const weeks = [
    { week: 1, start: "2026-12-20", end: "2026-12-26", in: 2300, out: 0, payroll: 0 },
    { week: 0, start: "2026-12-13", end: "2026-12-19", in: 12650, out: 1725, payroll: 0 },
    { week: 2, start: "2026-12-27", end: "2027-01-02", in: 0, out: 3450, payroll: 40000.5 },
  ];
  it("adds the weekly net to the cash in week order", () => {
    const f = cashForecast(10000, weeks);
    expect(f.rows.map((w) => w.week)).toEqual([0, 1, 2]);
    expect(f.rows.map((w) => w.net)).toEqual([10925, 2300, -43450.5]);
    expect(f.rows.map((w) => w.balance)).toEqual([20925, 23225, -20225.5]);
    expect(f.totals).toEqual({ in: 14950, out: 5175, payroll: 40000.5, net: -30225.5 });
    expect(f.end).toBe(-20225.5);
    expect(f.low).toEqual({ week: 2, start: "2026-12-27", balance: -20225.5 });
    expect(f.firstNegative).toBe(2);
    expect(f.hasCash).toBe(true);
  });
  it("without cash (no ledger access) starts at zero; no weeks → the cash itself", () => {
    const f = cashForecast(null, weeks.slice(0, 2));
    expect(f.hasCash).toBe(false);
    expect(f.end).toBe(13225);
    expect(f.firstNegative).toBe(null);
    expect(cashForecast(500, []).end).toBe(500);
    expect(cashForecast(500, null).low).toBe(null);
  });
  it("keeps cents exact", () => {
    const f = cashForecast(0.1, [{ week: 0, in: 0.2, out: 0, payroll: 0 }]);
    expect(f.end).toBe(0.3);
  });
});

describe("chart scaling", () => {
  it("rounds outwards to nice ticks and always shows zero", () => {
    expect(niceScale([120000, 85000, 43000])).toEqual({ min: 0, max: 150000, step: 50000, ticks: [0, 50000, 100000, 150000] });
    expect(niceScale([100, 80])).toEqual({ min: 0, max: 100, step: 25, ticks: [0, 25, 50, 75, 100] });
    const s = niceScale([-20225.5, 23225]);
    expect(s.min).toBeLessThanOrEqual(-20225.5);
    expect(s.max).toBeGreaterThanOrEqual(23225);
    expect(s.ticks).toContain(0);
    expect(niceScale([-5, -1]).max).toBe(0);
    expect(niceScale([])).toEqual({ min: 0, max: 1, step: 0.25, ticks: [0, 0.25, 0.5, 0.75, 1] });
    expect(niceScale([0, 0])).toEqual(niceScale([]));
    expect(niceScale([7]).ticks.at(-1)).toBeGreaterThanOrEqual(7);
  });
  it("places bars inside the plot, mirrored in RTL", () => {
    const scale = { min: 0, max: 100 };
    const l = barLayout({ n: 4, k: 2, width: 400, height: 200, scale });
    expect(l.slot).toBe(100);
    expect(l.y(0)).toBe(200);
    expect(l.y(100)).toBe(0);
    expect(l.y(50)).toBe(100);
    expect(l.x(0, 0)).toBeLessThan(l.x(0, 1));
    expect(l.x(3, 1) + l.bw).toBeLessThanOrEqual(400);
    const r = barLayout({ n: 4, k: 2, width: 400, height: 200, scale, rtl: true });
    expect(r.x(0, 0)).toBe(400 - l.x(0, 0) - l.bw);           // first category on the right
    expect(r.x(0, 0)).toBeGreaterThan(r.x(0, 1));             // first series nearest the start (right) edge
    const neg = barLayout({ n: 1, width: 100, height: 100, scale: { min: -50, max: 50 } });
    expect(neg.zero).toBe(50);
  });
  it("short axis labels", () => {
    expect(shortNum(1250000)).toBe("1.25M");
    expect(shortNum(45000)).toBe("45K");
    expect(shortNum(-3000)).toBe("-3K");
    expect(shortNum(250)).toBe("250");
    expect(shortNum(0)).toBe("0");
  });
});

describe("labels", () => {
  it("aging rows carry their share of the total", () => {
    const rows = agingRows({ current: 6900, d30: 1150, d60: 11500, d90: 0, over90: 0, total: 19550 });
    expect(rows.map((r) => r.key)).toEqual(["current", "d30", "d60", "d90", "over90"]);
    expect(rows.map((r) => r.share)).toEqual([35.3, 5.9, 58.8, 0, 0]);
    expect(agingRows(null).every((r) => r.amount === 0 && r.share === 0)).toBe(true);
  });
  it("payroll periods read month-year", () => {
    expect(periodLabel("2026-11")).toBe("11-2026");
    expect(periodLabel(null)).toBe("—");
  });
});
