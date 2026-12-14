# تطبيق الموظف للجوال — GDXora (Android / iOS)

التطبيق هو **نفس شيفرة بوابة الموظف** (`#/me/…`) مغلّفة بـ [Capacitor](https://capacitorjs.com)، ويضيف خدمة واحدة فقط:
**«تسجيل الحضور»** (`#/me/checkin`) — البصمة لا تكون إلا من التطبيق، بموقع الجهاز ومفتاح مربوط بالمستخدم. الويب يعرض كل
الخدمات الأخرى، وفيه «حضوري» للاطلاع فقط.

- معرّف التطبيق: `sa.gdxora.app` · الاسم: **GDXora**.
- ملفات الويب **مضمّنة داخل التطبيق** (لا يُحمَّل من رابط بعيد)؛ يتصل بـ Supabase مباشرة وبخادم الويب (`/api/v1/…`) للبصمة.
- لا مفاتيح سرية في التطبيق: فقط عنوان Supabase والمفتاح العام (anon / publishable) وعنوان الخادم.

---

## 1. التجربة المجانية (بلا حسابات متاجر مدفوعة)

الهدف الأول: تجربة التطبيق على أجهزة حقيقية **مجاناً**. إثبات المنصة (Play Integrity / App Attest) **مطفأ** (`ATTEST_MODE=off`)
ولا تحتاجه التجربة.

### أندرويد — تنزيل الـAPK من GitHub Actions
1. في المستودع: **Actions ← «Android APK (debug)»** — يعمل تلقائياً مع كل دفع إلى فرع `claude/mobile-app`، أو يدوياً بزر
   **Run workflow**. (المستودع عام، فدقائق Actions مجانية.)
2. افتح آخر تشغيل ناجح ← قسم **Artifacts** ← نزّل **`gdxora-debug-apk`** (ملف zip بداخله `app-debug.apk`).
3. انقل الملف إلى الهاتف وافتحه. سيطلب أندرويد السماح بـ **«تثبيت من مصادر غير معروفة»** (Install unknown apps) للتطبيق
   الذي فتحت منه الملف (المتصفح أو مدير الملفات) — فعّله ثم ثبّت.
4. عند أول «تسجيل حضور» يطلب التطبيق إذن الموقع: اختر **«أثناء استخدام التطبيق»** و**«الموقع الدقيق»**.

**على أي خادم يعمل الـAPK؟** على متغيرات المستودع (Settings ← Secrets and variables ← Actions ← **Variables**):
`VITE_PUBLIC_URL` و`VITE_SUPABASE_URL` و`VITE_SUPABASE_ANON_KEY` (قيم عامة فقط، لا Secrets). إن لم توجد يأخذ القيم العامة
من تطبيق الويب المنشور (`https://gd-xora.vercel.app`) — أي **بيانات الإنتاج نفسها**. لتجربة على مشروع اختبار، عرّف
المتغيرات الثلاثة. البصمة تحتاج أن يكون الخادم المنشور فيه 0046 وواجهة `/api/v1/mobile/attendance`؛ ومسار
`GET …/device` الأحدث اختياري (بدونه يعمل التطبيق، وتظهر رسالة «مربوط بجهاز آخر» عند البصمة بدل ظهورها مسبقاً).

**ملاحظة عن التحديثات:** النسخة موقّعة بمفتاح التصحيح (debug) الخاص بـ Actions، ويُحفظ في ذاكرة Actions ليُثبَّت كل إصدار
جديد فوق القديم. إن ظهر «لم يتم تثبيت التطبيق» (تعارض توقيع — مثلاً بعد انتهاء صلاحية الذاكرة المؤقتة) فاحذف التطبيق
وثبّت الجديد؛ **حذف التطبيق يحذف مفتاح الجهاز**، فيلزم أن تفك الإدارة ربط الجهاز القديم (القسم 5) قبل أول بصمة.

### قبل التجربة — في النظام (الويب)
- **الحضور ← البصمة من الجوال ← «مواقع الحضور»:** أضف موقع عمل (الإحداثيات ونصف القطر). إن لم يُسند لموظفين محددين فهو لموظفي فرعه (أو للجميع إن لم يحدد فرع).
- **بوابة الموظف مفعّلة** للشركة، وحساب الموظف **مُفعّل** (من بطاقة الموظف: «تفعيل حساب البوابة») ومرتبط ببطاقة موظف نشطة.
- **الحضور ← الدوام والورديات والعطل ← الإعدادات:** الموقع الوهمي «رفض» افتراضياً؛ واعتماد الأجهزة اختياري (إن فُعّل يظهر الجهاز «بانتظار الاعتماد» حتى
  يعتمده المسؤول).
- إن كانت الشركة تفرض التحقق بخطوتين فعلى الموظف إكماله عند الدخول.

### iOS مجاناً
- يلزم **Mac عليه Xcode** و**Apple ID مجاني** (بلا اشتراك المطوّرين). الخطوات في القسم 3-ب، مع اختيار
  **Personal Team** في التوقيع؛ وقد يلزم تغيير Bundle Identifier إلى معرّف فريد (مثل `sa.gdxora.app.test1`).
- على الآيفون: فعّل **Developer Mode** (الإعدادات ← الخصوصية والأمان)، وبعد التثبيت «ثق بالمطوّر» من
  الإعدادات ← عام ← إدارة الأجهزة والـVPN.
- **قيود النسخة المجانية:** تنتهي صلاحية التثبيت بعد **7 أيام** (أعد التشغيل من Xcode)، وعدد الأجهزة محدود،
  و**App Attest غير متاح** (لا يلزم للتجربة).
- **بلا Mac:** تنتظر تجربة iOS (لا يمكن بناؤه على ويندوز/لينكس).

---

## 2. البنية

| المسار | ما فيه |
|---|---|
| `capacitor.config.json` | المعرّف والاسم، `webDir: dist`، مسارا المشروعين `mobile/android` و`mobile/ios`، إعدادات `GdxPunch` |
| `src/lib/punchClient.js` | **تدفق البصمة كاملاً** (مشترك للمنصتين، مختبر): الربط، الموقع، التحدي، النص الموقّع، تحويل DER → P1363، الأخطاء بالعربية/الإنجليزية |
| `src/mobile/native.js` | يُحمَّل داخل التطبيق فقط: زر الرجوع في أندرويد، شريط الحالة، صنف `gdx-native` للمساحات الآمنة |
| `mobile/android/…/GdxPunchPlugin.java` | أدوات أندرويد: مفتاح في Android Keystore (StrongBox إن وجد)، التوقيع، الموقع + `isMock`، Play Integrity، فتح الإعدادات |
| `mobile/ios/App/App/GdxPunchPlugin.swift` | أدوات iOS: مفتاح في Secure Enclave، التوقيع، الموقع + `isSimulatedBySoftware`، App Attest، فتح الإعدادات |
| `api/v1/_attest.js` | تحقّق الخادم من إثبات المنصة (مطفأ افتراضياً) |
| `supabase/migrations/0049_device_attestation.sql` | عمودا نتيجة الإثبات على `attendance_devices` |
| `.github/workflows/android-apk.yml` | بناء APK التجربة |
| `scripts/mobile-build.mjs` | بناء الويب للتطبيق ثم `cap sync` (يرفض المفاتيح السرية) |
| `mobile/scripts/gen-assets.py` | يولّد الأيقونات وشاشة البداية من `public/icon-512.png` |

**التدفق** (`punchClient.punch({type})`): `GET /api/v1/mobile/attendance/device` — إن لم يوجد جهاز يُربط هذا الجهاز
(`POST …/device`)، وإن كان مربوطاً بمفتاح آخر تظهر: «هذا الحساب مربوط بجهاز آخر — اطلب من الإدارة فك الربط» ← موقع حديث
عالي الدقة (مهلة 20 ثانية) مع علامة الموقع الوهمي ← `POST …/challenge` ← توقيع `nonce|type|lat|lng|accuracy|client_ts`
← `POST …/punch`. العقد التفصيلي في `docs/API.md`.

---

## 3. البناء محلياً

### الإعدادات (عامة فقط)
أنشئ `.env.mobile` في جذر المستودع (**مستثنى من git**):
```
VITE_SUPABASE_URL=https://<project-ref>.supabase.co
VITE_SUPABASE_ANON_KEY=<anon / publishable key>
VITE_PUBLIC_URL=https://<your-domain>
```
`VITE_PUBLIC_URL` هو عنوان تطبيق الويب المنشور (يستخدمه التطبيق لـ `/api` ولروابط QR). يمكن تحديد خادم API مختلف بـ
`VITE_API_BASE`. السكربت يرفض مفتاح service-role / secret.

```bash
npm ci
npm run mobile:build              # الويب ← المشروعان (أو: npm run mobile:build -- android)
```

### 3-أ. أندرويد (Android Studio — مجاني)
1. ثبّت Android Studio (يأتي بـ JDK وAndroid SDK).
2. `npm run mobile:build -- android` ثم `npm run cap:android` (يفتح المشروع).
3. تشغيل على هاتف موصول (تصحيح USB مفعّل) بزر ▶، أو من الطرفية: `npm run android:apk` ← الناتج
   `mobile/android/app/build/outputs/apk/debug/app-debug.apk`.

### 3-ب. iOS (Xcode على Mac)
1. ثبّت Xcode من App Store.
2. `npm run mobile:build -- ios` ثم `npm run cap:ios` (يفتح `mobile/ios/App/App.xcodeproj`؛ الحزم عبر Swift Package Manager).
3. هدف **App** ← **Signing & Capabilities** ← اختر الفريق (Personal Team مجاناً، أو فريق الشركة المدفوع).
4. اختر الآيفون الموصول ثم ▶.

### الأيقونة وشاشة البداية
مؤقتة ومولّدة من شعار GDXora: `npm run mobile:assets` بعد تغيير `public/icon-512.png`.

---

## 4. الصلاحيات والخصوصية
- **الموقع «أثناء الاستخدام» فقط** ويُقرأ مرة واحدة عند الضغط على زر البصمة — لا تتبّع في الخلفية. نص سبب الطلب بالعربية
  والإنجليزية في `Info.plist` (iOS)، وفي صفحة «تسجيل الحضور» نفسها (أندرويد يعرض نافذة النظام).
- **الموقع الدقيق مطلوب:** إن منح الموظف «الموقع التقريبي» فقط أو رفض الإذن تظهر رسالة واضحة وزر **«فتح الإعدادات»**.
- خدمات الموقع مغلقة / انتهاء المهلة / ضعف الدقة / خارج الموقع: رسائل عربية/إنجليزية مفهومة.
- **لا نسخ احتياطي** لبيانات التطبيق (`allowBackup=false` وقواعد استخراج البيانات): المفتاح لا ينتقل لهاتف جديد.
- **حذف التطبيق أو إعادة ضبط الهاتف يحذف المفتاح** — يلزم فك الربط من الإدارة.

---

## 5. فك ربط جهاز (للمسؤول)
**الحضور ← البصمة من الجوال ← «أجهزة الموظفين»** (صلاحية `attendance.devices`):
- **«فك الربط»** مع ذكر السبب (يُحفظ في سجل التدقيق). بعدها يربط الموظف هاتفه الجديد تلقائياً عند أول «تسجيل حضور».
- إن كان «اعتماد الأجهزة» مفعّلاً يظهر الجهاز الجديد **«بانتظار الاعتماد»** ← **«اعتماد»** أو **«رفض»**.
- عمود الحالة يعرض نتيجة إثبات المنصة عند تفعيلها (تطبيق موثّق / فشل التحقق / بلا توثيق).

---

## 6. إثبات المنصة (Play Integrity / App Attest) — مطفأ افتراضياً
يؤكد أن الطلب من **تطبيقنا الأصلي غير المعدّل** على جهاز سليم، لا من سكربت يدّعي `platform: android`.

**في التطبيق:** `capacitor.config.json` ← `plugins.GdxPunch.attestation` (`false` افتراضياً) و`cloudProjectNumber`
(رقم مشروع Google Cloud). عند التفعيل يرسل التطبيق مع الربط حقل `attestation`؛ الـnonce = `base64url(SHA-256(المفتاح العام))`.

**في الخادم** (متغيرات بيئة Vercel — لا في المستودع):

| المتغير | المعنى |
|---|---|
| `ATTEST_MODE` | `off` (افتراضي: يُهمل الحقل، السلوك كما كان) · `log` (يتحقق ويسجّل النتيجة على الجهاز ولا يرفض) · `enforce` (يرفض الربط بلا إثبات صحيح؛ ويرفض الكل إن لم يُضبط التحقق) |
| `ATTEST_ANDROID_PACKAGE` | `sa.gdxora.app` افتراضياً |
| `PLAY_INTEGRITY_SERVICE_ACCOUNT` | JSON مفتاح حساب خدمة Google Cloud مخوّل باستدعاء Play Integrity API (**سرّي**) |
| `ATTEST_IOS_APP_ID` | `<Team ID>.sa.gdxora.app` |
| `APPLE_APP_ATTEST_ROOT_CA` | شهادة Apple «App Attestation Root CA» بصيغة PEM (عامة، من صفحة Apple PKI) |
| `ATTEST_IOS_ALLOW_DEVELOPMENT` | `1` لقبول إثباتات بيئة التطوير (بناء Xcode) |

**الإعداد عند النشر في المتاجر:**
- **Play Integrity:** Play Console ← التطبيق ← Release ← App integrity ← ربط مشروع Google Cloud وتفعيل Play Integrity API؛
  إنشاء حساب خدمة ومفتاح JSON ← `PLAY_INTEGRITY_SERVICE_ACCOUNT`؛ رقم المشروع ← `cloudProjectNumber`؛ ثم
  `attestation: true` وإعادة البناء. الحكم المطلوب: `PLAY_RECOGNIZED` + `MEETS_DEVICE_INTEGRITY` (النسخ المثبتة من
  خارج المتجر — مثل APK التجربة — لن تمر، لذلك يبقى `off` أثناء التجربة).
- **App Attest:** يحتاج اشتراك Apple Developer المدفوع: في Xcode ← Signing & Capabilities ← **+ App Attest**
  (`production` للمتجر)، ثم `attestation: true`.
- **التدرّج:** `log` أسبوعاً أو أسبوعين ومراقبة عمود الإثبات في «أجهزة الموظفين»، ثم `enforce`. الأجهزة المربوطة قبل
  التفعيل تبقى كما هي (الإثبات يُفحص عند الربط فقط).

---

## 7. النشر في المتاجر (لاحقاً — حسابات مدفوعة)

| الحساب | التكلفة | ملاحظات |
|---|---|---|
| Google Play Console | **25 دولاراً مرة واحدة** | حساب منظمة يتطلب رقم D-U-N-S (مجاني) والتحقق من الهوية؛ الحسابات الشخصية الجديدة تتطلب اختباراً مغلقاً قبل النشر العام |
| Apple Developer Program | **99 دولاراً سنوياً** | للمنظمة: رقم D-U-N-S؛ يلزم لـ TestFlight والمتجر وApp Attest |
| Google Cloud (Play Integrity) | مجاني ضمن الحد اليومي القياسي | للتحقق من الإثبات فقط |

### أندرويد (Google Play)
1. **مفتاح الرفع (keystore)** — مرة واحدة، **يحفظه المالك خارج المستودع** مع نسخة احتياطية آمنة:
   `keytool -genkeypair -v -keystore gdxora-upload.jks -keyalg RSA -keysize 4096 -validity 10000 -alias upload`
2. أنشئ `mobile/android/keystore.properties` (مستثنى من git):
   ```
   storeFile=/المسار/الكامل/gdxora-upload.jks
   storePassword=…
   keyAlias=upload
   keyPassword=…
   ```
3. ارفع `versionCode`/`versionName` في `mobile/android/app/build.gradle`، ثم `npm run mobile:build -- android` و
   في Android Studio: **Build ← Generate Signed App Bundle** (أو `./gradlew bundleRelease`) ← ملف `.aab`.
4. Play Console: إنشاء التطبيق، **Play App Signing** (Google تحفظ مفتاح التوقيع النهائي)، سياسة الخصوصية، نموذج
   **Data safety** (الموقع الدقيق عند البصمة فقط، غير مشارك، لغرض وظيفي)، تبرير إذن الموقع، ثم مسار اختبار داخلي ← إنتاج.

### iOS (App Store)
1. App Store Connect: إنشاء التطبيق بالمعرّف `sa.gdxora.app`.
2. Xcode: الفريق المدفوع، رفع رقم الإصدار، **Product ← Archive ← Distribute App** ← TestFlight ثم المراجعة.
3. «App Privacy»: الموقع الدقيق، مرتبط بالهوية، لغرض وظيفة التطبيق، بلا تتبّع.

---

## 8. ما تم التحقق منه وما لم يُتحقق منه بعد
- **مختبر آلياً:** تدفق البصمة كاملاً بجسر وهمي يوقّع بصيغة DER ويُتحقق منه بمدقق الخادم الحقيقي، النص الموقّع حرفياً،
  تحويل DER ← P1363، SHA-256، الأخطاء، زر الرجوع، عنوان API؛ تحقق الخادم من Play Integrity (بخادم Google وهمي) ومن
  App Attest (بسلسلة شهادات مولّدة بـ openssl)؛ أوضاع `off/log/enforce`؛ ترحيل 0049 واختباره.
- **لم يُختبر على جهاز حقيقي بعد:** الشيفرة الأصلية (Java/Swift) — تُبنى في GitHub Actions (أندرويد) وفي Xcode (iOS).
  أول تجربة على هاتف هي التحقق الفعلي من المفتاح والموقع وكشف الموقع الوهمي.
