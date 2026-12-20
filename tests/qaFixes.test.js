// QA retest 2026-12-20: create screens never crash on "/new", Back never lands on "/new", the company switch
// keeps the page, alert links carry their window, portal activation needs an e-mail, portal-only users get no
// management route.
import { describe, it, expect } from "vitest";
import { editorMode } from "../src/lib/editorMode.js";
import { createTrail, isNewRoute, createDirtyTracker } from "../src/lib/navHistory.js";
import { routeAfterOrgSwitch } from "../src/lib/orgSwitch.js";
import { filtersFromLink, linkStillApplies } from "../src/lib/reportLinks.js";
import { portalActivationBlock, portalPath, isPortalOnly } from "../src/lib/ess.js";
import { isOrderableRequest, isReceivableOrder } from "../src/lib/purchasing.js";

describe("editorMode — record editors that are also their own /new screen", () => {
  const base = { isNew: true, canManage: true, ready: true, record: null, form: null, editable: true };
  it("/new before the form is initialised → loading, never the read-only view (the null.status / null.lines crash)", () => {
    expect(editorMode({ ...base })).toBe("loading");
    expect(editorMode({ ...base, ready: false })).toBe("loading");
  });
  it("/new with the form → edit", () => expect(editorMode({ ...base, form: { lines: [] } })).toBe("edit"));
  it("/new without the permission → denied (a message), whatever else is loaded", () => {
    expect(editorMode({ ...base, canManage: false })).toBe("denied");
    expect(editorMode({ ...base, canManage: false, form: { lines: [] } })).toBe("denied");
  });
  it("a saved record: loading until it and the lookups arrive; view or edit after", () => {
    const saved = { ...base, isNew: false };
    expect(editorMode({ ...saved })).toBe("loading");
    expect(editorMode({ ...saved, record: { status: "draft" }, ready: false })).toBe("loading");
    expect(editorMode({ ...saved, record: { status: "approved" }, editable: false, form: null })).toBe("view");
    expect(editorMode({ ...saved, record: { status: "draft" }, editable: true, form: null })).toBe("view");
    expect(editorMode({ ...saved, record: { status: "draft" }, editable: true, form: {} })).toBe("edit");
    expect(editorMode({ ...saved, record: { status: "approved" }, canManage: false, editable: false })).toBe("view");
  });
  it("the view branch is only ever reached with a record", () => {
    for (const isNew of [true, false]) for (const canManage of [true, false]) for (const ready of [true, false])
      for (const form of [null, {}]) for (const editable of [true, false])
        if (editorMode({ isNew, canManage, ready, record: null, form, editable }) === "view") throw new Error("view without a record");
  });
});

describe("navigation history — Back never returns to a /new form", () => {
  it("isNewRoute", () => {
    expect(isNewRoute("/sales/quotations/new")).toBe(true);
    expect(isNewRoute("/sales/invoices/new?customer=1")).toBe(true);
    expect(isNewRoute("/me/requests/new/letter")).toBe(true);
    expect(isNewRoute("/sales/quotations/123")).toBe(false);
    expect(isNewRoute("/news")).toBe(false);
  });
  it("list → /new → save (go to the record replaces /new) → Back = the list", () => {
    const tr = createTrail("/sales/quotations");
    tr.onChange("/sales/quotations/new");
    expect(tr.shouldReplace("/sales/quotations/q1")).toBe(true);
    tr.markReplace(); tr.onChange("/sales/quotations/q1");
    expect(tr.stack).toEqual(["/sales/quotations", "/sales/quotations/q1"]);
    expect(tr.backSteps()).toBe(1);
    tr.onChange("/sales/quotations");
    expect(tr.stack).toEqual(["/sales/quotations"]);
  });
  it("same for purchase requests / orders, invoices, bills, journals, assets, commissions", () => {
    for (const list of ["/purchasing/requests", "/purchasing/orders", "/sales/invoices", "/finance/bills", "/accounting/journals", "/assets", "/finance/commissions"]) {
      const tr = createTrail("/");
      tr.onChange(list); tr.onChange(`${list}/new`);
      tr.markReplace(); tr.onChange(`${list}/abc`);
      expect(tr.stack).toEqual(["/", list, `${list}/abc`]);
      expect(tr.backSteps()).toBe(1);
    }
  });
  it("Back skips a /new entry still in the trail (e.g. left through a sidebar link)", () => {
    const tr = createTrail("/sales/quotations");
    tr.onChange("/sales/quotations/new");
    tr.onChange("/projects");                       // a link, not go(): pushed
    expect(tr.backSteps()).toBe(2);                 // history.go(-2) → the list
    tr.onChange("/sales/quotations");
    expect(tr.stack).toEqual(["/sales/quotations"]);
  });
  it("nothing to go back to → 0 (the caller opens the fallback list)", () => {
    expect(createTrail("/sales/quotations/q1").backSteps()).toBe(0);
    const tr = createTrail("/sales/quotations/new"); tr.markReplace(); tr.onChange("/sales/quotations/q1");
    expect(tr.backSteps()).toBe(0);
  });
  it("go() from a normal page pushes; the browser's own back pops", () => {
    const tr = createTrail("/sales/quotations");
    expect(tr.shouldReplace("/sales/quotations/q1")).toBe(false);
    tr.onChange("/sales/quotations/q1"); tr.onChange("/sales/quotations");
    expect(tr.stack).toEqual(["/sales/quotations"]);
  });
  it("replacePath keeps the trail in step", () => {
    const tr = createTrail("/sales/invoices"); tr.replaceCurrent("/sales/invoices?status=paid");
    expect(tr.current).toBe("/sales/invoices?status=paid");
  });
});

describe("unsaved-changes tracker", () => {
  it("a new form is clean until edited", () => {
    const d = createDirtyTracker();
    expect(d.step(null, null)).toBe(false);
    const f = { a: 1 };
    expect(d.step(f, null)).toBe(false);
    expect(d.step(f, null)).toBe(false);                // React may render twice
    expect(d.step({ a: 2 }, null)).toBe(true);
    expect(d.step({ a: 1 }, null)).toBe(false);          // edited back
  });
  it("cleared (after save) or another record → a fresh baseline", () => {
    const d = createDirtyTracker();
    d.step({ a: 1 }, null); expect(d.step({ a: 2 }, null)).toBe(true);
    expect(d.step(null, null)).toBe(false);
    expect(d.step({ id: "x", a: 9 }, null)).toBe(false);
    expect(d.step({ id: "y", a: 9 }, null)).toBe(false);
  });
  it("a reloaded record (new source) rebuilds the form without counting as an edit", () => {
    const d = createDirtyTracker();
    const r1 = { id: "x" }, r2 = { id: "x", updated_at: 2 };
    const f1 = { id: "x", v: 1 };
    d.step(f1, r1);
    expect(d.step({ id: "x", v: 2 }, r1)).toBe(true);
    const f2 = { id: "x", v: 2, updated_at: 2 };
    expect(d.step({ id: "x", v: 2 }, r2)).toBe(false);   // the render where the source changed
    expect(d.step(f2, r2)).toBe(false);                  // the effect rebuilt the form
    expect(d.step(f2, r2)).toBe(false);
    expect(d.step({ ...f2, v: 3 }, r2)).toBe(true);      // a real edit afterwards
  });
});

describe("switching company keeps the page", () => {
  const nav = [
    { items: [{ path: "/" }, { path: "/approvals", perm: "approvals.view" }] },
    { module: "sales", items: [{ path: "/sales/quotations", perm: "sales.view" }, { path: "/sales/invoices", perm: "sales.view" }] },
    { items: [{ path: "/purchasing/requests", perm: ["purchasing.view", "projects.view"] }, { path: "/purchasing/orders", perm: "purchasing.view" }] },
    { items: [{ path: "/projects", perm: "projects.view" }] },
    { items: [{ path: "/settings/branches", perm: "settings.manage" }, { path: "/reports", perm: "reports.view" }] },
  ];
  const details = [
    { path: "/reports/:key", perm: "reports.view" },
    { path: "/sales/quotations/:id", perm: "sales.view" },
    { path: "/purchasing/orders/:id", perm: "purchasing.view" },
    { path: "/projects/:id", perm: "projects.view" },
    { path: "/projects/:id/billing/:billingId", perm: "projects.view" },
  ];
  const all = { nav, details, can: () => true, modules: new Set(["sales"]) };
  it("a settings / list page the new company has → stay", () => {
    expect(routeAfterOrgSwitch("/settings/branches", all)).toBe("/settings/branches");
    expect(routeAfterOrgSwitch("/sales/invoices?status=paid", all)).toBe("/sales/invoices");
    expect(routeAfterOrgSwitch("/reports/expiry?days=30", all)).toBe("/reports/expiry");
  });
  it("a record (or /new) → its list", () => {
    expect(routeAfterOrgSwitch("/sales/quotations/0b7c", all)).toBe("/sales/quotations");
    expect(routeAfterOrgSwitch("/purchasing/orders/new", all)).toBe("/purchasing/orders");
    expect(routeAfterOrgSwitch("/projects/p1/billing/b1", all)).toBe("/projects");
  });
  it("no permission or module off in the new company → dashboard", () => {
    const can = (p) => (Array.isArray(p) ? p : [p]).includes("sales.view");
    expect(routeAfterOrgSwitch("/settings/branches", { ...all, can })).toBe("/");
    expect(routeAfterOrgSwitch("/purchasing/orders/x", { ...all, can })).toBe("/");
    expect(routeAfterOrgSwitch("/sales/invoices", { ...all, modules: new Set() })).toBe("/");
    expect(routeAfterOrgSwitch("/reports/expiry", { ...all, can })).toBe("/");
    expect(routeAfterOrgSwitch("/nowhere", all)).toBe("/");
    expect(routeAfterOrgSwitch("/", all)).toBe("/");
  });
  it("an array permission (purchase requests: purchasing.view or projects.view)", () => {
    const can = (p) => (Array.isArray(p) ? p : [p]).includes("projects.view");
    expect(routeAfterOrgSwitch("/purchasing/requests", { ...all, can })).toBe("/purchasing/requests");
  });
});

describe("report opened from a dashboard alert", () => {
  const filters = [
    { key: "days", type: "select", default: () => "60", options: [{ id: "30" }, { id: "60" }, { id: "90" }] },
    { key: "docs", type: "select", default: () => "all", options: [{ id: "all" }, { id: "ids" }, { id: "contracts" }] },
    { key: "as_of", type: "date", default: () => "2026-12-20" },
  ];
  it("the alert link sets the window and documents; unknown values fall back to the defaults", () => {
    const l = filtersFromLink(filters, "#/reports/expiry?days=30&docs=ids&from=documents_expiring");
    expect(l.values).toEqual({ days: "30", docs: "ids", as_of: "2026-12-20" });
    expect(l.linked).toEqual({ days: "30", docs: "ids" });
    expect(l.from).toBe("documents_expiring");
    expect(filtersFromLink(filters, "#/reports/expiry?days=7&as_of=junk").values).toEqual({ days: "60", docs: "all", as_of: "2026-12-20" });
    expect(filtersFromLink(filters, "#/reports/expiry").values.days).toBe("60");
  });
  it("the «from alert» note shows while the link's filters apply, and goes when the user changes one", () => {
    const l = filtersFromLink(filters, "?days=30&docs=ids&from=documents_expiring");
    expect(linkStillApplies(l, l.values)).toBe(true);
    expect(linkStillApplies(l, { ...l.values, days: "90" })).toBe(false);
    expect(linkStillApplies(filtersFromLink(filters, "?days=30"), { days: "30" })).toBe(false);   // no alert named
  });
});

describe("portal accounts and portal-only users", () => {
  it("activation needs an inactive account, a current employee and an e-mail", () => {
    expect(portalActivationBlock({ email: "a@b.co", status: "active" }, "inactive")).toBe(null);
    expect(portalActivationBlock({ email: "a@b.co" }, undefined)).toBe(null);
    expect(portalActivationBlock({ email: "  ", status: "active" }, "inactive")).toBe("no_email");
    expect(portalActivationBlock({ email: null }, "inactive")).toBe("no_email");
    expect(portalActivationBlock({ email: "a@b.co", status: "terminated" }, "inactive")).toBe("terminated");
    expect(portalActivationBlock({ email: "a@b.co" }, "active")).toBe("not_inactive");
  });
  it("a portal-only employee never gets a management route — everything opens the portal (#/me)", () => {
    const employee = { portalOnly: isPortalOnly(["ess.self"]), linked: true };
    expect(employee.portalOnly).toBe(true);
    for (const p of ["/", "/settings/roles", "/settings/users", "/hr/employees", "/payroll", "/sales/invoices/new", "/purchasing/orders/x",
                     "/reports/expiry", "/accounting/journals", "/hr/portal", "/mex"]) {
      expect(portalPath(p, employee)).toBe("/me");
    }
    expect(portalPath("/approvals", employee)).toBe("/me/team");
    expect(portalPath("/me/payslips", employee)).toBe("/me/payslips");
  });
  it("a management user linked to an employee gets the portal only on /me", () => {
    expect(portalPath("/settings/roles", { portalOnly: false, linked: true })).toBe(null);
    expect(portalPath("/me", { portalOnly: false, linked: true })).toBe("/me");
    expect(portalPath("/me", { portalOnly: false, linked: false })).toBe(null);
  });
});

describe("purchasing empty states link to the documents they start from", () => {
  it("RFQs start from approved requests not fully ordered", () => {
    expect(["approved", "partially_ordered", "ordered", "draft", "submitted"].map((status) => isOrderableRequest({ status }))).toEqual([true, true, false, false, false]);
  });
  it("receipts start from approved / sent / partially received orders", () => {
    expect(["approved", "sent", "partially_received", "received", "draft", "closed"].map((status) => isReceivableOrder({ status }))).toEqual([true, true, true, false, false, false]);
  });
});
