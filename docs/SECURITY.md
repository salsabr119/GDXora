# GDXora — أمان الدخول · Sign-in security

يغطي هذا الملف التحقق بخطوتين، والتسجيل بدعوة فقط، وقواعد كلمة المرور، وإعدادات Supabase Auth التي تُضبط يدوياً للإنتاج.
المرجع في الكود: `supabase/migrations/0032_auth_hardening.sql` و`0034_small_fixes.sql` (رموز الاسترداد) و`src/screens/security.jsx` و`src/lib/password.js` و`src/lib/recoveryCodes.js` و`api/mfa-recover.js`.

## 1. التحقق بخطوتين (TOTP) · Two-step verification

- **للمستخدم:** «الإعدادات ← حسابي والأمان» (`/account`). من هناك يفعّل تطبيق مصادقة (Google/Microsoft Authenticator، 1Password…) بمسح رمز QR أو إدخال المفتاح، ثم يؤكد برمز من 6 أرقام. يستطيع أيضاً إضافة جهاز ثانٍ أو إزالة جهاز. حقل الرمز يقبل الأرقام العربية (١٢٣) والإنجليزية.
- **عند الدخول:** إذا كان للمستخدم تطبيق مصادقة مفعّل، يُطلب الرمز بعد كلمة المرور وقبل فتح النظام (الجلسة تصبح `aal2`).
- يستخدم Supabase Auth MFA: `mfa.enroll / challengeAndVerify / listFactors / unenroll / getAuthenticatorAssuranceLevel`.

### إلزام الشركة · Company policy «إلزام التحقق بخطوتين»

في «الإعدادات ← بيانات الشركة» (صلاحية `settings.manage`) خياران:

| الخيار | يشمل |
|---|---|
| مالك الشركة (`mfa_owner`) | العضو `is_owner` |
| كل من يملك صلاحيات مالية (`mfa_finance`) | كل عضو نشط يحمل دوره صلاحية مالية واحدة على الأقل، **والمالك** (يملك كل الصلاحيات ضمناً) |

**الصلاحيات المالية** (`financial_permissions()`): كل صلاحيات وحدات `accounting` و`finance` و`payroll` (بما فيها العرض، وأي صلاحية تُضاف لاحقاً لهذه الوحدات)، إضافة إلى `hr.salaries` (الرواتب والآيبان)، و`sales.issue` (إصدار الفواتير يرحّل للدفاتر)، و`budget.approve`، و`integrations.manage` (مفتاح API يقرأ كل الوحدات).
مثال بالأدوار الافتراضية: يشمل الإلزام المالكَ، ومدير النظام، والمحاسب، والمدير المالي، ومسؤول المبيعات (`sales.issue`)، والموارد البشرية (`hr.salaries` و`payroll.*`)، و«اطلاع فقط» (يحمل `accounting.view`). لا يشمل مدير المشروع.

**التطبيق في قاعدة البيانات، لا في الواجهة فقط:**
- `auth_aal_ok()` يقرأ `aal` من الـ JWT (`request.jwt.claims` أو `request.jwt.claim.aal`، بنفس طريقة `request_role()` في 0009).
- `current_org_id()` لا يُرجع الشركة لعضو يشمله الإلزام وجلسته `aal1` ← `has_perm()` و`require_perm()` وكل سياسات RLS المرتبطة بالشركة ترفض؛ `require_perm()` يرجع الخطأ `two-factor authentication required`.
- يبقى ظاهراً له فقط اسم الشركة في القائمة وعضويته، لكي توجهه الواجهة لإدخال الرمز أو تفعيل التطبيق (`my_mfa_requirements()`).
- سياق الخدمة (`service_role` + `x-org-id` لمفاتيح API في `/api/v1`) لا يتأثر.
- دوال Vercel التي تستخدم توكن المستخدم (`requireMember` في `api/_lib.js`: الدعوات وZATCA) تتحقق من نفس السياسة عبر `mfa_required_for()`.
- تغيير الإعداد (`set_org_mfa_policy`) يتطلب `settings.manage` **وجلسة `aal2`**: من يفعّل الإلزام يكون قد فعّل التحقق لنفسه أولاً، وجلسة مسروقة بكلمة المرور فقط لا تستطيع إيقافه. كل تغيير يُسجَّل في سجل التدقيق.

### رموز الاسترداد الاحتياطية · Recovery codes (0034)

- **الإنشاء:** بعد تفعيل **أول** تطبيق مصادقة (أو إن لم تبقَ رموز) يُنشئ النظام 10 رموز بالشكل `XXXX-XXXX` (8 خانات من base32 بلا أحرف ملتبسة: لا `0 O 1 I`؛ 40 بت عشوائية من `extensions.gen_random_bytes`). تُعرض **مرة واحدة** مع نسخ وتنزيل ملف `.txt` وتحذير واضح. إضافة جهاز ثانٍ لا تغيّر الرموز.
- **«إنشاء رموز احتياطية جديدة»** في `/account`: يُبطل المجموعة السابقة كلها، ويتطلب جلسة `aal2` (`regenerate_mfa_recovery_codes()` ترفض `aal1`) — كلمة مرور مسروقة وحدها لا تنشئ رموزاً. الصفحة تعرض عدد الرموز المتبقية وتنبّه عند 2 أو أقل.
- **التخزين:** الجدول `mfa_recovery_codes (user_id, code_hash, used_at, created_at)` يحفظ **تجزئة bcrypt فقط** (`extensions.crypt` + `gen_salt('bf', 10)`، ملح لكل رمز). RLS مفعّل بلا سياسات والصلاحيات مسحوبة من `anon`/`authenticated`: لا يقرأ العميل الجدول إطلاقاً، ويعرف عدد رموزه غير المستخدمة فقط عبر `my_mfa_recovery_status()`.
- **الاستخدام:** في شاشة الرمز بعد كلمة المرور ← «فقدت جهازي — استخدام رمز احتياطي». يرسل الرمز إلى `POST /api/mfa-recover` بتوكن الجلسة (`aal1` يكفي؛ يُتحقق منه عبر `auth.getUser`). الدالة:
  1. ترفض الصيغة الخاطئة، وترفض إن لم يكن للحساب تطبيق مصادقة مفعّل.
  2. `mfa_recovery_consume(user, code)` (لـ `service_role` فقط): قفل لكل مستخدم، **حد 5 محاولات خاطئة في الساعة لكل مستخدم** (الجدول `mfa_recovery_attempts`)، يقارن مع التجزئات غير المستخدمة ويعلّم الرمز مستخدماً ذرّياً (مرة واحدة).
  3. تحذف كل عوامل MFA للمستخدم بـ `auth.admin.mfa.deleteFactor({ id, userId })` — Supabase ينهي بذلك كل جلساته. إن فشل الحذف يُعاد الرمز صالحاً (`mfa_recovery_finish(..., false)`).
  4. تسجّل `security.mfa_recovered` في سجل التدقيق لكل شركة هو عضو فيها (وإنشاء الرموز `security.mfa_recovery_codes`).
  ثم يسجّل المستخدم الدخول من جديد ويفعّل التطبيق على جهازه الجديد (إن كانت شركته تُلزم بالتحقق تنقله الواجهة لشاشة التفعيل مباشرة) ويحصل على رموز جديدة.
- إدخال الرمز يقبل الأحرف الصغيرة والمسافات وغياب الشرطة والأرقام العربية (`src/lib/recoveryCodes.js` و`mfa_recovery_normalise()`).

### فقدان الجوال بلا رموز · Operator reset

الوقاية: احفظ الرموز الاحتياطية وأضف جهازين. إن فُقدت الرموز أيضاً، فالعلاج لمشغّل المنصة فقط، بعد التحقق من هوية صاحب الحساب خارج النظام:
- لوحة Supabase ← Authentication ← Users ← المستخدم ← حذف عامل MFA؛ أو بالـ API الإداري: `auth.admin.mfa.listFactors({ userId })` ثم `auth.admin.mfa.deleteFactor({ id, userId })`؛ أو
- إيقاف إلزام الشركة مؤقتاً من محرر SQL: `update org_mfa_policy set mfa_owner = false, mfa_finance = false where org_id = '…';`
- لإبطال رموز مستخدم (مثلاً إن سُرّبت): `delete from mfa_recovery_codes where user_id = '…';` من محرر SQL.

## 2. التسجيل بدعوة فقط · Invite-only sign-up

- المفتاح على مستوى المنصة: الجدول `platform_settings` (صف واحد)، العمود `signup_open`. **الافتراضي `false`** = بدعوة فقط. لا يقرؤه ولا يكتبه العملاء (RLS بلا سياسات، والصلاحيات مسحوبة من `anon` و`authenticated`)؛ يقرأ الجميع قيمته فقط عبر `platform_signup_open()`.
- **التغيير** (مشغّل المنصة، محرر SQL في لوحة Supabase أو بمفتاح الخدمة):
  ```sql
  update platform_settings set signup_open = true,  updated_at = now();   -- فتح التسجيل العام
  update platform_settings set signup_open = false, updated_at = now();   -- بدعوة فقط
  ```
- عند الإغلاق: تختفي «حساب جديد» من صفحة الدخول، و`create_organization()` يرفض إنشاء شركة لمستخدم غير مدعو (`sign-up is by invitation only`) فلا يمكن الالتفاف عبر الـ API.
- **المدعو** = عضو في أي شركة (أُضيف عبر «إضافة / دعوة مستخدم» أو `add_member`)، أو مستخدم دعاه مشغّل المنصة (`auth.users.invited_at` غير فارغ).
- **فتح حساب لعميل جديد:** لوحة Supabase ← Authentication ← Users ← Invite user ببريده ← يختار كلمة المرور من الرسالة ← ينشئ شركته من شاشة «لنجهّز شركتك».

## 3. كلمة المرور · Passwords

الواجهة (التسجيل، كلمة مرور جديدة بعد رابط الاستعادة، تغيير كلمة المرور في «حسابي والأمان») تشترط: **10 أحرف على الأقل، فيها حرف إنجليزي ورقم**، وتعرض المشاكل في المربع الأحمر دون تعطيل زر الإرسال. الأرقام العربية تُحوّل إلى إنجليزية قبل الحفظ.
هذه الشروط إرشادية؛ **الحكم النهائي لإعدادات Supabase Auth** أدناه.

## 4. إعدادات يجب ضبطها يدوياً في لوحة Supabase للإنتاج · Manual production settings

`supabase/config.toml` يُستخدم محلياً فقط (`supabase start`) ولا يُطبَّق على الإنتاج؛ ربط GitHub يطبّق ملفات `migrations` فقط.

| المكان في اللوحة | الإعداد |
|---|---|
| Authentication ← Sign In / Providers ← Email | **Confirm email: ON**. **Minimum password length: 10**. **Password requirements: Letters and digits**. **Secure password change**: يُنصح بتفعيله |
| Authentication ← Sign In / Providers ← Email | **Prevent use of leaked passwords: ON** (يتطلب باقة Pro) |
| Authentication ← Sign In / Providers | **Allow new users to sign up**: أوقفه ما دامت المنصة بدعوة فقط (الدعوات من `/api/invite` ومن اللوحة تبقى تعمل) — طبقة ثانية فوق `signup_open` تمنع إنشاء حسابات فارغة؛ عند فتح التسجيل فعّل الاثنين |
| Authentication ← Multi-Factor | **TOTP (App Authenticator): Enabled** (مفعّل افتراضياً ومجاني) |
| Authentication ← Attack Protection | **CAPTCHA (hCaptcha / Turnstile)**: ⚠️ لا تفعّله قبل إضافة عنصر CAPTCHA للواجهة (`captchaToken` في الدخول والتسجيل والاستعادة) وإلا توقف الدخول |
| Authentication ← Rate Limits | راجع حدود الدخول/التسجيل والتحقق من الرموز وإرسال البريد؛ مع SMTP خاص (Authentication ← Emails ← SMTP) لإرسال الدعوات وروابط الاستعادة بحجم حقيقي |
| Authentication ← URL Configuration | Site URL وRedirect URLs = عنوان التطبيق المنشور |

## 5. الإشعارات بالبريد · Outbound e-mail (0039)

التفاصيل في `docs/NOTIFICATIONS.md`. باختصار: سجل الرسائل وإعداداتها يقرؤها حاملو `settings.manage` في الشركة فقط؛ التوليد والإرسال لـ `service_role` عبر `/api/cron/notifications` المحمي بـ `CRON_SECRET`؛ عناوين البريد واسم المرسل يُتحقق منها ضد حقن الترويسات، والقوالب تهرّب أسماء العملاء والشركة في HTML؛ السجلات أعداد فقط؛ رسائل العملاء فيها نص إيقاف وترويسة `List-Unsubscribe`. مفتاح `RESEND_API_KEY` سرّي في متغيرات Vercel فقط — بدونه لا يُرسل شيء (الرسائل «لم تُرسل»).
