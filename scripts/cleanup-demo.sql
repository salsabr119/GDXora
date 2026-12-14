-- ════════════════════════════════════════════════════════════════════════
-- GDXora · delete demo / test companies before go-live (owner-run, psql)
--
--   Dry run (default — changes nothing, prints what would be deleted):
--     psql "$DATABASE_URL" -v orgs="'<uuid-1>','<uuid-2>'" -f scripts/cleanup-demo.sql
--   Delete those companies (one transaction, all or nothing):
--     psql "$DATABASE_URL" -v orgs="'<uuid-1>','<uuid-2>'" -v confirm=yes -f scripts/cleanup-demo.sql
--   ...and also delete the sign-in accounts that belong ONLY to those companies:
--     ... -v confirm=yes -v delete_users=yes ...
--
-- Run it as the database owner (`postgres` — the Supabase connection string or SQL
-- editor role), AFTER taking a backup. See docs/GO_LIVE.md («حذف البيانات التجريبية»).
--
-- How it deletes (why it is safe):
--   * Every tenant table has org_id → organizations(id) ON DELETE CASCADE, and every
--     other foreign key between tenant tables is NO ACTION (checked at the end of the
--     statement), so ONE `delete from organizations` removes a company completely.
--   * But user triggers block that cascade on purpose: posted/issued documents are
--     immutable (0002 je_guard/jl_guard, 0004 invoices_guard, 0010 *_no_delete,
--     0024 quotations_no_delete, 0028 approval locks, 0027 budget lock), the owner
--     cannot be removed (0010 guard_owner), the default branch cannot be deleted
--     (0037), and audit/recalc triggers would write rows for the company being deleted.
--     There is no session flag that all of them honour, and session_replication_role
--     = replica would also switch off the foreign-key CASCADE itself.
--   * So, inside the transaction only, the script disables the enabled NON-internal
--     triggers on tables in schema public (`ALTER TABLE … DISABLE TRIGGER <name>`;
--     foreign-key triggers are internal and stay on, so the cascade still runs),
--     deletes the companies, re-enables exactly the triggers it disabled (restoring
--     ALWAYS/REPLICA modes) and verifies nothing is left before COMMIT. Any error
--     rolls everything back, including the trigger changes (DDL is transactional).
--   * ALTER TABLE takes an exclusive lock on each table until COMMIT: the app waits
--     for a few seconds. Run it at a quiet time.
--   * It refuses companies registered with ZATCA *production* (tax records must be
--     kept) unless `-v allow_zatca_production=yes`.
--   * Re-running with the same ids is a no-op (nothing found → nothing deleted).
-- ════════════════════════════════════════════════════════════════════════
\set ON_ERROR_STOP on
\set QUIET on
\pset footer off
set client_min_messages = notice;

\if :{?orgs}
\else
  \echo 'usage: psql <conn> -v orgs="''uuid1'',''uuid2''" [-v confirm=yes] [-v delete_users=yes] -f scripts/cleanup-demo.sql'
  \quit
\endif
\if :{?confirm}
\else
  \set confirm no
\endif
\if :{?delete_users}
\else
  \set delete_users no
\endif
\if :{?allow_zatca_production}
\else
  \set allow_zatca_production no
\endif

begin;

create temp table _cleanup_orgs on commit drop as
  select distinct unnest(array[:orgs]::uuid[]) as id;

select (:'confirm' = 'yes') as do_delete,
       (:'delete_users' = 'yes') as do_users,
       (:'allow_zatca_production' = 'yes') as allow_prod,
       (select count(*) from _cleanup_orgs) as n_requested,
       (select count(*) from _cleanup_orgs c join organizations o using (id)) as n_found \gset

\echo
\echo '── Companies requested ──'
select c.id, coalesce(o.name_ar, '— not found (already deleted?) —') as name_ar, o.name_en, o.created_at::date as created
  from _cleanup_orgs c left join organizations o using (id) order by o.created_at nulls last;

-- other companies stay: shown so the operator sees what is kept
select count(*) as companies_kept from organizations where id not in (select id from _cleanup_orgs);

-- row counts per tenant table for the requested companies (every table with org_id)
create function pg_temp.cleanup_counts() returns table (table_name text, rows bigint)
language plpgsql as $$
declare r record;
begin
  for r in
    select c.relname from pg_class c
    join pg_attribute a on a.attrelid = c.oid and a.attname = 'org_id' and not a.attisdropped
    where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
    order by c.relname
  loop
    table_name := r.relname;
    execute format('select count(*) from public.%I where org_id in (select id from _cleanup_orgs)', r.relname) into rows;
    if rows > 0 then return next; end if;
  end loop;
end $$;

\echo '── Rows that belong to these companies ──'
select * from pg_temp.cleanup_counts() order by rows desc, table_name;

-- sign-in accounts: members of the requested companies, split into
-- "only these companies" (deletable with delete_users=yes) and "also elsewhere" (kept)
create temp table _cleanup_users on commit drop as
  select m.user_id,
         u.email,
         not exists (select 1 from org_members x where x.user_id = m.user_id and x.org_id not in (select id from _cleanup_orgs))
         and not exists (select 1 from employees e where e.user_id = m.user_id and e.org_id not in (select id from _cleanup_orgs))
           as only_these
    from (select distinct user_id from org_members where org_id in (select id from _cleanup_orgs)) m
    left join auth.users u on u.id = m.user_id;

\echo '── Sign-in accounts of these companies (only_these = deleted with delete_users=yes) ──'
select email, only_these from _cleanup_users order by only_these desc, email;

\echo '── ZATCA units of these companies ──'
select o.name_ar, z.environment, z.status, z.activated_at::date as activated
  from zatca_egs z join organizations o on o.id = z.org_id
 where z.org_id in (select id from _cleanup_orgs) order by 1, 2;

select exists (select 1 from zatca_egs where org_id in (select id from _cleanup_orgs)
               and environment = 'production' and status in ('active', 'replaced')) as has_prod \gset

\if :do_delete
\else
  rollback;
  \echo
  \echo 'DRY RUN — nothing was changed. Re-run with -v confirm=yes to delete (after a backup).'
  \quit
\endif

\if :has_prod
  \if :allow_prod
    \echo 'WARNING: deleting a company registered with ZATCA production (allow_zatca_production=yes).'
  \else
    \echo 'REFUSED: a requested company is registered with ZATCA production. Its invoices are tax'
    \echo 'records that must be kept. Pass -v allow_zatca_production=yes only if you are certain.'
    rollback;
    \quit
  \endif
\endif

-- ── delete ──────────────────────────────────────────────────────────────
-- 1. switch off the user (non-internal) triggers of schema public for this transaction only
create temp table _cleanup_triggers on commit drop as
  select t.tgrelid::regclass as rel, t.tgname, t.tgenabled
    from pg_trigger t join pg_class c on c.oid = t.tgrelid
   where c.relnamespace = 'public'::regnamespace and not t.tgisinternal and t.tgenabled <> 'D';

do $$
declare r record;
begin
  for r in select * from _cleanup_triggers loop
    execute format('alter table %s disable trigger %I', r.rel, r.tgname);
  end loop;
end $$;

-- 2. the companies — ON DELETE CASCADE removes every tenant row
delete from organizations where id in (select id from _cleanup_orgs);
\echo
select :n_found::int as companies_deleted;

-- 3. restore the triggers exactly as they were (O = origin, A = always, R = replica)
do $$
declare r record;
begin
  for r in select * from _cleanup_triggers loop
    execute format('alter table %s %s trigger %I', r.rel,
                   case r.tgenabled when 'A' then 'enable always' when 'R' then 'enable replica' else 'enable' end, r.tgname);
  end loop;
end $$;

-- 4. sign-in accounts that belonged only to these companies (auth.users cascades to
--    identities, sessions, MFA factors and recovery codes)
\if :do_users
  delete from auth.users where id in (select user_id from _cleanup_users where only_these);
  select count(*) as accounts_deleted from _cleanup_users where only_these;
\else
  \echo 'sign-in accounts kept (pass -v delete_users=yes to delete those that belonged only to these companies)'
\endif

-- 5. verify before commit: nothing left, every trigger back on
do $$
declare left_rows bigint; still_off int;
begin
  select coalesce(sum(rows), 0) into left_rows from pg_temp.cleanup_counts();
  if left_rows > 0 then raise exception 'cleanup incomplete: % rows remain — rolled back', left_rows; end if;
  select count(*) into still_off from _cleanup_triggers c
    join pg_trigger t on t.tgrelid = c.rel and t.tgname = c.tgname where t.tgenabled <> c.tgenabled;
  if still_off > 0 then raise exception '% triggers not restored — rolled back', still_off; end if;
end $$;

commit;
\echo 'DONE — committed.'
