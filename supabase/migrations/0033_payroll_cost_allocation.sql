-- GDXora · 0033 — Payroll cost allocation across projects
--  • employee_project_allocations: an employee's salary cost split over
--    projects (pct) for a validity range [valid_from, valid_to]. On any date the
--    active rows of an employee add up to at most 100%; what is left over stays
--    general expense (salaries_expense). Two rows of one employee for the same
--    project may not overlap in time. New rows (or a changed project) must point
--    at an active project of the same company.
--  • no allocation active on the run's period end → today's behaviour: the
--    line's project (copied from employees.project_id) at 100%, or general
--    expense when the employee has no project.
--  • posting (post_payroll, same signature and guards as 0017) splits each
--    line's cost — gross − other deductions, and the employer GOSI share — over
--    the allocations valid at the period end. Salaries go to cost_labour per
--    project (salaries_expense for the remainder, or for everything when
--    labour_cost_to_projects is off, as before); employer GOSI stays on
--    gosi_expense tagged with the project. Each share is rounded to 2 decimals
--    and the rounding difference goes to the largest share, so a line's shares
--    add up to the line exactly; the journal and its totals are unchanged.
--  • a snapshot of what was posted (payroll_allocation_snapshots +
--    payroll_line_allocations) is written by the posting function; history is
--    kept: one row per version, exactly one current, each with the journal
--    that posted it.
--  • redistribute_payroll_run: recompute a posted run with the CURRENT
--    allocation table and post ONE adjusting journal with the difference
--    between what the ledger holds for the run (salaries_expense / cost_labour
--    / gosi_expense per project) and the new split. Nothing changed → nothing
--    posted. The journal is dated on the run's period end; a closed period is
--    refused (as every other posting in GDXora — there is no re-opening and no
--    posting into a later period).
--  • the approval-workflow triggers of 0028 on payroll_runs / payroll_lines
--    are untouched.

-- ── master data ─────────────────────────────────────────────────────────
create table employee_project_allocations (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references organizations(id) on delete cascade,
  employee_id uuid not null references employees(id) on delete cascade,
  project_id  uuid not null references projects(id) on delete cascade,
  pct         numeric(5,2) not null check (pct > 0 and pct <= 100),
  valid_from  date not null default date_trunc('month', current_date)::date,
  valid_to    date,
  note        text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  check (valid_to is null or valid_to >= valid_from)
);
create index on employee_project_allocations(employee_id, valid_from);
create index on employee_project_allocations(org_id, project_id);

select apply_org_policies('employee_project_allocations', 'payroll.view', 'payroll.manage');
create trigger employee_project_allocations_upd_at before update on employee_project_allocations
  for each row execute function set_updated_at();

create or replace function employee_project_allocations_check()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_day date; v_sum numeric;
begin
  if not exists (select 1 from employees where id = new.employee_id and org_id = new.org_id) then
    raise exception 'cost allocation: employee not found';
  end if;
  if tg_op = 'INSERT' or new.project_id is distinct from old.project_id then
    if not exists (select 1 from projects where id = new.project_id and org_id = new.org_id and status = 'active') then
      raise exception 'cost allocation project must be an active project of this company';
    end if;
  end if;
  if exists (select 1 from employee_project_allocations a
              where a.employee_id = new.employee_id and a.project_id = new.project_id and a.id <> new.id
                and a.valid_from <= coalesce(new.valid_to, 'infinity'::date)
                and coalesce(a.valid_to, 'infinity'::date) >= new.valid_from) then
    raise exception 'cost allocation overlaps another allocation of this employee to the same project';
  end if;
  -- the active total only changes where a range starts: check every start date
  select s.d, sum(a.pct) into v_day, v_sum
    from (select distinct valid_from d from employee_project_allocations where employee_id = new.employee_id) s
    join employee_project_allocations a
      on a.employee_id = new.employee_id and a.valid_from <= s.d and (a.valid_to is null or a.valid_to >= s.d)
   group by s.d having sum(a.pct) > 100
   order by s.d limit 1;
  if v_day is not null then
    raise exception 'cost allocations of an employee cannot exceed 100%% (% on %)', v_sum, v_day;
  end if;
  return null;
end $$;
-- immediate for direct edits; the save functions defer it to the end of the save so
-- that swapping two percentages (60/40 → 40/60) is not refused half-way
create constraint trigger employee_project_allocations_chk after insert or update on employee_project_allocations
  deferrable initially immediate for each row execute function employee_project_allocations_check();
revoke execute on function employee_project_allocations_check() from public, anon, authenticated;

-- save all allocation rows of one employee (the employee page) — all or nothing.
-- Rows with an id are updated in place (an existing row on a project that has
-- since finished keeps working), rows without one are added, missing rows deleted.
create or replace function set_employee_allocations(p_employee uuid, p_rows jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('payroll.manage'); r jsonb; n int := 0; v_id uuid;
begin
  if not exists (select 1 from employees where id = p_employee and org_id = v_org) then raise exception 'employee not found'; end if;
  set constraints employee_project_allocations_chk deferred;
  delete from employee_project_allocations
   where employee_id = p_employee and org_id = v_org
     and id not in (select (x->>'id')::uuid from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) x where nullif(x->>'id', '') is not null);
  for r in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    v_id := nullif(r->>'id', '')::uuid;
    if v_id is not null then
      update employee_project_allocations
         set project_id = (r->>'project_id')::uuid, pct = (r->>'pct')::numeric,
             valid_from = coalesce(nullif(r->>'valid_from', '')::date, valid_from),
             valid_to = nullif(r->>'valid_to', '')::date, note = nullif(trim(r->>'note'), '')
       where id = v_id and employee_id = p_employee and org_id = v_org;
      if not found then raise exception 'cost allocation not found'; end if;
    else
      insert into employee_project_allocations (org_id, employee_id, project_id, pct, valid_from, valid_to, note)
      values (v_org, p_employee, (r->>'project_id')::uuid, (r->>'pct')::numeric,
              coalesce(nullif(r->>'valid_from', '')::date, date_trunc('month', current_date)::date),
              nullif(r->>'valid_to', '')::date, nullif(trim(r->>'note'), ''));
    end if;
    n := n + 1;
  end loop;
  set constraints employee_project_allocations_chk immediate;
  perform log_audit(v_org, 'payroll.allocations', 'employee', p_employee::text, jsonb_build_object('rows', n));
  return n;
end $$;

-- bulk screen: from p_from on, each listed employee's split is exactly the given
-- projects (rows starting on/after p_from are replaced, rows running across it end
-- the day before). An empty list ends the employee's allocations. All or nothing.
-- p_rows: [{employee_id, allocations: [{project_id, pct}]}]
create or replace function save_cost_allocations(p_from date, p_rows jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('payroll.manage'); r jsonb; a jsonb; v_emp uuid; n int := 0;
begin
  if p_from is null then raise exception 'cost allocation: effective date is required'; end if;
  set constraints employee_project_allocations_chk deferred;
  for r in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    v_emp := (r->>'employee_id')::uuid;
    if not exists (select 1 from employees where id = v_emp and org_id = v_org) then raise exception 'employee not found'; end if;
    delete from employee_project_allocations where employee_id = v_emp and org_id = v_org and valid_from >= p_from;
    update employee_project_allocations set valid_to = p_from - 1
     where employee_id = v_emp and org_id = v_org and valid_from < p_from and (valid_to is null or valid_to >= p_from);
    for a in select * from jsonb_array_elements(coalesce(r->'allocations', '[]'::jsonb)) loop
      if coalesce((a->>'pct')::numeric, 0) = 0 then continue; end if;
      insert into employee_project_allocations (org_id, employee_id, project_id, pct, valid_from)
      values (v_org, v_emp, (a->>'project_id')::uuid, (a->>'pct')::numeric, p_from);
    end loop;
    n := n + 1;
  end loop;
  set constraints employee_project_allocations_chk immediate;
  perform log_audit(v_org, 'payroll.allocations', 'employee', null, jsonb_build_object('from', p_from, 'employees', n));
  return n;
end $$;

-- ── the split of one payroll line ───────────────────────────────────────
-- p_use_alloc = false: legacy split (the line's project at 100%)
create or replace function _payroll_line_shares(p_line uuid, p_on date, p_use_alloc boolean, p_to_projects boolean)
returns table (share_project uuid, share_pct numeric, share_account text, share_amount numeric, share_gosi numeric)
language plpgsql stable security definer set search_path = public as $$
declare
  l payroll_lines%rowtype; v_base numeric; v_gosi numeric; v_sum numeric;
  v_prj uuid[]; v_pct numeric[]; v_amt numeric[] := '{}'; v_gos numeric[] := '{}'; n int; i int; v_big int := 1;
begin
  select * into l from payroll_lines where id = p_line;
  if not found then return; end if;
  v_base := l.gross - l.other_deductions;
  v_gosi := l.gosi_employer;
  if p_use_alloc then
    select array_agg(a.project_id order by a.pct desc, a.valid_from, a.id), array_agg(a.pct order by a.pct desc, a.valid_from, a.id)
      into v_prj, v_pct
      from employee_project_allocations a
     where a.employee_id = l.employee_id and a.org_id = l.org_id
       and a.valid_from <= p_on and (a.valid_to is null or a.valid_to >= p_on);
  end if;
  if v_prj is null then
    v_prj := array[l.project_id]; v_pct := array[100::numeric];
  else
    select sum(x) into v_sum from unnest(v_pct) x;
    if v_sum < 100 then v_prj := array_append(v_prj, null::uuid); v_pct := array_append(v_pct, 100 - v_sum); end if;
  end if;
  n := array_length(v_pct, 1);
  for i in 1..n loop
    v_amt := array_append(v_amt, round(v_base * v_pct[i] / 100, 2));
    v_gos := array_append(v_gos, round(v_gosi * v_pct[i] / 100, 2));
    if v_pct[i] > v_pct[v_big] then v_big := i; end if;
  end loop;
  -- the rounding difference goes to the largest share: the shares add up to the line exactly
  v_amt[v_big] := v_amt[v_big] + (v_base - (select sum(x) from unnest(v_amt) x));
  v_gos[v_big] := v_gos[v_big] + (v_gosi - (select sum(x) from unnest(v_gos) x));
  for i in 1..n loop
    share_project := v_prj[i];
    share_pct := v_pct[i];
    share_account := case when coalesce(p_to_projects, false) and v_prj[i] is not null then 'cost_labour' else 'salaries_expense' end;
    share_amount := v_amt[i];
    share_gosi := v_gos[i];
    return next;
  end loop;
end $$;
revoke execute on function _payroll_line_shares(uuid, date, boolean, boolean) from public, anon, authenticated;

-- ── snapshot of what was posted ─────────────────────────────────────────
create table payroll_allocation_snapshots (
  id               uuid primary key default gen_random_uuid(),
  org_id           uuid not null references organizations(id) on delete cascade,
  run_id           uuid not null references payroll_runs(id) on delete cascade,
  version          int not null,
  kind             text not null check (kind in ('post', 'legacy', 'redistribution')),
  alloc_date       date not null,                       -- allocations valid on this date were used
  is_current       boolean not null default true,
  journal_entry_id uuid references journal_entries(id), -- the run's journal (post/legacy) or the adjusting one
  created_by       uuid default auth.uid(),
  created_at       timestamptz not null default now(),
  unique (run_id, version)
);
create unique index payroll_allocation_snapshots_current on payroll_allocation_snapshots(run_id) where is_current;

create table payroll_line_allocations (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references organizations(id) on delete cascade,
  snapshot_id  uuid not null references payroll_allocation_snapshots(id) on delete cascade,
  run_id       uuid not null references payroll_runs(id) on delete cascade,
  line_id      uuid not null references payroll_lines(id) on delete cascade,
  employee_id  uuid not null references employees(id),
  project_id   uuid references projects(id),           -- null: general expense
  account_key  text not null,
  pct          numeric(5,2) not null,
  amount       numeric(18,2) not null,
  gosi_amount  numeric(18,2) not null
);
create index on payroll_line_allocations(snapshot_id);
create index on payroll_line_allocations(org_id, project_id);

select apply_org_policies('payroll_allocation_snapshots', 'payroll.view', 'payroll.manage');
select apply_org_policies('payroll_line_allocations', 'payroll.view', 'payroll.manage');
-- written only by the posting functions
revoke insert, update, delete on payroll_allocation_snapshots, payroll_line_allocations from authenticated;

create or replace function _payroll_write_snapshot(p_run uuid, p_kind text, p_je uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare r payroll_runs%rowtype; v_flag boolean; v_id uuid; v_ver int;
begin
  select * into r from payroll_runs where id = p_run;
  select labour_cost_to_projects into v_flag from payroll_settings where org_id = r.org_id;
  select coalesce(max(version), 0) + 1 into v_ver from payroll_allocation_snapshots where run_id = p_run;
  update payroll_allocation_snapshots set is_current = false where run_id = p_run and is_current;
  insert into payroll_allocation_snapshots (org_id, run_id, version, kind, alloc_date, journal_entry_id)
  values (r.org_id, p_run, v_ver, p_kind, r.period_end, p_je) returning id into v_id;
  insert into payroll_line_allocations (org_id, snapshot_id, run_id, line_id, employee_id, project_id, account_key, pct, amount, gosi_amount)
  select r.org_id, v_id, p_run, l.id, l.employee_id, s.share_project, s.share_account, s.share_pct, s.share_amount, s.share_gosi
    from payroll_lines l
   cross join lateral _payroll_line_shares(l.id, r.period_end, p_kind <> 'legacy', v_flag) s
   where l.run_id = p_run;
  return v_id;
end $$;
revoke execute on function _payroll_write_snapshot(uuid, text, uuid) from public, anon, authenticated;

-- ── posting (0017 + the split) ──────────────────────────────────────────
create or replace function post_payroll(p_run uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('payroll.approve');
  r payroll_runs%rowtype; v_lines jsonb := '[]'::jsonb; x record; v_je uuid; v_kind text; v_snap uuid;
begin
  select * into r from payroll_runs where id = p_run and org_id = v_org for update;
  if not found or r.status <> 'approved' then raise exception 'approved payroll run not found'; end if;
  v_kind := case r.run_type when 'overtime' then 'عمل إضافي' when 'bonus' then 'مكافآت' when 'other' then coalesce(r.title, 'مسيّر إضافي') else 'رواتب' end;

  v_snap := _payroll_write_snapshot(p_run, 'post', null);
  for x in select account_key as acc, project_id, sum(amount) amt, sum(gosi_amount) gosi
             from payroll_line_allocations where snapshot_id = v_snap
            group by 1, 2 order by 1, 2 loop
    v_lines := v_lines
      || jsonb_build_object('account_key', x.acc, 'debit', x.amt, 'project_id', x.project_id, 'description', v_kind || ' ' || r.period)
      || jsonb_build_object('account_key', 'gosi_expense', 'debit', x.gosi, 'project_id', x.project_id, 'description', 'تأمينات ' || r.period);
  end loop;
  v_lines := v_lines
    || jsonb_build_object('account_key','gosi_payable','credit', r.total_gosi_employee + r.total_gosi_employer, 'description', 'تأمينات ' || r.period)
    || jsonb_build_object('account_key','employee_advances','credit',
                          (select coalesce(sum(advance_deduction),0) from payroll_lines where run_id = p_run), 'description', 'استرداد سلف ' || r.period)
    || jsonb_build_object('account_key','salaries_payable','credit', r.total_net, 'description', 'صافي ' || v_kind || ' ' || r.period);

  v_je := gl_post(v_org, r.period_end, 'مسيّر ' || v_kind || ' ' || r.period || ' — ' || r.number, 'payroll', r.id, v_lines);
  update payroll_allocation_snapshots set journal_entry_id = v_je where id = v_snap;
  update payroll_runs set status = 'posted', journal_entry_id = v_je where id = p_run;
  perform log_audit(v_org, 'payroll.post', 'payroll_run', p_run::text, jsonb_build_object('net', r.total_net));
  perform emit_event(v_org, 'payroll.posted', 'payroll_run', p_run,
                     jsonb_build_object('period', r.period, 'net', r.total_net, 'employees', r.employees_count));
  return v_je;
end $$;

-- ── re-distribution of a posted run ─────────────────────────────────────
-- returns the adjusting journal, or null when the current allocations give the
-- same split as what is already in the ledger
create or replace function redistribute_payroll_run(p_run uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('payroll.approve');
  r payroll_runs%rowtype; v_flag boolean; v_lines jsonb := '[]'::jsonb; x record; v_je uuid; v_n int := 0;
  v_nil constant uuid := '00000000-0000-0000-0000-000000000000';
begin
  select * into r from payroll_runs where id = p_run and org_id = v_org for update;
  if not found or r.status <> 'posted' then raise exception 'posted payroll run not found'; end if;
  select labour_cost_to_projects into v_flag from payroll_settings where org_id = v_org;

  for x in
    with split as (
      select s.* from payroll_lines l
       cross join lateral _payroll_line_shares(l.id, r.period_end, true, v_flag) s
       where l.run_id = p_run),
    target as (
      select acc, prj, sum(v) v from (
        select share_account acc, share_project prj, share_amount v from split
        union all
        select 'gosi_expense', share_project, share_gosi from split) t
       group by 1, 2),
    posted as (
      select a.system_key acc, jl.project_id prj, sum(jl.debit - jl.credit) v
        from journal_entries je
        join journal_lines jl on jl.entry_id = je.id
        join accounts a on a.id = jl.account_id
       where je.org_id = v_org and je.source_type = 'payroll' and je.source_id = p_run
         and je.status in ('posted', 'reversed')
         and a.system_key in ('salaries_expense', 'cost_labour', 'gosi_expense')
       group by 1, 2)
    select coalesce(t.acc, p.acc) acc, coalesce(t.prj, p.prj) prj, coalesce(t.v, 0) - coalesce(p.v, 0) d
      from target t
      full join posted p on p.acc = t.acc and coalesce(p.prj, v_nil) = coalesce(t.prj, v_nil)
     order by 1, 2
  loop
    if x.d = 0 then continue; end if;
    v_n := v_n + 1;
    v_lines := v_lines || jsonb_build_object('account_key', x.acc, 'project_id', x.prj,
                 'debit', greatest(x.d, 0), 'credit', greatest(-x.d, 0),
                 'description', 'إعادة توزيع ' || case when x.acc = 'gosi_expense' then 'تأمينات ' else 'رواتب ' end || r.period);
  end loop;
  if v_n = 0 then return null; end if;

  if exists (select 1 from fiscal_periods where org_id = v_org and status = 'closed'
              and r.period_end between start_date and end_date) then
    raise exception 'payroll cost cannot be redistributed: the period is closed for %', r.period_end;
  end if;

  -- runs posted before allocations existed: keep what was posted as version 1
  if not exists (select 1 from payroll_allocation_snapshots where run_id = p_run) then
    perform _payroll_write_snapshot(p_run, 'legacy', r.journal_entry_id);
  end if;
  v_je := gl_post(v_org, r.period_end, 'إعادة توزيع تكلفة مسيّر ' || r.period || ' — ' || r.number, 'payroll', r.id, v_lines);
  perform _payroll_write_snapshot(p_run, 'redistribution', v_je);
  perform log_audit(v_org, 'payroll.redistribute', 'payroll_run', p_run::text, jsonb_build_object('journal', v_je));
  perform emit_event(v_org, 'payroll.redistributed', 'payroll_run', p_run, jsonb_build_object('period', r.period, 'journal', v_je));
  return v_je;
end $$;

-- ── per-project totals of a run: the current snapshot, or a preview ─────
-- source: 'snapshot' (posted with a snapshot), 'legacy' (posted before 0033:
-- the line's project at 100%), 'preview' (draft/approved: current allocations)
create or replace function payroll_run_allocation(p_run uuid)
returns table (project_id uuid, project_code text, project_name text, account_key text,
               employees int, amount numeric, gosi_amount numeric, source text)
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('payroll.view'); r payroll_runs%rowtype; v_flag boolean; v_snap uuid;
begin
  select * into r from payroll_runs pr where pr.id = p_run and pr.org_id = v_org;
  if not found then raise exception 'payroll run not found'; end if;
  select labour_cost_to_projects into v_flag from payroll_settings s where s.org_id = v_org;
  select id into v_snap from payroll_allocation_snapshots s where s.run_id = p_run and s.is_current;
  if v_snap is not null then
    return query
      select a.project_id, p.code, p.name_ar, a.account_key, count(distinct a.employee_id)::int, sum(a.amount), sum(a.gosi_amount), 'snapshot'::text
        from payroll_line_allocations a left join projects p on p.id = a.project_id
       where a.snapshot_id = v_snap
       group by 1, 2, 3, 4 order by (a.project_id is null), 2, 3;
  else
    return query
      select s.share_project, p.code, p.name_ar, s.share_account, count(distinct l.employee_id)::int, sum(s.share_amount), sum(s.share_gosi),
             case when r.status = 'posted' then 'legacy' else 'preview' end
        from payroll_lines l
       cross join lateral _payroll_line_shares(l.id, r.period_end, r.status <> 'posted', v_flag) s
        left join projects p on p.id = s.share_project
       where l.run_id = p_run
       group by 1, 2, 3, 4 order by (s.share_project is null), 2, 3;
  end if;
end $$;
