import { describe, it, expect, vi } from "vitest";
import fs from "node:fs";
import path from "node:path";
import { parseCron, cronMatches, nextRun, cronJobs, startScheduler } from "../server/cron.js";

const at = (iso) => new Date(iso);

describe("cron schedules", () => {
  it("parses vercel.json — the single source of truth", () => {
    const jobs = cronJobs(JSON.parse(fs.readFileSync(path.resolve(__dirname, "../vercel.json"), "utf8")));
    expect(jobs.map((j) => j.path)).toEqual(["/api/cron/webhooks", "/api/cron/notifications"]);
    for (const j of jobs) {
      expect(cronMatches(j.cron, at("2026-12-14T03:00:00Z"))).toBe(true);    // 06:00 Riyadh
      expect(cronMatches(j.cron, at("2026-12-14T03:01:00Z"))).toBe(false);
      expect(nextRun(j.cron, at("2026-12-14T03:00:30Z")).toISOString()).toBe("2026-12-15T03:00:00.000Z");
    }
  });

  it("supports lists, ranges, steps and names", () => {
    const c = parseCron("*/15 8-17 * * mon-fri");
    expect(cronMatches(c, at("2026-12-14T08:45:00Z"))).toBe(true);            // Monday
    expect(cronMatches(c, at("2026-12-14T08:46:00Z"))).toBe(false);
    expect(cronMatches(c, at("2026-12-13T08:45:00Z"))).toBe(false);           // Sunday
    expect(cronMatches("0 0 1,15 jan *", at("2026-01-15T00:00:00Z"))).toBe(true);
    expect(cronMatches("0 0 * * 7", at("2026-12-13T00:00:00Z"))).toBe(true);  // 7 = Sunday
    expect(cronMatches("0 * * * *", at("2026-12-13T05:00:00Z"))).toBe(true);
    // day-of-month OR day-of-week when both are restricted (Vixie cron)
    expect(cronMatches("0 0 1 * mon", at("2026-12-14T00:00:00Z"))).toBe(true);
    expect(cronMatches("0 0 1 * mon", at("2026-12-01T00:00:00Z"))).toBe(true);
    expect(cronMatches("0 0 1 * mon", at("2026-12-02T00:00:00Z"))).toBe(false);
  });

  it("rejects invalid expressions", () => {
    for (const e of ["", "* * * *", "60 * * * *", "* 24 * * *", "* * 0 * *", "*/0 * * * *", "5-1 * * * *", "* * * foo *"])
      expect(() => parseCron(e), e).toThrow();
    expect(() => cronJobs({ crons: [{ schedule: "* * * * *" }] })).toThrow(/path/);
    expect(cronJobs({})).toEqual([]);
  });

  it("the scheduler calls due jobs once and skips overlapping runs", async () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(at("2026-12-14T02:59:30Z"));
      const calls = [];
      let release;
      const call = vi.fn((p) => { calls.push(p); return new Promise((r) => { release = r; }); });
      const log = { log: vi.fn(), warn: vi.fn(), error: vi.fn() };
      const s = startScheduler(cronJobs({ crons: [{ path: "/api/cron/a", schedule: "* * * * *" }, { path: "/api/cron/b", schedule: "0 3 * * *" }] }), call, { log });
      await vi.advanceTimersByTimeAsync(31_000);                               // → 03:00:01
      expect(calls).toEqual(["/api/cron/a", "/api/cron/b"]);
      await vi.advanceTimersByTimeAsync(60_000);                               // → 03:01 — a still running
      expect(calls).toEqual(["/api/cron/a", "/api/cron/b"]);
      expect(log.warn).toHaveBeenCalled();
      release({ status: 200 });
      await vi.advanceTimersByTimeAsync(60_000);                               // → 03:02
      expect(calls.filter((p) => p === "/api/cron/b")).toHaveLength(1);
      s.stop();
    } finally { vi.useRealTimers(); }
  });
});
