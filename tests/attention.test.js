import { describe, it, expect } from "vitest";
import { sortAttention, attentionClass, attentionTitle, attentionAction, bellBadge, bellItems, attentionHref, hasAmount, BELL_MAX } from "../src/lib/attention.js";

const row = (kind, severity, extra = {}) => ({ kind, severity, title_ar: `ع ${kind}`, title_en: `E ${kind}`, link: `/${kind}`, ...extra });

describe("attention helpers", () => {
  it("sorts danger, warning, info, then unknown — keeping the server order inside a severity", () => {
    const rows = [row("a", "info"), row("b", "warning"), row("c", "danger"), row("d", "warning"), row("e", "other"), row("f", "danger")];
    expect(sortAttention(rows).map((r) => r.kind)).toEqual(["c", "f", "b", "d", "a", "e"]);
    expect(sortAttention(null)).toEqual([]);
    expect(rows[0].kind).toBe("a");                      // input untouched
  });
  it("colours by severity: red, amber, blue, grey", () => {
    expect(["danger", "warning", "info", "x", undefined].map(attentionClass)).toEqual(["bad", "warn", "note", "grey", "grey"]);
  });
  it("picks the title and the action label in the user's language", () => {
    const r = row("ar_overdue", "danger", { action_ar: "تحصيل", action_en: "Collect" });
    expect(attentionTitle(r)).toBe("ع ar_overdue");
    expect(attentionTitle(r, "en")).toBe("E ar_overdue");
    expect(attentionTitle({ title_ar: "فقط" }, "en")).toBe("فقط");
    expect(attentionAction(r)).toBe("تحصيل ›");
    expect(attentionAction(r, "en")).toBe("Collect ›");
    expect(attentionAction({}, "ar")).toBe("فتح ›");
    expect(attentionAction({ action_ar: "توزيع" }, "en")).toBe("توزيع ›");
  });
  it("bell badge: empty for none, 9+ above nine", () => {
    expect(bellBadge(0)).toBe("");
    expect(bellBadge(null)).toBe("");
    expect(bellBadge("3")).toBe("3");
    expect(bellBadge(9)).toBe("9");
    expect(bellBadge(12)).toBe("9+");
  });
  it("bell dropdown: at most eight rows, most severe first, and how many more", () => {
    const rows = Array.from({ length: 11 }, (_, i) => row(`k${i}`, i === 10 ? "danger" : "info"));
    const { shown, more } = bellItems(rows);
    expect(BELL_MAX).toBe(8);
    expect(shown).toHaveLength(8);
    expect(shown[0].kind).toBe("k10");
    expect(more).toBe(3);
    expect(bellItems([row("a", "info")])).toEqual({ shown: [row("a", "info")], more: 0 });
    expect(bellItems(null)).toEqual({ shown: [], more: 0 });
  });
  it("links only to in-app routes", () => {
    expect(attentionHref({ link: "/projects/abc" })).toBe("#/projects/abc");
    expect(attentionHref({ link: "/reports/overdue" })).toBe("#/reports/overdue");
    expect(attentionHref({ link: "https://evil.example" })).toBe("#/");
    expect(attentionHref({ link: "//evil.example" })).toBe("#/");
    expect(attentionHref({})).toBe("#/");
  });
  it("shows an amount only when there is one", () => {
    expect(hasAmount({ amount: 11500 })).toBe(true);
    expect(hasAmount({ amount: "2300.50" })).toBe(true);
    expect(hasAmount({ amount: null })).toBe(false);
    expect(hasAmount({ amount: 0 })).toBe(false);
    expect(hasAmount({})).toBe(false);
  });
});
