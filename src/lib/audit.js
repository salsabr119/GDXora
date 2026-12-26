// The audit log (سجل التدقيق) in words: action and entity labels, the record page of an entry,
// and a readable before/after of its details. Pure — used by the screen and the tests.

/** entity (audit_log.entity) → [Arabic, English] */
export const ENTITY_LABELS = {
  bill: ["فاتورة مورد", "Vendor bill"], invoice: ["فاتورة ضريبية", "Tax invoice"], payment: ["سند قبض/صرف", "Voucher"],
  journal_entry: ["قيد يومية", "Journal entry"], quotation: ["عرض سعر", "Quotation"], project: ["مشروع", "Project"],
  progress_billing: ["مستخلص", "Progress billing"], retention_release: ["إفراج محتجزات", "Retention release"],
  purchase_request: ["طلب شراء", "Purchase request"], rfq: ["طلب عروض أسعار", "Request for quotation"],
  purchase_order: ["أمر شراء", "Purchase order"], purchase_receipt: ["استلام", "Goods receipt"], purchase_settings: ["إعدادات المشتريات", "Purchasing settings"],
  payroll_run: ["مسيّر رواتب", "Payroll run"], employee: ["موظف", "Employee"], employees: ["موظفون", "Employees"],
  leave_request: ["طلب إجازة", "Leave request"], employee_advance: ["سلفة موظف", "Employee advance"],
  ess_request: ["طلب موظف", "Employee request"], ess_letter: ["خطاب موظف", "Employee letter"], ess_letter_seal: ["ختم الخطابات", "Letter seal"],
  ess_settings: ["إعدادات بوابة الموظف", "Portal settings"], fixed_asset: ["أصل ثابت", "Fixed asset"],
  asset_depreciation_run: ["إهلاك شهري", "Depreciation run"], asset_settings: ["إعدادات الأصول", "Asset settings"],
  fiscal_period: ["فترة مالية", "Fiscal period"], organization: ["الشركة", "Company"], org_member: ["مستخدم", "User"], member: ["مستخدم", "User"],
  branch: ["فرع", "Branch"], api_key: ["مفتاح API", "API key"], approval_settings: ["إعدادات الاعتماد", "Approval settings"],
  approval_request: ["طلب اعتماد", "Approval request"], vendor: ["مورد", "Vendor"], commission_agreement: ["اتفاقية عمولة", "Commission agreement"],
  commission_entry: ["عمولة", "Commission"], timesheet: ["جدول ساعات", "Timesheet"], temp_workers: ["عمالة مؤقتة (أجير)", "Temporary workers"],
  attendance_punches: ["بصمات الحضور", "Attendance punches"], attendance_punch: ["بصمة حضور", "Attendance punch"],
  attendance_adjustments: ["تعديلات الحضور", "Attendance adjustments"], attendance_settings: ["إعدادات الحضور", "Attendance settings"],
  attendance_device: ["جهاز بصمة", "Punch device"], notification_outbox: ["رسالة إشعار", "Notification"], notification_settings: ["إعدادات الإشعارات", "Notification settings"],
};

/** the verb (last part of the action) → [Arabic, English] */
const VERBS = {
  create: ["إنشاء", "Create"], save: ["حفظ", "Save"], update: ["تعديل", "Update"], delete: ["حذف", "Delete"], delete_draft: ["حذف مسودة", "Delete draft"],
  post: ["ترحيل", "Post"], issue: ["إصدار", "Issue"], approve: ["اعتماد", "Approve"], reject: ["رفض", "Reject"], cancel: ["إلغاء", "Cancel"],
  close: ["إقفال", "Close"], reverse: ["عكس", "Reverse"], revoke: ["إلغاء", "Revoke"], submit: ["رفع للاعتماد", "Submit for approval"],
  sent: ["تعليم كمُرسَل", "Mark as sent"], send: ["إرسال", "Send"], accept: ["قبول", "Accept"], award: ["ترسية", "Award"], quote: ["تسجيل عرض", "Record a quote"],
  settings: ["تعديل الإعدادات", "Change settings"], generate: ["إنشاء", "Generate"], decide: ["قرار", "Decision"], request: ["طلب", "Request"],
  revise: ["مراجعة", "Revise"], to_project: ["تحويل إلى مشروع", "Convert to project"], import: ["استيراد", "Import"], boq_import: ["استيراد جدول الكميات", "Import BOQ"],
  progress: ["تحديث الإنجاز", "Update progress"], variation: ["أمر تغيير", "Variation order"], invoice: ["فوترة", "Invoice"], from_progress: ["من الإنجاز", "From progress"],
  from_po: ["إنشاء من أمر شراء", "Create from purchase order"], match_override: ["اعتماد فرق المطابقة", "Approve match variance"],
  three_way_match: ["مطابقة ثلاثية", "Three-way match"], capitalise: ["رسملة", "Capitalise"], dispose: ["استبعاد", "Dispose"], transfer: ["نقل", "Transfer"],
  in_service: ["تشغيل", "Put in service"], depreciation_run: ["إهلاك", "Depreciate"], depreciation_reverse: ["عكس الإهلاك", "Reverse depreciation"],
  opening_import: ["استيراد أرصدة افتتاحية", "Import opening balances"], allocations: ["توزيع على المشاريع", "Project allocation"],
  redistribute: ["إعادة توزيع", "Redistribute"], payout: ["صرف", "Pay out"], add: ["إضافة", "Add"], branches: ["الفروع المسموحة", "Allowed branches"],
  default: ["جعله افتراضياً", "Make default"], reminder: ["تذكير", "Reminder"], resend: ["إعادة إرسال", "Resend"], test: ["رسالة تجريبية", "Test message"],
  apply: ["تطبيق", "Apply"], attest: ["توثيق", "Attest"], upload: ["رفع", "Upload"], remove: ["إزالة", "Remove"], record: ["تسجيل", "Record"],
  deduct: ["خصم", "Deduct"], reopen: ["إعادة فتح", "Reopen"], review: ["مراجعة", "Review"], day: ["تعديل يوم", "Edit a day"], overtime: ["عمل إضافي", "Overtime"],
  punches: ["بصمات", "Punches"], reactivate: ["إعادة تفعيل", "Reactivate"], assign_managers: ["تعيين المديرين", "Assign managers"],
  mfa_policy: ["سياسة التحقق بخطوتين", "Two-step policy"], agent: ["وسيط", "Agent"], release: ["إفراج", "Release"], email: ["تغيير البريد", "Change e-mail"],
  login: ["دخول", "Sign-in"], signup: ["تسجيل", "Sign-up"],
};

/** a few whole actions whose words differ from verb + entity */
const ACTIONS = {
  "ess.data_change.apply": ["تطبيق تعديل بيانات موظف", "Apply an employee data change"],
  "ess.advance.deduct": ["خصم سلفة من المسيّر", "Deduct an advance in payroll"],
  "ess.advance.record": ["تسجيل سلفة موظف", "Record an employee advance"],
  "portal.email": ["تغيير بريد بوابة الموظف", "Change the portal e-mail"],
  "period.close": ["إقفال فترة مالية", "Close a fiscal period"],
  "member.add": ["إضافة مستخدم", "Add a user"],
  "member.branches": ["تعديل الفروع المسموحة لمستخدم", "Change a user's allowed branches"],
  "security.mfa_policy": ["تعديل سياسة التحقق بخطوتين", "Change the two-step policy"],
  "bill.match_override": ["اعتماد فرق المطابقة الثلاثية", "Approve a three-way match variance"],
  "bill.three_way_match": ["مطابقة ثلاثية عند الترحيل", "Three-way match at posting"],
};

const pick = (pair, lang) => (pair ? pair[lang === "en" ? 1 : 0] : null);

/** an entity name in words (falls back to the raw key) */
export const entityLabel = (entity, lang = "ar") => pick(ENTITY_LABELS[entity], lang) || entity || "";

/** an action name in words: «ترحيل — فاتورة مورد» (falls back to the raw key) */
export function actionLabel(action, entity, lang = "ar") {
  if (!action) return "";
  if (ACTIONS[action]) return pick(ACTIONS[action], lang);
  const parts = String(action).split(".");
  const verb = pick(VERBS[parts[parts.length - 1]], lang);
  if (!verb) return action;
  const head = parts.slice(0, -1).join("_");
  const noun = pick(ENTITY_LABELS[head], lang) || pick(ENTITY_LABELS[entity], lang) || head.replace(/_/g, " ");
  return noun ? `${verb} — ${noun}` : verb;
}

/** entity → the table its id lives in and the record page (for the number and the link) */
export const ENTITY_PAGES = {
  bill: { table: "bills", path: (id) => `/finance/bills/${id}` },
  invoice: { table: "invoices", path: (id) => `/sales/invoices/${id}` },
  journal_entry: { table: "journal_entries", path: (id) => `/accounting/journals/${id}` },
  quotation: { table: "quotations", path: (id) => `/sales/quotations/${id}` },
  purchase_request: { table: "purchase_requests", path: (id) => `/purchasing/requests/${id}` },
  rfq: { table: "purchase_rfqs", path: (id) => `/purchasing/rfqs/${id}` },
  purchase_order: { table: "purchase_orders", path: (id) => `/purchasing/orders/${id}` },
  payroll_run: { table: "payroll_runs", path: (id) => `/payroll/${id}` },
  project: { table: "projects", path: (id) => `/projects/${id}`, numberCol: "code" },
  fixed_asset: { table: "fixed_assets", path: (id) => `/assets/${id}`, numberCol: "code" },
  payment: { table: "payments", path: () => "/finance/payments" },
  purchase_receipt: { table: "purchase_receipts", path: () => "/purchasing/receipts" },
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** the record page of an entry, or null */
export function entryLink(r) {
  const p = ENTITY_PAGES[r?.entity];
  return p && UUID.test(r.entity_id || "") ? p.path(r.entity_id) : null;
}

/** the document number an entry names in its details (number / code), or the one looked up */
export const entryNumber = (r, looked = {}) =>
  r?.details?.number || r?.details?.code || looked[`${r?.entity}:${r?.entity_id}`] || null;

/** entity → ids to look the numbers up for (only entities with a page, only uuids, only those without a number) */
export function idsToResolve(rows) {
  const out = {};
  for (const r of rows || []) {
    if (!ENTITY_PAGES[r.entity] || !UUID.test(r.entity_id || "") || r.details?.number || r.details?.code) continue;
    (out[r.entity] ||= new Set()).add(r.entity_id);
  }
  return Object.fromEntries(Object.entries(out).map(([k, v]) => [k, [...v]]));
}

const show = (v) => (v === null || v === undefined || v === "" ? "—" : typeof v === "object" ? JSON.stringify(v) : String(v));

/**
 * a readable change list from an entry's details:
 *   { from, to } pairs (at the top or one level down, e.g. details.changes.phone) → { field, before, after }
 *   { before: {...}, after: {...} } / { old, new } → one row per changed key
 *   anything else → one row per key with only the value (before = null)
 */
export function detailRows(details) {
  if (!details || typeof details !== "object") return [];
  const isPair = (v) => v && typeof v === "object" && !Array.isArray(v) && ("from" in v || "to" in v) && Object.keys(v).every((k) => k === "from" || k === "to");
  const rows = [];
  const b = details.before ?? details.old, a = details.after ?? details.new;
  if (b && a && typeof b === "object" && typeof a === "object") {
    for (const k of [...new Set([...Object.keys(b), ...Object.keys(a)])]) if (show(b[k]) !== show(a[k])) rows.push({ field: k, before: show(b[k]), after: show(a[k]) });
    return rows;
  }
  if (isPair(details)) return [{ field: "", before: show(details.from), after: show(details.to) }];
  for (const [k, v] of Object.entries(details)) {
    if (isPair(v)) rows.push({ field: k, before: show(v.from), after: show(v.to) });
    else if (v && typeof v === "object" && !Array.isArray(v) && Object.values(v).length && Object.values(v).every(isPair))
      for (const [k2, v2] of Object.entries(v)) rows.push({ field: k2, before: show(v2.from), after: show(v2.to) });
    else rows.push({ field: k, before: null, after: show(v) });
  }
  return rows;
}

/** does an entry match the free-text search (action / entity / their words / user / number / details)? */
export function auditMatches(r, q, lang = "ar", looked = {}) {
  const s = String(q || "").trim().toLowerCase();
  if (!s) return true;
  const hay = [r.action, r.entity, r.entity_id, r.actor_name, actionLabel(r.action, r.entity, lang), actionLabel(r.action, r.entity, lang === "en" ? "ar" : "en"),
               entityLabel(r.entity, "ar"), entityLabel(r.entity, "en"), entryNumber(r, looked), r.details ? JSON.stringify(r.details) : ""].join(" ").toLowerCase();
  return hay.includes(s);
}
