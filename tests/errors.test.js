import { describe, it, expect } from "vitest";
import { friendlyError, isNotFound } from "../src/errors.js";

describe("friendly errors", () => {
  const notFound = { code: "PGRST116", message: "Cannot coerce the result to a single JSON object", details: "The result contains 0 rows" };
  it("recognises a .single() lookup with no row", () => {
    expect(isNotFound(notFound)).toBe(true);
    expect(isNotFound({ message: "Cannot coerce the result to a single JSON object" })).toBe(true);
    expect(isNotFound({ code: "23505", message: "duplicate key" })).toBe(false);
    expect(isNotFound(null)).toBe(false);
  });
  it("explains it in plain words", () => {
    expect(friendlyError(notFound, "ar")).toMatch(/السجل غير موجود/);
    expect(friendlyError(notFound, "en")).toMatch(/Record not found/);
  });
  it("explains the approval workflow errors", () => {
    expect(friendlyError({ message: "this progress billing needs approval before it can be invoiced" }, "ar")).toMatch(/اعتماد المالية/);
    expect(friendlyError({ message: "this document is under approval — withdraw the approval request to change it" }, "en")).toMatch(/withdraw/);
    expect(friendlyError({ message: "every department must approve this payroll run first" }, "ar")).toMatch(/مدير قسم/);
    expect(friendlyError({ message: "you cannot approve your own request — another approver must decide it (or withdraw it)" }, "ar")).toMatch(/رفعته بنفسك/);
  });
});

describe("auth hardening errors", () => {
  it("explains a missing second factor before the generic permission message", () => {
    expect(friendlyError({ message: "two-factor authentication required" }, "en")).toMatch(/two-step verification/);
    expect(friendlyError({ message: "enable two-factor authentication on your own account first (aal2 session required)" }, "en")).toMatch(/Turn on two-step/);
  });
  it("explains invite-only sign-up and weak passwords", () => {
    expect(friendlyError({ message: "sign-up is by invitation only" }, "ar")).toMatch(/بدعوة فقط/);
    expect(friendlyError({ message: "Password should be at least 10 characters." }, "en")).toMatch(/Weak password/);
    expect(friendlyError({ message: "Password is known to be weak and easy to guess, please choose a different one." }, "en")).toMatch(/leaks/);
  });
});
