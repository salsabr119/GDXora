import { describe, it, expect, vi, afterEach } from "vitest";
import { today, localDate, localStamp } from "../src/lib/format.js";
import { periodRange, recentMonths, normalizeSelection } from "../src/lib/periods.js";
import { daysLeft } from "../src/lib/ajeer.js";

// "today" is the calendar date in Riyadh (UTC+3), not in UTC
afterEach(() => vi.useRealTimers());
const at = (iso) => { vi.useFakeTimers(); vi.setSystemTime(new Date(iso)); };

describe("today() in Asia/Riyadh", () => {
  it("after 21:00 UTC it is already tomorrow in Riyadh", () => {
    at("2026-12-14T22:30:00Z");
    expect(today()).toBe("2026-12-15");
  });
  it("before 21:00 UTC it is the same day", () => {
    at("2026-12-14T20:00:00Z");
    expect(today()).toBe("2026-12-14");
  });
  it("exactly at midnight Riyadh (21:00 UTC) the date flips", () => {
    at("2026-12-14T20:59:59Z");
    expect(today()).toBe("2026-12-14");
    at("2026-12-14T21:00:00Z");
    expect(today()).toBe("2026-12-15");
  });
  it("ignores the machine's own time zone (works the same on a UTC server)", () => {
    expect(localDate(new Date("2026-06-30T23:59:00Z"))).toBe("2026-07-01");
    expect(localDate(new Date("2026-06-30T00:30:00Z"))).toBe("2026-06-30");
  });
  it("localStamp is Riyadh wall-clock time", () => {
    expect(localStamp(new Date("2026-12-14T22:30:00Z"))).toBe("2026-12-15 01:30");
    expect(localStamp(new Date("2026-12-14T00:05:00Z"))).toBe("2026-12-14 03:05");
  });
});

describe("dashboard periods around midnight Riyadh", () => {
  it("month: the 1st of a new month begins at 21:00 UTC on the last day", () => {
    at("2026-11-30T22:30:00Z");   // 01:30 on 1 Dec in Riyadh
    expect(periodRange({ kind: "month" }, today())).toEqual({ from: "2026-12-01", to: "2026-12-01" });
    expect(recentMonths(today(), 2)).toEqual(["2026-12", "2026-11"]);
    at("2026-11-30T20:30:00Z");   // 23:30 on 30 Nov in Riyadh
    expect(periodRange({ kind: "month" }, today())).toEqual({ from: "2026-11-01", to: "2026-11-30" });
  });
  it("quarter: Q4 starts at 21:00 UTC on 30 September", () => {
    at("2026-09-30T21:15:00Z");
    expect(periodRange({ kind: "quarter" }, today())).toEqual({ from: "2026-10-01", to: "2026-10-01" });
    at("2026-09-30T20:45:00Z");
    expect(periodRange({ kind: "quarter" }, today())).toEqual({ from: "2026-07-01", to: "2026-09-30" });
  });
  it("year: the new year starts at 21:00 UTC on 31 December", () => {
    at("2026-12-31T21:30:00Z");
    expect(periodRange({ kind: "year" }, today())).toEqual({ from: "2027-01-01", to: "2027-01-01" });
    at("2026-12-31T20:30:00Z");
    expect(periodRange({ kind: "year" }, today())).toEqual({ from: "2026-01-01", to: "2026-12-31" });
  });
  it("the current month can be picked right after midnight Riyadh", () => {
    at("2026-11-30T22:00:00Z");
    expect(normalizeSelection({ kind: "pick", month: "2026-12" }, today())).toEqual({ kind: "pick", month: "2026-12" });
  });
  it("days left counts from the Riyadh date", () => {
    at("2026-12-14T22:30:00Z");
    expect(daysLeft("2026-12-15")).toBe(0);
  });
});
