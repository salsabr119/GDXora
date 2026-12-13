-- Small fixes: today in Riyadh (local_today), two-factor recovery codes,
-- project health for accounting.view
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000002a1', 'recover@a.test',    '{"full_name":"Recover"}'),
  ('00000000-0000-0000-0000-0000000002a2', 'other@a.test',      '{"full_name":"Other"}'),
  ('00000000-0000-0000-0000-0000000002a3', 'ledger-only@a.test','{"full_name":"Ledger"}');

-- ── 1. local_today(): the calendar date in Riyadh (UTC+3) ───────────────
select t.ok(local_today() = (now() at time zone 'Asia/Riyadh')::date, 'local_today is the Riyadh date');
select t.ok(local_today() in (current_date, current_date + 1) or current_setting('TimeZone') <> 'UTC', 'UTC server: Riyadh is the same day or one ahead');
-- the expression at fixed instants: 22:30 UTC is already the next day in Riyadh, 20:00 UTC is not
select t.ok(('2026-12-14 22:30:00+00'::timestamptz at time zone 'Asia/Riyadh')::date = '2026-12-15', '22:30 UTC → next day in Riyadh');
select t.ok(('2026-12-14 20:00:00+00'::timestamptz at time zone 'Asia/Riyadh')::date = '2026-12-14', '20:00 UTC → same day in Riyadh');
-- document dates default to the Riyadh date
select t.ok((select pg_get_expr(adbin, adrelid) from pg_attrdef d join pg_attribute a on a.attrelid = d.adrelid and a.attnum = d.adnum
              where d.adrelid = 'journal_entries'::regclass and a.attname = 'entry_date') = 'local_today()', 'journal date defaults to local_today()');
select t.ok((select bool_and(pg_get_expr(adbin, adrelid) like '%local_today()%') from pg_attrdef d join pg_attribute a on a.attrelid = d.adrelid and a.attnum = d.adnum
              where (d.adrelid, a.attname) in (('bills'::regclass, 'bill_date'), ('payments'::regclass, 'payment_date'), ('quotations'::regclass, 'issue_date'),
                                                ('quotations'::regclass, 'valid_until'), ('retention_releases'::regclass, 'release_date'),
                                                ('progress_billings'::regclass, 'period_to'), ('employee_project_allocations'::regclass, 'valid_from'))),
            'other document dates default to local_today()');
select t.ok(not exists (select 1 from pg_proc where proname in ('project_health', 'ajeer_expiring', 'ar_aging', 'ap_aging', 'leave_balance')
                         and (prosrc ~* 'current_date' or coalesce(pg_get_expr(proargdefaults, 0), '') ~* 'current_date')),
            'health, Ajeer alerts, aging and leave balance no longer use current_date');

-- ── 3. project health for accounting.view ───────────────────────────────
-- a role with the ledger only (accounting.view), and the HR user from 99h
insert into roles (org_id, key, name_ar, name_en) select id, 'ledger_only', 'دفتر الأستاذ فقط', 'Ledger only' from t.v where k = 'orgA';
insert into role_permissions (org_id, role_key, perm_key) select id, 'ledger_only', 'accounting.view' from t.v where k = 'orgA';
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);
select t.act('00000000-0000-0000-0000-00000000000a', (select id from t.v where k = 'orgA'));
select add_member('ledger-only@a.test', 'ledger_only', 'محاسب الدفاتر');
select add_member('recover@a.test', 'hr', 'مستخدم الاسترداد');
select t.ok(exists (select 1 from projects_health_summary() where danger + warning + info > 0), 'owner: some project has warnings');
insert into t.v (k, id) select 'sickPrj', project_id from projects_health_summary() where danger + warning + info > 0 order by danger desc, warning desc limit 1;
create temp table owner_view as select * from projects_health_summary();
grant select on owner_view to authenticated;

select t.act('00000000-0000-0000-0000-0000000002a3', (select id from t.v where k = 'orgA'));
select t.ok(has_perm('accounting.view') and not has_perm('projects.view'), 'ledger-only user: accounting.view without projects.view');
select t.ok(exists (select 1 from project_health((select id from t.v where k = 'sickPrj'))), 'accounting.view sees the project warnings');
select t.ok((select count(*) from projects_health_summary()) = (select count(*) from owner_view)
            and not exists (select project_id, danger, warning, info from owner_view except select project_id, danger, warning, info from projects_health_summary()),
            'accounting.view gets the same summary as the owner');
select t.act('00000000-0000-0000-0000-0000000000a7', (select id from t.v where k = 'orgA'));
select t.ok(not has_perm('projects.view') and not has_perm('accounting.view'), 'HR user holds neither permission');
select t.ok(not exists (select 1 from project_health((select id from t.v where k = 'sickPrj'))) and not exists (select 1 from projects_health_summary()),
            'HR-only user still sees no project health');

-- ── 2. recovery codes ───────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000002a1', null);
select t.fails($$select regenerate_mfa_recovery_codes()$$, 'aal2 session required');
select set_config('request.jwt.claim.aal', 'aal2', false);
insert into t.v (k, txt) select 'rc' || n, c from regenerate_mfa_recovery_codes() with ordinality as x(c, n);
select t.ok((select count(*) = 10 and count(distinct txt) = 10 and bool_and(txt ~ '^[2-9A-HJ-NP-Z]{4}-[2-9A-HJ-NP-Z]{4}$')
               from t.v where k ~ '^rc\d+$'), 'ten distinct XXXX-XXXX codes without look-alike characters');
select t.ok((select remaining = 10 and generated_at is not null from my_mfa_recovery_status()), 'user sees 10 unused codes');
-- clients never touch the table
select t.fails($$select count(*) from mfa_recovery_codes$$, 'permission denied');
select t.fails($$select count(*) from mfa_recovery_attempts$$, 'permission denied');
select t.fails($$insert into mfa_recovery_codes (user_id, code_hash) values (auth.uid(), 'x')$$, 'permission denied');
select t.fails($$select * from mfa_recovery_consume(auth.uid(), 'AAAA-BBBB')$$, 'permission denied');
select t.fails($$select mfa_recovery_finish(auth.uid(), 1, true, 1)$$, 'permission denied');
-- another user sees only their own (none)
select t.act('00000000-0000-0000-0000-0000000002a2', null);
select t.ok((select remaining = 0 from my_mfa_recovery_status()), 'another user does not see these codes');
select t.fails($$select code_hash from mfa_recovery_codes where user_id = '00000000-0000-0000-0000-0000000002a1'$$, 'permission denied');
reset role;
select set_config('request.jwt.claim.sub', '', false);
select set_config('request.jwt.claim.aal', '', false);

select t.ok(exists (select 1 from audit_log where org_id = (select id from t.v where k = 'orgA') and action = 'security.mfa_recovery_codes' and actor_id = '00000000-0000-0000-0000-0000000002a1'),
            'code generation audited in the user''s company');

-- stored hashed (bcrypt), never in clear
select t.ok((select count(*) = 10 and bool_and(code_hash like '$2a$10$%') from mfa_recovery_codes where user_id = '00000000-0000-0000-0000-0000000002a1'), 'codes stored as bcrypt hashes');
select t.ok(not exists (select 1 from mfa_recovery_codes c join t.v on t.v.k ~ '^rc\d+$'
                         where position(replace(t.v.txt, '-', '') in c.code_hash) > 0 or position(t.v.txt in c.code_hash) > 0), 'no code appears in clear');
select t.ok(mfa_recovery_normalise(' ab٢٣-cd٤٥ ') = 'AB23CD45' and mfa_recovery_normalise('ab23 cd45') = 'AB23CD45', 'input normalised: case, spaces, dash, Arabic digits');

-- the service role (/api/mfa-recover) checks codes
set role service_role;
select t.ok((select status = 'invalid' and code_id is null from mfa_recovery_consume('00000000-0000-0000-0000-0000000002a1', 'ZZZZ-ZZZZ')), 'wrong code fails');
select t.ok((select status = 'invalid' from mfa_recovery_consume('00000000-0000-0000-0000-0000000002a1', 'not a code')), 'malformed code fails');
select t.ok((select status = 'invalid' from mfa_recovery_consume('00000000-0000-0000-0000-0000000002a2', (select txt from t.v where k = 'rc1'))),
            'a code does not work for another user');
select status as s1, code_id as c1 from mfa_recovery_consume('00000000-0000-0000-0000-0000000002a1', lower(replace((select txt from t.v where k = 'rc1'), '-', ' '))) \gset
select t.ok(:'s1' = 'ok' and (select used_at is not null and user_id = '00000000-0000-0000-0000-0000000002a1' from mfa_recovery_codes where id = :c1),
            'right code (lowercase, space instead of dash) works and is marked used');
select mfa_recovery_finish('00000000-0000-0000-0000-0000000002a1', :c1, true, 1);
select t.ok((select status = 'invalid' from mfa_recovery_consume('00000000-0000-0000-0000-0000000002a1', (select txt from t.v where k = 'rc1'))), 'a code works once');
select t.ok((select count(*) = 9 from mfa_recovery_codes where user_id = '00000000-0000-0000-0000-0000000002a1' and used_at is null), '9 codes left');
select t.ok((select details ->> 'factors_removed' = '1' and details ->> 'codes_left' = '9' and actor_id = '00000000-0000-0000-0000-0000000002a1'
               from audit_log where action = 'security.mfa_recovered' and org_id = (select id from t.v where k = 'orgA')), 'recovery audited');
-- the authenticator could not be removed: the code is given back
select code_id as c2 from mfa_recovery_consume('00000000-0000-0000-0000-0000000002a1', (select txt from t.v where k = 'rc2')) \gset
select mfa_recovery_finish('00000000-0000-0000-0000-0000000002a1', :c2, false);
select t.ok((select used_at is null from mfa_recovery_codes where id = :c2), 'failed removal gives the code back');

-- rate limit: 5 wrong codes per user per hour (3 wrong so far for this user)
select mfa_recovery_consume('00000000-0000-0000-0000-0000000002a1', 'ZZZZ-ZZZ' || n) from generate_series(2, 3) n;
select t.ok((select count(*) = 5 from mfa_recovery_attempts where user_id = '00000000-0000-0000-0000-0000000002a1' and not ok), '5 failures recorded');
select t.ok((select status = 'rate_limited' from mfa_recovery_consume('00000000-0000-0000-0000-0000000002a1', (select txt from t.v where k = 'rc2'))),
            'after 5 failures even a right code is refused');
select t.ok((select used_at is null from mfa_recovery_codes where id = :c2), 'a refused attempt does not use the code');
select t.ok((select status = 'invalid' from mfa_recovery_consume('00000000-0000-0000-0000-0000000002a2', 'ZZZZ-ZZZZ')), 'the limit is per user');
reset role;
update mfa_recovery_attempts set at = at - interval '61 minutes' where user_id = '00000000-0000-0000-0000-0000000002a1';
set role service_role;
select t.ok((select status = 'ok' from mfa_recovery_consume('00000000-0000-0000-0000-0000000002a1', (select txt from t.v where k = 'rc2'))), 'an hour later the code works');

-- a new set invalidates the old one
reset role;
set role authenticated;
select t.act('00000000-0000-0000-0000-0000000002a1', null);
select set_config('request.jwt.claim.aal', 'aal2', false);
insert into t.v (k, txt) select 'nc' || n, c from regenerate_mfa_recovery_codes() with ordinality as x(c, n);
select t.ok((select remaining = 10 from my_mfa_recovery_status()), 'new set: 10 codes');
reset role;
set role service_role;
select t.ok((select status = 'invalid' from mfa_recovery_consume('00000000-0000-0000-0000-0000000002a1', (select txt from t.v where k = 'rc3'))), 'old codes stop working');
select t.ok((select status = 'ok' from mfa_recovery_consume('00000000-0000-0000-0000-0000000002a1', (select txt from t.v where k = 'nc3'))), 'new codes work');
reset role;
select set_config('request.jwt.claim.sub', '', false);
select set_config('request.jwt.claim.aal', '', false);
\echo '  ✓ small fixes: local_today, recovery codes (hashed, one-time, rate-limited, regenerable, private), health for accounting.view'
