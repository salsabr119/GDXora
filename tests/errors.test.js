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
});
