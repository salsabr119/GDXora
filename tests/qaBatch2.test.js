// QA retest, batch 2 (0053): attestation next step, portal settings switch-off impact, the portal preview's
// sections and the company / branch context line next to the save button. Fictitious data only.
import { describe, it, expect } from "vitest";
import {
  attestNextStep, employeeAttestNote, servicesTurnedOff, pendingForTurnedOff, previewSections,
  SERVICE_LABELS, SERVICE_OFF_EFFECT, SERVICE_REQUEST_KINDS,
} from "../src/lib/ess.js";
import { saveContext } from "../src/lib/branches.js";

describe("attestation: next step and owner", () => {
  it("awaiting → send to the chamber (HR)", () => {
    const n = attestNextStep({ status: "valid", attest_status: "awaiting" });
    expect(n.ar).toContain("إرسال");
    expect(n.who_ar).toBe("الموارد البشرية");
    expect(n.done).toBe(false);
  });
  it("sent → upload the attested copy (HR)", () => {
    const n = attestNextStep({ status: "valid", attest_status: "sent" });
    expect(n.ar).toContain("رفع النسخة المصدّقة");
    expect(n.who_en).toBe("HR");
  });
  it("attested → ready for the employee", () => {
    const n = attestNextStep({ status: "valid", attest_status: "attested" });
    expect(n.ar).toContain("جاهز للموظف");
    expect(n.done).toBe(true);
  });
  it("normal or revoked letters have no next step", () => {
    expect(attestNextStep({ status: "valid", attest_status: null })).toBeNull();
    expect(attestNextStep({ status: "revoked", attest_status: "sent" })).toBeNull();
    expect(attestNextStep(null)).toBeNull();
  });
  it("the employee gets a plain sentence without internal roles", () => {
    for (const st of ["awaiting", "sent", "attested"]) {
      const n = employeeAttestNote({ status: "valid", attest_status: st });
      expect(n.ar.length).toBeGreaterThan(10);
      expect(n.en.length).toBeGreaterThan(10);
    }
    expect(employeeAttestNote({ status: "valid" })).toBeNull();
  });
});

describe("portal settings: switching services off", () => {
  it("every service has a label, an effect text and its request kinds", () => {
    for (const [k] of SERVICE_LABELS) {
      expect(SERVICE_OFF_EFFECT[k]).toHaveLength(2);
      expect(Array.isArray(SERVICE_REQUEST_KINDS[k])).toBe(true);
    }
  });
  it("lists only services going from on (or unset) to off", () => {
    expect(servicesTurnedOff({}, { leave: false, letters: true })).toEqual(["leave"]);
    expect(servicesTurnedOff({ leave: false }, { leave: false })).toEqual([]);
    expect(servicesTurnedOff({ leave: false }, { leave: true })).toEqual([]);
    expect(servicesTurnedOff(null, null)).toEqual([]);
  });
  it("counts the pending requests of the services being switched off", () => {
    const pending = [
      { kind: "leave", status: "pending" }, { kind: "leave", status: "pending" }, { kind: "letter", status: "pending" },
      { kind: "advance", status: "approved" }, { kind: "other", status: "pending" },
    ];
    expect(pendingForTurnedOff({}, { leave: false, advances: false, payslips: false }, pending)).toEqual([{ service: "leave", count: 2 }]);
    expect(pendingForTurnedOff({}, { letters: false, other: false }, pending)).toEqual([{ service: "letters", count: 1 }, { service: "other", count: 1 }]);
    expect(pendingForTurnedOff({}, {}, pending)).toEqual([]);
  });
  it("states that attendance is only hidden (the punch API does not read the switch)", () => {
    expect(SERVICE_OFF_EFFECT.attendance[0]).toContain("فقط");
    expect(SERVICE_OFF_EFFECT.attendance[1]).toMatch(/does not stop punches/);
  });
});

describe("portal preview sections", () => {
  it("follows the service switches like the portal shell", () => {
    const s = previewSections({ services: { payslips: false, attendance: false }, leave: { annual: {} }, home: { is_manager: true } });
    expect(s.payslips).toBe(false);
    expect(s.leave).toBe(true);
    expect(s.quick.map((q) => q[0])).toEqual(["leave", "letter", "advance", "team"]);
    expect(s.services.off.map((x) => x[1])).toEqual(["Payslips", "Attendance"]);
  });
  it("no leave block when the server sent none", () => {
    expect(previewSections({ services: {}, leave: null }).leave).toBe(false);
  });
});

describe("save context line", () => {
  const branches = [{ id: "b1", code: "HQ", name_ar: "الرئيسي", name_en: "Head office", is_default: true }, { id: "b2", code: "JED", name_ar: "فرع جدة", name_en: "Jeddah" }];
  const org = { name_ar: "شركة تجريبية", name_en: "Demo Co" };
  it("single-branch company: the company only", () => {
    expect(saveContext({ org, branches: [branches[0]] })).toEqual({ company: "شركة تجريبية", branch: null, kind: "single" });
  });
  it("the record's branch", () => {
    expect(saveContext({ org, branches, branchId: "b2" })).toMatchObject({ branch: "فرع جدة (JED)", kind: "record" });
    expect(saveContext({ org, branches, branchId: "b2", lang: "en" })).toMatchObject({ company: "Demo Co", branch: "Jeddah (JED)" });
  });
  it("no branch yet: the user's default, else the company default", () => {
    expect(saveContext({ org, branches, myBranchId: "b2" })).toMatchObject({ branch: "فرع جدة (JED)", kind: "default" });
    expect(saveContext({ org, branches })).toMatchObject({ branch: "الرئيسي (HQ)", kind: "default" });
  });
  it("company-wide records: all branches", () => {
    expect(saveContext({ org, branches, companyWide: true })).toMatchObject({ branch: null, kind: "all" });
  });
});
