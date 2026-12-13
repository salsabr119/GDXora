import { describe, it, expect } from "vitest";
import { isActive, activeGroup, loadOpen, saveOpen, withActive } from "../src/lib/sidenav.js";

const groups = [
  { group: ["الرئيسية", "Home"], flat: true, items: [{ path: "/" }, { path: "/approvals" }] },
  { group: ["المحاسبة", "Accounting"], items: [{ path: "/accounting/journals" }] },
  { group: ["المشاريع", "Projects"], items: [{ path: "/projects" }] },
];
const mem = () => { const m = new Map(); return { getItem: (k) => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)) }; };

describe("sidebar", () => {
  it("marks the page and its detail pages active, but '/' only on the dashboard", () => {
    expect(isActive("/projects", "/projects/123")).toBe(true);
    expect(isActive("/projects", "/projectsX")).toBe(false);
    expect(isActive("/", "/projects")).toBe(false);
    expect(isActive("/", "/")).toBe(true);
  });
  it("finds the group of the current page", () => {
    expect(activeGroup(groups, "/projects/abc/billing/x")).toBe("المشاريع");
    expect(activeGroup(groups, "/nowhere")).toBe(null);
  });
  it("remembers open groups and always opens the current one", () => {
    const s = mem();
    expect(loadOpen(s)).toBe(null);
    saveOpen(new Set(["المحاسبة"]), s);
    const open = withActive(loadOpen(s), groups, "/projects/1");
    expect([...open].sort()).toEqual(["المحاسبة", "المشاريع"].sort());
  });
  it("survives broken or blocked storage", () => {
    expect(loadOpen({ getItem: () => "{bad" })).toBe(null);
    expect(loadOpen({ getItem: () => { throw new Error("blocked"); } })).toBe(null);
    expect(() => saveOpen(new Set(), { setItem: () => { throw new Error("full"); } })).not.toThrow();
  });
});
