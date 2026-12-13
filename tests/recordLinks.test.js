import { describe, it, expect } from "vitest";
import { recordAt } from "../src/lib/recordLinks.js";

const id = "6f1c2a4e-1b2c-4d5e-8f90-123456789abc";
const id2 = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d";

describe("record links", () => {
  it("maps a record page to its table and id", () => {
    expect(recordAt(`/sales/invoices/${id}`)).toEqual({ table: "invoices", id });
    expect(recordAt(`/projects/${id}`)).toEqual({ table: "projects", id });
    expect(recordAt(`/projects/${id}/billing/${id2}`)).toEqual({ table: "progress_billings", id: id2 });
    expect(recordAt(`/payroll/${id}?tab=lines`)).toEqual({ table: "payroll_runs", id });
    expect(recordAt(`/finance/bills/${id}`)).toEqual({ table: "bills", id });
  });
  it("ignores lists, new records and non-ids", () => {
    expect(recordAt("/")).toBeNull();
    expect(recordAt("/sales/invoices")).toBeNull();
    expect(recordAt("/sales/invoices/new")).toBeNull();
    expect(recordAt("/reports/trial-balance")).toBeNull();
    expect(recordAt(null)).toBeNull();
  });
});
