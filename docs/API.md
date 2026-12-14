# GDXora API — دليل الربط

- **العنوان الأساسي:** `https://<your-domain>/api/v1`
- **المواصفات الكاملة:** `GET /api/v1/openapi.json` (OpenAPI 3.1)
- **المصادقة:** يُنشئ مدير النظام المفتاح من «الإعدادات ← الربط والتكامل»، ويُرسل مع كل طلب هكذا:

```
Authorization: Bearer gdx_<prefix>_<secret>
```

كل مفتاح مرتبط **بشركة واحدة** وبصلاحيات (scopes) محددة، مثل `invoices:read` و `invoices:write` و `customers:read` و `customers:write` و `accounts:read` و `reports:read` و `projects:read` و `vendors:read` و `employees:read` و `attendance:read` و `attendance:write` (تُقبل أيضاً بالصيغة `attendance.write`).

## أمثلة

```bash
# إنشاء فاتورة مبسطة وإصدارها مباشرة (ترقيم + ICV/PIH + قيد + XML/QR)
curl -X POST https://erp.example.com/api/v1/invoices \
  -H "Authorization: Bearer $GDX_KEY" -H "Content-Type: application/json" \
  -d '{"invoice_kind":"simplified","issue":true,
       "lines":[{"description":"اشتراك شهري","quantity":1,"unit_price":500,"tax_code":"VAT15"}]}'

# الفواتير الصادرة في فترة
curl "https://erp.example.com/api/v1/invoices?status=issued&from=2026-01-01&to=2026-03-31" -H "Authorization: Bearer $GDX_KEY"

# ملف XML لفاتورة
curl https://erp.example.com/api/v1/invoices/<id>/xml -H "Authorization: Bearer $GDX_KEY"

# ميزان المراجعة
curl "https://erp.example.com/api/v1/reports/trial-balance?to=2026-12-31" -H "Authorization: Bearer $GDX_KEY"
```

### الحضور والانصراف (أجهزة البصمة والأنظمة الأخرى)

```bash
# بصمات من جهاز (idempotent: البصمة نفسها مرتين لا تتكرر). at بدون منطقة زمنية = توقيت الرياض
curl -X POST https://erp.example.com/api/v1/attendance/punches \
  -H "Authorization: Bearer $GDX_KEY" -H "Content-Type: application/json" \
  -d '{"punches":[{"employee_code":"EMP-00012","at":"2026-11-03T07:02:00+03:00","device":"gate-1"},
                  {"employee_code":"EMP-00012","date":"2026-11-03","time":"16:05"}]}'
# → {"data":{"inserted":2,"duplicates":0,"errors":[]}}   الأسطر الخاطئة تُذكر في errors ولا تمنع غيرها

# الأيام المحسوبة (الحالة، دقائق التأخير والانصراف المبكر والإضافي) — 62 يوماً كحد أقصى
curl "https://erp.example.com/api/v1/attendance?from=2026-11-01&to=2026-11-30" -H "Authorization: Bearer $GDX_KEY"
```

### البصمة من تطبيق الجوال (جلسة الموظف لا مفتاح API)

ترسل مع كل طلب `Authorization: Bearer <access token>` و `x-org-id`. المنصة `ios` أو `android` (يُرفض `web` إلا إذا فعّلت الشركة «السماح بالبصمة من المتصفح» للاختبار).

0. `GET /api/v1/mobile/attendance/device` → `{data: null}` (لا جهاز مربوط) أو `{data: {status: "active"|"pending", public_key, registered_at}}` — يقارن التطبيق `public_key` بمفتاحه ليعرف «مربوط بهذا الجهاز» من «مربوط بجهاز آخر» قبل البصمة.
1. `POST /api/v1/mobile/attendance/device` `{public_key, platform, label, attestation?}` — ربط الجهاز: مفتاح ECDSA P-256 عام (SPKI بصيغة base64) والمفتاح الخاص لا يغادر الجهاز. جهاز واحد لكل مستخدم.
   `attestation` اختياري: `{platform: "android", token}` (Play Integrity) أو `{platform: "ios", key_id, attestation}` (App Attest)، والـ nonce = `base64url(SHA-256(SPKI))`. يُهمل تماماً ما دام `ATTEST_MODE=off` (الافتراضي) — انظر `docs/MOBILE_APP.md`.
2. `POST /api/v1/mobile/attendance/challenge` → `{nonce, expires_at}` — صالح مرة واحدة لمدة 60 ثانية.
3. `POST /api/v1/mobile/attendance/punch` `{nonce, type: "in"|"out", lat, lng, accuracy, client_ts, mock?, signature}` — التوقيع ECDSA P-256 / SHA-256 (صيغة IEEE-P1363 كما في WebCrypto، base64) على النص `nonce|type|lat|lng|accuracy|client_ts`، وكل قيمة فيه هي `String()` للقيمة المرسلة في JSON نفسها (التطبيق يقرّب الإحداثيات إلى 7 منازل والدقة إلى منزلة واحدة قبل الإرسال والتوقيع، ويحوّل توقيع DER الأصلي إلى P1363 — `src/lib/punchClient.js`). وقت البصمة هو وقت الخادم.

### القراءة الذاتية للموظف (بوابة الموظف، RPC عبر Supabase)

- `my_attendance(p_from date, p_to date)` — أيام الموظف المسجّل نفسه فقط (62 يوماً كحد أقصى؛ لا شيء لمن ليس له بطاقة موظف مرتبطة بـ `employees.user_id`). الأعمدة: `work_date, day_type, status, code, holiday_name, leave_type, expected_minutes, first_in, last_out, worked_minutes, late_minutes, early_minutes, overtime_minutes, ot_approved_minutes, excused, punches` (`punches` مصفوفة JSON: `at, type, source, site, review_status`).
- `my_attendance_summary(p_month text 'YYYY-MM')` — صف واحد: `month, workdays, present_days, absent_days, excused_days, leave_days, late_days, late_minutes, early_minutes, worked_minutes, overtime_minutes, ot_approved_minutes`.
- قيم `status`: `present, late, early_leave, absent, excused, incomplete, on_leave, holiday, weekend, none` (اليوم الحالي أو القادم بلا بصمة).

رموز الأخطاء:

| الرمز | المعنى |
|---|---|
| 401 | المفتاح غير صالح أو ملغى أو منتهٍ |
| 403 | المفتاح لا يملك الصلاحية المطلوبة |
| 422 | الطلب يخالف قاعدة عمل، والسبب مذكور في `error` |

## Webhooks

اشترك من «الإعدادات ← الربط والتكامل ← Webhooks». الأحداث المتاحة: `invoice.issued` و `bill.posted` و `payment.received` و `payment.made` و `payroll.posted` و `organization.created`. يمكن أيضاً استخدام أنماط مثل `invoice.*` أو `*` للاشتراك في مجموعة أحداث.

```http
POST <your-url>
X-GDXora-Event: invoice.issued
X-GDXora-Delivery: 1234
X-GDXora-Signature: t=1790000000,v1=5f2c…
Content-Type: application/json

{"id":1234,"type":"invoice.issued","org_id":"…","entity":"invoice","entity_id":"…",
 "data":{"number":"INV-00042","total":1150,"customer_id":"…"},"created_at":"…"}
```

**التحقق من التوقيع (Node):**

```js
import crypto from "node:crypto";
const [t, v1] = sig.split(",").map((p) => p.split("=")[1]);
const expected = crypto.createHmac("sha256", SECRET).update(`${t}.${rawBody}`).digest("hex");
const valid = crypto.timingSafeEqual(Buffer.from(v1), Buffer.from(expected)) && Date.now() / 1000 - t < 300;
```

- الرد بأي رمز 2xx يؤكد الاستلام.
- إذا لم يصل رد 2xx، يعيد النظام المحاولة بعد دقيقة، ثم 5 دقائق، ثم 30 دقيقة، ثم ساعتين، ثم 12 ساعة، ويتوقف بعد 6 محاولات.
- قد يصل الحدث الواحد أكثر من مرة. استخدم `id` لتجاهل المكرر.
