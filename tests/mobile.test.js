import { describe, it, expect } from "vitest";
import { cardLayout, isStatusColumn, footerLayout, bottomTabs, currentNavItem, cardLabel, MAX_CARD_FIELDS } from "../src/lib/mobile.js";

const keys = (cols) => cols.map((c) => c.key);

describe("table rows as cards", () => {
  it("without hints: first column is the title, the status column the badge, the rest label/value pairs", () => {
    const cols = [
      { key: "number", label: "No." }, { key: "date", label: "Date", type: "date" }, { key: "customer", label: "Customer" },
      { key: "total", label: "Total", type: "money" }, { key: "status", label: "Status" },
    ];
    const l = cardLayout(cols);
    expect(l.title.key).toBe("number");
    expect(l.badge.key).toBe("status");
    expect(keys(l.fields)).toEqual(["date", "customer", "total"]);
    expect(l.more).toEqual([]);
    expect(l.secondary).toEqual([]);
  });

  it(`shows at most ${MAX_CARD_FIELDS} pairs; the rest go behind «المزيد»`, () => {
    const cols = ["a", "b", "c", "d", "e", "f", "g"].map((k) => ({ key: k, label: k.toUpperCase() }));
    const l = cardLayout(cols);
    expect(l.title.key).toBe("a");
    expect(keys(l.fields)).toEqual(["b", "c", "d", "e"]);
    expect(keys(l.more)).toEqual(["f", "g"]);
    expect(keys(cardLayout(cols, 2).more)).toEqual(["d", "e", "f", "g"]);
  });

  it("follows the hints: primary, caption, secondary, badge, mobileWide, hideOnMobile", () => {
    const cols = [
      { key: "code", label: "Code", caption: true }, { key: "name", label: "Project", primary: true },
      { key: "customer", label: "Customer", secondary: true }, { key: "contract", label: "Contract", type: "money", hideOnMobile: true },
      { key: "billed", label: "Billed", mobileWide: true }, { key: "status", label: "Status", badge: true },
      { key: "health", label: "Alerts", mobileWide: true },
    ];
    const l = cardLayout(cols);
    expect(l.title.key).toBe("name");
    expect(keys(l.captions)).toEqual(["code"]);
    expect(keys(l.secondary)).toEqual(["customer"]);
    expect(l.badge.key).toBe("status");
    expect(keys(l.wide)).toEqual(["billed", "health"]);
    expect(l.fields).toEqual([]);
    expect(JSON.stringify(l)).not.toContain("contract");
  });

  it("an explicit badge wins over a status-like column; that column becomes a pair", () => {
    const l = cardLayout([{ key: "name", label: "Name" }, { key: "status", label: "Status" }, { key: "flag", label: "", badge: true }]);
    expect(l.badge.key).toBe("flag");
    expect(keys(l.fields)).toEqual(["status"]);
  });

  it("columns without a label (buttons, flags) go to the bottom, not to the pairs", () => {
    const l = cardLayout([{ key: "name", label: "Name" }, { key: "x", label: "" }, { key: "city", label: "City" }]);
    expect(keys(l.extra)).toEqual(["x"]);
    expect(keys(l.fields)).toEqual(["city"]);
  });

  it("uses mobileLabel on the card", () => {
    expect(cardLabel({ label: "Total incl. VAT", mobileLabel: "Total" })).toBe("Total");
    expect(cardLabel({ label: "Total" })).toBe("Total");
  });

  it("recognises status-like columns", () => {
    expect(isStatusColumn({ key: "status" })).toBe(true);
    expect(isStatusColumn({ key: "zatca_status" })).toBe(true);
    expect(isStatusColumn({ key: "x", type: "badge" })).toBe(true);
    expect(isStatusColumn({ key: "statuses" })).toBe(false);
    expect(isStatusColumn({ key: "total" })).toBe(false);
  });

  it("copes with no columns", () => {
    const l = cardLayout(undefined);
    expect(l.title).toBe(null);
    expect(l.badge).toBe(null);
    expect(l.fields).toEqual([]);
  });

  it("totals row: caption cells and the column under each value", () => {
    const cols = [{ key: "a", label: "A" }, { key: "b", label: "B" }, { key: "c", label: "C" }, { key: "d", label: "Amount" }, { key: "e", label: "Status" }];
    const l = footerLayout([{ span: 3 }, { span: 1 }, {}], cols);
    expect(l[0]).toEqual({ title: true });
    expect(l[1].column.key).toBe("d");
    expect(l[2].column.key).toBe("e");
    // one cell per column: the first one is the caption («الإجمالي»)
    const m = footerLayout([{}, {}, { span: 1 }], cols);
    expect(m[0].title).toBe(true);
    expect(m[1].column.key).toBe("b");
    expect(m[2].column.key).toBe("c");
    // more cells than columns: the extra ones have no column → caption
    expect(footerLayout([{}, {}], [{ key: "a", label: "A" }])[1]).toEqual({ title: true });
  });
});

describe("bottom bar", () => {
  const nav = (paths) => [{ group: ["الرئيسية", "Home"], flat: true, items: [{ path: "/" }, { path: "/approvals" }] },
    { group: ["x", "x"], items: paths.map((p) => ({ path: p, label: [p, p] })) }];

  it("shows only the tabs the user's sidebar has (permission / module)", () => {
    expect(bottomTabs(nav(["/sales/invoices", "/projects"]), "/").map((b) => b.path)).toEqual(["/", "/sales/invoices", "/projects"]);
    expect(bottomTabs(nav(["/projects"]), "/").map((b) => b.path)).toEqual(["/", "/projects"]);
    expect(bottomTabs(nav([]), "/").map((b) => b.path)).toEqual(["/"]);
    expect(bottomTabs([], "/")).toEqual([]);
  });

  it("highlights the current section, including its detail pages; home only on the dashboard", () => {
    const on = (path) => bottomTabs(nav(["/sales/invoices", "/projects"]), path).filter((b) => b.active).map((b) => b.path);
    expect(on("/")).toEqual(["/"]);
    expect(on("/projects/123/billing/9")).toEqual(["/projects"]);
    expect(on("/sales/invoices/new")).toEqual(["/sales/invoices"]);
    expect(on("/finance/bills")).toEqual([]);
  });

  it("top-bar title: the deepest sidebar item holding the page", () => {
    const groups = [{ group: ["g", "g"], items: [{ path: "/", label: ["الرئيسية", "Home"] }, { path: "/payroll", label: ["مسيّرات", "Runs"] },
      { path: "/payroll/allocations", label: ["توزيع", "Allocation"] }] }];
    expect(currentNavItem(groups, "/payroll/allocations").path).toBe("/payroll/allocations");
    expect(currentNavItem(groups, "/payroll/abc").path).toBe("/payroll");
    expect(currentNavItem(groups, "/").path).toBe("/");
    expect(currentNavItem(groups, "/nowhere")).toBe(null);
  });
});
