-- ════════════════════════════════════════════════════════════════════════
-- GDXora self-hosting · grants on GoTrue's objects (run by scripts/migrate.sh
-- before the app migrations, once GoTrue has created schema auth). Idempotent.
-- Mirrors Supabase: RLS policies call auth.uid(); server code reads auth.users
-- through the service role.
-- ════════════════════════════════════════════════════════════════════════
grant usage on schema auth to anon, authenticated, service_role;
grant execute on all functions in schema auth to anon, authenticated, service_role;
grant select on auth.users to service_role;
