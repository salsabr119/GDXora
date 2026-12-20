// Employee portal (بوابة الموظف) — pure helpers shared by the portal, the HR screens and the tests.
// Rules live in 0048_employee_portal.sql; this file only formats what the database returns.
// Nothing here touches the DOM or browser-only APIs, so the same code runs in the mobile app (Capacitor).
import { amountInArabicWords } from "./tafqeet.js";
import { amountInEnglishWords } from "./tafqeetEn.js";
import { nationalityName } from "./nationality.js";
import { plainDate } from "./format.js";

/* ── platform ─────────────────────────────────────────────────────────── */
/** running inside the native app shell (Capacitor)? Check-in / check-out exists only there. */
export function isNativeApp(win = typeof window !== "undefined" ? window : undefined) {
  try { return Boolean(win?.Capacitor?.isNativePlatform?.()); } catch { return false; }
}

/** a PostgREST / Postgres error meaning "this RPC is not installed" (feature detection of optional modules) */
export function isMissingFunction(err) {
  const s = `${err?.code || ""} ${err?.message || err || ""} ${err?.details || ""} ${err?.hint || ""}`;
  return /PGRST202|42883|Could not find the function|function .* does not exist/i.test(s);
}

/** a self-service user: holds ess.self and no other permission (the role `employee`) — they only ever see the portal */
export function isPortalOnly(perms) {
  const list = [...(perms || [])];
  return list.length > 0 && list.every((p) => p === "ess.self");
}

/**
 * Which portal page the app shows instead of the management shell, or null for the management shell.
 * A portal-only user (role «employee»: ess.self only) never gets a management route: any path that is not
 * under /me opens the portal home (/me), and the approvals inbox maps to the team page. A management user
 * linked to an employee gets the portal only on /me paths.
 */
export function portalPath(path, { portalOnly = false, linked = false } = {}) {
  const p = String(path || "/");
  const onMe = p === "/me" || p.startsWith("/me/") || p.startsWith("/me?");
  if (!portalOnly && !(linked && onMe)) return null;
  return onMe ? p : p.startsWith("/approvals") ? "/me/team" : "/me";
}

/** SA03 •••• 7519 (display only — the database already masks what it sends) */
export function maskIban(v) {
  const s = String(v || "").replace(/\s/g, "");
  if (s.length < 8) return s;
  return `${s.slice(0, 4)}${"•".repeat(s.length - 8)}${s.slice(-4)}`;
}

/* ── catalogues ───────────────────────────────────────────────────────── */
export const LEAVE_TYPES = {
  annual: ["سنوية", "Annual"], sick: ["مرضية", "Sick"], unpaid: ["بدون راتب", "Unpaid"], maternity: ["وضع", "Maternity"],
  hajj: ["حج", "Hajj"], marriage: ["زواج", "Marriage"], bereavement: ["وفاة قريب", "Bereavement"], other: ["أخرى", "Other"],
};
export const LETTER_TYPES = {
  salary: ["تعريف بالراتب", "Salary certificate"],
  employment: ["شهادة عمل", "Employment certificate"],
  to_whom: ["خطاب إلى من يهمه الأمر", "To whom it may concern"],
  experience: ["شهادة خبرة", "Experience certificate"],
};
export const REQUEST_KINDS = {
  leave: ["إجازة", "Leave"], letter: ["خطاب", "Letter"], data_change: ["تحديث بيانات", "Data update"],
  advance: ["سلفة", "Advance"], other: ["طلب آخر", "Other request"],
};
export const DATA_FIELDS = {
  phone: ["الجوال", "Mobile"], address: ["العنوان", "Address"],
  emergency_contact_name: ["اسم جهة الطوارئ", "Emergency contact"], emergency_contact_phone: ["جوال الطوارئ", "Emergency phone"],
  emergency_contact_relation: ["صلة القرابة", "Relationship"], bank_name: ["البنك", "Bank"], iban: ["الآيبان", "IBAN"],
  amount: ["المبلغ", "Amount"], months: ["عدد الأشهر", "Months"], installment: ["القسط الشهري", "Monthly installment"],
  reason: ["السبب", "Reason"], lang: ["لغة الخطاب", "Language"], include_salary: ["يتضمن الراتب", "States the salary"],
  addressee: ["الجهة الموجّه إليها", "Addressed to"], text: ["التفاصيل", "Details"], leave_type: ["نوع الإجازة", "Leave type"],
};
export const ACCOUNT_STATUS = {
  inactive: ["", "غير مفعّل", "Not activated"], active: ["ok", "مفعّل", "Active"], suspended: ["bad", "موقوف", "Suspended"],
};

/** the title of a portal request / leave */
export function requestTitle(item, lang = "ar") {
  const i = lang === "en" ? 1 : 0;
  if (!item) return "";
  if (item.kind === "leave" || item.source === "leave") return `${REQUEST_KINDS.leave[i]} ${LEAVE_TYPES[item.subtype || item.leave_type]?.[i] || ""}`.trim();
  if (item.kind === "letter") return LETTER_TYPES[item.subtype]?.[i] || REQUEST_KINDS.letter[i];
  if (item.kind === "other") return `${REQUEST_KINDS.other[i]}${item.subtype ? ` — ${item.subtype}` : ""}`;
  return REQUEST_KINDS[item.kind]?.[i] || item.kind;
}

/**
 * status of a portal request for a badge → { tone, ar, en }:
 * pending names the step it waits for, approved says what it produced
 */
export function requestStatus(item) {
  const st = item?.status;
  if (st === "pending") {
    const step = item.step_name_ar;
    return { tone: "warn", ar: step ? `بانتظار ${step}` : "قيد المراجعة", en: item.step_name_en ? `Waiting for ${item.step_name_en}` : "In review" };
  }
  if (st === "approved") {
    if (item.kind === "letter") return { tone: "ok", ar: "صدر الخطاب", en: "Letter issued" };
    if (item.kind === "data_change") return { tone: "ok", ar: "تم التحديث", en: "Updated" };
    if (item.kind === "other") return { tone: "ok", ar: "تمت المعالجة", en: "Done" };
    return { tone: "ok", ar: "معتمد", en: "Approved" };
  }
  if (st === "rejected") return { tone: "bad", ar: "مرفوض", en: "Rejected" };
  if (st === "cancelled") return { tone: "", ar: "مسحوب", en: "Withdrawn" };
  return { tone: "", ar: st || "—", en: st || "—" };
}

/* ── payslip ──────────────────────────────────────────────────────────── */
const n2 = (v) => Math.round(Number(v || 0) * 100) / 100;
/**
 * payroll line → what a payslip shows: earnings and deductions (non-zero, basic always), totals and a check
 * that the database figures add up (gross − deductions = net).
 */
export function payslipBreakdown(line) {
  const l = line || {};
  const earnings = [
    ["basic", "الراتب الأساسي", "Basic salary", n2(l.basic)],
    ["housing", "بدل السكن", "Housing allowance", n2(l.housing)],
    ["transport", "بدل النقل", "Transport allowance", n2(l.transport)],
    ["other_allowances", "بدلات أخرى", "Other allowances", n2(l.other_allowances)],
    ["overtime", "العمل الإضافي", "Overtime", n2(l.overtime)],
    ["additions", "إضافات", "Additions", n2(l.additions)],
  ].filter((r) => r[0] === "basic" || r[3] !== 0);
  const deductions = [
    ["gosi_employee", "التأمينات الاجتماعية (حصة الموظف)", "GOSI (employee share)", n2(l.gosi_employee)],
    ["advance_deduction", "قسط سلفة", "Advance installment", n2(l.advance_deduction)],
    ["other_deductions", "خصومات أخرى", "Other deductions", n2(l.other_deductions)],
  ].filter((r) => r[3] !== 0);
  const gross = n2(earnings.reduce((s, r) => s + r[3], 0));
  const totalDeductions = n2(deductions.reduce((s, r) => s + r[3], 0));
  const net = l.net != null ? n2(l.net) : n2(gross - totalDeductions);
  return { earnings, deductions, gross, totalDeductions, net, balanced: Math.abs(gross - totalDeductions - net) < 0.005,
           grossMatches: l.gross == null || Math.abs(gross - n2(l.gross)) < 0.005 };
}

/** «نوفمبر 2026» / "November 2026" from "2026-11" */
export function periodLabel(period, lang = "ar") {
  const m = /^(\d{4})-(\d{2})$/.exec(String(period || ""));
  if (!m) return String(period || "");
  const ar = ["يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"];
  const en = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
  return `${(lang === "en" ? en : ar)[Number(m[2]) - 1]} ${m[1]}`;
}

/* ── letters ──────────────────────────────────────────────────────────── */
/** placeholders a letter template may use (Settings → بوابة الموظف → نصوص الخطابات) */
export const LETTER_PLACEHOLDERS = [
  "company_name", "employee_name", "title", "nationality", "id_type", "national_id", "job_title", "department",
  "hire_date", "end_date", "addressee", "salary_total", "salary_words", "salary_breakdown", "basic", "housing", "transport", "other",
  "issue_date", "number", "employee_code",
];

export const DEFAULT_LETTER_TEMPLATES = {
  salary_ar: "تشهد {company_name} بأن {title}/ {employee_name}، {nationality} الجنسية، ويحمل {id_type} رقم ({national_id})، يعمل لديها بوظيفة «{job_title}» منذ {hire_date}، ولا يزال على رأس العمل حتى تاريخه.[salary]\n\nويتقاضى راتباً شهرياً إجمالياً قدره {salary_total} ريال ({salary_words})، مفصّلاً كالتالي: {salary_breakdown}.[/salary]\n\nوقد أُعطي هذا الخطاب بناءً على طلبه لتقديمه إلى {addressee}، دون أدنى مسؤولية على الشركة.",
  salary_en: "{company_name} certifies that {title} {employee_name}, a {nationality} national holding {id_type} No. ({national_id}), has been employed with the company as \"{job_title}\" since {hire_date} and is still in service as of this date.[salary]\n\nThe employee's total monthly salary is SAR {salary_total} ({salary_words}), made up of {salary_breakdown}.[/salary]\n\nThis letter is issued at the employee's request to be submitted to {addressee}, without any liability on the company.",
  employment_ar: "تشهد {company_name} بأن {title}/ {employee_name}، {nationality} الجنسية، ويحمل {id_type} رقم ({national_id})، يعمل لديها بوظيفة «{job_title}»{department} منذ {hire_date}، ولا يزال على رأس العمل حتى تاريخه.\n\nوقد أُعطيت هذه الشهادة بناءً على طلبه، دون أدنى مسؤولية على الشركة.",
  employment_en: "{company_name} certifies that {title} {employee_name}, a {nationality} national holding {id_type} No. ({national_id}), has been employed with the company as \"{job_title}\"{department} since {hire_date} and is still in service as of this date.\n\nThis certificate is issued at the employee's request, without any liability on the company.",
  to_whom_ar: "إلى {addressee}\n\nتحية طيبة وبعد،\n\nتفيد {company_name} بأن {title}/ {employee_name}، {nationality} الجنسية، ويحمل {id_type} رقم ({national_id})، يعمل لديها بوظيفة «{job_title}» منذ {hire_date}، ولا يزال على رأس العمل.[salary] ويتقاضى راتباً شهرياً إجمالياً قدره {salary_total} ريال ({salary_words}).[/salary]\n\nوقد أُعطي هذا الخطاب بناءً على طلبه، دون أدنى مسؤولية على الشركة.\n\nوتفضلوا بقبول فائق الاحترام والتقدير.",
  to_whom_en: "To {addressee}\n\n{company_name} hereby confirms that {title} {employee_name}, a {nationality} national holding {id_type} No. ({national_id}), has been employed with the company as \"{job_title}\" since {hire_date} and is still in service.[salary] The employee's total monthly salary is SAR {salary_total} ({salary_words}).[/salary]\n\nThis letter is issued at the employee's request, without any liability on the company.\n\nYours faithfully,",
  experience_ar: "تشهد {company_name} بأن {title}/ {employee_name}، {nationality} الجنسية، ويحمل {id_type} رقم ({national_id})، قد عمل لديها بوظيفة «{job_title}»{department} خلال الفترة من {hire_date} إلى {end_date}، وقد كان خلال فترة عمله مثالاً للجد والإخلاص.\n\nوقد أُعطيت هذه الشهادة بناءً على طلبه، ونتمنى له التوفيق.",
  experience_en: "{company_name} certifies that {title} {employee_name}, a {nationality} national holding {id_type} No. ({national_id}), worked with the company as \"{job_title}\"{department} from {hire_date} to {end_date}, and was diligent and dedicated throughout.\n\nThis certificate is issued at the employee's request. We wish them every success.",
};

/** placeholders a template uses that the system does not know (shown as a warning when saving) */
export function unknownPlaceholders(template) {
  const found = [...String(template || "").matchAll(/\{([a-z_]+)\}/g)].map((m) => m[1]);
  return [...new Set(found.filter((k) => !LETTER_PLACEHOLDERS.includes(k)))];
}

/**
 * fill a template: {key} → values[key] (unknown / empty → ""), [salary]…[/salary] kept only when the
 * letter states the salary; blank lines collapsed
 */
export function fillLetter(template, values, { includeSalary = false } = {}) {
  return String(template || "")
    .replace(/\[salary\]([\s\S]*?)\[\/salary\]/g, (_, inner) => (includeSalary ? inner : ""))
    .replace(/\{([a-z_]+)\}/g, (_, k) => { const v = values?.[k]; return v === null || v === undefined ? "" : String(v); })
    .replace(/[ \t]+\n/g, "\n").replace(/\n{3,}/g, "\n\n").trim();
}

const money = (v) => Number(v || 0).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });

/** «الراتب الأساسي 6,000.00 ريال، وبدل السكن 1,500.00 ريال» — the non-zero components only */
export function salaryBreakdown(s, en = false) {
  if (!s) return "";
  const parts = [["basic", "الراتب الأساسي", "a basic salary of"], ["housing", "بدل السكن", "a housing allowance of"],
    ["transport", "بدل النقل", "a transport allowance of"], ["other", "بدلات أخرى", "other allowances of"]]
    .filter(([k]) => Number(s[k]) > 0)
    .map(([k, ar, e]) => (en ? `${e} SAR ${money(s[k])}` : `${ar} ${money(s[k])} ريال`));
  if (!parts.length) return "";
  if (en) return parts.length === 1 ? parts[0] : `${parts.slice(0, -1).join(", ")} and ${parts[parts.length - 1]}`;
  return parts.join("، و");
}

/** the values of a letter row (ess_letters, from letter_document) for fillLetter */
export function letterValues(letter, org) {
  const en = letter?.lang === "en";
  const e = letter?.employee || {};
  const s = letter?.salary || null;
  const saudi = String(e.nationality || "").toUpperCase() === "SA";
  const name = en ? e.name_en || e.name_ar : e.name_ar;
  const dep = en ? e.department_en : e.department_ar;
  return {
    company_name: en ? org?.name_en || org?.legal_name || org?.name_ar : org?.legal_name || org?.name_ar,
    employee_name: name, employee_code: e.code,
    title: en ? (e.gender === "female" ? "Ms." : "Mr.") : (e.gender === "female" ? "السيدة" : "السيد"),
    nationality: nationalityName(e.nationality, en ? "en" : "ar"),
    id_type: en ? (saudi ? "National ID" : "Iqama") : (saudi ? "الهوية الوطنية" : "الإقامة"),
    national_id: e.national_id || "—", job_title: e.job_title || "—",
    department: dep ? (en ? ` in ${dep}` : ` في ${dep}`) : "",
    hire_date: plainDate(e.hire_date), end_date: plainDate(e.termination_date),
    addressee: letter?.addressee || (en ? "whom it may concern" : "من يهمه الأمر"),
    salary_total: s ? money(s.total) : "", salary_breakdown: salaryBreakdown(s, en), salary_words: s ? (en ? amountInEnglishWords(s.total) : amountInArabicWords(s.total)) : "",
    basic: s ? money(s.basic) : "", housing: s ? money(s.housing) : "", transport: s ? money(s.transport) : "", other: s ? money(s.other) : "",
    issue_date: plainDate(letter?.issue_date), number: letter?.number || "",
  };
}

/** the template a letter uses: the one stored with it (the company's), else the built-in one for its type and language */
export function letterTemplate(letter) {
  const key = `${letter?.letter_type}_${letter?.lang === "en" ? "en" : "ar"}`;
  return letter?.template || DEFAULT_LETTER_TEMPLATES[key] || "";
}

/**
 * 0055 — the employee fields a letter must have to be issued (in this order). Keys: employee_name | name_en
 * (an English letter), nationality, national_id, job_title, hire_date, end_date, salary. Mirrors _ess_letter_missing()
 * in 0055 — keep both in step.
 */
export const LETTER_REQUIRED_LABELS = {
  employee_name: ["اسم الموظف", "Employee name"], name_en: ["الاسم بالإنجليزية", "Name in English"],
  nationality: ["الجنسية", "Nationality"], national_id: ["رقم الهوية", "ID number"], job_title: ["المسمى الوظيفي", "Job title"],
  hire_date: ["تاريخ التعيين", "Hire date"], end_date: ["تاريخ انتهاء الخدمة", "End of service date"], salary: ["بيانات الراتب", "Salary details"],
};
const SALARY_PLACEHOLDERS = ["salary_total", "salary_words", "salary_breakdown", "basic", "housing", "transport", "other"];
/** placeholder → the required field it needs */
const PLACEHOLDER_FIELD = {
  employee_name: "employee_name", nationality: "nationality", id_type: "nationality", national_id: "national_id",
  job_title: "job_title", hire_date: "hire_date", end_date: "end_date",
  ...Object.fromEntries(SALARY_PLACEHOLDERS.map((k) => [k, "salary"])),
};

/** the placeholders a template uses; the [salary] part counts only when the letter states the salary */
export function templatePlaceholders(template, { includeSalary = false } = {}) {
  let tpl = String(template || "");
  if (!includeSalary) tpl = tpl.replace(/\[salary\][\s\S]*?\[\/salary\]/g, "");
  const found = [...tpl.matchAll(/\{([a-z_]+)\}/g)].map((m) => m[1]);
  return [...new Set(includeSalary ? found : found.filter((k) => !SALARY_PLACEHOLDERS.includes(k)))];
}

/** the fields a letter needs: { type, lang, template (the company's text, else the built-in one), includeSalary } */
export function requiredLetterFields({ type, lang = "ar", template = null, includeSalary = false } = {}) {
  const en = lang === "en";
  const incl = Boolean(includeSalary) && ["salary", "to_whom"].includes(type);
  const tpl = template || DEFAULT_LETTER_TEMPLATES[`${type}_${en ? "en" : "ar"}`] || "";
  const fields = new Set(templatePlaceholders(tpl, { includeSalary: incl }).map((k) => PLACEHOLDER_FIELD[k]).filter(Boolean));
  const order = ["employee_name", "nationality", "national_id", "job_title", "hire_date", "end_date", "salary"];
  return order.filter((k) => fields.has(k)).map((k) => (k === "employee_name" && en ? "name_en" : k));
}

const blank = (v) => v === null || v === undefined || String(v).trim() === "";

/**
 * the required fields a letter (a preview draft, or a letter row) lacks. The server's list wins when it sent one
 * (letter.missing — computed before the salary is hidden from an approver without the salaries permission).
 */
export function missingLetterFields(letter) {
  if (Array.isArray(letter?.missing)) return letter.missing;
  const e = letter?.employee || {};
  const s = letter?.salary;
  const has = {
    employee_name: !blank(e.name_ar), name_en: !blank(e.name_en), nationality: !blank(e.nationality),
    national_id: !blank(e.national_id), job_title: !blank(e.job_title), hire_date: !blank(e.hire_date),
    end_date: !blank(e.termination_date), salary: Boolean(s) && Number(s.total) > 0,
  };
  return requiredLetterFields({ type: letter?.letter_type, lang: letter?.lang, template: letter?.template, includeSalary: letter?.include_salary })
    .filter((k) => !has[k]);
}

/** «رقم الهوية، المسمى الوظيفي» / "ID number, Job title" */
export function missingLabels(keys, lang = "ar") {
  const en = lang === "en";
  return (keys || []).map((k) => LETTER_REQUIRED_LABELS[k]?.[en ? 1 : 0] || k).join(en ? ", " : "، ");
}

/** a missing value inside a preview's text: ⟦national_id⟧ — LetterDocument draws it as a red «رقم الهوية: ناقص» */
export const MISSING_MARK = /⟦([a-z_]+)⟧/;

/**
 * the text of a letter: the template stored with it (the company's), else the built-in one. In a preview, a
 * placeholder whose field is missing becomes ⟦field⟧ (instead of «—» or an empty string).
 */
export function letterText(letter, org) {
  const values = letterValues(letter, org);
  const missing = new Set(letter?.preview ? missingLetterFields(letter) : []);
  if (letter?.preview) {
    for (const [ph, f] of Object.entries(PLACEHOLDER_FIELD)) {
      const key = f === "employee_name" && letter?.lang === "en" ? "name_en" : f;
      if (missing.has(key) && !(f === "salary" && letter?.salary_hidden)) values[ph] = `⟦${key}⟧`;
    }
  }
  const includeSalary = Boolean(letter?.include_salary) && (Boolean(letter?.salary) || (missing.has("salary") && !letter?.salary_hidden));
  return fillLetter(letterTemplate(letter), values, { includeSalary });
}

/** the public verification link printed as a QR on a letter */
export function verifyUrl(origin, token) {
  return `${String(origin || "").replace(/\/+$/, "")}/#/verify/${encodeURIComponent(token || "")}`;
}

/* ── attendance (0046 — optional) ─────────────────────────────────────── */
/**
 * normalise rows of my_attendance(): tolerant to missing columns — whatever the follow-up returns,
 * the page shows date, status, first in, last out, late and overtime minutes and a flag
 */
export function attendanceRows(rows) {
  return (Array.isArray(rows) ? rows : []).map((r) => ({
    date: r.date ?? r.day ?? r.work_date ?? null,
    status: r.status ?? null,
    first_in: r.first_in ?? r.check_in ?? null,
    last_out: r.last_out ?? r.check_out ?? null,
    late_minutes: r.late_minutes ?? null,
    overtime_minutes: r.overtime_minutes ?? null,
    flagged: Boolean(r.flagged),
  }));
}

/** HH:MM of a timestamp / time value (local display only) */
export function hhmm(v) {
  if (!v) return "—";
  const m = /(\d{2}):(\d{2})/.exec(String(v));
  if (m && !/T|Z|\+/.test(String(v))) return `${m[1]}:${m[2]}`;
  const d = new Date(v);
  if (Number.isNaN(d.getTime())) return String(v);
  return d.toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit", timeZone: "Asia/Riyadh" });
}

/* ── portal navigation ────────────────────────────────────────────────── */
export const PORTAL_TABS = [
  { path: "/me", label: ["الرئيسية", "Home"], icon: "home" },
  { path: "/me/requests", label: ["طلباتي", "Requests"], icon: "page" },
  { path: "/me/payslips", label: ["رواتبي", "Payslips"], icon: "payroll", service: "payslips" },
  { path: "/me/more", label: ["المزيد", "More"], icon: "more" },
];

/** the portal tab a path belongs to (/me alone is home; detail pages under their list) */
export function activePortalTab(path) {
  const p = String(path || "").split("?")[0];
  if (p === "/me" || p === "/me/") return "/me";
  const hit = PORTAL_TABS.filter((t) => t.path !== "/me" && (p === t.path || p.startsWith(`${t.path}/`)));
  return hit.length ? hit[0].path : "/me/more";
}

/* ── letters: signature / stamp images and chamber attestation (0051) ─── */
/** letter types the employee may ask to have attested by the chamber of commerce */
export const ATTEST_TYPES = ["salary", "employment", "to_whom"];
export const ATTESTATION_KINDS = { normal: ["عادي", "Normal"], chamber: ["مصدّق من الغرفة التجارية", "Chamber of commerce attested"] };
export const ATTEST_STATUS = {
  awaiting: ["warn", "صدر — بانتظار التصديق", "Issued — awaiting attestation"],
  sent: ["info", "أُرسل للغرفة التجارية", "Sent to the chamber of commerce"],
  attested: ["ok", "تم التصديق", "Attested"],
};
const ATTEST_ORDER = ["awaiting", "sent", "attested"];

/** badge of a letter's attestation → { tone, ar, en } | null for a normal letter */
export function attestBadge(letter) {
  const s = ATTEST_STATUS[letter?.attest_status];
  return s ? { tone: s[0], ar: s[1], en: s[2] } : null;
}

/**
 * the three attestation steps for a timeline: each with done / current and when it happened (from the history)
 */
export function attestSteps(letter) {
  const cur = ATTEST_ORDER.indexOf(letter?.attest_status);
  const hist = Array.isArray(letter?.attest_history) ? letter.attest_history : [];
  return ATTEST_ORDER.map((k, i) => {
    const last = [...hist].reverse().find((h) => h.status === k);
    return { key: k, ar: ATTEST_STATUS[k][1], en: ATTEST_STATUS[k][2], done: cur >= i, current: cur === i, at: last?.at || null, note: last?.note || null };
  });
}

/**
 * what HR may do next (mirrors set_letter_attestation): start tracking a normal letter of an attestable type,
 * then sent, then attested (attested again = replace the copy). Revoked letters: nothing.
 */
export function attestActions(letter) {
  if (!letter || letter.status !== "valid") return [];
  const st = letter.attest_status;
  if (!st) return ATTEST_TYPES.includes(letter.letter_type) ? ["awaiting"] : [];
  if (st === "awaiting") return ["sent", "attested"];
  if (st === "sent") return ["attested"];
  return ["attested"];   // replace the attested copy
}

/** days since a timestamp (whole days, never negative) — for «at the chamber for N days» */
export function daysSince(ts, now = new Date()) {
  if (!ts) return null;
  const d = new Date(ts);
  if (Number.isNaN(d.getTime())) return null;
  return Math.max(0, Math.floor((now.getTime() - d.getTime()) / 86400000));
}

export const SEAL_UPLOAD_MAX = 5 * 1024 * 1024;       // a picked image (it is resized before saving)
export const SEAL_STORED_MAX = 700000;                 // the stored data URL (≈ 500 KB image; 0051 check)
export const SEAL_EDGE = 800;                          // longest edge of the stored image, px
export const ATTESTED_FILE_MAX = 5 * 1024 * 1024;      // the attested copy (data URL ≤ 7 000 000 chars in 0051)

/** a picked signature / stamp file → null when acceptable, else an error code: type | size */
export function checkSealFile(file) {
  if (!file) return "type";
  const okType = /^image\/(png|jpeg)$/.test(file.type || "") || (!file.type && /\.(png|jpe?g)$/i.test(file.name || ""));
  if (!okType) return "type";
  if (!(file.size > 0) || file.size > SEAL_UPLOAD_MAX) return "size";
  return null;
}

/** a picked attested copy → null when acceptable, else an error code: type | size */
export function checkAttestedFile(file) {
  if (!file) return "type";
  const okType = /^(application\/pdf|image\/(png|jpeg))$/.test(file.type || "") || (!file.type && /\.(pdf|png|jpe?g)$/i.test(file.name || ""));
  if (!okType) return "type";
  if (!(file.size > 0) || file.size > ATTESTED_FILE_MAX) return "size";
  return null;
}

/** the size an image is stored at: longest edge ≤ max, never enlarged, whole pixels */
export function sealFitSize(w, h, max = SEAL_EDGE) {
  const W = Math.max(1, Math.round(Number(w) || 1)), H = Math.max(1, Math.round(Number(h) || 1));
  const k = Math.min(1, max / Math.max(W, H));
  return { w: Math.max(1, Math.round(W * k)), h: Math.max(1, Math.round(H * k)) };
}

/** bytes of the payload of a base64 data URL (approximate: padding aware) */
export function dataUrlBytes(url) {
  const s = String(url || "");
  const i = s.indexOf(",");
  if (i < 0) return 0;
  const b = s.slice(i + 1).replace(/\s/g, "");
  return Math.max(0, Math.floor((b.length * 3) / 4) - (b.endsWith("==") ? 2 : b.endsWith("=") ? 1 : 0));
}

/**
 * Why an employee's portal account cannot be activated from the accounts list (null = it can):
 * already activated or suspended, service ended, or no e-mail on the employee record (the e-mail is the login
 * and receives the invitation).
 */
export function portalActivationBlock(employee, accountStatus) {
  if ((accountStatus || "inactive") !== "inactive") return "not_inactive";
  if (employee?.status === "terminated") return "terminated";
  if (!String(employee?.email || "").trim()) return "no_email";
  return null;
}

/* ── attestation: the next step and who does it (0053) ────────────────── */
/**
 * What happens next with a chamber-attested letter → { ar, en, who_ar, who_en, done } | null for a normal or
 * revoked letter. HR sees the action and its owner; the employee a plain sentence (employeeAttestNote).
 */
export function attestNextStep(letter) {
  if (!letter || letter.status === "revoked") return null;
  switch (letter.attest_status) {
    case "awaiting": return { ar: "إرسال الخطاب للغرفة التجارية", en: "Send the letter to the chamber of commerce", who_ar: "الموارد البشرية", who_en: "HR", done: false };
    case "sent":     return { ar: "رفع النسخة المصدّقة بعد تصديق الغرفة", en: "Upload the attested copy once the chamber attests it", who_ar: "الموارد البشرية", who_en: "HR", done: false };
    case "attested": return { ar: "جاهز للموظف — ينزّل النسخة المصدّقة من البوابة", en: "Ready for the employee — download the attested copy in the portal", who_ar: "الموظف", who_en: "Employee", done: true };
    default: return null;
  }
}

/** the employee's version of the next step (no internal roles) */
export function employeeAttestNote(letter) {
  if (!letter || letter.status === "revoked") return null;
  switch (letter.attest_status) {
    case "awaiting": return { ar: "صدر خطابك. الموارد البشرية ستُرسله للغرفة التجارية للتصديق.", en: "Your letter is issued. HR will send it to the chamber of commerce." };
    case "sent":     return { ar: "خطابك لدى الغرفة التجارية. سنُشعرك عند رفع النسخة المصدّقة.", en: "Your letter is at the chamber of commerce. You will be notified when the attested copy is uploaded." };
    case "attested": return { ar: "تم التصديق — نزّل النسخة المصدّقة.", en: "Attested — download the attested copy." };
    default: return null;
  }
}

/* ── portal settings: what each switch does (checked against 0048 / 0051) ── */
/** the portal request kinds each service covers (ess_inbox kinds) — services without requests map to [] */
export const SERVICE_REQUEST_KINDS = {
  payslips: [], leave: ["leave"], letters: ["letter"], advances: ["advance"], data_change: ["data_change"], other: ["other"],
  announcements: [], attendance: [],
};

/**
 * What switching a service OFF does, precisely (the server functions check the switch through _ess_me(service);
 * attendance is only hidden in the portal menu — the punch API does not read the switch).
 */
export const SERVICE_OFF_EFFECT = {
  payslips: ["يخفي «رواتبي» وآخر راتب في الرئيسية، ويمنع فتح القسائم وتنزيلها من البوابة. المسيّرات والقسائم نفسها لا تتغير.",
    "Hides «Payslips» and the last pay on the home page, and blocks opening / downloading payslips in the portal. Payroll runs and payslips are unchanged."],
  leave: ["يخفي «إجازاتي» ويمنع طلب إجازة جديدة وسحب طلب معلّق من البوابة. الطلبات المعلّقة تبقى في مسار الاعتماد ويُبتّ فيها كالمعتاد، وتظهر للموظف في «طلباتي».",
    "Hides «My leave» and blocks new leave requests and withdrawing a pending one in the portal. Pending requests stay in the approval workflow and are decided as usual; the employee still sees them under «Requests»."],
  letters: ["يمنع طلب خطاب جديد ويخفي «خطاباتي» وفتح الخطابات الصادرة من البوابة. الطلبات المعلّقة تبقى ويمكن اعتمادها (فيصدر الخطاب)، والخطابات الصادرة تبقى سارية وصفحة التحقق تعمل.",
    "Blocks new letter requests and hides «My letters» and opening issued letters in the portal. Pending requests stay and can be approved (the letter is issued); issued letters stay valid and verifiable."],
  advances: ["يمنع طلب سلفة جديد ويخفي صفحة السلف. الطلبات المعلّقة تبقى قابلة للاعتماد، وأقساط السلف القائمة تستمر في الرواتب.",
    "Blocks new advance requests and hides the advances page. Pending requests can still be approved; installments of existing advances continue in payroll."],
  data_change: ["يمنع طلب تحديث بيانات جديد. الطلبات المعلّقة تبقى ويُبتّ فيها كالمعتاد.", "Blocks new data-update requests. Pending ones stay and are decided as usual."],
  other: ["يمنع «طلب آخر» جديد. الطلبات المعلّقة تبقى ويُبتّ فيها كالمعتاد.", "Blocks new «other» requests. Pending ones stay and are decided as usual."],
  announcements: ["يخفي الإعلانات في البوابة فقط؛ الإعلانات نفسها لا تُحذف.", "Hides announcements in the portal only; they are not deleted."],
  attendance: ["يخفي «حضوري» وزر تسجيل الحضور من قائمة البوابة فقط. لا يوقف البصمة من الأجهزة أو التطبيق ولا يغيّر سجلات الحضور.",
    "Only hides «My attendance» and the check-in entry in the portal menu. It does not stop punches from devices or the app, nor change attendance records."],
};

/** services switched from on (or unset) to off between two settings objects */
export function servicesTurnedOff(before, after) {
  const was = before || {}, now = after || {};
  return Object.keys(SERVICE_REQUEST_KINDS).filter((k) => was[k] !== false && now[k] === false);
}

/**
 * Before saving: the services being switched off that still have pending requests → [{ service, count }].
 * pending = rows of ess_inbox('pending') (the caller's branches).
 */
export function pendingForTurnedOff(before, after, pending) {
  const rows = Array.isArray(pending) ? pending : [];
  return servicesTurnedOff(before, after)
    .map((service) => ({ service, count: rows.filter((r) => SERVICE_REQUEST_KINDS[service].includes(r.kind) && r.status === "pending").length }))
    .filter((x) => x.count > 0);
}

/** the portal services with their labels (settings screen, preview) */
export const SERVICE_LABELS = [
  ["payslips", "رواتبي (قسائم الراتب)", "Payslips"], ["leave", "إجازاتي", "Leave"], ["letters", "الخطابات والشهادات", "Letters"],
  ["advances", "السلف", "Advances"], ["data_change", "طلب تحديث بيانات", "Data update"], ["other", "طلبات أخرى", "Other requests"],
  ["announcements", "الإعلانات", "Announcements"], ["attendance", "حضوري (وتسجيل الحضور في تطبيق الجوال)", "Attendance (and mobile check-in)"],
];

/**
 * «معاينة كموظف»: which parts of the portal the employee gets, from portal_preview() — the same switches the portal
 * shell applies (svcOn: a service is on unless set to false), and the home page's quick actions (web: no check-in).
 */
export function previewSections(p) {
  const svc = p?.services || {};
  const on = (k) => svc[k] !== false;
  const quick = [
    on("leave") && ["leave", "page", "طلب إجازة", "Request leave"],
    on("letters") && ["letter", "quote", "خطاب تعريف", "Salary letter"],
    on("payslips") && ["payslips", "payroll", "كشف الراتب", "Payslip"],
    on("advances") && ["advance", "wallet", "طلب سلفة", "Advance"],
    on("attendance") && ["attendance", "clock", "حضوري", "My attendance"],
    p?.home?.is_manager && ["team", "people", "فريقي", "My team"],
  ].filter(Boolean);
  return {
    payslips: on("payslips"), leave: on("leave") && Boolean(p?.leave), letters: on("letters"), advances: on("advances"),
    announcements: on("announcements"), quick,
    services: {
      on: SERVICE_LABELS.filter(([k]) => on(k)).map(([, ar, en]) => [ar.replace(/ \(.*\)$/, ""), en.replace(/ \(.*\)$/, "")]),
      off: SERVICE_LABELS.filter(([k]) => !on(k)).map(([, ar, en]) => [ar.replace(/ \(.*\)$/, ""), en.replace(/ \(.*\)$/, "")]),
    },
  };
}
