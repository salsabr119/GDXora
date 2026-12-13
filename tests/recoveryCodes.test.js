import { describe, it, expect } from "vitest";
import { normaliseRecoveryCode, isRecoveryCode, formatRecoveryCode, recoveryCodesText, RECOVERY_ALPHABET } from "../src/lib/recoveryCodes.js";

describe("recovery codes", () => {
  it("alphabet: 32 symbols, no look-alikes", () => {
    expect(RECOVERY_ALPHABET).toHaveLength(32);
    expect(new Set(RECOVERY_ALPHABET).size).toBe(32);
    for (const c of "01OI") expect(RECOVERY_ALPHABET).not.toContain(c);
  });
  it("accepts lowercase, a missing dash, spaces around and inside", () => {
    for (const s of ["ABCD-2345", "abcd-2345", "abcd2345", "  ABCD 2345 ", "ab cd-23 45", "abcd_2345"]) {
      expect(normaliseRecoveryCode(s)).toBe("ABCD2345");
      expect(isRecoveryCode(s)).toBe(true);
    }
  });
  it("accepts Arabic-Indic and Persian digits", () => {
    expect(normaliseRecoveryCode("abcd-٢٣٤٥")).toBe("ABCD2345");
    expect(isRecoveryCode("ABCD-۲۳۴۵")).toBe(true);
  });
  it("rejects wrong length and characters outside the alphabet", () => {
    for (const s of ["", "ABCD-234", "ABCD-23456", "ABCD-2301", "OBCD-2345", "IBCD-2345", "ABCD-23!5", "123456"]) expect(isRecoveryCode(s)).toBe(false);
  });
  it("formats as XXXX-XXXX", () => {
    expect(formatRecoveryCode(" abcd2345 ")).toBe("ABCD-2345");
  });
  it("download text lists every code once", () => {
    const txt = recoveryCodesText(["ABCD-2345", "WXYZ-6789"], { email: "a@b.sa", stamp: "2026-12-15 01:30" });
    expect(txt).toContain(" 1. ABCD-2345");
    expect(txt).toContain(" 2. WXYZ-6789");
    expect(txt).toContain("a@b.sa");
  });
});
