// Letters (0051): pure helpers for the signature / stamp upload and the chamber attestation flow
import { describe, it, expect } from "vitest";
import {
  attestBadge, attestSteps, attestActions, daysSince, checkSealFile, checkAttestedFile, sealFitSize, dataUrlBytes,
  ATTEST_TYPES, SEAL_UPLOAD_MAX, ATTESTED_FILE_MAX,
} from "../src/lib/ess.js";
import { renderNotification } from "../src/lib/notifyTemplates.js";

describe("attestation status", () => {
  it("a normal letter has no badge", () => {
    expect(attestBadge({ attestation: "none", attest_status: null })).toBeNull();
    expect(attestBadge(null)).toBeNull();
  });
  it("names each step in Arabic and English", () => {
    expect(attestBadge({ attest_status: "awaiting" })).toEqual({ tone: "warn", ar: "صدر — بانتظار التصديق", en: "Issued — awaiting attestation" });
    expect(attestBadge({ attest_status: "sent" }).ar).toBe("أُرسل للغرفة التجارية");
    expect(attestBadge({ attest_status: "attested" })).toMatchObject({ tone: "ok", ar: "تم التصديق" });
  });
  it("timeline marks done / current and takes the latest date of each step", () => {
    const s = attestSteps({ attest_status: "sent", attest_history: [
      { status: "awaiting", at: "2026-12-01T09:00:00Z" }, { status: "sent", at: "2026-12-03T09:00:00Z", note: "عبر الخدمة" }] });
    expect(s.map((x) => [x.key, x.done, x.current])).toEqual([["awaiting", true, false], ["sent", true, true], ["attested", false, false]]);
    expect(s[1]).toMatchObject({ at: "2026-12-03T09:00:00Z", note: "عبر الخدمة" });
    expect(s[2].at).toBeNull();
  });
  it("HR actions follow the database rules", () => {
    expect(attestActions({ status: "valid", letter_type: "salary", attest_status: null })).toEqual(["awaiting"]);
    expect(attestActions({ status: "valid", letter_type: "experience", attest_status: null })).toEqual([]);
    expect(attestActions({ status: "valid", attest_status: "awaiting" })).toEqual(["sent", "attested"]);
    expect(attestActions({ status: "valid", attest_status: "sent" })).toEqual(["attested"]);
    expect(attestActions({ status: "valid", attest_status: "attested" })).toEqual(["attested"]);   // replace the copy
    expect(attestActions({ status: "revoked", attest_status: "sent" })).toEqual([]);
    expect(ATTEST_TYPES).toEqual(["salary", "employment", "to_whom"]);
  });
  it("days at the chamber", () => {
    const now = new Date("2026-12-15T12:00:00Z");
    expect(daysSince("2026-12-05T12:00:00Z", now)).toBe(10);
    expect(daysSince("2026-12-16T12:00:00Z", now)).toBe(0);
    expect(daysSince(null, now)).toBeNull();
    expect(daysSince("x", now)).toBeNull();
  });
});

describe("upload checks", () => {
  it("signature / stamp: PNG or JPEG within the size", () => {
    expect(checkSealFile({ type: "image/png", size: 1000, name: "s.png" })).toBeNull();
    expect(checkSealFile({ type: "image/jpeg", size: 1000, name: "s.jpg" })).toBeNull();
    expect(checkSealFile({ type: "", size: 1000, name: "stamp.JPEG" })).toBeNull();
    expect(checkSealFile({ type: "image/gif", size: 1000, name: "s.gif" })).toBe("type");
    expect(checkSealFile({ type: "image/svg+xml", size: 1000, name: "s.svg" })).toBe("type");
    expect(checkSealFile({ type: "application/pdf", size: 1000, name: "s.pdf" })).toBe("type");
    expect(checkSealFile({ type: "image/png", size: SEAL_UPLOAD_MAX + 1, name: "s.png" })).toBe("size");
    expect(checkSealFile({ type: "image/png", size: 0, name: "s.png" })).toBe("size");
    expect(checkSealFile(null)).toBe("type");
  });
  it("attested copy: PDF, PNG or JPEG up to 5 MB", () => {
    expect(checkAttestedFile({ type: "application/pdf", size: 2e6, name: "a.pdf" })).toBeNull();
    expect(checkAttestedFile({ type: "image/jpeg", size: 2e6, name: "scan.jpg" })).toBeNull();
    expect(checkAttestedFile({ type: "application/msword", size: 2e6, name: "a.doc" })).toBe("type");
    expect(checkAttestedFile({ type: "application/pdf", size: ATTESTED_FILE_MAX + 1, name: "a.pdf" })).toBe("size");
  });
  it("stored size: longest edge capped, never enlarged", () => {
    expect(sealFitSize(1600, 800)).toEqual({ w: 800, h: 400 });
    expect(sealFitSize(300, 900)).toEqual({ w: 267, h: 800 });
    expect(sealFitSize(120, 60)).toEqual({ w: 120, h: 60 });
    expect(sealFitSize(0, 0)).toEqual({ w: 1, h: 1 });
  });
  it("data URL payload size", () => {
    expect(dataUrlBytes("data:image/png;base64,AAAA")).toBe(3);
    expect(dataUrlBytes("data:image/png;base64,AAA=")).toBe(2);
    expect(dataUrlBytes("data:image/png;base64,AA==")).toBe(1);
    expect(dataUrlBytes("nope")).toBe(0);
  });
});

describe("e-mail to the employee", () => {
  it("renders each attestation step in both languages with a link to the letter", () => {
    const m = renderNotification({ kind: "ess_letter_attest", data: { employee_name: "موظف تجريبي", letter_number: "LTR-00004",
      status: "attested", note: "تم", link: "/me/letters/abc" } }, { appUrl: "https://app.example.test" });
    expect(m.subject).toContain("LTR-00004");
    expect(m.subject).toContain("تم التصديق");
    expect(m.text).toContain("attested");
    expect(m.html).toContain("https://app.example.test/#/me/letters/abc");
    const s = renderNotification({ kind: "ess_letter_attest", data: { letter_number: "LTR-1", status: "sent", expected_on: "2026-12-20" } });
    expect(s.text).toContain("أُرسل للغرفة التجارية");
    expect(s.text).toContain("2026");
  });
});
