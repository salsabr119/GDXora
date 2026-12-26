// Map database errors to messages a non-technical user understands.
import { matchErrorText } from "./lib/purchasing.js";

const RULES = [
  // branches (0037_branches.sql) — before the generic "cannot be deleted" / "iban" rules below
  [/default branch cannot be deleted/i, "لا يُحذف الفرع الافتراضي — اجعل فرعاً آخر افتراضياً أولاً", "The default branch cannot be deleted — make another branch the default first"],
  [/branch_default_active/i, "لا يُوقف الفرع الافتراضي — اجعل فرعاً آخر افتراضياً أولاً", "The default branch cannot be deactivated — make another branch the default first"],
  [/on table "branches" violates foreign key/i, "الفرع عليه مستندات أو قيود — أوقفه بدلاً من حذفه", "The branch has documents or entries — deactivate it instead of deleting it"],
  [/branch is inactive|branch not found or inactive/i, "الفرع موقوف أو غير موجود — اختر فرعاً نشطاً", "The branch is inactive or missing — choose an active branch"],
  [/branch_doc_prefix_format/i, "بادئة الترقيم حرف إنجليزي كبير ثم حتى 7 حروف كبيرة أو أرقام (مثال: RYD)", "The numbering prefix is a capital letter followed by up to 7 capitals or digits (e.g. RYD)"],
  [/branch_iban_format/i, "رقم الآيبان غير صحيح — SA متبوعاً بـ 22 رقماً", "Invalid IBAN — SA followed by 22 digits"],
  // branch-restricted users (0043_branch_scope.sql)
  [/branch access denied/i, "هذا السجل يتبع فرعاً خارج الفروع المسموحة لك — لا يمكنك إنشاؤه أو تعديله فيه", "This record belongs to a branch outside your allowed branches — you cannot create or change it there"],
  [/only a user with access to every branch can change branch access/i, "تغيير الفروع المسموحة يتطلب مستخدماً له الوصول إلى كل الفروع", "Only a user with access to every branch can change allowed branches"],
  [/default branch must be one of the allowed branches/i, "الفرع الافتراضي يجب أن يكون أحد الفروع المسموحة للمستخدم", "The default branch must be one of the user's allowed branches"],
  [/owner always has access to every branch/i, "المالك يرى كل الفروع دائماً ولا يُقيَّد", "The owner always has access to every branch"],
  [/limited to this branch only/i, "مستخدم مقيّد بهذا الفرع وحده — غيّر فروعه المسموحة أولاً", "A user is limited to this branch only — change their allowed branches first"],
  [/allowed branches must be branches of this company/i, "الفروع المسموحة يجب أن تكون من فروع الشركة", "Allowed branches must be branches of this company"],
  // approval workflow (0028_approvals.sql) — before the generic rules below
  [/needs approval before it can be invoiced/i, "المستخلص يحتاج اعتماد المالية قبل إنشاء الفاتورة — ارفعه للاعتماد", "The billing needs finance approval before it can be invoiced — submit it for approval"],
  [/every department must approve/i, "يجب أن يعتمد كل مدير قسم أسطر موظفيه قبل اعتماد المسيّر", "Every department manager must approve the run first"],
  [/under approval — withdraw/i, "المستند مرفوع للاعتماد ولا يُعدّل — اسحب طلب الاعتماد أولاً إن أردت التعديل", "The document is under approval — withdraw the request to change it"],
  [/cannot approve your own request/i, "لا يمكنك اعتماد طلب رفعته بنفسك — يعتمده معتمد آخر، أو اسحب الطلب لتعديله", "You cannot approve a request you submitted — another approver must decide it, or withdraw it"],
  [/rejection needs a reason/i, "اكتب سبب الرفض", "Give the reason for the rejection"],
  [/not the approver of this step/i, "لست المعتمد لهذه المرحلة", "You are not the approver of this step"],
  [/already submitted for approval/i, "المستند مرفوع للاعتماد مسبقاً", "Already submitted for approval"],
  [/approval workflow is off/i, "مسار الاعتماد غير مفعّل لهذا النوع — فعّله من بيانات الشركة", "The approval workflow is off for this document type — turn it on in Company settings"],
  [/no longer pending|earlier approval step/i, "تغيّرت حالة الطلب — حدّث الصفحة", "The request changed — reload the page"],
  [/already carried out/i, "نُفّذ المستند بالفعل ولا يمكن سحب اعتماده", "The document was already carried out — the approval cannot be withdrawn"],
  [/cannot coerce the result to a single json object|JSON object requested, multiple \(or no\) rows returned/i, "السجل غير موجود أو يتبع شركة أخرى — تم نقلك إلى الرئيسية، وإن كان يتبع شركة أخرى فاخترها من القائمة أعلاه", "Record not found or it belongs to another company — you were taken to the dashboard; if it belongs to another company, pick it from the list above"],
  [/dynamically imported module|Importing a module script failed|Failed to load module script/i, "تم تحديث النظام إلى نسخة جديدة — حدّث الصفحة ثم أعد المحاولة", "GDXora was updated — reload the page and try again"],
  // notifications (0039_notifications.sql)
  [/reminder for this invoice was already sent today/i, "أُرسل تذكير لهذه الفاتورة اليوم — يمكن إرسال تذكير واحد يومياً", "A reminder for this invoice was already sent today — one a day"],
  [/customer has opted out of reminders/i, "العميل أوقف التذكيرات — ألغِ «إيقاف التذكيرات» من بطاقته إن وافق", "The customer has opted out of reminders"],
  [/customer has no e-mail address/i, "لا يوجد بريد إلكتروني للعميل — أضفه من شاشة العملاء", "The customer has no e-mail address — add it in Customers"],
  [/invoice has no open balance/i, "لا يوجد رصيد مستحق على الفاتورة", "This invoice has no open balance"],
  [/only an issued invoice can be reminded/i, "التذكير للفواتير المُصدرة فقط", "Only an issued invoice can be reminded"],
  [/your account has no usable e-mail address/i, "لا يوجد بريد صالح لحسابك", "Your account has no usable e-mail address"],
  [/too many test messages/i, "رسائل تجريبية كثيرة — حاول بعد ساعة", "Too many test messages — try again in an hour"],
  [/only a failed or skipped message can be sent again/i, "تُعاد الرسائل الفاشلة أو غير المرسلة فقط", "Only a failed or skipped message can be sent again"],
  [/invalid e-mail address/i, "أحد عناوين البريد غير صحيح — راجع المستلمين وبريد الرد", "One of the e-mail addresses is invalid — check the recipients and reply-to"],
  [/invalid sender name/i, "اسم المرسل غير صالح", "Invalid sender name"],
  // payroll cost allocation (0033_payroll_cost_allocation.sql)
  [/cost allocations of an employee cannot exceed 100/i, "مجموع نسب توزيع الموظف على المشاريع يتجاوز 100% في تاريخ ما — قلّل النسب أو أنهِ التوزيع السابق", "The employee's project shares exceed 100% on some date — reduce them or end the earlier split"],
  [/cost allocation overlaps another allocation/i, "يوجد توزيع آخر على نفس المشروع في فترة متداخلة — اجعل نهاية الأول قبل بداية الثاني", "Another split on the same project overlaps this period"],
  [/cost allocation project must be an active project/i, "اختر مشروعاً نشطاً من مشاريع الشركة", "Choose an active project of this company"],
  [/cannot be redistributed: the period is closed/i, "الفترة المالية لهذا المسيّر مقفلة — لا يمكن إعادة توزيع تكلفته", "The run's fiscal period is closed — its cost cannot be redistributed"],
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
  [/two-factor authentication required/i, "شركتك تُلزم بالتحقق بخطوتين — أدخل رمز تطبيق المصادقة أو فعّله من «حسابي والأمان»", "Your company requires two-step verification — enter your authenticator code or turn it on in My account & security"],
  [/enable two-factor authentication on your own account first|aal2 session required|AAL2 (session )?(is )?required/i, "فعّل التحقق بخطوتين لحسابك وادخل به أولاً", "Turn on two-step verification for your account and sign in with it first"],
  // two-factor recovery codes (0034, api/mfa-recover.js)
  [/too many wrong recovery codes/i, "أدخلت رموزاً احتياطية خاطئة عدة مرات — انتظر ساعة ثم حاول مرة أخرى", "Too many wrong recovery codes — wait an hour and try again"],
  [/invalid or already used recovery code/i, "الرمز الاحتياطي غير صحيح أو سبق استخدامه", "The recovery code is wrong or was already used"],
  [/enter a recovery code like/i, "أدخل الرمز الاحتياطي بالشكل ABCD-2345", "Enter a recovery code like ABCD-2345"],
  [/two-step verification is not on for this account/i, "التحقق بخطوتين غير مفعّل لهذا الحساب — سجّل الدخول بكلمة المرور فقط", "Two-step verification is not on for this account — sign in with your password"],
  [/could not remove the authenticator/i, "تعذّرت إزالة تطبيق المصادقة ولم يُستهلك الرمز — حاول مرة أخرى", "Could not remove the authenticator; the code was not used — try again"],
  [/invalid totp code|invalid mfa code|mfa_verification_failed/i, "رمز التحقق غير صحيح أو انتهت صلاحيته — أدخل الرمز الحالي من التطبيق", "The code is wrong or expired — enter the current code from the app"],
  [/invitation only/i, "التسجيل بدعوة فقط — اطلب من مسؤول شركتك إضافتك", "Sign-up is by invitation only — ask your company administrator to add you"],
  [/signups not allowed|signup is disabled/i, "التسجيل بدعوة فقط — اطلب من مسؤول شركتك إضافتك", "Sign-up is by invitation only — ask your company administrator to add you"],
  [/pwned|known to be weak|leaked/i, "كلمة المرور هذه ظهرت في تسريبات معروفة — اختر كلمة مرور أخرى", "This password appears in known data leaks — choose another"],
  [/password should (be at least|contain)|weak password/i, "كلمة المرور ضعيفة — 10 أحرف على الأقل تتضمن حروفاً إنجليزية وأرقاماً", "Weak password — at least 10 characters with letters and digits"],
  [/new password should be different/i, "كلمة المرور الجديدة يجب أن تختلف عن الحالية", "The new password must differ from the current one"],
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
  const match = matchErrorText(msg, lang);            // three-way match refusals (0044) name the order lines
  if (match) return match;
  for (const [re, ar, en] of RULES) if (re.test(msg)) return lang === "ar" ? ar : en;
  return msg || (lang === "ar" ? "حدث خطأ غير متوقع" : "Unexpected error");
}
