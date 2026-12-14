#!/usr/bin/env bash
# GDXora database migrations for self-hosted installs (docker compose, a customer server,
# Cloud SQL). Applies supabase/migrations/*.sql in file-name order, each file in its own
# transaction, and records it in supabase_migrations.schema_migrations — the table the
# Supabase CLI uses, so a database that came from a Supabase project continues where it was.
# Re-running applies only new files. Concurrent runs wait on an advisory lock.
#
#   scripts/migrate.sh bootstrap   roles + schemas GoTrue/PostgREST need (supabase/selfhost/bootstrap.sql)
#   scripts/migrate.sh up          wait for GoTrue's auth schema, grant on it, apply pending migrations (default)
#   scripts/migrate.sh status      applied / pending, and files changed after they were applied
#   scripts/migrate.sh all         bootstrap, then up
#
# Connection: the usual libpq variables (PGHOST, PGPORT, PGUSER, PGPASSWORD, PGDATABASE) or
# DATABASE_URL. PGUSER must own the app schema (postgres on a plain server; on Cloud SQL the
# built-in "postgres" user). bootstrap also needs AUTHENTICATOR_PASSWORD and AUTH_ADMIN_PASSWORD
# (default: PGPASSWORD). Do NOT run bootstrap against a Supabase-hosted project.
#   MIGRATIONS_DIR (default supabase/migrations), AUTH_WAIT_SECONDS (default 120)
set -euo pipefail
cd "$(dirname "$0")/.."
DIR="${MIGRATIONS_DIR:-supabase/migrations}"
SELFHOST="${SELFHOST_DIR:-supabase/selfhost}"
CMD="${1:-up}"
export PGOPTIONS="${PGOPTIONS:--c client_min_messages=warning}"
PSQL=(psql -X -q -v ON_ERROR_STOP=1 --set=SHOW_CONTEXT=errors)
[ -n "${DATABASE_URL:-}" ] && PSQL+=(-d "$DATABASE_URL")

q() { "${PSQL[@]}" -At -c "$1"; }

wait_db() {
  for _ in $(seq 1 60); do q "select 1" >/dev/null 2>&1 && return 0; sleep 1; done
  echo "database not reachable" >&2; exit 1
}

sha() { sha256sum "$1" | cut -d' ' -f1; }

ensure_table() {
  "${PSQL[@]}" <<'SQL'
create schema if not exists supabase_migrations;
create table if not exists supabase_migrations.schema_migrations (version text primary key, statements text[], name text);
alter table supabase_migrations.schema_migrations add column if not exists applied_at timestamptz default now();
alter table supabase_migrations.schema_migrations add column if not exists checksum text;
SQL
}

bootstrap() {
  local pw="${PGPASSWORD:-}"
  [ -n "${AUTHENTICATOR_PASSWORD:-$pw}" ] && [ -n "${AUTH_ADMIN_PASSWORD:-$pw}" ] \
    || { echo "set AUTHENTICATOR_PASSWORD and AUTH_ADMIN_PASSWORD (or PGPASSWORD)" >&2; exit 2; }
  echo "bootstrap: roles, schemas, default grants"
  "${PSQL[@]}" -v authenticator_password="${AUTHENTICATOR_PASSWORD:-$pw}" \
               -v auth_admin_password="${AUTH_ADMIN_PASSWORD:-$pw}" -f "$SELFHOST/bootstrap.sql" >/dev/null
}

wait_auth() {
  local secs="${AUTH_WAIT_SECONDS:-120}"
  for _ in $(seq 1 "$secs"); do
    [ "$(q "select to_regclass('auth.users') is not null and to_regprocedure('auth.uid()') is not null")" = "t" ] && return 0
    sleep 1
  done
  echo "auth.users / auth.uid() missing after ${secs}s — is the auth service (GoTrue) running and migrated?" >&2; exit 1
}

up() {
  wait_auth
  "${PSQL[@]}" -f "$SELFHOST/after-auth.sql" >/dev/null
  ensure_table
  local applied script n=0
  applied="$(q "select version from supabase_migrations.schema_migrations")"
  script="$(mktemp)"; trap 'rm -f "$script"' RETURN
  echo "select pg_advisory_lock(7242019);" > "$script"
  for f in "$DIR"/*.sql; do
    local base version name
    base="$(basename "$f" .sql)"; version="${base%%_*}"; name="${base#*_}"
    grep -qxF "$version" <<<"$applied" && continue
    # each file in its own transaction; re-check inside the lock so a concurrent run cannot apply it twice
    cat >> "$script" <<SQL
\\echo migrate  $base
begin;
select (exists (select 1 from supabase_migrations.schema_migrations where version = '$version'))::int as already \\gset
\\if :already
  \\echo          (already applied by a concurrent run)
\\else
  \\i $f
  insert into supabase_migrations.schema_migrations (version, name, checksum) values ('$version', '$name', '$(sha "$f")');
\\endif
commit;
SQL
    n=$((n + 1))
  done
  echo "select pg_advisory_unlock(7242019);" >> "$script"
  echo "notify pgrst, 'reload schema';" >> "$script"
  if [ "$n" -eq 0 ]; then echo "up to date ($(grep -c . <<<"$applied") migrations applied)"; "${PSQL[@]}" -c "notify pgrst, 'reload schema'"; return 0; fi
  "${PSQL[@]}" -o /dev/null -f "$script"
  echo "✓ applied $n migration(s)"
}

status() {
  ensure_table
  local rows; rows="$(q "select version || '|' || coalesce(checksum, '') from supabase_migrations.schema_migrations")"
  local pending=0
  for f in "$DIR"/*.sql; do
    local base version row
    base="$(basename "$f" .sql)"; version="${base%%_*}"
    row="$(grep "^$version|" <<<"$rows" || true)"
    if [ -z "$row" ]; then echo "pending  $base"; pending=$((pending + 1))
    elif [ -n "${row#*|}" ] && [ "${row#*|}" != "$(sha "$f")" ]; then echo "CHANGED  $base (file differs from what was applied)"
    else echo "applied  $base"; fi
  done
  echo "$pending pending"
}

wait_db
case "$CMD" in
  bootstrap) bootstrap ;;
  up) up ;;
  status) status ;;
  all) bootstrap; up ;;
  *) echo "usage: $0 [bootstrap|up|status|all]" >&2; exit 2 ;;
esac
