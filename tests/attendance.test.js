import { describe, it, expect } from "vitest";
import { toMinutes, fmtMinutes, spanMinutes, expectedMinutes, computeDay, overtimePay, lateDeduction, weekStart, addDays,
  monthDays, timesheetIssues, importRowsToPunches } from "../src/lib/attendance.js";

const t = (ar) => ar;
const S1 = { start: "07:00", end: "16:00", breakMinutes: 60, graceMinutes: 15 };   // as 99y_attendance_test.sql
const day = (p) => computeDay({ shift: S1, ...p });

describe("time math", () => {
  it("parses and formats", () => {
    expect(toMinutes("07:05")).toBe(425);
    expect(toMinutes("7:05:30")).toBe(425);
    expect(toMinutes("24:00")).toBe(null);
    expect(toMinutes("")).toBe(null);
    expect(fmtMinutes(475)).toBe("7:55");
    expect(fmtMinutes(-30)).toBe("-0:30");
  });
  it("spans midnight", () => {
    expect(spanMinutes("22:00", "06:00")).toBe(480);
    expect(spanMinutes("07:00", "16:00")).toBe(540);
  });
  it("weeks start on Sunday", () => {
    expect(weekStart("2026-10-07")).toBe("2026-10-04");
    expect(weekStart("2026-10-04")).toBe("2026-10-04");
    expect(addDays("2026-10-31", 1)).toBe("2026-11-01");
    expect(monthDays("2026-02")).toHaveLength(28);
  });
});

describe("day status (same cases as the SQL test)", () => {
  it("present within the grace", () => expect(day({ firstIn: 425, lastOut: 960, punches: 2 }))
    .toMatchObject({ status: "present", code: "P", worked: 475, expected: 480, late: 0, early: 0, overtime: 0 }));
  it("late from the shift start", () => expect(day({ firstIn: 440, lastOut: 960, punches: 2 })).toMatchObject({ status: "late", late: 20 }));
  it("early leave", () => expect(day({ firstIn: 420, lastOut: 930, punches: 2 })).toMatchObject({ status: "early_leave", early: 30, worked: 450 }));
  it("overtime", () => expect(day({ firstIn: 420, lastOut: 1110, punches: 2 })).toMatchObject({ status: "present", worked: 630, overtime: 150 }));
  it("absent / excused / today", () => {
    expect(day({}).status).toBe("absent");
    expect(day({ excused: true }).code).toBe("X");
    expect(day({ past: false }).status).toBe("none");
  });
  it("weekend and holiday work is overtime", () => {
    expect(day({ dayType: "weekend", firstIn: 480, lastOut: 720, punches: 2 })).toMatchObject({ status: "weekend", overtime: 180 });
    expect(day({ dayType: "holiday", firstIn: 480, lastOut: 660, punches: 2 })).toMatchObject({ status: "holiday", overtime: 120 });
  });
  it("leave wins", () => expect(day({ onLeave: true, firstIn: 420, lastOut: 960, punches: 2 })).toMatchObject({ status: "on_leave", overtime: 0 }));
  it("one punch is incomplete", () => expect(day({ firstIn: 420, punches: 1 })).toMatchObject({ status: "incomplete", worked: 0 }));
  it("Ramadan: 6 hours (art. 98), not for an opted-out employee", () => {
    expect(day({ ramadanHours: 6, firstIn: 420, lastOut: 840, punches: 2 })).toMatchObject({ status: "present", expected: 360, worked: 360, early: 0 });
    expect(day({ ramadanHours: 6, ramadanReduced: false, firstIn: 420, lastOut: 840, punches: 2 })).toMatchObject({ status: "early_leave", expected: 480, early: 120 });
  });
  it("no shift: the calendar hours", () => expect(expectedMinutes({ dailyHours: 8 })).toBe(480));
  it("overnight shift", () => expect(computeDay({ shift: { start: "22:00", end: "06:00", breakMinutes: 0, graceMinutes: 10 }, firstIn: 1322, lastOut: 1805, punches: 2 }))
    .toMatchObject({ status: "present", worked: 483, overtime: 3, late: 0 }));
});

describe("pay (art. 107)", () => {
  it("overtime pay = hours × basic ÷ 30 ÷ 8 × 1.5", () => {
    expect(overtimePay(600, 6000)).toBe(375);
    expect(overtimePay(90, 4500)).toBe(42.19);
    expect(overtimePay(60, 6000, { rate: 2, monthDays: 26 })).toBe(57.69);
  });
  it("late deduction", () => expect(lateDeduction(30, 6000)).toBe(12.5));
});

describe("timesheets and import", () => {
  it("caps a day at the worked hours", () => {
    const worked = { "2026-10-04": 475 };
    expect(timesheetIssues([{ key: 1, work_date: "2026-10-04", project_id: "p", hours: 7.5 }], worked, t)).toEqual([]);
    expect(timesheetIssues([{ key: 1, work_date: "2026-10-04", project_id: "p", hours: 9 }], worked, t)).toHaveLength(1);
    expect(timesheetIssues([{ key: 1, work_date: "2026-10-04", project_id: null, hours: 0 }], worked, t)).toHaveLength(2);
  });
  it("turns Excel rows into punches; an out before the in is the next day", () => {
    const r = importRowsToPunches([
      { line: 2, code: "E1", date: "2026-10-20", check_in: "22:00", check_out: "06:05" },
      { line: 3, code: "E1", date: "2026-10-21", check_in: "", check_out: "" },
      { line: 4, code: "", date: "2026-10-21", check_in: "07:00" },
      { line: 5, code: "E2", date: "21/10/2026", check_in: "07:00" }], t);
    expect(r.punches).toEqual([
      { employee_code: "E1", date: "2026-10-20", time: "22:00", work_date: "2026-10-20", type: "in" },
      { employee_code: "E1", date: "2026-10-21", time: "06:05", work_date: "2026-10-20", type: "out" }]);
    expect(r.errors).toHaveLength(2);
  });
});

// QA 2026-12-26: the BOQ picker never shows «null — …»; the timesheet shows in / out and net hours
import { boqItemLabel, dayHoursText } from "../src/lib/attendance.js";
describe("timesheet labels (0057)", () => {
  const t = (ar) => ar;
  it("BOQ item: number and title, or whichever exists, or a clear placeholder", () => {
    expect(boqItemLabel({ item_no: "1.1", description: "حديد تسليح" }, t)).toBe("1.1 — حديد تسليح");
    expect(boqItemLabel({ item_no: null, description: "أعمال حفر" }, t)).toBe("أعمال حفر");
    expect(boqItemLabel({ item_no: "  ", description: "" }, t)).toBe("بند بلا رقم أو وصف");
    expect(boqItemLabel({ item_no: "3", description: null }, t)).toBe("3");
    expect(boqItemLabel(null, t)).not.toMatch(/null|undefined/);
  });
  it("day hours: in–out · net", () => {
    expect(dayHoursText("08:00", "16:00", 480)).toBe("08:00–16:00 · 8:00");
    expect(dayHoursText("08:00", "", 0)).toBe("08:00");
    expect(dayHoursText("", "", 0)).toBe("");
    expect(dayHoursText("07:00", "16:00", 480)).toBe("07:00–16:00 · 8:00");
  });
});
