import { describe, it, expect } from "vitest";
import {
  arNorm, matchPages, groupResults, flatten, optionId, paletteKey, isTypingTarget, opensPalette,
  loadRecent, pushRecent, visibleRecent,
} from "../src/lib/search.js";

const groups = [
  { group: ["الرئيسية", "Home"], items: [{ path: "/", label: ["لوحة المعلومات", "Dashboard"] }] },
  { group: ["المحاسبة", "Accounting"], items: [
    { path: "/accounting/journals", label: ["القيود اليومية", "Journal entries"] },
    { path: "/accounting/trial-balance", label: ["ميزان المراجعة", "Trial balance"] },
  ]},
  { group: ["المبيعات والفوترة", "Sales & invoicing"], items: [
    { path: "/sales/invoices", label: ["الفواتير الضريبية", "Tax invoices"] },
    { path: "/sales/customers", label: ["العملاء", "Customers"] },
  ]},
];
const mem = () => { const m = new Map(); return { getItem: (k) => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)) }; };

describe("arNorm (same rules as ar_norm in the database)", () => {
  it("normalises Arabic letters, tashkeel, tatweel, digits and case", () => {
    expect(arNorm("أَحْمَد")).toBe("احمد");
    expect(arNorm("إيمان آمنة")).toBe("ايمان امنه");
    expect(arNorm("مصطفى محـــمد")).toBe("مصطفي محمد");
    expect(arNorm("INV-٠٠٠٠٢")).toBe("inv-00002");
    expect(arNorm("  a   b ")).toBe("a b");
    expect(arNorm(null)).toBe("");
  });
});

describe("page matching", () => {
  it("finds a sidebar page by part of its Arabic name", () => {
    const r = matchPages(groups, "ميزان");
    expect(r.map((p) => p.link)).toEqual(["/accounting/trial-balance"]);
    expect(r[0]).toMatchObject({ kind: "page", id: "/accounting/trial-balance", label: ["ميزان المراجعة", "Trial balance"] });
  });
  it("ignores hamza / ta marbuta differences and matches English", () => {
    expect(matchPages(groups, "الفواتير الضريبيه")[0].link).toBe("/sales/invoices");
    expect(matchPages(groups, "trial BAL")[0].link).toBe("/accounting/trial-balance");
  });
  it("label matches come before group-only matches", () => {
    const r = matchPages(groups, "المحاسبه");   // the group name only
    expect(r.map((p) => p.link)).toEqual(["/accounting/journals", "/accounting/trial-balance"]);
    expect(matchPages(groups, "العملاء")[0].link).toBe("/sales/customers");
  });
  it("only pages it was given (already filtered by permission), nothing for an empty query", () => {
    expect(matchPages(groups.slice(0, 1), "ميزان")).toEqual([]);
    expect(matchPages(groups, "  ")).toEqual([]);
    expect(matchPages(groups, "ا", 2)).toHaveLength(2);
  });
});

describe("grouping", () => {
  const rows = [
    { kind: "journal", id: "j1", title: "JV-00005 — فاتورة مبيعات INV-00002", rank: 53.5 },
    { kind: "invoice", id: "i1", title: "INV-00002", rank: 109 },
    { kind: "journal", id: "j2", title: "JV-00009", rank: 60 },
    { kind: "customer", id: "c1", title: "عميل", rank: 53.5 },
  ];
  it("orders kinds by their best match, items by rank, pages last", () => {
    const g = groupResults(rows, [{ kind: "page", id: "/x", link: "/x" }]);
    expect(g.map((x) => x.kind)).toEqual(["invoice", "journal", "customer", "page"]);
    expect(g[1].items.map((x) => x.id)).toEqual(["j2", "j1"]);
    expect(flatten(g).map((x) => x.id)).toEqual(["i1", "j2", "j1", "c1", "/x"]);
  });
  it("handles no results", () => {
    expect(groupResults([], [])).toEqual([]);
    expect(groupResults(null)).toEqual([]);
  });
  it("gives every option a stable, valid DOM id", () => {
    expect(optionId({ kind: "page", id: "/accounting/trial-balance" })).toBe("gs-opt-page-_accounting_trial-balance");
    expect(optionId({ kind: "invoice", id: "5ccd46de-2481" })).toBe("gs-opt-invoice-5ccd46de-2481");
  });
});

describe("keyboard", () => {
  it("moves with the arrows, wrapping around", () => {
    expect(paletteKey("ArrowDown", 0, 3)).toEqual({ type: "move", index: 1 });
    expect(paletteKey("ArrowDown", 2, 3)).toEqual({ type: "move", index: 0 });
    expect(paletteKey("ArrowUp", 0, 3)).toEqual({ type: "move", index: 2 });
    expect(paletteKey("ArrowUp", 2, 3)).toEqual({ type: "move", index: 1 });
    expect(paletteKey("Home", 2, 3)).toEqual({ type: "move", index: 0 });
    expect(paletteKey("End", 0, 3)).toEqual({ type: "move", index: 2 });
  });
  it("opens with Enter only on an item, closes with Esc, ignores other keys", () => {
    expect(paletteKey("Enter", 1, 3)).toEqual({ type: "open" });
    expect(paletteKey("Enter", 0, 0)).toBe(null);
    expect(paletteKey("ArrowDown", 0, 0)).toBe(null);
    expect(paletteKey("Escape", 0, 0)).toEqual({ type: "close" });
    expect(paletteKey("a", 0, 3)).toBe(null);
  });
  it("Ctrl+K / ⌘K open from anywhere, '/' only outside text fields", () => {
    const body = { tagName: "BODY" }, input = { tagName: "INPUT" }, area = { tagName: "textarea" }, edit = { tagName: "DIV", isContentEditable: true };
    expect(opensPalette({ key: "k", ctrlKey: true, target: input })).toBe(true);
    expect(opensPalette({ key: "K", metaKey: true, target: body })).toBe(true);
    expect(opensPalette({ key: "ك", code: "KeyK", ctrlKey: true, target: body })).toBe(true);   // Arabic keyboard layout
    expect(opensPalette({ key: "k", ctrlKey: true, shiftKey: true, target: body })).toBe(false);
    expect(opensPalette({ key: "k", target: body })).toBe(false);
    expect(opensPalette({ key: "/", target: body })).toBe(true);
    expect(opensPalette({ key: "/", target: input })).toBe(false);
    expect(opensPalette({ key: "/", target: area })).toBe(false);
    expect(opensPalette({ key: "/", target: edit })).toBe(false);
    expect(isTypingTarget({ tagName: "select" })).toBe(true);
    expect(isTypingTarget(null)).toBe(false);
  });
});

describe("recently opened", () => {
  const item = (n) => ({ kind: "invoice", id: `i${n}`, link: `/sales/invoices/i${n}`, title: `INV-${n}`, rank: 100 });
  it("keeps the last 8, newest first, without duplicates", () => {
    const s = mem();
    for (let i = 1; i <= 10; i++) pushRecent("orgA", item(i), s);
    pushRecent("orgA", item(5), s);
    const r = loadRecent("orgA", s);
    expect(r).toHaveLength(8);
    expect(r.map((x) => x.id)).toEqual(["i5", "i10", "i9", "i8", "i7", "i6", "i4", "i3"]);
    expect(r[0]).not.toHaveProperty("rank");
  });
  it("is kept per company", () => {
    const s = mem();
    pushRecent("orgA", item(1), s);
    expect(loadRecent("orgB", s)).toEqual([]);
  });
  it("survives broken, foreign or blocked storage", () => {
    expect(loadRecent("orgA", { getItem: () => "{bad" })).toEqual([]);
    expect(loadRecent("orgA", { getItem: () => '[{"kind":"x","link":"https://evil.test"}, 5]' })).toEqual([]);
    expect(loadRecent("orgA", { getItem: () => { throw new Error("blocked"); } })).toEqual([]);
    const blocked = { getItem: () => null, setItem: () => { throw new Error("quota"); } };
    expect(pushRecent("orgA", item(1), blocked).map((x) => x.id)).toEqual(["i1"]);
  });
  it("drops pages that are no longer in the user's sidebar", () => {
    const recent = [{ kind: "page", link: "/accounting/trial-balance" }, { kind: "page", link: "/payroll" }, item(1)];
    expect(visibleRecent(recent, groups).map((x) => x.link)).toEqual(["/accounting/trial-balance", "/sales/invoices/i1"]);
  });
});
