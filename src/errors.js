// Map database errors to messages a non-technical user understands.
const RULES = [
  [/cannot coerce the result to a single json object|JSON object requested, multiple \(or no\) rows returned/i, "السجل غير موجود أو يتبع شركة أخرى — تم نقلك إلى الرئيسية، وإن كان يتبع شركة أخرى فاخترها من القائمة أعلاه", "Record not found or it belongs to another company — you were taken to the dashboard; if it belongs to another company, pick it from the list above"],
  [/dynamically imported module|Importing a module script failed|Failed to load module script/i, "تم تحديث النظام إلى نسخة جديدة — حدّث الصفحة ثم أعد المحاولة", "GDXora was updated — reload the page and try again"],
  [/not balanced/i, "القيد غير متوازن — مجموع المدين لا يساوي مجموع الدائن", "Entry is not balanced (debit ≠ credit)"],
  [/at least two lines/i, "القيد يحتاج سطرين على الأقل", "An entry needs at least two lines"],
  [/group, inactive or foreign/i, "لا يمكن الترحيل على حساب رئيسي أو موقوف", "Cannot post to a group or inactive account"],
  [/period is closed/i, "الفترة المالية مقفلة", "The fiscal period is closed"],
  [/immutable|cannot change|cannot be deleted/i, "لا يمكن تعديل مستند مُصدر أو مُرحّل — استخدم إشعاراً دائناً أو قيداً عكسياً", "Issued/posted documents cannot be changed — use a credit note or a reversing entry"],
  [/pending ZATCA/i, "الفاتورة السابقة لم تكتمل معالجتها لدى ZATCA — افتحها وأعد المعالجة", "The previous invoice is still pending ZATCA processing — open it and retry"],
  [/customer VAT number/i, "الفاتورة الضريبية (B2B) تتطلب الرقم الضريبي للعميل", "A standard invoice needs the customer's VAT number"],
  [/national address/i, "الفاتورة الضريبية تتطلب العنوان الوطني الكامل للعميل", "A standard invoice needs the customer's full national address"],
  [/requires a customer/i, "اختر العميل", "Select a customer"],
  [/exceeds the remaining value/i, "قيمة الإشعار الدائن تتجاوز المتبقي من الفاتورة الأصلية", "Credit note exceeds the remaining invoice value"],
  [/exceeds (invoice|bill) balance/i, "المبلغ أكبر من الرصيد المتبقي", "Amount exceeds the outstanding balance"],
  [/invalid login credentials/i, "البريد أو كلمة المرور غير صحيحة", "Incorrect e-mail or password"],
  [/email not confirmed/i, "لم يتم تأكيد البريد بعد — افتح رابط التأكيد المرسل إلى بريدك", "E-mail not confirmed yet — open the confirmation link we sent"],
  [/rate limit/i, "محاولات كثيرة — انتظر قليلاً ثم حاول مرة أخرى", "Too many attempts — wait a moment and try again"],
  [/permission denied/i, "ليست لديك صلاحية لهذا الإجراء", "You don't have permission for this action"],
  [/row-level security/i, "ليست لديك صلاحية لهذا الإجراء", "You don't have permission for this action"],
  [/no active organization/i, "اختر الشركة أولاً", "Select a company first"],
  [/duplicate key/i, "القيمة مستخدمة مسبقاً (رمز مكرر)", "This value is already used (duplicate code)"],
  [/vat_format/i, "الرقم الضريبي غير صحيح — 15 رقماً يبدأ وينتهي بـ 3", "Invalid VAT number — 15 digits starting and ending with 3"],
  [/iban/i, "رقم الآيبان غير صحيح — SA متبوعاً بـ 22 رقماً", "Invalid IBAN — SA followed by 22 digits"],
  [/not-null constraint/i, "يوجد حقل مطلوب فارغ — أكمل البيانات", "A required field is empty"],
  [/already exists/i, "موجود مسبقاً", "Already exists"],
  [/net salary cannot be negative/i, "صافي الراتب لا يمكن أن يكون سالباً", "Net salary cannot be negative"],
  [/exceeds the contract/i, "الكمية التراكمية تتجاوز كمية العقد", "Cumulative quantity exceeds the contract quantity"],
  [/nothing to bill/i, "لا توجد أعمال جديدة لفوترتها في هذا المستخلص", "Nothing new to bill in this period"],
];

/** a `.single()` lookup that matched no row (missing record, or one in another company) */
export function isNotFound(err) {
  return err?.code === "PGRST116" || /cannot coerce the result to a single json object/i.test(err?.message || "");
}

/** the column and value behind a duplicate-key error ("Key (org_id, code)=(…, PRJ-1) already exists."), or null */
export function duplicateOf(err) {
  if (err?.code !== "23505" && !/duplicate key/i.test(err?.message || "")) return null;
  const m = /Key \((?:org_id, )?([a-z_]+)\)=\((?:[0-9a-f-]{36}, )?(.*)\) already exists/i.exec(err?.details || "");
  return m ? { column: m[1], value: m[2] } : { column: null, value: null };
}

export function friendlyError(err, lang = "ar") {
  const msg = err?.message || String(err || "");
  const dup = duplicateOf(err);
  if (dup?.value) return lang === "ar" ? `القيمة «${dup.value}» مستخدمة مسبقاً في سجل آخر — غيّرها` : `"${dup.value}" is already used by another record — change it`;
  for (const [re, ar, en] of RULES) if (re.test(msg)) return lang === "ar" ? ar : en;
  return msg || (lang === "ar" ? "حدث خطأ غير متوقع" : "Unexpected error");
}
