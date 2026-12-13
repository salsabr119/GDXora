import { describe, it, expect } from "vitest";
import { passwordIssues, toLatinDigits, toArabicDigits, normaliseOtp, isOtp } from "../src/lib/password.js";

const t = (ar) => ar;

describe("password rules", () => {
  it("needs 10 characters with letters and digits", () => {
    expect(passwordIssues("", t)).toHaveLength(1);
    expect(passwordIssues("abc123", t).map((i) => i.msg).join()).toMatch(/10 أحرف/);
    expect(passwordIssues("abcdefghijk", t).map((i) => i.msg).join()).toMatch(/رقماً/);
    expect(passwordIssues("1234567890", t).map((i) => i.msg).join()).toMatch(/حرفاً/);
    expect(passwordIssues("Secure2026pw", t)).toEqual([]);
  });
  it("counts Arabic-Indic digits as digits", () => {
    expect(passwordIssues("abcdefgh١٢", t)).toEqual([]);
  });
  it("checks the confirmation", () => {
    expect(passwordIssues("Secure2026pw", t, { confirm: "Secure2026px" }).map((i) => i.key)).toEqual(["confirm"]);
    expect(passwordIssues("Secure٢٠٢٦pw", t, { confirm: "Secure2026pw" })).toEqual([]);
  });
});

describe("digits and one-time codes", () => {
  it("converts digits both ways", () => {
    expect(toLatinDigits("١٢٣۴۵۶")).toBe("123456");
    expect(toArabicDigits("2026")).toBe("٢٠٢٦");
  });
  it("accepts a 6-digit code typed in Arabic digits or with spaces", () => {
    expect(normaliseOtp("١٢٣ ٤٥٦")).toBe("123456");
    expect(isOtp("١٢٣٤٥٦")).toBe(true);
    expect(isOtp("12345")).toBe(false);
    expect(isOtp("12a456")).toBe(false);
  });
});
