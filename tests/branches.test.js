import { describe, expect, it } from "vitest";
import { activeBranches, usesBranches, branchLabel, defaultBranchFor, isDocPrefix, numberPreview, branchFilters, formatAddress, documentOrg,
         allowedBranches, memberScope, scopeToSave, interBranchMatrix, approvalBranchBadge } from "../src/lib/branches.js";

const HQ = { id: "hq", code: "HQ", name_ar: "المركز الرئيسي", name_en: "Head office", is_default: true, active: true };
const RYD = { id: "ryd", code: "RYD", name_ar: "فرع الرياض", name_en: "Riyadh", is_default: false, active: true, doc_prefix: "RYD" };
const OLD = { id: "old", code: "OLD", name_ar: "فرع مغلق", is_default: false, active: false };
const ALL = [RYD, OLD, HQ];

describe("branch lists", () => {
  it("active branches, default first", () => {
    expect(activeBranches(ALL).map((b) => b.id)).toEqual(["hq", "ryd"]);
    expect(activeBranches(null)).toEqual([]);
  });
  it("pickers only once there is more than one branch", () => {
    expect(usesBranches([HQ])).toBe(false);
    expect(usesBranches([HQ, RYD])).toBe(true);
    expect(usesBranches(undefined)).toBe(false);
  });
  it("labels", () => {
    expect(branchLabel(RYD)).toBe("فرع الرياض (RYD)");
    expect(branchLabel(RYD, "en")).toBe("Riyadh (RYD)");
    expect(branchLabel(null)).toBe("—");
  });
});

describe("default branch of a new document (same order as _resolve_branch)", () => {
  it("source document, then project, then user, then company default", () => {
    expect(defaultBranchFor({ branches: ALL, sourceBranchId: "ryd", projectBranchId: "hq" })).toBe("ryd");
    expect(defaultBranchFor({ branches: ALL, projectBranchId: "ryd", userBranchId: "hq" })).toBe("ryd");
    expect(defaultBranchFor({ branches: ALL, userBranchId: "ryd" })).toBe("ryd");
    expect(defaultBranchFor({ branches: ALL })).toBe("hq");
  });
  it("skips inactive or unknown branches", () => {
    expect(defaultBranchFor({ branches: ALL, projectBranchId: "old", userBranchId: "nope" })).toBe("hq");
    expect(defaultBranchFor({ branches: [] })).toBe(null);
  });
});

describe("numbering", () => {
  it("prefix format", () => {
    expect(isDocPrefix("RYD")).toBe(true);
    expect(isDocPrefix("JED2")).toBe(true);
    expect(isDocPrefix("ryd")).toBe(false);
    expect(isDocPrefix("2RY")).toBe(false);
    expect(isDocPrefix("ABCDEFGHI")).toBe(false);
    expect(isDocPrefix("")).toBe(false);
  });
  it("branch series vs company series", () => {
    expect(numberPreview("INV", "RYD")).toBe("INV-RYD-00001");
    expect(numberPreview("rv", "RYD", { n: 12 })).toBe("RV-RYD-00012");
    expect(numberPreview("INV", null)).toBe("INV-00001");
    expect(numberPreview("INV", "RYD", { base: "F-" })).toBe("F-RYD-00001");
  });
});

describe("filter chips", () => {
  it("one chip per branch, none for a single-branch company", () => {
    const f = branchFilters([HQ, RYD]);
    expect(f.map((x) => x.key)).toEqual(["HQ", "RYD"]);
    expect(f[1].test({ branch_id: "ryd" })).toBe(true);
    expect(f[1].test({ branch_id: "hq" })).toBe(false);
    expect(branchFilters([HQ])).toEqual([]);
  });
});

describe("what a document prints", () => {
  const org = { id: "o", name_ar: "شركة", logo_data: "ORG", phone: "1", iban: "SA-ORG", invoice_footer: "تذييل", building_no: "7777", city: "الرياض" };
  const identity = {
    legal_name: "شركة المثال", name_ar: "شركة", name_en: "Example", vat_number: "300000000000003", cr_number: "1010",
    seller_address: { building_no: "7777", street: "شارع الشركة", city: "الرياض", district: "حي", postal_code: "11111" },
    address: { building_no: "1234", street: "شارع الفرع", city: "جدة", district: "حي", postal_code: "22222" },
    branch_id: "ryd", branch_name_ar: "فرع جدة", is_default_branch: false,
    logo_data: "BR", phone: "2", email: null, website: null, bank_name: "بنك", iban: "SA-BR", footer: "تذييل الفرع",
  };
  it("without an identity: the company row", () => {
    expect(documentOrg(org, null)).toBe(org);
  });
  it("tax invoice: taxpayer and seller address stay the company's, the branch is named with its address", () => {
    const d = documentOrg(org, identity, { taxInvoice: true });
    expect([d.legal_name, d.vat_number, d.cr_number, d.building_no]).toEqual(["شركة المثال", "300000000000003", "1010", "7777"]);
    expect([d.logo_data, d.iban, d.invoice_footer, d.phone]).toEqual(["BR", "SA-BR", "تذييل الفرع", "2"]);
    expect(d.branch_name).toBe("فرع جدة");
    expect(d.branch_address).toBe(formatAddress(identity.address));
  });
  it("other documents print the branch address", () => {
    const d = documentOrg(org, identity);
    expect(d.building_no).toBe("1234");
    expect(d.branch_address).toBe(null);
  });
  it("the default branch is not named", () => {
    const d = documentOrg(org, { ...identity, is_default_branch: true, address: identity.seller_address }, { taxInvoice: true });
    expect(d.branch_name).toBe(null);
    expect(d.branch_address).toBe(null);
  });
  it("addresses", () => {
    expect(formatAddress({ building_no: "1", city: "جدة" })).toBe("1، جدة");
    expect(formatAddress(null)).toBe("");
  });
});

describe("branch-restricted users (0043)", () => {
  it("allowed branches: null scope = every branch", () => {
    expect(allowedBranches(ALL, null).map((b) => b.id)).toEqual(["ryd", "old", "hq"]);
    expect(allowedBranches(ALL, ["ryd"]).map((b) => b.id)).toEqual(["ryd"]);
    expect(allowedBranches(null, ["ryd"])).toEqual([]);
    // a restricted user's default for a new document is one of their branches, not the company default
    expect(defaultBranchFor({ branches: allowedBranches(ALL, ["ryd"]) })).toBe("ryd");
  });
  it("what Settings → Users shows", () => {
    expect(memberScope({ is_owner: true, branch_ids: ["ryd"] })).toEqual({ all: true, ids: [] });
    expect(memberScope({ branch_ids: ["ryd"] }, { roleHasAll: true })).toEqual({ all: true, ids: [] });
    expect(memberScope({ branch_ids: null })).toEqual({ all: true, ids: [] });
    expect(memberScope({ branch_ids: ["ryd", "hq"] }, { branches: [HQ, RYD] })).toEqual({ all: false, ids: ["hq", "ryd"] });
  });
  it("what is saved", () => {
    expect(scopeToSave(true, ["ryd"], ALL)).toEqual({ value: null, issue: null });
    expect(scopeToSave(false, [], ALL)).toEqual({ value: null, issue: "none" });
    expect(scopeToSave(false, ["ryd", "ryd"], ALL)).toEqual({ value: ["ryd"], issue: null });
    expect(scopeToSave(false, ["ryd", "old", "hq"], ALL)).toEqual({ value: null, issue: null });   // every branch = unrestricted
  });
  it("inter-branch matrix mirrors itself and nets to zero", () => {
    const m = interBranchMatrix([
      { branch_id: "ryd", counter_branch_id: "hq", balance: -2800 }, { branch_id: "hq", counter_branch_id: "ryd", balance: 2800 },
      { branch_id: "hq", counter_branch_id: "old", balance: 100 }, { branch_id: "old", counter_branch_id: "hq", balance: "-100" }], [HQ, RYD, OLD]);
    expect(m.ids).toEqual(["hq", "ryd", "old"]);
    expect(m.cell("hq", "ryd")).toBe(2800);
    expect(m.cell("ryd", "hq")).toBe(-2800);
    expect(m.rowTotal("hq")).toBe(2900);
    expect(m.total).toBe(0);
    expect(m.balanced).toBe(true);
    expect(interBranchMatrix([{ branch_id: "hq", counter_branch_id: null, balance: 5 }]).balanced).toBe(false);
  });
});

describe("approval branch badge (0054)", () => {
  const row = { branch_id: "ryd", branch_code: "RYD", branch_name_ar: "فرع الرياض", branch_name_en: "Riyadh" };
  it("hidden while the company has a single branch", () => {
    expect(approvalBranchBadge(row, { multi: false })).toBeNull();
    expect(approvalBranchBadge(row)).toBeNull();
    expect(approvalBranchBadge(null, { multi: true })).toBeNull();
  });
  it("the request's branch, in the user's language", () => {
    expect(approvalBranchBadge(row, { multi: true })).toEqual({ label: "فرع الرياض", companyWide: false });
    expect(approvalBranchBadge(row, { multi: true, lang: "en" })).toEqual({ label: "Riyadh", companyWide: false });
    expect(approvalBranchBadge({ ...row, branch_name_en: null }, { multi: true, lang: "en" }).label).toBe("فرع الرياض");
    expect(approvalBranchBadge({ branch_id: "x", branch_code: "X" }, { multi: true }).label).toBe("X");
  });
  it("no branch = company-wide", () => {
    expect(approvalBranchBadge({ branch_id: null }, { multi: true })).toEqual({ label: "كل الفروع", companyWide: true });
    expect(approvalBranchBadge({}, { multi: true, lang: "en" })).toEqual({ label: "Company-wide", companyWide: true });
  });
});
