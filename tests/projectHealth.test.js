import { describe, it, expect } from "vitest";
import { sortHealth, healthBadge, compact, HEALTH_ACTIONS } from "../src/lib/projectHealth.js";

describe("project health helpers", () => {
  it("orders danger, warning, info", () => {
    const rows = [{ code: "a", severity: "info" }, { code: "b", severity: "danger" }, { code: "c", severity: "warning" }];
    expect(sortHealth(rows).map((r) => r.severity)).toEqual(["danger", "warning", "info"]);
    expect(sortHealth(null)).toEqual([]);
  });
  it("builds short badges with whole-riyal amounts", () => {
    expect(compact(454250)).toBe("454,250");
    expect(healthBadge({ code: "invoices_overdue", amount: 454250 })).toBe("مستحق 454,250");
    expect(healthBadge({ code: "boq_over_contract", amount: 1 })).toBe("الكميات تتجاوز العقد");
    expect(healthBadge({ code: "retention_held", amount: 5000.4 }, "en")).toBe("Retention 5,000");
  });
  it("maps every action to a project tab", () => {
    for (const a of Object.values(HEALTH_ACTIONS)) expect(["boq", "billings", "invoices", "budget", "bills", "retention"]).toContain(a.tab);
  });
});
