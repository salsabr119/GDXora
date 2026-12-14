-- ════════════════════════════════════════════════════════════════════════
-- GDXora self-hosting · platform bootstrap (run by scripts/migrate.sh bootstrap)
-- ════════════════════════════════════════════════════════════════════════
-- Creates what Supabase's managed platform provides before GoTrue (auth) and
-- PostgREST (rest) can start on a plain Postgres: the API roles, the auth
-- server's own role and schema, and the default grants the migrations expect.
-- Idempotent; passwords are (re)set from psql variables on every run, so a
-- password rotation is: change the env, run bootstrap, restart auth + rest.
--   :authenticator_password  PostgREST's login role
--   :auth_admin_password     GoTrue's login role (owns schema auth, runs GoTrue's own migrations)
-- NOT applied to Supabase-hosted projects (they have all of this already).
-- ════════════════════════════════════════════════════════════════════════

-- API roles (same names and attributes as on Supabase)
select 'create role anon nologin noinherit' where not exists (select 1 from pg_roles where rolname = 'anon') \gexec
select 'create role authenticated nologin noinherit' where not exists (select 1 from pg_roles where rolname = 'authenticated') \gexec
select 'create role service_role nologin noinherit bypassrls' where not exists (select 1 from pg_roles where rolname = 'service_role') \gexec

-- PostgREST connects as authenticator and switches to the role named in the request's JWT
select 'create role authenticator login noinherit' where not exists (select 1 from pg_roles where rolname = 'authenticator') \gexec
select format('alter role authenticator with login noinherit password %L', :'authenticator_password') \gexec
grant anon, authenticated, service_role to authenticator;
alter role authenticator set statement_timeout = '30s';
alter role anon set statement_timeout = '15s';
alter role authenticated set statement_timeout = '30s';

-- GoTrue (supabase/gotrue) owns schema auth and creates its tables there itself
select 'create role supabase_auth_admin login noinherit createrole' where not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') \gexec
select format('alter role supabase_auth_admin with login noinherit createrole password %L', :'auth_admin_password') \gexec
alter role supabase_auth_admin set search_path = auth;
alter role supabase_auth_admin set idle_in_transaction_session_timeout = '60s';
create schema if not exists auth authorization supabase_auth_admin;
alter schema auth owner to supabase_auth_admin;
grant usage on schema auth to anon, authenticated, service_role;

-- extensions live in their own schema, as on Supabase (the migrations call extensions.digest(...) etc.)
create schema if not exists extensions;
grant usage on schema extensions to anon, authenticated, service_role;
create extension if not exists pgcrypto with schema extensions;

-- objects the migration role creates in public are reachable by the API roles; RLS and
-- column grants in the migrations then decide what each role may actually do (as on Supabase)
grant usage on schema public to anon, authenticated, service_role;
alter default privileges in schema public grant all on tables    to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
alter default privileges in schema public grant all on functions to anon, authenticated, service_role;
