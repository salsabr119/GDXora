import { describe, expect, it } from "vitest";
import { fmtDate as fmtDateRaw, fmtDateTime as fmtDateTimeRaw, plainDate, date as dateRaw } from "../src/lib/format.js";
// the display helpers wrap their text in LRI…PDI isolates; compare the visible text
const bare = (s) => s.replace(/[\u2066-\u2069]/g, "");
const fmtDate = (d) => bare(fmtDateRaw(d)), fmtDateTime = (d) => bare(fmtDateTimeRaw(d)), date = (d) => bare(dateRaw(d));
import { nationalityName, nationalityOptions, countryName, NATIONALITIES } from "../src/lib/nationality.js";
import { applyFilter, countFilters, hashQuery, selectedFilter, withParam } from "../src/lib/filters.js";
import { crumbsFor } from "../src/lib/breadcrumbs.js";

describe("dates inside Arabic text", () => {
  it("are isolated left-to-right so the bidi algorithm cannot reorder their parts", () => {
    expect(fmtDateRaw("2026-03-05")).toBe("\u206605-03-2026\u2069");
    expect(plainDate("2026-03-05")).toBe("05-03-2026");          // file names, spreadsheets
    expect(fmtDateRaw(null)).toBe("—");
  });
});

describe("fmtDate — one display format DD-MM-YYYY", () => {
  it("plain dates are shown as is, without a time-zone shift", () => {
    expect(fmtDate("2026-03-05")).toBe("05-03-2026");
    expect(fmtDate("2026-12-31")).toBe("31-12-2026");
    expect(date("2026-01-01", "en")).toBe("01-01-2026");   // same in both languages
  });
  it("instants become their calendar day in Riyadh", () => {
    expect(fmtDate("2026-03-05T22:30:00Z")).toBe("06-03-2026");      // 01:30 on the 6th in Riyadh
    expect(fmtDate("2026-03-05T10:00:00+00:00")).toBe("05-03-2026");
    expect(fmtDate(new Date(Date.UTC(2026, 0, 31, 21, 0)))).toBe("01-02-2026");
  });
  it("empty and unreadable values", () => {
    expect(fmtDate(null)).toBe("—");
    expect(fmtDate("")).toBe("—");
    expect(fmtDate(undefined)).toBe("—");
    expect(fmtDate("not a date")).toBe("not a date");
  });
  it("date + time", () => {
    expect(fmtDateTime("2026-03-05T09:07:00Z")).toBe("05-03-2026 12:07");
    expect(fmtDateTime(null)).toBe("—");
  });
});

describe("nationality → demonym under «الجنسية»", () => {
  it("nationality in the UI language", () => {
    expect(nationalityName("SA", "ar")).toBe("سعودي");
    expect(nationalityName("EG", "ar")).toBe("مصري");
    expect(nationalityName("EG", "en")).toBe("Egyptian");
    expect(nationalityName("in", "en")).toBe("Indian");
    expect(nationalityName("PH", "en")).toBe("Filipino");
  });
  it("covers the common workforce nationalities", () => {
    for (const c of ["SA", "EG", "IN", "PK", "BD", "PH", "NP", "LK", "YE", "SD", "JO", "SY", "LB", "PS", "ID", "ET", "KE", "UG", "TR", "GB", "US"]) {
      expect(NATIONALITIES[c], c).toBeTruthy();
      expect(nationalityName(c, "ar")).not.toBe(c);
      expect(nationalityName(c, "en")).not.toBe(c);
    }
  });
  it("falls back to the code (or free text) and a dash when empty", () => {
    expect(nationalityName("ZZ", "ar")).toBe("ZZ");
    expect(nationalityName("هندي", "ar")).toBe("هندي");
    expect(nationalityName(null)).toBe("—");
  });
  it("the country name stays available", () => {
    expect(countryName("EG", "ar")).toBe("مصر");
    expect(countryName("GB", "en")).toBe("United Kingdom");
  });
  it("datalist options: «مصري (EG)», Saudi first, codes as ids", () => {
    const ar = nationalityOptions("ar");
    expect(ar[0]).toEqual({ id: "SA", label: "سعودي (SA)" });
    expect(ar.find((x) => x.id === "EG").label).toBe("مصري (EG)");
    expect(nationalityOptions("en").find((x) => x.id === "PK").label).toBe("Pakistani (PK)");
  });
});

describe("filter chips", () => {
  const rows = [{ s: "draft" }, { s: "issued" }, { s: "issued" }, { s: "paid" }];
  const filters = [
    { key: "draft", test: (r) => r.s === "draft" },
    { key: "issued", test: (r) => r.s === "issued" },
    { key: "overdue", test: () => false },
  ];
  it("counts every chip", () => {
    expect(countFilters(rows, filters)).toEqual({ all: 4, draft: 1, issued: 2, overdue: 0 });
    expect(countFilters(null, filters)).toEqual({ all: 0, draft: 0, issued: 0, overdue: 0 });
  });
  it("applies the selected chip; none / unknown → all rows", () => {
    expect(applyFilter(rows, filters, "issued")).toHaveLength(2);
    expect(applyFilter(rows, filters, "")).toBe(rows);
    expect(applyFilter(rows, filters, "nope")).toBe(rows);
    expect(applyFilter(null, filters, "issued")).toBe(null);
  });
  it("reads the chip from the hash query", () => {
    expect(hashQuery("#/sales/invoices?status=overdue&x=1").get("x")).toBe("1");
    expect(selectedFilter("#/sales/invoices?status=overdue", filters)).toBe("overdue");
    expect(selectedFilter("#/sales/invoices?status=bogus", filters)).toBe("");
    expect(selectedFilter("#/sales/invoices", filters)).toBe("");
    expect(selectedFilter("#/projects/1?billing=draft", filters, "billing")).toBe("draft");
  });
  it("writes the chip into the hash path, keeping other keys", () => {
    expect(withParam("#/sales/invoices", "status", "overdue")).toBe("/sales/invoices?status=overdue");
    expect(withParam("#/sales/invoices?status=draft", "status", "")).toBe("/sales/invoices");
    expect(withParam("/finance/bills?project=7&status=draft", "status", "all")).toBe("/finance/bills?project=7");
    expect(withParam("#/x?a=1", "status", "paid")).toBe("/x?a=1&status=paid");
  });
});

describe("breadcrumbs", () => {
  const nav = [
    { group: ["الرئيسية", "Home"], items: [{ path: "/", label: ["لوحة المعلومات", "Dashboard"] }, { path: "/approvals", label: ["الاعتمادات", "Approvals"] }] },
    { group: ["المبيعات والفوترة", "Sales"], items: [{ path: "/sales/quotations", label: ["عروض الأسعار", "Quotations"] }, { path: "/sales/invoices", label: ["الفواتير الضريبية", "Tax invoices"] }] },
    { group: ["المشاريع", "Projects"], items: [{ path: "/projects", label: ["المشاريع والعقود", "Projects & contracts"] }] },
    { group: ["الرواتب", "Payroll"], items: [{ path: "/payroll", label: ["مسيّرات الرواتب", "Payroll runs"] }, { path: "/payroll/allocations", label: ["التوزيع", "Allocation"] }] },
  ];
  const details = [{ path: "/sales/invoices/:id" }, { path: "/projects/:id" }, { path: "/projects/:id/billing/:billingId" }, { path: "/payroll/:id" }];

  it("a list from the sidebar: group (link to its first page) › list", () => {
    expect(crumbsFor("/sales/invoices?status=overdue", nav, details)).toEqual({ detail: false, trail: [
      { label: "المبيعات والفوترة", path: "/sales/quotations" }, { label: "الفواتير الضريبية", path: null }] });
  });
  it("the group is not a link to the page itself", () => {
    expect(crumbsFor("/projects", nav, details).trail[0]).toEqual({ label: "المشاريع", path: null });
  });
  it("a detail page: group › list (link); the page adds the record", () => {
    expect(crumbsFor("/sales/invoices/abc", nav, details, "en")).toEqual({ detail: true, trail: [
      { label: "Sales", path: "/sales/quotations" }, { label: "Tax invoices", path: "/sales/invoices" }] });
    expect(crumbsFor("/projects/1/billing/2", nav, details).trail.map((c) => c.label)).toEqual(["المشاريع", "المشاريع والعقود"]);
  });
  it("a sidebar page wins over a detail pattern; the closest list is the parent", () => {
    expect(crumbsFor("/payroll/allocations", nav, details).detail).toBe(false);
    expect(crumbsFor("/payroll/42", nav, details).trail[1]).toEqual({ label: "مسيّرات الرواتب", path: "/payroll" });
  });
  it("no trail on the dashboard or an unknown page", () => {
    expect(crumbsFor("/", nav, details).trail).toEqual([]);
    expect(crumbsFor("/nowhere/1", nav, details).trail).toEqual([]);
    expect(crumbsFor("/approvals", nav, details).trail[0]).toEqual({ label: "الرئيسية", path: "/" });
  });
});
