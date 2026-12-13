# GDXora — notes for contributors & AI sessions

- Multi-tenant ERP (Saudi services/contracting). React 18 + Vite, Supabase, Vercel. Arabic-first (RTL) with English.
- **Business rules live in Postgres** (`supabase/migrations/`), not the UI. New tables: add `org_id`, then
  `select apply_org_policies(table, view_perm, manage_perm)`; status/number/total columns are written only by
  `security definer` functions (revoke column update, grant the editable ones). Posted/issued documents are immutable.
- Supabase keeps extensions in schema `extensions` — call `extensions.digest(...)`, `extensions.gen_random_bytes(...)`.
- Modules post to the ledger with `gl_post(org, date, memo, source_type, source_id, lines)` using account `system_key`s,
  and emit events with `emit_event()`.
- UI: screens in `src/screens/`, registered in `src/nav.js` (permission-gated). Master data uses `Resource` (`src/crud.jsx`).
  Bilingual strings inline: `t("عربي", "English")`.
- **Validation rule (UX):** never disable a submit button to signal missing input. On submit, collect problems and show them
  with `useIssues()` + `<Issues/>` (red box titled «الرجاء إكمال ما يلي…»), and mark fields/lines via `invalid`. Master-data
  forms get this from `validateRecord()` (field `required` / `validate`). Server errors still surface as red toasts.
- ZATCA library `src/lib/zatca/` is isomorphic (browser + Node); keep `tests/zatca.test.js` green (includes the official QR vector).
- Hosting-neutral: `api/*` stay plain `(req, res)` handlers (run by Vercel and by `server/index.js`), cron schedules live only
  in `vercel.json`, the browser reaches auth only through `src/lib/auth.js`. Self-hosting: `docs/SELF_HOSTING.md`.
- Payroll formulas exist in SQL (authoritative) and `src/lib/payroll.js` — change both and both tests.
- **Production is Postgres 17** (CI runs `postgres:17`). Run the DB tests on 17, not only 16. Postgres 17 evaluates index
  expressions (CREATE INDEX, REINDEX, restore) with `search_path = pg_catalog, pg_temp`, so a function reached from an index
  expression must schema-qualify every call inside it (`public.ar_norm(...)`, `extensions.…`) — see 0036.
- SQL test fixtures (`supabase/tests/`): every UUID, `t.v` key, e-mail and code must be unique across the **whole suite** —
  all files run in one database, so a reused fixture id collides with another file's.
- `node_modules` is an untracked symlink: never `git add -A` / `git add .`; add files by explicit path.
- Vercel is on **Hobby** until go-live: crons may run **daily only** (`vercel.json`); hourly notifications after the Pro
  upgrade (`docs/GO_LIVE.md`).
- **Treat the repository as public.** Never commit personal e-mails, test accounts, passwords or hints, Supabase project refs,
  Vercel team/project ids, or real companies' names and figures — use fictional placeholders (`*.test`, `<your-domain>`).

## Checks before pushing
```bash
npm test && npm run build
PGHOST=… PGUSER=… ./scripts/test-db.sh          # plain Postgres 17 (as production; 16 also works)
node scripts/e2e.mjs                              # with `npx supabase start` running (or the compose stack, see SELF_HOSTING.md)
```
