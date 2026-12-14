import { describe, it, expect } from "vitest";
import { basisFor, round2, splitCommission, partyRates, milestoneTotal, agreementState, daysLeft, inWindow,
         agreementProblems, summarize, payoutSelection, coversProject } from "../src/lib/commissions.js";

const t = (ar, en) => en;
const base = { title: "وساطة", agent_id: "a", trigger_type: "per_invoice", rate: 5, valid_from: "2026-01-01", customer_id: "c", payment_days: 30 };

describe("commission arithmetic", () => {
  it("the basis follows the trigger", () => {
    expect(basisFor("per_invoice")).toBe("invoiced");
    expect(basisFor("per_collection")).toBe("collected");
    expect(["on_award", "on_advance", "milestones"].map(basisFor)).toEqual(["contract_value", "contract_value", "contract_value"]);
  });
  it("rounds half away from zero like Postgres", () => {
    expect(round2(1.005)).toBe(1.01);
    expect(round2(-1.005)).toBe(-1.01);
    expect(round2(2.675)).toBe(2.68);
    expect(round2(null)).toBe(0);
  });
  it("splits 5 % of 100,000 into 2,500 + 2,500 and gives the rounding to the agent", () => {
    expect(splitCommission(100000, 5, 50)).toEqual({ total: 5000, second: 2500, agent: 2500 });
    expect(splitCommission(1234.57, 2.5, 0)).toEqual({ total: 30.86, second: 0, agent: 30.86 });
    expect(splitCommission(1000.01, 3, 33.33)).toEqual({ total: 30, second: 10, agent: 20 });
    expect(splitCommission(-50000, 5, 50)).toEqual({ total: -2500, second: -1250, agent: -1250 });
  });
  it("each party's effective rate", () => {
    expect(partyRates(5, 50)).toEqual({ agent: 2.5, second: 2.5 });
    expect(partyRates(3, 0)).toEqual({ agent: 3, second: 0 });
    expect(partyRates(4, 25)).toEqual({ agent: 3, second: 1 });
  });
  it("milestones add up", () => {
    expect(milestoneTotal([{ pct: 50 }, { pct: "30" }, { pct: 20 }])).toBe(100);
    expect(milestoneTotal([{ pct: 33.33 }, { pct: 33.33 }, { pct: 33.34 }])).toBe(100);
    expect(milestoneTotal(null)).toBe(0);
  });
});

describe("agreement state and validity", () => {
  const a = { status: "active", valid_from: "2026-01-01", valid_to: "2026-12-31" };
  it("an active agreement past its end date shows as expired", () => {
    expect(agreementState(a, "2026-12-31")).toBe("active");
    expect(agreementState(a, "2027-01-01")).toBe("expired");
    expect(agreementState({ status: "active", valid_to: null }, "2099-01-01")).toBe("active");
    expect(agreementState({ status: "terminated", valid_to: "2020-01-01" }, "2026-01-01")).toBe("terminated");
  });
  it("days left until the end date", () => {
    expect(daysLeft(a, "2026-12-01")).toBe(30);
    expect(daysLeft({ valid_to: null }, "2026-12-01")).toBeNull();
  });
  it("documents count only inside the window (and never for a draft)", () => {
    expect(inWindow(a, "2026-06-01")).toBe(true);
    expect(inWindow(a, "2025-12-31")).toBe(false);
    expect(inWindow(a, "2027-01-01")).toBe(false);
    expect(inWindow({ ...a, status: "terminated", terminated_on: "2026-03-31" }, "2026-04-01")).toBe(false);
    expect(inWindow({ ...a, status: "draft" }, "2026-06-01")).toBe(false);
    expect(inWindow({ status: "active", valid_from: "2026-01-01", valid_to: null }, "2040-01-01")).toBe(true);
  });
});

describe("agreement form problems", () => {
  const keys = (a) => agreementProblems(a, t).map((p) => p.key);
  it("a complete agreement has none", () => {
    expect(agreementProblems(base, t)).toEqual([]);
  });
  it("needs a title, an agent, a trigger, a rate and a start", () => {
    expect(keys({})).toEqual(expect.arrayContaining(["title", "agent_id", "trigger_type", "rate", "valid_from", "scope"]));
    expect(keys({ ...base, rate: 0 })).toEqual(["rate"]);
    expect(keys({ ...base, rate: 120 })).toEqual(["rate"]);
  });
  it("a customer or projects", () => {
    expect(keys({ ...base, customer_id: null })).toEqual(["scope"]);
    expect(keys({ ...base, customer_id: null, project_ids: ["p"] })).toEqual([]);
  });
  it("a split needs another party and a share below 100 %", () => {
    expect(keys({ ...base, second_party_id: "a", second_party_share: 50 })).toEqual(["second_party_id"]);
    expect(keys({ ...base, second_party_id: "b", second_party_share: 100 })).toEqual(["second_party_share"]);
    expect(keys({ ...base, second_party_id: "b", second_party_share: 50 })).toEqual([]);
  });
  it("end after start", () => {
    expect(keys({ ...base, valid_to: "2025-12-31" })).toEqual(["valid_to"]);
  });
  it("milestones: named, positive, when, and 100 % in total", () => {
    const ms = { ...base, trigger_type: "milestones" };
    expect(keys(ms)).toEqual(["milestones"]);
    expect(keys({ ...ms, milestones: [{ label: "الترسية", pct: 50, on: "award" }, { label: "الاستلام", pct: 50, on: "completion" }] })).toEqual([]);
    expect(keys({ ...ms, milestones: [{ label: "", pct: 0, on: "x" }] })).toEqual(["ms0", "ms0", "ms0", "milestones"]);
    expect(agreementProblems({ ...ms, milestones: [{ label: "أ", pct: 60, on: "award" }] }, t)[0].msg).toMatch(/now 60%/);
  });
});

describe("statement and payout", () => {
  const e = (amount, status, extra = {}) => ({ amount, status, payee_id: "a", ...extra });
  it("sums accrued, approved, paid and the balance owed (cancelled left out)", () => {
    expect(summarize([e(2500, "accrued"), e(5000, "approved"), e(-1250, "approved"), e(800, "paid"), e(100, "cancelled")]))
      .toEqual({ accrued: 2500, approved: 3750, paid: 800, cancelled: 100, balance: 6250 });
    expect(summarize(null).balance).toBe(0);
  });
  it("a payout: approved entries of one agent, not on another payout, positive total", () => {
    expect(payoutSelection([e(2500, "approved"), e(-1250, "approved")], t)).toEqual({ payee: "a", total: 1250, problems: [] });
    expect(payoutSelection([], t).problems).toHaveLength(1);
    expect(payoutSelection([e(10, "accrued")], t).problems).toContain("Only approved commissions can be paid");
    expect(payoutSelection([e(10, "approved"), e(10, "approved", { payee_id: "b" })], t).problems).toContain("One payout pays one agent");
    expect(payoutSelection([e(10, "approved", { payment_id: "x" })], t).problems).toContain("Some commissions are already on another payout");
    expect(payoutSelection([e(-10, "approved")], t).problems).toContain("The payout total must be above zero");
  });
  it("scope: listed projects, else every project of the customer", () => {
    expect(coversProject({ project_ids: ["p1"], customer_id: "c" }, { id: "p2", customer_id: "c" })).toBe(false);
    expect(coversProject({ project_ids: [], customer_id: "c" }, { id: "p2", customer_id: "c" })).toBe(true);
    expect(coversProject({ project_ids: [], customer_id: null }, { id: "p2", customer_id: "c" })).toBe(false);
  });
});
