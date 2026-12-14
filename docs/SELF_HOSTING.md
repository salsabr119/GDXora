# GDXora — الاستضافة الذاتية · Self-hosting

نفس الحزمة (image) تعمل في ثلاث بيئات دون تعديل في الكود:

| البيئة | قاعدة البيانات | Auth / REST | التطبيق |
|---|---|---|---|
| Vercel + Supabase (الحالي) | Supabase | Supabase | Vercel (نفس ملفات `api/`) |
| خادم العميل (on-premise) | `db` في docker compose | `auth` (GoTrue) و `rest` (PostgREST) | `app` (هذا الـ image) |
| سحابة مُدارة في منطقة سعودية | Cloud SQL for PostgreSQL | GoTrue و PostgREST على Cloud Run | `app` على Cloud Run |

القواعد التجارية تبقى في Postgres (الدوال والمحفّزات وRLS)، والمتصفح يستخدم supabase-js كما هو. لذلك لا يتغير شيء في الواجهة أو في القواعد بين البيئات.

## 1. البنية · Architecture

```
                         ┌──────────────── one public origin (https://erp.example.sa) ────────────────┐
 Browser (supabase-js) ──►  proxy (Caddy 2.11.9, TLS)                                                  │
                         │    /rest/v1/*  ──► rest  (postgrest/postgrest:v16.8) ──┐                    │
                         │    /auth/v1/*  ──► auth  (supabase/gotrue:v2.199.0)  ──┤                    │
                         │    /*          ──► app   (gdxora: node server/index.js)│                    │
                         └────────────────────────────────┬────────────────────────┼────────────────────┘
                                                          │ SUPABASE_URL=          │
                                                          │ http://proxy:8000      ▼
 app: dist/ (SPA) + /api/** (api/*.js handlers)           └──────────────► db (postgres:17.12-alpine3.24)
      + in-process cron (vercel.json "crons")                              roles: anon · authenticated ·
                                                                           service_role · authenticator ·
 one-shot jobs (image gdxora-migrate, psql):                               supabase_auth_admin
   db-init  → scripts/migrate.sh bootstrap   (roles, schema auth, extensions, default grants)
   migrate  → scripts/migrate.sh up          (waits for GoTrue's schema, applies supabase/migrations)
```

- **JWT واحد:** GoTrue يوقّع جلسات المستخدمين بـ `JWT_SECRET`، وPostgREST يتحقق بنفس السر ويحوّل الطلب إلى الدور (`anon` / `authenticated` / `service_role`) فتعمل RLS كما في Supabase. مفتاحا `ANON_KEY` و `SERVICE_ROLE_KEY` هما JWT موقّعان بنفس السر (`scripts/gen-keys.mjs`).
- **أصل واحد (origin):** المتصفح لا يحتاج عنواناً لـ Supabase. `server/index.js` يحقن في `index.html` مفتاح anon فقط (`window.__GDX_CONFIG__`)، وsupabase-js يستخدم نفس الأصل. لذلك نفس الـ build يصلح لكل عميل. على Vercel لا يوجد حقن، فتبقى `VITE_*` كما هي.
- **`server/index.js`:** خادم Node بسيط (`node:http`، بلا Express). يخدم `dist/` (الملفات ذات البصمة في `/assets/*` تُخزَّن سنة `immutable`، و`index.html` بـ `no-cache`، والمسارات بلا امتداد ترجع للـ SPA). ويوجّه `/api/**` إلى ملفات `api/` بنفس قواعد Vercel: `[...path]` يلتقط مقطعاً أو أكثر، والملفات التي تبدأ بـ `_` ليست مسارات، و`req.query` و`req.body` بنفس سلوك Vercel، ومهلة لكل مسار من `functions.maxDuration` في `vercel.json` (الافتراضي `API_TIMEOUT_SECONDS=30`). وفيه `GET /healthz`.
- **المهام المجدولة:** `CRON_ENABLED=1` يشغّل مجدولاً داخل الحاوية يقرأ `crons` من `vercel.json` (مصدر واحد، بتوقيت UTC مثل Vercel) ويستدعي المسار بـ `Authorization: Bearer $CRON_SECRET`. شغّله على **نسخة واحدة فقط** من التطبيق. البديل مجدول خارجي (الفقرة 7).

## 2. المتطلبات · Requirements

- خادم Linux (x86_64 أو arm64)، ‏2 vCPU و 4 GB RAM كحد أدنى لشركة صغيرة. و 8 GB لعدة شركات. القرص SSD بسعة 40 GB أو أكثر، وأضف إليها مساحة النسخ الاحتياطية.
- Docker Engine 24+ مع Docker Compose v2.
- اسم نطاق (DNS A record) يشير للخادم، والمنفذان 80 و443 مفتوحان (Caddy يصدر شهادة TLS تلقائياً). أو `SITE_ADDRESS=:80` إذا كان أمامه موازن أحمال يتولى TLS.
- خادم SMTP لرسائل الدعوة واستعادة كلمة المرور.
- للبناء من المصدر فقط: Node 22 (لتوليد المفاتيح). أما التثبيت من صور جاهزة فلا يحتاج Node، ويكفي `openssl` كما في الفقرة 3.

## 3. التثبيت على خادم العميل · Install

```bash
# 1) الملفات: docker-compose.yml و docker/Caddyfile و .env.docker.example (من حزمة الإصدار أو من المستودع)
git clone https://github.com/salsabr119/GDXora.git gdxora && cd gdxora      # or unpack the release bundle

# 2) الإعداد والأسرار · configuration and secrets
cp .env.docker.example .env
node scripts/gen-keys.mjs            # prints JWT_SECRET, ANON_KEY, SERVICE_ROLE_KEY, POSTGRES_PASSWORD, CRON_SECRET, ZATCA_ENCRYPTION_KEY
#   paste the values into .env, then set SITE_URL, SITE_ADDRESS and SMTP_*
chmod 600 .env

# 3) التشغيل · start (builds locally; with released images set GDXORA_IMAGE / GDXORA_MIGRATE_IMAGE and use `pull`)
docker compose up -d --build         # or: docker compose pull && docker compose up -d
docker compose ps                    # db-init and migrate: "Exited (0)"; the others: running / healthy
docker compose logs migrate          # "✓ applied 39 migration(s)" on the first run, "up to date" afterwards

# 4) فحص · check
curl -fsS https://erp.example.sa/healthz            # {"ok":true}
curl -fsS https://erp.example.sa/auth/v1/health     # GoTrue
```

**أول مستخدم:** المنصة بالدعوة فقط افتراضياً (migration 0032). لفتح التسجيل مؤقتاً لإنشاء أول شركة:

```bash
docker compose exec db psql -U postgres -d gdxora -c "update platform_settings set signup_open = true"
# sign up in the browser, create the company, then close it again:
docker compose exec db psql -U postgres -d gdxora -c "update platform_settings set signup_open = false"
```

للتجربة المحلية بلا SMTP: `docker compose -f docker-compose.yml -f docker-compose.dev.yml up -d --build`. هذا الملف يؤكد التسجيلات تلقائياً (`GOTRUE_MAILER_AUTOCONFIRM=true`) ويفتح Postgres على `127.0.0.1:54322`.

اختبار شامل ضد الحزمة · end-to-end test against the stack:

```bash
set -a; . ./.env; set +a
SUPABASE_URL=$SITE_URL SUPABASE_ANON_KEY=$ANON_KEY SUPABASE_SERVICE_ROLE_KEY=$SERVICE_ROLE_KEY \
  API_BASE=$SITE_URL/api/v1 node scripts/e2e.mjs
```

## 4. الترحيلات · Migrations

`scripts/migrate.sh` هو أداة الترحيل لكل التثبيتات الذاتية، ويعمل في image مستقل اسمه `gdxora-migrate` (Postgres client مع SQL فقط):

| الأمر | ماذا يفعل |
|---|---|
| `migrate.sh bootstrap` | ينشئ الأدوار `anon` و`authenticated` و`service_role` (bypassrls) و`authenticator` و`supabase_auth_admin`، والمخطط `auth` (مملوك لـ GoTrue)، و`extensions`، والصلاحيات الافتراضية. يعمل أكثر من مرة دون ضرر، ويعيد ضبط كلمات المرور من البيئة |
| `migrate.sh up` | ينتظر حتى ينشئ GoTrue الجدول `auth.users`، ثم يعطي الأدوار صلاحياتها عليه، ثم يطبّق ملفات `supabase/migrations/*.sql` الجديدة فقط، بترتيب الاسم، وكل ملف في معاملة مستقلة. بعدها يرسل `NOTIFY pgrst` ليعيد PostgREST تحميل المخطط |
| `migrate.sh status` | يعرض ما طُبّق وما ينتظر، ويحذّر إذا تغيّر ملف بعد تطبيقه (checksum) |

السجل في `supabase_migrations.schema_migrations`، وهو نفس جدول Supabase CLI. لذلك يمكن نقل قاعدة بيانات من مشروع Supabase (`pg_dump`) ومتابعة الترحيل منها. التشغيلان المتزامنان لا يطبّقان نفس الملف مرتين (advisory lock + فحص داخل المعاملة).

```bash
docker compose run --rm migrate status
docker compose run --rm migrate up
```

## 5. الترقية · Upgrades

```bash
docker compose exec -T db pg_dump -U postgres -Fc gdxora > backup-before-upgrade.dump   # always first
# set the new version: GDXORA_IMAGE=…:1.5.0 and GDXORA_MIGRATE_IMAGE=…:1.5.0 in .env (or git pull for source installs)
docker compose pull                  # or: docker compose build
docker compose up -d                 # db-init → auth → migrate (new files only) → rest/app restart
docker compose logs migrate
```

- الترحيلات تتقدم إلى الأمام فقط. الرجوع لإصدار سابق يكون باستعادة النسخة الاحتياطية.
- **ندعم آخر إصدارين فقط.** من هو أقدم يرقّي على مراحل (إصداراً بعد إصدار) حتى تمر كل الترحيلات بالترتيب المختبَر.
- يُرقّى GoTrue وPostgREST مع إصدارات GDXora (الوسوم مثبتة في `docker-compose.yml`) ولا يُرقّيان منفصلين.

## 6. النسخ الاحتياطي · Backups

```bash
# يومياً 01:30 (crontab على الخادم) — custom format، احتفظ بـ 14 نسخة · daily dump, keep 14
30 1 * * * cd /opt/gdxora && docker compose exec -T db pg_dump -U postgres -Fc gdxora > /backup/gdxora-$(date +\%F).dump && find /backup -name 'gdxora-*.dump' -mtime +14 -delete

# استعادة · restore (stop everything that uses the database first)
docker compose stop proxy app rest auth
docker compose run --rm db-init                       # roles exist (needed on a fresh server)
docker compose exec -T db psql -U postgres -c "drop database gdxora with (force)" -c "create database gdxora"
docker compose exec -T db pg_restore -U postgres -d gdxora --exit-on-error < /backup/gdxora-2026-12-01.dump
docker compose up -d                                  # migrate: "up to date" (or applies newer files)
```
(الملكية محفوظة في النسخة، لذلك لا تستخدم `--no-owner`: المخطط `auth` يجب أن يبقى ملكاً لـ `supabase_auth_admin`، وإلا فشلت ترحيلات GoTrue القادمة.)

- `pg_dump` يشمل المخطط `auth`، أي المستخدمين وكلمات المرور المشفّرة وعوامل التحقق الثنائي.
- انسخ الملف إلى مكان آخر خارج الخادم (S3 متوافق أو NAS) ومشفّراً. وجرّب الاستعادة مرة كل ربع سنة.
- احفظ أيضاً `.env` (الأسرار) في خزنة منفصلة عن النسخ.

## 7. الأسرار · Secrets

| المتغير | لماذا يهم |
|---|---|
| `ZATCA_ENCRYPTION_KEY` | **انسخه احتياطياً قبل أي شيء.** يشفّر المفاتيح الخاصة وشهادات ZATCA في `zatca_egs`. إذا ضاع، فكل شركة تعيد الربط مع ZATCA (OTP جديد من بوابة فاتورة). وإذا لم يُضبط، يُشتق من `SERVICE_ROLE_KEY`، وعندها يؤدي تدوير `JWT_SECRET` إلى نفس النتيجة. اضبطه دائماً |
| `JWT_SECRET` | تغييره يُبطل كل الجلسات ومفتاحي anon/service. بعده: `JWT_SECRET=… node scripts/gen-keys.mjs --keys-only`، ثم حدّث `.env`، ثم `docker compose up -d` |
| `SERVICE_ROLE_KEY` | يتجاوز RLS. يبقى في الخادم فقط ولا يصل للمتصفح أبداً (الحاوية تحقن `ANON_KEY` فقط) |
| `POSTGRES_PASSWORD` | يُستخدم لـ `postgres` و`authenticator` و`supabase_auth_admin`. عند التغيير: `docker compose run --rm db-init` ثم إعادة تشغيل `auth` و`rest` (كلمة `postgres` نفسها تُغيَّر بـ `ALTER ROLE`) |
| `CRON_SECRET` | يحمي `/api/cron/*` |

**التحقق من الجلسة في الـ API:** مع `SUPABASE_JWT_SECRET` (يأخذ قيمة `JWT_SECRET` في compose) يتحقق `requireMember` من توقيع الـ JWT وصلاحيته محلياً (HS256)، فلا يرسل طلباً إلى GoTrue مع كل استدعاء. المقابل أن الجلسة بعد تسجيل الخروج تبقى مقبولة في `/api/*` حتى تنتهي صلاحية الرمز (`JWT_EXPIRY`، الافتراضي ساعة). أما REST فيتبع نفس قاعدة Supabase. إذا لم يُضبط السر، أو كان الرمز موقّعاً بمفتاح غير متماثل (ES256/RS256 — مفاتيح التوقيع الجديدة في Supabase، كما في مشروع Vercel)، يُسأل GoTrue (`auth.getUser`). أما `/api/mfa-recover` فيسأل GoTrue دائماً.

مجدول خارجي بدل المجدول الداخلي · external scheduler instead of `CRON_ENABLED`:

```bash
# crontab / systemd timer — same schedules as vercel.json (UTC)
0 3 * * * curl -fsS -H "Authorization: Bearer $CRON_SECRET" https://erp.example.sa/api/cron/webhooks
0 3 * * * curl -fsS -H "Authorization: Bearer $CRON_SECRET" https://erp.example.sa/api/cron/notifications

# Google Cloud Scheduler
gcloud scheduler jobs create http gdxora-webhooks --location=me-central2 --schedule="0 3 * * *" --time-zone=UTC \
  --uri=https://erp.example.sa/api/cron/webhooks --http-method=GET \
  --headers="Authorization=Bearer ${CRON_SECRET}"
```

## 8. السحابة المُدارة في السعودية · Cloud Run + Cloud SQL (me-central2, Dammam)

نفس المكوّنات، لكن الخدمات مُدارة:

| compose | Google Cloud |
|---|---|
| `db` | Cloud SQL for PostgreSQL 17 (me-central2)، مع HA ونسخ تلقائية واستعادة لنقطة زمنية (PITR) |
| `db-init` / `migrate` | **Cloud Run Job** من image `gdxora-migrate` (`bootstrap` مرة، ثم `up` مع كل إصدار). يتصل عبر Cloud SQL connector/Private IP |
| `auth` | Cloud Run service من `supabase/gotrue:v2.199.0` |
| `rest` | Cloud Run service من `postgrest/postgrest:v16.8` |
| `app` | Cloud Run service من image `gdxora` (`PORT` يضبطه Cloud Run، و`/healthz` لفحص startup) |
| `proxy` | External HTTPS Load Balancer + serverless NEGs: ‏`/rest/v1/*` و`/auth/v1/*` (مع URL rewrite يحذف البادئة) وكل ما عداه للتطبيق. أو Caddy كخدمة Cloud Run رابعة |
| `CRON_ENABLED` | **Cloud Scheduler** (الأوامر أعلاه)، و`CRON_ENABLED=0` لأن Cloud Run يشغّل عدة نسخ ويوقف الخاملة |
| `.env` | Secret Manager (لكل سر متغيّر)، و`SUPABASE_URL` يشير لعنوان الموازن الداخلي |
| backups | نسخ Cloud SQL التلقائية، مع `pg_dump` أسبوعي إلى Cloud Storage في نفس المنطقة |

يجب التحقق منه قبل الإنتاج على Cloud SQL، لأن المستخدم `postgres` هناك ليس superuser:

- إنشاء `service_role` بخاصية `BYPASSRLS`: المتوقع أن `cloudsqlsuperuser` يملكها، لكن هذا يحتاج تأكيداً.
- ملكية `auth` لـ `supabase_auth_admin`، ثم `grant select on auth.users to service_role` في `after-auth.sql`. هذا يتطلب أن يكون `postgres` عضواً في `supabase_auth_admin` (`grant supabase_auth_admin to postgres`).
- الامتدادات `pgcrypto` و`pg_trgm` مدعومة في Cloud SQL.

## 9. ما لا يوفره هذا الإعداد بعد · Not covered yet

- Supabase Storage و Realtime و Edge Functions: التطبيق لا يستخدمها حالياً.
- لوحة Supabase Studio: الإدارة تكون بـ `psql`.
- صور منشورة بإصدارات (registry) وحزمة إصدار للعميل: الخطوة التالية في الخطة (المرحلة 1).
