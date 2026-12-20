import { describe, it, expect } from "vitest";
import {
  requiredLetterFields, missingLetterFields, missingLabels, templatePlaceholders, letterText, DEFAULT_LETTER_TEMPLATES,
} from "../src/lib/ess.js";

const org = { name_ar: "شركة تجريبية", legal_name: "شركة تجريبية المحدودة", name_en: "Demo Co" };
const emp = { code: "EMP-1", name_ar: "سالم التجريبي", name_en: "Salem Test", nationality: "SA", national_id: "1000000001", gender: "male",
  job_title: "فني", hire_date: "2024-03-01", termination_date: null };
const draft = (over = {}) => ({ letter_type: "employment", lang: "ar", include_salary: false, preview: true, employee: { ...emp }, salary: null, ...over });
const BASE = ["employee_name", "nationality", "national_id", "job_title", "hire_date"];

describe("requiredLetterFields (0055)", () => {
  for (const type of ["salary", "employment", "to_whom", "experience"]) {
    it(`${type}: ar and en built-in texts`, () => {
      const extra = type === "experience" ? ["end_date"] : [];
      expect(requiredLetterFields({ type, lang: "ar" })).toEqual([...BASE, ...extra]);
      expect(requiredLetterFields({ type, lang: "en" })).toEqual(["name_en", ...BASE.slice(1), ...extra]);
    });
  }
  it("salary fields only when the letter states the salary (salary / to_whom)", () => {
    expect(requiredLetterFields({ type: "salary", includeSalary: true })).toEqual([...BASE, "salary"]);
    expect(requiredLetterFields({ type: "to_whom", lang: "en", includeSalary: true })).toContain("salary");
    expect(requiredLetterFields({ type: "salary", includeSalary: false })).not.toContain("salary");
    expect(requiredLetterFields({ type: "employment", includeSalary: true })).not.toContain("salary");   // never stated there
  });
  it("a custom template without {national_id} does not need the ID", () => {
    const tpl = "تشهد {company_name} بأن {employee_name} يعمل بوظيفة {job_title}{department}.";
    expect(requiredLetterFields({ type: "employment", template: tpl })).toEqual(["employee_name", "job_title"]);
  });
  it("{id_type} alone needs the nationality; salary placeholders outside [salary] count only when stated", () => {
    expect(requiredLetterFields({ type: "salary", template: "{id_type}: {salary_total}" })).toEqual(["nationality"]);
    expect(requiredLetterFields({ type: "salary", template: "{id_type}: {salary_total}", includeSalary: true })).toEqual(["nationality", "salary"]);
  });
  it("templatePlaceholders drops the [salary] part unless included", () => {
    expect(templatePlaceholders(DEFAULT_LETTER_TEMPLATES.salary_ar)).not.toContain("salary_total");
    expect(templatePlaceholders(DEFAULT_LETTER_TEMPLATES.salary_ar, { includeSalary: true })).toContain("salary_breakdown");
  });
});

describe("missingLetterFields (0055)", () => {
  it("complete file → nothing missing", () => {
    expect(missingLetterFields(draft())).toEqual([]);
    expect(missingLetterFields(draft({ letter_type: "salary", include_salary: true, salary: { total: 8000, basic: 8000 } }))).toEqual([]);
  });
  it("no national ID → national_id", () => {
    expect(missingLetterFields(draft({ employee: { ...emp, national_id: null } }))).toEqual(["national_id"]);
    expect(missingLetterFields(draft({ employee: { ...emp, national_id: "  " }, lang: "en" }))).toEqual(["national_id"]);
  });
  it("English letter without an English name, experience without an end date, salary without pay", () => {
    expect(missingLetterFields(draft({ lang: "en", employee: { ...emp, name_en: null } }))).toEqual(["name_en"]);
    expect(missingLetterFields(draft({ letter_type: "experience" }))).toEqual(["end_date"]);
    expect(missingLetterFields(draft({ letter_type: "to_whom", include_salary: true, salary: { total: 0 } }))).toEqual(["salary"]);
    expect(missingLetterFields(draft({ letter_type: "salary", include_salary: true, salary: null, employee: { ...emp, job_title: "" } })))
      .toEqual(["job_title", "salary"]);
  });
  it("custom template without the ID → issues fine without it", () => {
    expect(missingLetterFields(draft({ template: "{employee_name} — {job_title}", employee: { ...emp, national_id: null } }))).toEqual([]);
  });
  it("the server's list wins (computed before the salary is hidden)", () => {
    expect(missingLetterFields(draft({ missing: ["salary"], salary: null, salary_hidden: true }))).toEqual(["salary"]);
    expect(missingLetterFields(draft({ missing: [], employee: { ...emp, national_id: null } }))).toEqual([]);
  });
  it("labels in Arabic and English", () => {
    expect(missingLabels(["national_id", "job_title"], "ar")).toBe("رقم الهوية، المسمى الوظيفي");
    expect(missingLabels(["national_id", "job_title"], "en")).toBe("ID number, Job title");
  });
});

describe("letterText marks missing fields in a preview (0055)", () => {
  it("⟦national_id⟧ instead of «—» in a preview; issued letters unchanged", () => {
    const pv = letterText(draft({ employee: { ...emp, national_id: null } }), org);
    expect(pv).toContain("رقم (⟦national_id⟧)");
    expect(pv).not.toContain("—");
    const issued = letterText(draft({ preview: false, employee: { ...emp, national_id: null } }), org);
    expect(issued).toContain("رقم (—)");
  });
  it("the salary part shows marks when the salary is missing, not when it is only hidden", () => {
    const miss = letterText(draft({ letter_type: "salary", include_salary: true, salary: null }), org);
    expect(miss).toContain("⟦salary⟧");
    const hidden = letterText(draft({ letter_type: "salary", include_salary: true, salary: null, salary_hidden: true, missing: [] }), org);
    expect(hidden).not.toContain("⟦");
    expect(hidden).not.toContain("ويتقاضى");
  });
  it("English letter without an English name", () => {
    expect(letterText(draft({ lang: "en", employee: { ...emp, name_en: null } }), org)).toContain("⟦name_en⟧");
  });
});
