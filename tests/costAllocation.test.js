import { describe, it, expect } from "vitest";
import { friendlyError } from "../src/errors.js";
import { activeOn, totalOn, peakTotal, allocationIssues, remainderOn, monthStart } from "../src/lib/costAllocation.js";

const t = (ar) => ar;
const projects = [{ id: "p1", label: "برج الشمال", status: "active" }, { id: "p2", label: "مجمع الجنوب", status: "active" },
                  { id: "px", label: "مشروع منتهٍ", status: "completed" }];

// same cases as supabase/tests/99l_cost_allocation_test.sql
describe("cost allocation rules", () => {
  const split = [{ key: "a", project_id: "p1", pct: 60, valid_from: "2026-01-01" }, { key: "b", project_id: "p2", pct: 40, valid_from: "2026-01-01" }];
  it("totals and remainder on a day", () => {
    expect(totalOn(split, "2026-08-31")).toBe(100);
    expect(remainderOn(split, "2026-08-31")).toBe(0);
    expect(remainderOn([{ project_id: "p2", pct: 80, valid_from: "2026-08-01" }], "2026-08-31")).toBe(20);
    expect(remainderOn(split, "2025-12-31")).toBe(null);
    expect(activeOn([{ pct: 10, valid_from: "2026-01-01", valid_to: "2026-07-31" }], "2026-08-01")).toEqual([]);
    expect(monthStart("2026-12-13")).toBe("2026-12-01");
  });
  it("accepts a valid split, and ranges that follow each other", () => {
    expect(allocationIssues(split, projects, t)).toEqual([]);
    expect(allocationIssues([{ key: "a", project_id: "p1", pct: 100, valid_from: "2026-01-01", valid_to: "2026-07-31" },
                             { key: "b", project_id: "p2", pct: 80, valid_from: "2026-08-01" }], projects, t)).toEqual([]);
  });
  it("refuses more than 100% on any date", () => {
    const rows = [...split, { key: "c", project_id: "px", pct: 10, valid_from: "2026-06-01", id: "x", orig_project_id: "px" }];
    expect(peakTotal(rows)).toEqual({ day: "2026-06-01", total: 110 });
    expect(allocationIssues(rows, projects, t).some((i) => typeof i === "string" && /110%/.test(i))).toBe(true);
  });
  it("refuses overlapping ranges on the same project", () => {
    const rows = [...split, { key: "c", project_id: "p1", pct: 0.5, valid_from: "2026-12-01" }];
    expect(allocationIssues(rows, projects, t).find((i) => i.key === "c").msg).toMatch(/متداخلتان/);
  });
  it("refuses a new row on an inactive project, keeps an existing one", () => {
    expect(allocationIssues([{ key: "a", project_id: "px", pct: 50, valid_from: "2026-01-01" }], projects, t)[0].msg).toMatch(/غير نشط/);
    expect(allocationIssues([{ key: "a", id: "1", orig_project_id: "px", project_id: "px", pct: 50, valid_from: "2026-01-01" }], projects, t)).toEqual([]);
  });
  it("checks each row's fields", () => {
    const msgs = allocationIssues([{ key: "a", pct: 0, valid_from: "2026-02-01", valid_to: "2026-01-01" }], projects, t).map((i) => i.msg);
    expect(msgs).toHaveLength(3);
  });
});

describe("cost allocation errors", () => {
  it("explains the database rules in plain words", () => {
    expect(friendlyError({ message: "cost allocations of an employee cannot exceed 100% (110.00 on 2026-01-01)" }, "ar")).toMatch(/يتجاوز 100%/);
    expect(friendlyError({ message: "cost allocation project must be an active project of this company" }, "en")).toMatch(/active project/);
    expect(friendlyError({ message: "payroll cost cannot be redistributed: the period is closed for 2026-07-31" }, "ar")).toMatch(/إعادة توزيع/);
  });
});
