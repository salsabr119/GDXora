-- Payroll cost allocation: employees split over projects, posting by allocation, redistribution of posted runs
\set QUIET on
set client_min_messages = warning;
insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000000c1', 'alloc-owner@l.test',   '{"full_name":"Owner"}'),
  ('00000000-0000-0000-0000-0000000000c2', 'alloc-hr@l.test',      '{"full_name":"HR"}'),
  ('00000000-0000-0000-0000-0000000000c3', 'alloc-sales@l.test',   '{"full_name":"Sales"}'),
  ('00000000-0000-0000-0000-0000000000c4', 'alloc-finance@l.test', '{"full_name":"Finance"}');

-- the run's salary/GOSI expense in the ledger (all its journals) = its current snapshot
create or replace function t.ledger_matches_snapshot(p_run uuid) returns boolean language sql security definer set search_path = public as $$
  with snap as (
    select acc, prj, sum(v) v from (
      select a.account_key acc, a.project_id prj, a.amount v from payroll_line_allocations a
        join payroll_allocation_snapshots s on s.id = a.snapshot_id where s.run_id = p_run and s.is_current
      union all
      select 'gosi_expense', a.project_id, a.gosi_amount from payroll_line_allocations a
        join payroll_allocation_snapshots s on s.id = a.snapshot_id where s.run_id = p_run and s.is_current) x
     group by 1, 2 having sum(v) <> 0),
  led as (
    select a.system_key acc, jl.project_id prj, sum(jl.debit - jl.credit) v
      from journal_entries je join journal_lines jl on jl.entry_id = je.id join accounts a on a.id = jl.account_id
     where je.source_type = 'payroll' and je.source_id = p_run and a.system_key in ('salaries_expense', 'cost_labour', 'gosi_expense')
     group by 1, 2 having sum(jl.debit - jl.credit) <> 0)
  select (select count(*) from snap) > 0
     and not exists (select * from snap except select * from led) and not exists (select * from led except select * from snap)
$$;
-- the run's journal is exactly what 0017's post_payroll produced (the line's project at 100%)
create or replace function t.legacy_matches(p_run uuid) returns boolean language sql security definer set search_path = public as $$
  with f as (select coalesce((select labour_cost_to_projects from payroll_settings ps join payroll_runs r on r.org_id = ps.org_id where r.id = p_run), false) f),
  legacy as (
    select acc, prj, sum(v) v from (
      select case when f.f and l.project_id is not null then 'cost_labour' else 'salaries_expense' end acc, l.project_id prj, l.gross - l.other_deductions v
        from payroll_lines l, f where l.run_id = p_run
      union all
      select 'gosi_expense', l.project_id, l.gosi_employer from payroll_lines l where l.run_id = p_run) x
     group by 1, 2 having sum(v) <> 0),
  led as (
    select a.system_key acc, jl.project_id prj, sum(jl.debit - jl.credit) v
      from payroll_runs r join journal_lines jl on jl.entry_id = r.journal_entry_id join accounts a on a.id = jl.account_id
     where r.id = p_run and a.system_key in ('salaries_expense', 'cost_labour', 'gosi_expense')
     group by 1, 2 having sum(jl.debit - jl.credit) <> 0)
  select not exists (select * from legacy except select * from led) and not exists (select * from led except select * from legacy)
$$;
create or replace function t.payroll_journals(p_run uuid) returns int language sql security definer set search_path = public as $$
  select count(*)::int from journal_entries where source_type = 'payroll' and source_id = p_run
$$;
grant execute on all functions in schema t to authenticated;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);

-- ── a fresh company with three active projects, a finished one, four employees ──
select t.act('00000000-0000-0000-0000-0000000000c1', null);
insert into t.v select 'orgL', create_organization('شركة لام التجريبية', 'Lam Demo Co');
select t.act('00000000-0000-0000-0000-0000000000c1', (select id from t.v where k = 'orgL'));
select add_member('alloc-hr@l.test', 'hr', 'الموارد البشرية');
select add_member('alloc-sales@l.test', 'sales', 'المبيعات');
select add_member('alloc-finance@l.test', 'finance_manager', 'المدير المالي');

insert into projects (name_ar) values ('برج الشمال') returning id as p1 \gset
insert into projects (name_ar) values ('مجمع الجنوب') returning id as p2 \gset
insert into projects (name_ar) values ('محطة الشرق') returning id as p3 \gset
insert into projects (name_ar) values ('مشروع منتهٍ') returning id as px \gset
update projects set status = 'completed' where id = :'px';

select (save_employees(jsonb_build_array(jsonb_build_object('first_name_ar', 'مهندس', 'last_name_ar', 'المواقع', 'nationality', 'SA', 'hire_date', '2020-01-01',
          'basic_salary', 10000, 'housing_allowance', 2500, 'transport_allowance', 500, 'project_id', :'p3'))))[1] as e1 \gset
select (save_employees('[{"first_name_ar": "مشرف", "last_name_ar": "الموقع", "nationality": "EG", "hire_date": "2021-03-01", "basic_salary": 4000, "housing_allowance": 1000}]'))[1] as e2 \gset
select (save_employees(jsonb_build_array(jsonb_build_object('first_name_ar', 'فني', 'last_name_ar', 'كهرباء', 'nationality', 'IN', 'hire_date', '2022-01-01',
          'basic_salary', 3000, 'housing_allowance', 0, 'project_id', :'p1'))))[1] as e3 \gset
select (save_employees('[{"first_name_ar": "محاسب", "last_name_ar": "التكاليف", "nationality": "PK", "hire_date": "2022-01-01", "basic_salary": 1234.57, "housing_allowance": 0}]'))[1] as e4 \gset

-- revenue on the second project and no cost yet → no_cost_recorded
select create_journal('2026-06-15', 'دفعة مقدمة مجمع الجنوب', jsonb_build_array(
  jsonb_build_object('account_id', (select id from accounts where system_key = 'bank'), 'debit', 50000),
  jsonb_build_object('account_id', (select id from accounts where system_key = 'revenue_contracts'), 'credit', 50000, 'project_id', :'p2')), true);
select t.ok(exists (select 1 from project_health(:'p2') where code = 'no_cost_recorded'), 'revenue without cost → no_cost_recorded');

-- ── A. no allocations: posting is exactly as before ────────────────────
select generate_payroll('2026-07') as jul \gset
select approve_payroll(:'jul');
select post_payroll(:'jul') as jul_je \gset
select t.ok(t.legacy_matches(:'jul'), 'no allocations → the journal is the legacy one (default project at 100%, else general expense)');
select t.ok((select count(*) = 1 and bool_and(kind = 'post' and is_current and journal_entry_id = :'jul_je' and alloc_date = '2026-07-31')
               from payroll_allocation_snapshots where run_id = :'jul'), 'posting writes the snapshot, linked to the journal');
select t.ok((select project_id = :'p3' and pct = 100 and account_key = 'cost_labour' and amount = 13000 and gosi_amount = 1468.75
               from payroll_line_allocations where run_id = :'jul' and employee_id = :'e1'), 'snapshot: default project at 100%');
select t.ok((select project_id is null and account_key = 'salaries_expense' from payroll_line_allocations where run_id = :'jul' and employee_id = :'e2'),
            'snapshot: no project → general expense');
select t.ok(t.ledger_matches_snapshot(:'jul'), 'ledger = snapshot (July)');

-- ── B. master data rules (HR: payroll.manage) ─────────────────────────
select t.act('00000000-0000-0000-0000-0000000000c2', (select id from t.v where k = 'orgL'));
select t.ok(set_employee_allocations(:'e1', jsonb_build_array(
  jsonb_build_object('project_id', :'p1', 'pct', 60, 'valid_from', '2026-01-01'),
  jsonb_build_object('project_id', :'p2', 'pct', 40, 'valid_from', '2026-01-01', 'note', 'إشراف'))) = 2, 'site supervisor split 60/40');
select t.fails(format($$insert into employee_project_allocations (employee_id, project_id, pct, valid_from) values ('%s', '%s', 10, '2026-01-01')$$, :'e1', :'p3'),
               'cannot exceed 100%');
select t.fails(format($$insert into employee_project_allocations (employee_id, project_id, pct, valid_from) values ('%s', '%s', 10, '2026-12-01')$$, :'e1', :'p1'),
               'overlaps another allocation');
select t.fails(format($$update employee_project_allocations set pct = 50 where employee_id = '%s' and project_id = '%s'$$, :'e1', :'p2'), 'cannot exceed 100%');
select t.fails(format($$select set_employee_allocations('%s', '[{"project_id": "%s", "pct": 70, "valid_from": "2026-01-01"}, {"project_id": "%s", "pct": 40, "valid_from": "2026-01-01"}]')$$, :'e1', :'p1', :'p2'),
               'cannot exceed 100%');
select t.ok((select string_agg(pct::text, ',' order by pct desc) = '60.00,40.00' from employee_project_allocations where employee_id = :'e1'), 'rejected save changed nothing (all or nothing)');
select t.fails(format($$insert into employee_project_allocations (employee_id, project_id, pct) values ('%s', '%s', 50)$$, :'e3', :'px'), 'active project');
-- swapping the percentages in one save is fine (the 100% check runs on the saved result)
select set_employee_allocations(:'e1', (select jsonb_agg(jsonb_build_object('id', id, 'project_id', project_id, 'pct', 100 - pct, 'valid_from', valid_from, 'note', note) order by pct)
                                          from employee_project_allocations where employee_id = :'e1'));   -- 40 → 60 first: 120% half-way
select t.ok((select pct = 40 from employee_project_allocations where employee_id = :'e1' and project_id = :'p1'), 'swap 60/40 → 40/60 in one save');
select set_employee_allocations(:'e1', (select jsonb_agg(jsonb_build_object('id', id, 'project_id', project_id, 'pct', 100 - pct, 'valid_from', valid_from, 'note', note))
                                          from employee_project_allocations where employee_id = :'e1'));
-- a row kept on a project that has since finished stays editable; a new one is refused
select t.act('00000000-0000-0000-0000-0000000000c1', (select id from t.v where k = 'orgL'));
insert into projects (name_ar) values ('مشروع قصير') returning id as py \gset
select t.act('00000000-0000-0000-0000-0000000000c2', (select id from t.v where k = 'orgL'));
select set_employee_allocations(:'e3', jsonb_build_array(jsonb_build_object('project_id', :'py', 'pct', 50, 'valid_from', '2026-01-01', 'valid_to', '2026-03-31')));
select t.act('00000000-0000-0000-0000-0000000000c1', (select id from t.v where k = 'orgL'));
update projects set status = 'completed' where id = :'py';
select t.act('00000000-0000-0000-0000-0000000000c2', (select id from t.v where k = 'orgL'));
select t.ok(set_employee_allocations(:'e3', (select jsonb_agg(jsonb_build_object('id', id, 'project_id', project_id, 'pct', 50, 'valid_from', valid_from, 'valid_to', '2026-02-28'))
                                                from employee_project_allocations where employee_id = :'e3')) = 1, 'existing row on a finished project still editable');
select t.fails(format($$select set_employee_allocations('%s', '[{"project_id": "%s", "pct": 10, "valid_from": "2026-01-01", "valid_to": "2026-01-31"}]')$$, :'e3', :'py'), 'active project');
select set_employee_allocations(:'e3', '[]');
select t.fails(format($$insert into employee_project_allocations (employee_id, project_id, pct) values ('%s', '%s', 0)$$, :'e3', :'p1'), 'check constraint');
-- over time: 100% on P1 until July, then 80% on P2 (20% stays general) — ranges that do not overlap in time add up separately
select set_employee_allocations(:'e2', jsonb_build_array(
  jsonb_build_object('project_id', :'p1', 'pct', 100, 'valid_from', '2026-01-01', 'valid_to', '2026-07-31'),
  jsonb_build_object('project_id', :'p2', 'pct', 80, 'valid_from', '2026-08-01')));
select t.fails(format($$insert into employee_project_allocations (employee_id, project_id, pct, valid_from) values ('%s', '%s', 30, '2026-07-15')$$, :'e2', :'p3'),
               'cannot exceed 100%');
-- bulk screen path: thirds (99.99%) → rounding
select t.ok(save_cost_allocations('2026-01-01', jsonb_build_array(jsonb_build_object('employee_id', :'e4', 'allocations', jsonb_build_array(
  jsonb_build_object('project_id', :'p1', 'pct', 33.33), jsonb_build_object('project_id', :'p2', 'pct', 33.33), jsonb_build_object('project_id', :'p3', 'pct', 33.33))))) = 1,
  'bulk save');
select t.fails(format($$select redistribute_payroll_run('%s')$$, :'jul'), 'permission denied: payroll.approve');

-- ── no payroll rights: nothing visible, nothing allowed ──────────────
select t.act('00000000-0000-0000-0000-0000000000c3', (select id from t.v where k = 'orgL'));
select t.ok((select count(*) from employee_project_allocations) = 0 and (select count(*) from payroll_line_allocations) = 0
            and (select count(*) from payroll_allocation_snapshots) = 0, 'no payroll.view → allocations hidden');
select t.fails(format($$select set_employee_allocations('%s', '[]')$$, :'e1'), 'permission denied: payroll.manage');
select t.fails(format($$select save_cost_allocations('2026-01-01', '[]')$$), 'permission denied: payroll.manage');
select t.fails(format($$select redistribute_payroll_run('%s')$$, :'jul'), 'permission denied: payroll.approve');
select t.fails(format($$select * from payroll_run_allocation('%s')$$, :'jul'), 'permission denied: payroll.view');
select t.fails(format($$insert into employee_project_allocations (employee_id, project_id, pct) values ('%s', '%s', 10)$$, :'e3', :'p1'), 'row-level security');

-- ── C. August: posted by allocation ──────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000000c1', (select id from t.v where k = 'orgL'));
select generate_payroll('2026-08') as aug \gset
select t.ok((select source = 'preview' and sum(amount) over () = 13000 + 5000 + 3000 + 1234.57 from payroll_run_allocation(:'aug') limit 1), 'draft run: preview of the split');
select approve_payroll(:'aug');
select post_payroll(:'aug') as aug_je \gset
select t.ok((select total = (select sum(gross - other_deductions) + sum(gosi_employer) from payroll_lines where run_id = :'aug')
               and status = 'posted' from journal_entries where id = :'aug_je'), 'journal total unchanged');
select t.ok((select sum(debit) = sum(credit) from journal_lines where entry_id = :'aug_je'), 'journal balanced');
select t.ok((select string_agg(format('%s:%s:%s:%s', p.name_ar, a.pct, a.amount, a.gosi_amount), ',' order by a.pct desc)
               = 'برج الشمال:60.00:7800.00:881.25,مجمع الجنوب:40.00:5200.00:587.50'
               from payroll_line_allocations a join projects p on p.id = a.project_id where a.run_id = :'aug' and a.employee_id = :'e1'),
            '60/40 split of salary and employer GOSI');
select t.ok((select count(*) = 2 and sum(amount) filter (where project_id = :'p2' and account_key = 'cost_labour') = 4000
                 and sum(amount) filter (where project_id is null and account_key = 'salaries_expense' and pct = 20) = 1000
                 and sum(gosi_amount) filter (where project_id is null) = 20
               from payroll_line_allocations where run_id = :'aug' and employee_id = :'e2'), 'remainder 20% stays general expense');
select t.ok((select count(*) = 1 and bool_and(project_id = :'p1' and pct = 100 and amount = 3000)
               from payroll_line_allocations where run_id = :'aug' and employee_id = :'e3'), 'employee without allocations → default project at 100%');
select t.ok((select string_agg(amount::text, ',' order by amount) = '0.12,411.48,411.48,411.49' and sum(amount) = 1234.57 and sum(gosi_amount) = 30
               from payroll_line_allocations where run_id = :'aug' and employee_id = :'e4'), 'rounding: the cent goes to the largest share, the line is matched exactly');
select t.ok(not exists (select 1 from payroll_lines l where l.run_id = :'aug' and (l.gross - l.other_deductions, l.gosi_employer)
                        <> (select sum(amount), sum(gosi_amount) from payroll_line_allocations a where a.line_id = l.id)), 'every line split exactly');
select t.ok((select sum(jl.debit) from journal_lines jl join accounts a on a.id = jl.account_id
              where jl.entry_id = :'aug_je' and a.system_key = 'salaries_expense' and jl.project_id is null) = 1000.12, 'general salaries = remainders');
select t.ok((select sum(jl.debit) from journal_lines jl join accounts a on a.id = jl.account_id
              where jl.entry_id = :'aug_je' and a.system_key = 'cost_labour' and jl.project_id = :'p2') = 5200 + 4000 + 411.48
            or (select sum(jl.debit) from journal_lines jl join accounts a on a.id = jl.account_id
              where jl.entry_id = :'aug_je' and a.system_key = 'cost_labour' and jl.project_id = :'p2') = 5200 + 4000 + 411.49, 'project labour cost per project');
select t.ok(t.ledger_matches_snapshot(:'aug'), 'ledger = snapshot (August)');
select t.ok(not exists (select 1 from project_health(:'p2') where code = 'no_cost_recorded'), 'allocated payroll clears no_cost_recorded');
select t.ok((select source = 'snapshot' from payroll_run_allocation(:'aug') limit 1)
            and (select sum(amount) from payroll_run_allocation(:'aug')) = 22234.57, 'posted run: totals from the snapshot');

-- ── D. redistribute the July run with the current allocations ─────────
select t.act('00000000-0000-0000-0000-0000000000c4', (select id from t.v where k = 'orgL'));
select redistribute_payroll_run(:'jul') as adj1 \gset
select t.ok((select source_type = 'payroll' and source_id = :'jul' and status = 'posted' and entry_date = '2026-07-31' from journal_entries where id = :'adj1'),
            'one adjusting journal on the run date');
select t.ok((select sum(debit) = sum(credit) from journal_lines where entry_id = :'adj1'), 'adjusting journal balanced');
select t.ok((select sum(jl.credit - jl.debit) from journal_lines jl join accounts a on a.id = jl.account_id
              where jl.entry_id = :'adj1' and a.system_key = 'cost_labour' and jl.project_id = :'p3') = 13000 - 411.48
            or (select sum(jl.credit - jl.debit) from journal_lines jl join accounts a on a.id = jl.account_id
              where jl.entry_id = :'adj1' and a.system_key = 'cost_labour' and jl.project_id = :'p3') = 13000 - 411.49, 'reclassified out of the default project');
select t.ok(t.ledger_matches_snapshot(:'jul'), 'ledger = new snapshot (July)');
select t.ok((select string_agg(format('%s:%s:%s', version, kind, is_current), ',' order by version) = '1:post:f,2:redistribution:t'
               and bool_and(journal_entry_id is not null) from payroll_allocation_snapshots where run_id = :'jul'), 'history kept: posted version and current version');
select t.ok((select journal_entry_id = :'adj1' from payroll_allocation_snapshots where run_id = :'jul' and is_current), 'current snapshot names the adjusting journal');
select t.ok(redistribute_payroll_run(:'jul') is null and t.payroll_journals(:'jul') = 2
            and (select count(*) from payroll_allocation_snapshots where run_id = :'jul') = 2, 'idempotent: nothing changed → nothing posted');
select t.ok(redistribute_payroll_run(:'aug') is null and t.payroll_journals(:'aug') = 1, 'a run posted with the current split needs no adjustment');
select t.fails(format($$select redistribute_payroll_run('%s')$$, :'aug_je'), 'posted payroll run not found');

-- ── E. the split changes from July → second adjustment ───────────────
select t.act('00000000-0000-0000-0000-0000000000c2', (select id from t.v where k = 'orgL'));
select save_cost_allocations('2026-07-01', jsonb_build_array(jsonb_build_object('employee_id', :'e1', 'allocations', jsonb_build_array(
  jsonb_build_object('project_id', :'p1', 'pct', 100)))));
select t.ok((select string_agg(format('%s:%s:%s', pct, valid_from, coalesce(valid_to::text, '-')), ',' order by valid_from, pct)
               = '40.00:2026-01-01:2026-06-30,60.00:2026-01-01:2026-06-30,100.00:2026-07-01:-' from employee_project_allocations where employee_id = :'e1'),
            'bulk save ends the running split the day before and starts the new one');
select t.act('00000000-0000-0000-0000-0000000000c1', (select id from t.v where k = 'orgL'));
select redistribute_payroll_run(:'jul') as adj2 \gset
select t.ok(:'adj2' <> :'adj1' and t.payroll_journals(:'jul') = 3 and t.ledger_matches_snapshot(:'jul'), 'second adjustment brings July to the new split');
select t.ok((select amount = 13000 and project_id = :'p1' from payroll_line_allocations a join payroll_allocation_snapshots s on s.id = a.snapshot_id
              where s.run_id = :'jul' and s.is_current and a.employee_id = :'e1'), 'July: supervisor fully on P1');
select redistribute_payroll_run(:'aug');
select t.ok(t.payroll_journals(:'aug') = 2 and t.ledger_matches_snapshot(:'aug'), 'August redistributed too');

-- ── F. closed period → refused, like every posting ───────────────────
insert into fiscal_periods (name, start_date, end_date) values ('2026-07', '2026-07-01', '2026-07-31') on conflict do nothing;
select close_period((select id from fiscal_periods where start_date = '2026-07-01'));
select save_cost_allocations('2026-07-01', jsonb_build_array(jsonb_build_object('employee_id', :'e1', 'allocations', jsonb_build_array(
  jsonb_build_object('project_id', :'p2', 'pct', 100)))));
select t.fails(format($$select redistribute_payroll_run('%s')$$, :'jul'), 'cannot be redistributed: the period is closed');
select t.ok(t.payroll_journals(:'jul') = 3 and (select count(*) from payroll_allocation_snapshots where run_id = :'jul') = 3, 'nothing written for the closed period');

-- ── G. labour_cost_to_projects off → general salaries, still tagged per project ──
update payroll_settings set labour_cost_to_projects = false;
select create_extra_payroll('2026-08', 'bonus', null, array[:'e1', :'e3']::uuid[]) as bonus \gset
update payroll_lines set additions = 1000 where run_id = :'bonus';
select approve_payroll(:'bonus');
select post_payroll(:'bonus') as bonus_je \gset
select t.ok((select count(*) = 0 from journal_lines jl join accounts a on a.id = jl.account_id where jl.entry_id = :'bonus_je' and a.system_key = 'cost_labour')
            and (select sum(jl.debit) = 2000 from journal_lines jl join accounts a on a.id = jl.account_id where jl.entry_id = :'bonus_je' and a.system_key = 'salaries_expense'),
            'flag off: everything on general salaries');
select t.ok(t.ledger_matches_snapshot(:'bonus'), 'ledger = snapshot (bonus run)');
update payroll_settings set labour_cost_to_projects = true;

-- ── H. approval workflow on: posting still needs every approval ─────
select set_approval_workflow('payroll_run', true);
select generate_payroll('2026-10') as oct \gset
select t.fails(format($$select approve_payroll('%s')$$, :'oct'), 'every department must approve');
select t.fails(format($$select post_payroll('%s')$$, :'oct'), 'approved payroll run not found');
select submit_for_approval('payroll_run', :'oct') as orq \gset
select t.ok(decide_approval(:'orq', true) = 'approved', 'run approved through the workflow');
select approve_payroll(:'oct');
select post_payroll(:'oct');
select t.ok(t.ledger_matches_snapshot(:'oct') and (select count(*) = 1 from payroll_line_allocations where run_id = :'oct' and employee_id = :'e1' and project_id = :'p2'),
            'approved run posted by allocation');
select set_approval_workflow('payroll_run', false);

-- ── I. tenant isolation ───────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-00000000000a', (select id from t.v where k = 'orgA'));
select t.ok((select count(*) from employee_project_allocations where org_id = (select id from t.v where k = 'orgL')) = 0
            and (select count(*) from payroll_line_allocations where org_id = (select id from t.v where k = 'orgL')) = 0, 'other company sees nothing');
select t.fails(format($$select redistribute_payroll_run('%s')$$, :'jul'), 'posted payroll run not found');
select t.fails(format($$select set_employee_allocations('%s', '[]')$$, :'e1'), 'employee not found');
select t.fails(format($$select * from payroll_run_allocation('%s')$$, :'jul'), 'payroll run not found');
select t.fails(format($$insert into employee_project_allocations (org_id, employee_id, project_id, pct) values ('%s', '%s', '%s', 10)$$,
               (select id from t.v where k = 'orgL'), :'e1', :'p1'), 'row-level security');
select t.fails(format($$insert into employee_project_allocations (employee_id, project_id, pct) values ((select id from employees limit 1), '%s', 10)$$, :'p1'),
               'active project of this company');
-- runs posted by the earlier tests (no allocations anywhere) kept the legacy journal
select t.ok((select bool_and(t.legacy_matches(id)) and count(*) > 0 from payroll_runs where status = 'posted'), 'org A: every posted run is the legacy journal');
reset role;
select t.ok((select bool_and(t.legacy_matches(r.id)) and count(*) >= 3 from payroll_runs r
              where r.status = 'posted' and r.org_id <> (select id from t.v where k = 'orgL')), 'every other company: legacy journals unchanged');
\echo '  ✓ cost allocation: 60/40 splits, remainder to general expense, rounding, redistribution (idempotent, closed periods), approvals, isolation'
