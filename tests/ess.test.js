import { describe, it, expect } from "vitest";
import {
  salaryBreakdown, fillLetter, unknownPlaceholders, letterValues, letterText, DEFAULT_LETTER_TEMPLATES, LETTER_PLACEHOLDERS, verifyUrl,
  payslipBreakdown, periodLabel, requestStatus, requestTitle, isNativeApp, isMissingFunction, isPortalOnly, maskIban,
  attendanceRows, hhmm, activePortalTab,
} from "../src/lib/ess.js";

const org = { name_ar: "شركة تجريبية", legal_name: "شركة تجريبية المحدودة", name_en: "Demo Co" };
const letter = (over = {}) => ({
  letter_type: "salary", lang: "ar", include_salary: true, number: "LTR-00007", issue_date: "2026-12-01", addressee: "البنك التجريبي",
  employee: { code: "EMP-1", name_ar: "سالم التجريبي", name_en: "Salem Test", nationality: "SA", national_id: "1000000001", gender: "male",
              job_title: "فني", hire_date: "2024-03-01", department_ar: "التشغيل", department_en: "Operations" },
  salary: { total: 8000, basic: 6000, housing: 1500, transport: 500, other: 0 }, ...over,
});

describe("letter placeholders", () => {
  it("fills known keys, empties unknown / missing ones", () => {
    expect(fillLetter("{a} و {b} و {c}", { a: "س", b: 0 })).toBe("س و 0 و");
  });
  it("keeps the [salary] block only when the letter states the salary", () => {
    const tpl = "يعمل لدينا.[salary] راتبه {salary_total}.[/salary] انتهى.";
    expect(fillLetter(tpl, { salary_total: "8,000.00" }, { includeSalary: true })).toBe("يعمل لدينا. راتبه 8,000.00. انتهى.");
    expect(fillLetter(tpl, { salary_total: "8,000.00" }, { includeSalary: false })).toBe("يعمل لدينا. انتهى.");
  });
  it("every built-in template uses known placeholders only", () => {
    for (const [k, tpl] of Object.entries(DEFAULT_LETTER_TEMPLATES)) expect(unknownPlaceholders(tpl), k).toEqual([]);
    expect(unknownPlaceholders("{employee_name} {salry}")).toEqual(["salry"]);
    expect(LETTER_PLACEHOLDERS).toContain("salary_words");
  });
  it("salary certificate in Arabic: name, ID type, amount in words, addressee", () => {
    const txt = letterText(letter(), org);
    expect(txt).toContain("شركة تجريبية المحدودة");
    expect(txt).toContain("السيد/ سالم التجريبي");
    expect(txt).toContain("الهوية الوطنية رقم (1000000001)");
    expect(txt).toContain("8,000.00 ريال (فقط ثمانية آلاف ريال سعودي لا غير)");
    expect(txt).toContain("البنك التجريبي");
    expect(txt).toContain("الراتب الأساسي 6,000.00 ريال، وبدل السكن 1,500.00 ريال، وبدل النقل 500.00 ريال.");
    expect(txt).not.toContain("بدلات أخرى");
    expect(txt).not.toMatch(/\{|\[salary\]/);
  });
  it("salary breakdown in English", () => {
    expect(salaryBreakdown({ basic: 5000, housing: 0, transport: 300, other: 200 }, true))
      .toBe("a basic salary of SAR 5,000.00, a transport allowance of SAR 300.00 and other allowances of SAR 200.00");
    expect(salaryBreakdown(null)).toBe("");
  });
  it("without the salary amount no figure is printed", () => {
    const txt = letterText(letter({ include_salary: false, salary: null }), org);
    expect(txt).not.toContain("8,000");
    expect(txt).not.toContain("راتباً");
  });
  it("English letter, iqama for a non-Saudi, default addressee, company template wins", () => {
    const l = letter({ lang: "en", addressee: null, employee: { ...letter().employee, nationality: "EG", gender: "female" } });
    const v = letterValues(l, org);
    expect(v.title).toBe("Ms.");
    expect(v.id_type).toBe("Iqama");
    expect(v.addressee).toBe("whom it may concern");
    expect(v.company_name).toBe("Demo Co");
    expect(letterText({ ...l, template: "Dear {addressee}, {employee_name}." }, org)).toBe("Dear whom it may concern, Salem Test.");
  });
  it("experience letter states the end date; verification URL", () => {
    const txt = letterText(letter({ letter_type: "experience", include_salary: false, salary: null,
      employee: { ...letter().employee, termination_date: "2026-06-30" } }), org);
    expect(txt).toContain("30-06-2026");
    expect(verifyUrl("https://erp.example.test/", "ab12")).toBe("https://erp.example.test/#/verify/ab12");
  });
});

describe("payslip math", () => {
  const line = { basic: 6000, housing: 1500, transport: 500, other_allowances: 0, overtime: 250.5, additions: 0,
                 gosi_employee: 731.25, advance_deduction: 1000, other_deductions: 0, gross: 8250.5, net: 6519.25 };
  it("earnings and deductions add up to the net from the database", () => {
    const b = payslipBreakdown(line);
    expect(b.earnings.map((r) => r[0])).toEqual(["basic", "housing", "transport", "overtime"]);
    expect(b.deductions.map((r) => r[0])).toEqual(["gosi_employee", "advance_deduction"]);
    expect(b.gross).toBe(8250.5);
    expect(b.totalDeductions).toBe(1731.25);
    expect(b.net).toBe(6519.25);
    expect(b.balanced).toBe(true);
    expect(b.grossMatches).toBe(true);
  });
  it("flags figures that do not add up; basic always shown", () => {
    expect(payslipBreakdown({ ...line, net: 6000 }).balanced).toBe(false);
    expect(payslipBreakdown({ basic: 0, net: 0 }).earnings.map((r) => r[0])).toEqual(["basic"]);
  });
  it("period labels", () => {
    expect(periodLabel("2026-11")).toBe("نوفمبر 2026");
    expect(periodLabel("2026-01", "en")).toBe("January 2026");
    expect(periodLabel("x")).toBe("x");
  });
});

describe("request status mapping", () => {
  it("pending names the step it waits for", () => {
    expect(requestStatus({ status: "pending", step_name_ar: "المدير المباشر", step_name_en: "Direct manager" }))
      .toEqual({ tone: "warn", ar: "بانتظار المدير المباشر", en: "Waiting for Direct manager" });
    expect(requestStatus({ status: "pending" }).ar).toBe("قيد المراجعة");
  });
  it("approved says what it produced", () => {
    expect(requestStatus({ status: "approved", kind: "letter" }).ar).toBe("صدر الخطاب");
    expect(requestStatus({ status: "approved", kind: "data_change" }).ar).toBe("تم التحديث");
    expect(requestStatus({ status: "approved", kind: "leave" })).toEqual({ tone: "ok", ar: "معتمد", en: "Approved" });
    expect(requestStatus({ status: "rejected" }).tone).toBe("bad");
    expect(requestStatus({ status: "cancelled" }).ar).toBe("مسحوب");
  });
  it("titles", () => {
    expect(requestTitle({ kind: "leave", subtype: "sick" })).toBe("إجازة مرضية");
    expect(requestTitle({ kind: "letter", subtype: "to_whom" }, "en")).toBe("To whom it may concern");
    expect(requestTitle({ kind: "other", subtype: "تقنية" })).toBe("طلب آخر — تقنية");
  });
});

describe("platform and portal helpers", () => {
  it("check-in only inside the native shell", () => {
    expect(isNativeApp({})).toBe(false);
    expect(isNativeApp({ Capacitor: { isNativePlatform: () => false } })).toBe(false);
    expect(isNativeApp({ Capacitor: { isNativePlatform: () => true } })).toBe(true);
    expect(isNativeApp(undefined)).toBe(false);
  });
  it("feature detection of optional RPCs", () => {
    expect(isMissingFunction({ code: "PGRST202", message: "Could not find the function public.my_attendance" })).toBe(true);
    expect(isMissingFunction({ code: "42883", message: "function my_attendance(date, date) does not exist" })).toBe(true);
    expect(isMissingFunction({ code: "42501", message: "permission denied" })).toBe(false);
  });
  it("self-service users", () => {
    expect(isPortalOnly(new Set(["ess.self"]))).toBe(true);
    expect(isPortalOnly(["ess.self", "hr.view"])).toBe(false);
    expect(isPortalOnly([])).toBe(false);
  });
  it("IBAN mask, attendance rows, times, tabs", () => {
    expect(maskIban("SA0380000000608010167519")).toBe("SA03••••••••••••••••7519");
    expect(attendanceRows([{ work_date: "2026-12-01", status: "late", first_in: "2026-12-01T05:20:00Z", late_minutes: 20 }])[0])
      .toEqual({ date: "2026-12-01", status: "late", first_in: "2026-12-01T05:20:00Z", last_out: null, late_minutes: 20, overtime_minutes: null, flagged: false });
    expect(attendanceRows(null)).toEqual([]);
    expect(hhmm("2026-12-01T05:20:00Z")).toBe("08:20");
    expect(hhmm("07:45:00")).toBe("07:45");
    expect(hhmm(null)).toBe("—");
    expect(activePortalTab("/me")).toBe("/me");
    expect(activePortalTab("/me/payslips/abc")).toBe("/me/payslips");
    expect(activePortalTab("/me/leave?new=1")).toBe("/me/more");
  });
});
