-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0045 — RLS performance: evaluate row-independent checks once
-- ════════════════════════════════════════════════════════════════════════
-- The org policies (apply_org_policies, 0001) and the hand-written ones call
-- has_perm('…') — and members_read calls auth.uid() — directly. Those calls do
-- not depend on the row, but written bare Postgres runs them for every row
-- the scan touches: listing 2,000 invoices spent ≈0.4 ms per row in
-- has_perm('sales.view') (≈850 ms in all). Wrapped in a scalar sub-select,
-- `(select has_perm('sales.view'))`, the planner turns the call into an
-- InitPlan evaluated once per statement (Supabase's documented RLS advice;
-- current_org_id() and branch_scope() were already written that way).
--
-- 1. Every policy in schema public is rewritten from its own definition
--    (pg_policies): each call of
--        has_perm('<literal>')  current_org_id()  auth.uid()
--        branch_scope()         current_default_branch()  request_role()
--    that is not yet the whole of a scalar sub-select becomes
--    `( SELECT <call> AS <name>)`. ALTER POLICY keeps the name, the command,
--    the roles and PERMISSIVE/RESTRICTIVE; only USING / WITH CHECK change.
--    These functions are STABLE and read only the request (JWT, headers) and
--    the membership tables, so within one statement each returns one value —
--    evaluating it once is the same predicate.
--    Deliberately left per row (their argument is a column of the row):
--      is_org_member(id | org_id)                 organizations, org_mfa_policy
--      has_perm(_approval_doc_view_perm(doc_type)) approval requests/steps/events
--      _invoice_branch(…), _project_branch(…) …   the branch-scope policies
-- 2. The rewrite proves itself before it commits: for every policy, the new
--    expression with all such sub-selects unwrapped must equal the old one
--    unwrapped the same way (as deparsed by Postgres), the policy's name,
--    command, roles and kind must be unchanged, and no unwrapped call may
--    remain. Otherwise the migration fails and nothing changes.
-- 3. apply_org_policies() writes the wrapped form for future tables.
-- 4. One index: invoices (org_id, created_at desc) for the latest-invoices lists.
-- ════════════════════════════════════════════════════════════════════════

-- ── 1/2. rewrite the existing policies ─────────────────────────────────
-- the row-independent calls (regex of the call, alias Postgres gives the sub-select's column)
create function pg_temp.rls_calls() returns table (call text, alias text) language sql immutable as $$
  values ($r$has_perm\('[a-z0-9_.]+'::text\)$r$, 'has_perm'),
         ($r$current_org_id\(\)$r$,               'current_org_id'),
         ($r$auth\.uid\(\)$r$,                     'uid'),
         ($r$branch_scope\(\)$r$,                  'branch_scope'),
         ($r$current_default_branch\(\)$r$,        'current_default_branch'),
         ($r$request_role\(\)$r$,                  'request_role')
$$;

-- wrap every bare call: not already right after «SELECT », not the tail of a longer name
create function pg_temp.rls_wrap(p text) returns text language plpgsql immutable as $$
declare c record;
begin
  for c in select * from pg_temp.rls_calls() loop
    p := regexp_replace(p, '(?<!SELECT )(?<![A-Za-z0-9_.])((?:public\.)?' || c.call || ')',
                        '( SELECT \1 AS ' || c.alias || ')', 'g');
  end loop;
  return p;
end $$;

-- the inverse: every `( SELECT <call> AS <alias>)` back to the bare call
create function pg_temp.rls_unwrap(p text) returns text language plpgsql immutable as $$
declare c record;
begin
  for c in select * from pg_temp.rls_calls() loop
    p := regexp_replace(p, '\( SELECT ((?:public\.)?' || c.call || ') AS ' || c.alias || '\)', '\1', 'g');
  end loop;
  return p;
end $$;

create temp table rls_before as
  select tablename, policyname, permissive, roles, cmd, qual, with_check
    from pg_policies where schemaname = 'public';

do $$
declare r record; v_qual text; v_check text; v_sql text; n int := 0; v_bad text;
begin
  for r in select * from rls_before order by tablename, policyname loop
    v_qual  := pg_temp.rls_wrap(r.qual);
    v_check := pg_temp.rls_wrap(r.with_check);
    continue when v_qual is not distinct from r.qual and v_check is not distinct from r.with_check;
    v_sql := format('alter policy %I on public.%I', r.policyname, r.tablename);
    if v_qual  is not null then v_sql := v_sql || format(' using (%s)', v_qual); end if;
    if v_check is not null then v_sql := v_sql || format(' with check (%s)', v_check); end if;
    execute v_sql;
    n := n + 1;
  end loop;

  -- proof: same policies, same expressions modulo the sub-select wrappers, nothing left bare
  select string_agg(coalesce(b.tablename, a.tablename) || '.' || coalesce(b.policyname, a.policyname), ', ') into v_bad
    from rls_before b
    full join (select tablename, policyname, permissive, roles, cmd, qual, with_check
                 from pg_policies where schemaname = 'public') a using (tablename, policyname)
   where a.policyname is null or b.policyname is null
      or a.permissive is distinct from b.permissive or a.roles is distinct from b.roles or a.cmd is distinct from b.cmd
      or pg_temp.rls_unwrap(a.qual)       is distinct from pg_temp.rls_unwrap(b.qual)
      or pg_temp.rls_unwrap(a.with_check) is distinct from pg_temp.rls_unwrap(b.with_check)
      or pg_temp.rls_wrap(a.qual)         is distinct from a.qual
      or pg_temp.rls_wrap(a.with_check)   is distinct from a.with_check;
  if v_bad is not null then
    raise exception 'RLS rewrite changed or missed policies: %', v_bad;
  end if;
  raise notice 'RLS: % policies rewritten with once-per-statement checks', n;
end $$;
drop table rls_before;
drop function pg_temp.rls_unwrap(text), pg_temp.rls_wrap(text), pg_temp.rls_calls();

-- ── 3. future tables ─────────────────────────────────────────────────────
create or replace function apply_org_policies(p_table text, p_view text, p_manage text)
returns void language plpgsql as $$
begin
  execute format('alter table %I enable row level security', p_table);
  execute format($p$create policy %1$s_read on %1$I for select to authenticated
                    using (org_id = (select current_org_id()) and (select has_perm(%2$L)))$p$, p_table, p_view);
  execute format($p$create policy %1$s_ins on %1$I for insert to authenticated
                    with check (org_id = (select current_org_id()) and (select has_perm(%2$L)))$p$, p_table, p_manage);
  execute format($p$create policy %1$s_upd on %1$I for update to authenticated
                    using (org_id = (select current_org_id()) and (select has_perm(%2$L)))
                    with check (org_id = (select current_org_id()) and (select has_perm(%2$L)))$p$, p_table, p_manage);
  execute format($p$create policy %1$s_del on %1$I for delete to authenticated
                    using (org_id = (select current_org_id()) and (select has_perm(%2$L)))$p$, p_table, p_manage);
  execute format('create trigger %1$s_org before insert or update on %1$I
                  for each row execute function enforce_org_id()', p_table);
end $$;
revoke execute on function apply_org_policies(text, text, text) from public, anon, authenticated;

-- ── 4. index for the «latest documents» lists ───────────────────────────
-- The dashboard's latest invoices (order by created_at desc limit 8) and the sales list sort by created_at
-- within the company. With the permission check out of the row loop the sort is what is left: at 32,000
-- invoices the latest 50 took ≈10 ms (bitmap scan of the whole company + top-N sort) and ≈3 ms with this
-- index (ordered index scan that stops after 50 rows). No effect below a few thousand rows.
create index if not exists invoices_org_id_created_at_idx on invoices (org_id, created_at desc);
