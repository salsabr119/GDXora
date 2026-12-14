-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0046 — Attendance (الحضور والانصراف), timesheets (جداول الساعات)
--                 and signed mobile punches with geofences
-- ════════════════════════════════════════════════════════════════════════
-- 1. Work calendars and shifts
--    • work_calendars: one per company (branch_id NULL) and optionally one per
--      branch: working weekdays (0 = Sunday … 6 = Saturday; Saudi default
--      Sun–Thu, Fri/Sat weekend), daily hours (default 8) and a default shift.
--      No calendar → Sun–Thu, 8 hours, no shift.
--    • ramadan_periods: date ranges entered by the company each year with the
--      reduced daily hours (default 6 — Labour Law art. 98, for Muslim
--      employees; employees.ramadan_reduced_hours = false opts one out).
--    • public_holidays: date ranges per company (branch NULL) or branch. Only
--      the fixed-date days are seeded, for the current year: Founding Day
--      (22 Feb) and National Day (23 Sep). The Eids follow the Hijri calendar
--      and are entered by the company.
--    • work_shifts: start / end (an end at or before the start crosses
--      midnight), unpaid break minutes, grace minutes for lateness.
--      employees.shift_id → shift; else the calendar's default shift.
-- 2. Punches and the computed day
--    • attendance_punches: any number per employee per day (first in / last
--      out); source manual | import | api | mobile; unique per employee and
--      instant (imports and API retries are idempotent). work_date: given, or
--      the Riyadh date (a punch before end+4h of an overnight shift belongs to
--      the previous day). Mobile punches carry location, device and review
--      flags; flagged / rejected punches do not count until HR accepts them.
--    • attendance_adjustments: per employee per day — excused absence and the
--      approved overtime minutes.
--    • _attendance_days(): the status is computed, never stored:
--        on_leave (approved leave) > holiday > weekend > no punch: absent
--        (day passed; excused when marked) > one punch: incomplete > late
--        (first in after start + grace: minutes from the start) > early_leave
--        (last out before the expected end) > present.
--      expected = shift length − break (no shift: calendar hours), in Ramadan
--      at most the Ramadan hours; worked = last out − first in − break;
--      overtime = worked − expected on a working day, all worked minutes on a
--      weekend / holiday. Minutes are whole (floor).
-- 3. Timesheets: weekly (Sunday) per employee, hours per day split by project
--    (+ optional BOQ item / cost code); a day's total ≤ the worked minutes
--    recorded by attendance. Entered by attendance.manage, or by a project
--    manager (projects.manage + projects.manager_employee_id = their employee
--    record) for the employees of their projects, on their projects only.
--    Approval through the generic engine (0028) as doc type `timesheet`:
--    one parallel step per approver — the project's manager, else the
--    employee's unit head, else holders of timesheets.approve; never the
--    submitter. Workflow off → submitting approves.
-- 4. Payroll (attendance_settings.payroll_enabled — «احتساب الحضور في الرواتب»):
--    _payroll_add_line (0017) adds, on regular runs: unexcused absence days to
--    the unpaid days (same 30-day basis as unpaid leave); approved overtime
--    as the line's overtime = minutes × basic ÷ (30 × 8 × 60) × 1.5 (art. 107;
--    divisors and rate are settings); optional late deduction = minutes ×
--    basic ÷ (30 × 8 × 60) into other deductions. Cost allocation:
--    _payroll_line_shares (0033) splits a line by the approved timesheet hours
--    of the period per project when there are any, else as before (% table,
--    else the default project). The snapshot (0043 _payroll_write_snapshot)
--    records the basis. post_payroll is unchanged (it posts the snapshot).
-- 5. Reports, attention items (0044 + two), attendance_today() for the HR
--    dashboard.
-- 6. Mobile punches (server side): attendance_sites (geofences),
--    attendance_devices (one bound device per user, ECDSA P-256 public key),
--    attendance_challenges (single-use nonce, 60 s). The signature is
--    verified in the API (node crypto); the service-role-only SQL function
--    consumes the nonce and applies geofence, accuracy, duplicate, clock-skew,
--    impossible-travel and mock-location rules. Platform ios / android only
--    (web refused unless attendance_settings.allow_web_punch, for testing). See docs/SECURITY.md.
--    The employee portal reads my_attendance() / my_attendance_summary() (own records only).
-- 7. Permissions attendance.view / attendance.manage / timesheets.approve /
--    attendance.devices; branch scope (0043 pattern) on every new table.
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. permissions ──────────────────────────────────────────────────────
insert into permissions (key, module, name_ar, name_en) values
  ('attendance.view',    'attendance', 'عرض الحضور والانصراف وجداول الساعات',      'View attendance and timesheets'),
  ('attendance.manage',  'attendance', 'إدارة الحضور والدوام وجداول الساعات',      'Manage attendance, work calendars and timesheets'),
  ('timesheets.approve', 'attendance', 'اعتماد جداول الساعات',                      'Approve timesheets'),
  ('attendance.devices', 'attendance', 'إدارة أجهزة البصمة ومواقع الحضور',          'Manage punch devices and work sites')
on conflict do nothing;

-- 0044 default_role_permissions + attendance: HR views and manages attendance; the administrator
-- holds everything ('%'); viewers get attendance.view from '%.view'. Project managers keep projects.%
-- only — they enter and read timesheets of their projects through projects.manage / projects.view.
create or replace function default_role_permissions()
returns table (role_key text, pattern text) language sql immutable as $$
  values ('admin', '%'),
    ('accountant', 'accounting.view'), ('accountant', 'accounting.manage'), ('accountant', 'accounting.post'),
    ('accountant', 'sales.view'), ('accountant', 'sales.manage'), ('accountant', 'sales.issue'),
    ('accountant', 'finance.view'), ('accountant', 'finance.manage'),
    ('finance_manager', 'accounting.%'), ('finance_manager', 'sales.%'), ('finance_manager', 'finance.%'),
    ('finance_manager', 'payroll.view'), ('finance_manager', 'payroll.approve'), ('finance_manager', 'audit.view'),
    ('finance_manager', 'approvals.view'), ('finance_manager', 'approvals.billing'),
    ('finance_manager', 'commissions.%'),
    ('finance_manager', 'purchasing.view'), ('finance_manager', 'purchasing.approve'), ('finance_manager', 'purchasing.override'),
    ('sales', 'sales.view'), ('sales', 'sales.manage'), ('sales', 'sales.issue'),
    ('project_manager', 'projects.%'),
    ('hr', 'hr.%'), ('hr', 'payroll.view'), ('hr', 'payroll.manage'),
    ('hr', 'attendance.view'), ('hr', 'attendance.manage'),
    ('viewer', '%.view')
$$;
insert into role_permissions (org_id, role_key, perm_key)
select r.org_id, r.key, p.perm from roles r
  join (values ('admin', 'attendance.view'), ('admin', 'attendance.manage'), ('admin', 'timesheets.approve'), ('admin', 'attendance.devices'),
               ('hr', 'attendance.view'), ('hr', 'attendance.manage'), ('viewer', 'attendance.view')) p(role_key, perm)
    on p.role_key = r.key
on conflict do nothing;

-- ── 2. settings ─────────────────────────────────────────────────────────
create table attendance_settings (
  org_id                    uuid primary key references organizations(id) on delete cascade,
  payroll_enabled           boolean not null default false,          -- احتساب الحضور في الرواتب
  overtime_rate             numeric(4,2) not null default 1.5 check (overtime_rate >= 1),
  hourly_month_days         numeric(5,2) not null default 30 check (hourly_month_days > 0),
  hourly_day_hours          numeric(4,2) not null default 8 check (hourly_day_hours > 0),
  late_deduction            boolean not null default false,
  overtime_auto_approve     boolean not null default false,
  geo_max_accuracy_m        int not null default 100 check (geo_max_accuracy_m between 5 and 5000),
  device_approval           boolean not null default false,          -- every new device waits for an administrator
  mock_location             text not null default 'reject' check (mock_location in ('reject', 'flag')),
  punch_dedupe_minutes      int not null default 2 check (punch_dedupe_minutes between 0 and 120),
  location_retention_months int not null default 24 check (location_retention_months between 1 and 120),
  allow_web_punch           boolean not null default false,          -- testing / development only: punches come from the native app
  updated_at                timestamptz not null default now()
);
alter table attendance_settings enable row level security;
create policy attendance_settings_read on attendance_settings for select to authenticated
  using (org_id = (select current_org_id()));
revoke insert, update, delete on attendance_settings from anon, authenticated;   -- set_attendance_settings()

create or replace function set_attendance_settings(p jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('attendance.manage'); s attendance_settings%rowtype;
begin
  if p ?| array['payroll_enabled', 'overtime_rate', 'hourly_month_days', 'hourly_day_hours', 'late_deduction'] then
    perform require_perm('payroll.manage');       -- what changes pay needs the payroll permission too
  end if;
  if p ?| array['device_approval', 'geo_max_accuracy_m', 'mock_location', 'location_retention_months', 'allow_web_punch'] then
    perform require_perm('attendance.devices');
  end if;
  insert into attendance_settings (org_id) values (v_org) on conflict do nothing;
  select * into s from attendance_settings where org_id = v_org;
  s := jsonb_populate_record(s, p - 'org_id' - 'updated_at');
  update attendance_settings set
    payroll_enabled = s.payroll_enabled, overtime_rate = s.overtime_rate, hourly_month_days = s.hourly_month_days,
    hourly_day_hours = s.hourly_day_hours, late_deduction = s.late_deduction, overtime_auto_approve = s.overtime_auto_approve,
    geo_max_accuracy_m = s.geo_max_accuracy_m, device_approval = s.device_approval, mock_location = s.mock_location,
    punch_dedupe_minutes = s.punch_dedupe_minutes, location_retention_months = s.location_retention_months,
    allow_web_punch = s.allow_web_punch, updated_at = now()
   where org_id = v_org;
  perform log_audit(v_org, 'attendance.settings', 'attendance_settings', v_org::text, p);
end $$;

-- ── 3. calendars, Ramadan, holidays, shifts ─────────────────────────────
create table work_shifts (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references organizations(id) on delete cascade,
  branch_id      uuid,                                      -- null: every branch
  code           text not null,
  name_ar        text not null,
  name_en        text,
  start_time     time not null,
  end_time       time not null,                             -- ≤ start: ends the next day
  break_minutes  int not null default 0 check (break_minutes between 0 and 600),
  grace_minutes  int not null default 15 check (grace_minutes between 0 and 240),
  active         boolean not null default true,
  created_at     timestamptz not null default now(),
  unique (org_id, code),
  foreign key (org_id, branch_id) references branches(org_id, id),
  check (start_time <> end_time)
);

create table work_calendars (
  id               uuid primary key default gen_random_uuid(),
  org_id           uuid not null references organizations(id) on delete cascade,
  branch_id        uuid,                                    -- null: the company calendar
  week_days        smallint[] not null default '{0,1,2,3,4}',
  daily_hours      numeric(4,2) not null default 8 check (daily_hours > 0 and daily_hours <= 24),
  default_shift_id uuid references work_shifts(id) on delete set null,
  updated_at       timestamptz not null default now(),
  unique nulls not distinct (org_id, branch_id),
  foreign key (org_id, branch_id) references branches(org_id, id),
  check (cardinality(week_days) between 1 and 7 and week_days <@ '{0,1,2,3,4,5,6}'::smallint[])
);

create table ramadan_periods (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references organizations(id) on delete cascade,
  start_date  date not null,
  end_date    date not null,
  hours       numeric(4,2) not null default 6 check (hours > 0 and hours <= 24),
  created_at  timestamptz not null default now(),
  check (end_date >= start_date and end_date - start_date <= 31)
);

create table public_holidays (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references organizations(id) on delete cascade,
  branch_id   uuid,                                         -- null: every branch
  start_date  date not null,
  end_date    date not null,
  name_ar     text not null,
  name_en     text,
  created_at  timestamptz not null default now(),
  foreign key (org_id, branch_id) references branches(org_id, id),
  check (end_date >= start_date and end_date - start_date <= 31)
);
create index on public_holidays(org_id, start_date);

alter table employees
  add column shift_id uuid references work_shifts(id) on delete set null,
  add column ramadan_reduced_hours boolean not null default true,   -- art. 98 (Muslim employees)
  add column attendance_exempt boolean not null default false;      -- not tracked: no absence / lateness in payroll or alerts
alter table projects add column manager_employee_id uuid references employees(id) on delete set null;

-- same-company references
create or replace function attendance_refs_check()
returns trigger language plpgsql security definer set search_path = public as $$
declare j jsonb := to_jsonb(new);
begin
  if tg_table_name = 'employees' and (j ->> 'shift_id') is not null
     and not exists (select 1 from work_shifts where id = (j ->> 'shift_id')::uuid and org_id = (j ->> 'org_id')::uuid) then
    raise exception 'shift not found';
  elsif tg_table_name = 'projects' and (j ->> 'manager_employee_id') is not null
     and not exists (select 1 from employees where id = (j ->> 'manager_employee_id')::uuid and org_id = (j ->> 'org_id')::uuid) then
    raise exception 'project manager employee not found';
  elsif tg_table_name = 'work_calendars' and (j ->> 'default_shift_id') is not null
     and not exists (select 1 from work_shifts where id = (j ->> 'default_shift_id')::uuid and org_id = (j ->> 'org_id')::uuid) then
    raise exception 'shift not found';
  elsif tg_table_name = 'ramadan_periods' and exists (
      select 1 from ramadan_periods r where r.org_id = (j ->> 'org_id')::uuid and r.id <> (j ->> 'id')::uuid
         and r.start_date <= (j ->> 'end_date')::date and r.end_date >= (j ->> 'start_date')::date) then
    raise exception 'Ramadan periods cannot overlap';
  end if;
  return new;
end $$;
create trigger employees_zref before insert or update of shift_id on employees
  for each row execute function attendance_refs_check();
create trigger projects_zref before insert or update of manager_employee_id on projects
  for each row execute function attendance_refs_check();
create trigger work_calendars_zref before insert or update on work_calendars
  for each row execute function attendance_refs_check();
create trigger ramadan_periods_zref before insert or update on ramadan_periods
  for each row execute function attendance_refs_check();
revoke execute on function attendance_refs_check() from public, anon, authenticated;

select apply_org_policies('work_shifts',     'attendance.view', 'attendance.manage');
select apply_org_policies('work_calendars',  'attendance.view', 'attendance.manage');
select apply_org_policies('ramadan_periods', 'attendance.view', 'attendance.manage');
select apply_org_policies('public_holidays', 'attendance.view', 'attendance.manage');
create trigger work_calendars_upd_at before update on work_calendars for each row execute function set_updated_at();

-- ── 4. punches, adjustments ─────────────────────────────────────────────
create table attendance_sites (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references organizations(id) on delete cascade,
  branch_id   uuid,                                         -- null: every branch
  project_id  uuid references projects(id) on delete set null,
  name        text not null,
  lat         double precision not null check (lat between -90 and 90),
  lng         double precision not null check (lng between -180 and 180),
  radius_m    int not null default 150 check (radius_m between 10 and 10000),
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  foreign key (org_id, branch_id) references branches(org_id, id)
);
-- employees limited to some sites; an employee with no row may punch at any active site of their branch
create table attendance_site_employees (
  org_id      uuid not null references organizations(id) on delete cascade,
  site_id     uuid not null references attendance_sites(id) on delete cascade,
  employee_id uuid not null references employees(id) on delete cascade,
  primary key (site_id, employee_id)
);
create index on attendance_site_employees(employee_id);

create table attendance_devices (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references organizations(id) on delete cascade,
  user_id       uuid not null,
  employee_id   uuid not null references employees(id) on delete cascade,
  public_key    text not null,                              -- ECDSA P-256, SPKI DER, base64
  label         text,
  platform      text not null check (platform in ('ios', 'android', 'web')),
  user_agent    text,
  status        text not null default 'active' check (status in ('pending', 'active', 'rejected', 'revoked')),
  registered_at timestamptz not null default now(),
  decided_by    uuid,
  decided_at    timestamptz,
  revoked_by    uuid,
  revoked_at    timestamptz,
  revoke_reason text,
  last_used_at  timestamptz
);
-- one bound (or waiting) device per user and company
create unique index attendance_devices_one on attendance_devices(org_id, user_id) where status in ('pending', 'active');
create index on attendance_devices(org_id, status);

create table attendance_challenges (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references organizations(id) on delete cascade,
  user_id     uuid not null,
  device_id   uuid not null references attendance_devices(id) on delete cascade,
  nonce       text not null unique,
  created_at  timestamptz not null default now(),
  expires_at  timestamptz not null,
  used_at     timestamptz
);
create index on attendance_challenges(expires_at);

create table attendance_punches (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references organizations(id) on delete cascade,
  employee_id   uuid not null references employees(id) on delete cascade,
  punched_at    timestamptz not null,
  work_date     date not null,
  punch_type    text check (punch_type in ('in', 'out')),
  source        text not null default 'manual' check (source in ('manual', 'import', 'api', 'mobile')),
  device_ref    text,                                      -- biometric terminal id (API)
  device_id     uuid references attendance_devices(id) on delete set null,   -- mobile
  site_id       uuid references attendance_sites(id) on delete set null,
  lat           double precision,                          -- stored only at punch time; cleared after the retention period
  lng           double precision,
  accuracy_m    double precision,
  distance_m    double precision,
  client_ts     timestamptz,
  flags         text[] not null default '{}',
  review_status text not null default 'ok' check (review_status in ('ok', 'flagged', 'accepted', 'rejected')),
  review_note   text,
  reviewed_by   uuid,
  reviewed_at   timestamptz,
  created_by    uuid default auth.uid(),
  created_at    timestamptz not null default now(),
  unique (employee_id, punched_at)
);
create index on attendance_punches(org_id, work_date);
create index on attendance_punches(employee_id, work_date);
create index on attendance_punches(org_id, review_status) where review_status = 'flagged';

create table attendance_adjustments (
  id                  uuid primary key default gen_random_uuid(),
  org_id              uuid not null references organizations(id) on delete cascade,
  employee_id         uuid not null references employees(id) on delete cascade,
  work_date           date not null,
  excused             boolean not null default false,
  note                text,
  ot_approved_minutes int check (ot_approved_minutes >= 0),
  ot_approved_by      uuid,
  ot_approved_at      timestamptz,
  updated_at          timestamptz not null default now(),
  unique (employee_id, work_date)
);

-- a punch's work day: the Riyadh date; on an overnight shift a punch before end + 4 h is the previous day's
create or replace function attendance_punch_fill()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_local timestamp; s record;
begin
  if not exists (select 1 from employees where id = new.employee_id and org_id = new.org_id) then
    raise exception 'employee not found';
  end if;
  if new.work_date is null then
    v_local := new.punched_at at time zone 'Asia/Riyadh';
    new.work_date := v_local::date;
    select sh.start_time, sh.end_time into s
      from employees e
      left join lateral (select c.default_shift_id from work_calendars c
                          where c.org_id = e.org_id and (c.branch_id = e.branch_id or c.branch_id is null)
                          order by c.branch_id nulls last limit 1) cal on true
      join work_shifts sh on sh.id = coalesce(e.shift_id, cal.default_shift_id)
     where e.id = new.employee_id;
    if s.end_time is not null and s.end_time <= s.start_time and s.end_time < time '20:00'
       and v_local::time < s.end_time + interval '4 hours' then
      new.work_date := new.work_date - 1;
    end if;
  end if;
  return new;
end $$;
create trigger attendance_punches_fill before insert on attendance_punches
  for each row execute function attendance_punch_fill();
revoke execute on function attendance_punch_fill() from public, anon, authenticated;

select apply_org_policies('attendance_sites',          'attendance.view',    'attendance.devices');
select apply_org_policies('attendance_site_employees', 'attendance.view',    'attendance.devices');
select apply_org_policies('attendance_devices',        'attendance.devices', 'attendance.devices');
select apply_org_policies('attendance_punches',        'attendance.view',    'attendance.manage');
select apply_org_policies('attendance_adjustments',    'attendance.view',    'attendance.manage');
alter table attendance_challenges enable row level security;            -- service role only (no policy)
revoke all on attendance_challenges from anon, authenticated;
-- punches, adjustments and devices change only through the functions below
revoke insert, update, delete on attendance_punches, attendance_adjustments, attendance_devices from anon, authenticated;
create trigger attendance_adjustments_upd_at before update on attendance_adjustments for each row execute function set_updated_at();

-- ── 5. timesheets ───────────────────────────────────────────────────────
create table timesheets (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references organizations(id) on delete cascade,
  employee_id   uuid not null references employees(id) on delete cascade,
  week_start    date not null check (extract(dow from week_start) = 0),   -- Sunday
  status        text not null default 'draft' check (status in ('draft', 'submitted', 'approved', 'rejected')),
  total_hours   numeric(7,2) not null default 0,
  submitted_at  timestamptz,
  approved_at   timestamptz,
  approved_by   uuid,
  approved_name text,
  decision_note text,
  created_by    uuid default auth.uid(),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (employee_id, week_start)
);
create index on timesheets(org_id, status);

create table timesheet_entries (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references organizations(id) on delete cascade,
  timesheet_id uuid not null references timesheets(id) on delete cascade,
  employee_id  uuid not null references employees(id) on delete cascade,
  work_date    date not null,
  project_id   uuid not null references projects(id),
  boq_item_id  uuid references project_boq_items(id) on delete set null,
  cost_code    text,
  hours        numeric(5,2) not null check (hours > 0 and hours <= 24),
  note         text
);
create index on timesheet_entries(timesheet_id);
create index on timesheet_entries(employee_id, work_date);
create index on timesheet_entries(org_id, project_id, work_date);

select apply_org_policies('timesheets',        'attendance.view', 'attendance.manage');
select apply_org_policies('timesheet_entries', 'attendance.view', 'attendance.manage');
revoke insert, update, delete on timesheets, timesheet_entries from anon, authenticated;
create trigger timesheets_upd_at before update on timesheets for each row execute function set_updated_at();

-- ── 6. branch scope (0043 pattern) ──────────────────────────────────────
-- employee rows: the employee's branch; configuration rows: their branch, NULL = every branch (readable by all)
do $$
declare r record;
begin
  for r in select * from (values
    ('attendance_punches'), ('attendance_adjustments'), ('timesheets'), ('timesheet_entries'),
    ('attendance_devices'), ('attendance_site_employees')
  ) as t(tbl) loop
    execute format('create policy %1$s_branch_scope on %1$I as restrictive for all to authenticated
                      using ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]))
                      with check ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]))', r.tbl);
    execute format('create trigger %1$s_zzscope before insert or update or delete on %1$I
                      for each row execute function branch_scope_guard(%2$L)', r.tbl, 'employee');
  end loop;
  for r in select * from (values ('work_shifts'), ('work_calendars'), ('public_holidays'), ('attendance_sites')) as t(tbl) loop
    execute format('create policy %1$s_branch_scope on %1$I as restrictive for all to authenticated
                      using ((select branch_scope()) is null or branch_id is null or branch_id = any((select branch_scope())::uuid[]))
                      with check ((select branch_scope()) is null or branch_id = any((select branch_scope())::uuid[]))', r.tbl);
    execute format('create trigger %1$s_zzscope before insert or update or delete on %1$I
                      for each row execute function branch_scope_guard(%2$L)', r.tbl, 'self');
  end loop;
end $$;

-- ── 7. seeding: settings + the fixed-date holidays of the current year ──
create or replace function _attendance_seed(p_org uuid)
returns void language plpgsql security definer set search_path = public as $$
declare y int := extract(year from local_today())::int;
begin
  insert into attendance_settings (org_id) values (p_org) on conflict do nothing;
  insert into public_holidays (org_id, start_date, end_date, name_ar, name_en)
  select p_org, d, d, n_ar, n_en
    from (values (make_date(y, 2, 22), 'يوم التأسيس', 'Founding Day'),
                 (make_date(y, 9, 23), 'اليوم الوطني', 'National Day')) v(d, n_ar, n_en)
   where not exists (select 1 from public_holidays h where h.org_id = p_org and h.start_date = v.d);
end $$;
revoke execute on function _attendance_seed(uuid) from public, anon, authenticated;
select _attendance_seed(id) from organizations;

create or replace function organizations_attendance_seed()
returns trigger language plpgsql security definer set search_path = public as $$
begin perform _attendance_seed(new.id); return null; end $$;
create trigger organizations_zattendance after insert on organizations
  for each row execute function organizations_attendance_seed();
revoke execute on function organizations_attendance_seed() from public, anon, authenticated;

-- ── 8. the computed day ─────────────────────────────────────────────────
-- every day of [p_from, p_to] for each employee in service on it (security definer: callers check access)
create or replace function _attendance_days(p_org uuid, p_from date, p_to date, p_employees uuid[] default null)
returns table (employee_id uuid, work_date date, branch_id uuid, day_type text, holiday_name text, leave_type text,
               ramadan boolean, shift_id uuid, expected_minutes int, first_in timestamptz, last_out timestamptz,
               punches int, worked_minutes int, late_minutes int, early_minutes int, overtime_minutes int,
               excused boolean, ot_approved_minutes int, status text, code text)
-- jit off: the plan's estimated cost (per-day sub-selects) crosses jit_above_cost and compiling takes seconds
language sql stable security definer set search_path = public set jit = off as $$
  with cfg as (select coalesce((select s.overtime_auto_approve from attendance_settings s where s.org_id = p_org), false) as auto_ot),
  e as (
    select x.id, coalesce(x.branch_id, (select b.id from branches b where b.org_id = x.org_id and b.is_default)) as br,
           x.hire_date, x.termination_date, x.ramadan_reduced_hours as rr,
           coalesce(cal.week_days, '{0,1,2,3,4}'::smallint[]) as week_days, coalesce(cal.daily_hours, 8) as daily_hours,
           sh.id as sid, sh.start_time, sh.end_time, coalesce(sh.break_minutes, 0) as brk, coalesce(sh.grace_minutes, 0) as grace
      from employees x
      left join lateral (select c.week_days, c.daily_hours, c.default_shift_id from work_calendars c
                          where c.org_id = x.org_id
                            and (c.branch_id = coalesce(x.branch_id, (select b.id from branches b where b.org_id = x.org_id and b.is_default))
                                 or c.branch_id is null)
                          order by c.branch_id nulls last limit 1) cal on true
      left join work_shifts sh on sh.id = coalesce(x.shift_id, cal.default_shift_id)
     where x.org_id = p_org and (p_employees is null or x.id = any(p_employees))
       and x.hire_date <= p_to and (x.termination_date is null or x.termination_date >= p_from)
       and not (x.status = 'terminated' and x.termination_date is null)),
  p as (
    select a.employee_id, a.work_date, min(a.punched_at) as fi, max(a.punched_at) as lo, count(*)::int as n
      from attendance_punches a
     where a.org_id = p_org and a.work_date between p_from and p_to and a.review_status in ('ok', 'accepted')
       and (p_employees is null or a.employee_id = any(p_employees))
     group by 1, 2),
  d as (
    select e.*, g::date as wd from e
     cross join generate_series(greatest(p_from, e.hire_date), least(p_to, coalesce(e.termination_date, p_to)), interval '1 day') g),
  k as (
    select d.*,
           extract(dow from d.wd)::smallint = any(d.week_days) as workday,
           (select h.name_ar from public_holidays h where h.org_id = p_org and (h.branch_id is null or h.branch_id = d.br)
               and d.wd between h.start_date and h.end_date order by h.branch_id nulls last limit 1) as hol,
           (select l.leave_type from leave_requests l where l.employee_id = d.id and l.status = 'approved'
               and d.wd between l.start_date and l.end_date order by l.start_date limit 1) as lv,
           (select r.hours from ramadan_periods r where r.org_id = p_org and d.wd between r.start_date and r.end_date limit 1) as rh,
           p.fi, p.lo, coalesce(p.n, 0) as n, coalesce(adj.excused, false) as exc, adj.ot_approved_minutes as ota,
           case when d.sid is not null then (d.wd + d.start_time) at time zone 'Asia/Riyadh' end as s_start,
           case when d.sid is not null
                then (extract(epoch from (d.end_time - d.start_time)
                        + case when d.end_time <= d.start_time then interval '24 hours' else interval '0' end) / 60)::int - d.brk
                else (d.daily_hours * 60)::int end as normal
      from d
      left join p on p.employee_id = d.id and p.work_date = d.wd
      left join attendance_adjustments adj on adj.employee_id = d.id and adj.work_date = d.wd),
  m as (
    select k.*,
           case when not k.workday or k.hol is not null or k.lv is not null then 0
                when k.rh is not null and k.rr then least(k.normal, (k.rh * 60)::int)
                else k.normal end as expected,
           case when k.n >= 2 then greatest(0, floor(extract(epoch from k.lo - k.fi) / 60)::int - k.brk) else 0 end as worked
      from k),
  c as (
    select m.*,
           case when m.workday and m.hol is null and m.lv is null and m.s_start is not null and m.n >= 1
                     and m.fi > m.s_start + make_interval(mins => m.grace)
                then floor(extract(epoch from m.fi - m.s_start) / 60)::int else 0 end as late,
           case when m.workday and m.hol is null and m.lv is null and m.s_start is not null and m.n >= 2
                     and m.lo < m.s_start + make_interval(mins => m.expected + m.brk)
                then floor(extract(epoch from m.s_start + make_interval(mins => m.expected + m.brk) - m.lo) / 60)::int else 0 end as early,
           case when m.n < 2 or m.lv is not null then 0
                when not m.workday or m.hol is not null then m.worked
                else greatest(0, m.worked - m.expected) end as ot
      from m)
  select c.id, c.wd, c.br,
         case when c.hol is not null then 'holiday' when not c.workday then 'weekend' else 'workday' end,
         c.hol, c.lv, c.rh is not null and c.rr, c.sid, c.expected, c.fi, case when c.n >= 2 then c.lo end, c.n, c.worked,
         c.late, c.early, c.ot, c.exc,
         case when c.ota is not null then least(c.ota, c.ot) when (select auto_ot from cfg) then c.ot else 0 end,
         x.status,
         case x.status when 'on_leave' then 'V' when 'holiday' then 'H' when 'weekend' then 'W' when 'excused' then 'X'
                       when 'absent' then 'A' when 'incomplete' then 'I' when 'late' then 'L' when 'early_leave' then 'E'
                       when 'present' then 'P' else '' end
    from c
   cross join lateral (select case when c.lv is not null then 'on_leave'
                                   when c.hol is not null then 'holiday'
                                   when not c.workday then 'weekend'
                                   when c.n = 0 then case when c.exc then 'excused' when c.wd < local_today() then 'absent' else 'none' end
                                   when c.n = 1 then 'incomplete'
                                   when c.late > 0 then 'late'
                                   when c.early > 0 then 'early_leave'
                                   else 'present' end as status) x
   order by c.id, c.wd
$$;
revoke execute on function _attendance_days(uuid, date, date, uuid[]) from public, anon, authenticated;

-- the attendance sheet for the caller: attendance.view, the caller's branches
create or replace function attendance_sheet(p_from date, p_to date, p_employees uuid[] default null, p_department uuid default null)
returns table (employee_id uuid, employee_code text, employee_name text, department_id uuid, work_date date, day_type text,
               holiday_name text, leave_type text, ramadan boolean, expected_minutes int, first_in timestamptz, last_out timestamptz,
               punches int, worked_minutes int, late_minutes int, early_minutes int, overtime_minutes int, excused boolean,
               ot_approved_minutes int, status text, code text)
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('attendance.view'); v_scope uuid[] := branch_scope();
begin
  if p_to < p_from or p_to - p_from > 62 then raise exception 'choose a period of at most 62 days'; end if;
  return query
    select a.employee_id, e.code, e.first_name_ar || ' ' || e.last_name_ar, e.department_id, a.work_date, a.day_type,
           a.holiday_name, a.leave_type, a.ramadan, a.expected_minutes, a.first_in, a.last_out, a.punches, a.worked_minutes,
           a.late_minutes, a.early_minutes, a.overtime_minutes, a.excused, a.ot_approved_minutes, a.status, a.code
      from _attendance_days(v_org, p_from, p_to, p_employees) a
      join employees e on e.id = a.employee_id
     where (v_scope is null or a.branch_id = any(v_scope))
       and (p_department is null or e.department_id = p_department)
     order by e.code, a.work_date;
end $$;

-- per employee totals for a period (lateness / absence and overtime reports, and payroll)
create or replace function attendance_summary(p_from date, p_to date)
returns table (employee_id uuid, employee_code text, employee_name text, workdays int, present_days int, absent_days int,
               excused_days int, leave_days int, late_days int, late_minutes int, early_days int, early_minutes int,
               incomplete_days int, worked_minutes int, overtime_minutes int, ot_approved_minutes int)
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('attendance.view'); v_scope uuid[] := branch_scope();
begin
  if p_to < p_from or p_to - p_from > 62 then raise exception 'choose a period of at most 62 days'; end if;
  return query
    select a.employee_id, e.code, e.first_name_ar || ' ' || e.last_name_ar,
           count(*) filter (where a.day_type = 'workday' and a.status <> 'on_leave')::int,
           count(*) filter (where a.status in ('present', 'late', 'early_leave', 'incomplete'))::int,
           count(*) filter (where a.status = 'absent')::int,
           count(*) filter (where a.status = 'excused')::int,
           count(*) filter (where a.status = 'on_leave')::int,
           count(*) filter (where a.late_minutes > 0)::int, coalesce(sum(a.late_minutes), 0)::int,
           count(*) filter (where a.early_minutes > 0)::int, coalesce(sum(a.early_minutes), 0)::int,
           count(*) filter (where a.status = 'incomplete')::int,
           coalesce(sum(a.worked_minutes), 0)::int, coalesce(sum(a.overtime_minutes), 0)::int, coalesce(sum(a.ot_approved_minutes), 0)::int
      from _attendance_days(v_org, p_from, p_to, null) a
      join employees e on e.id = a.employee_id
     where v_scope is null or a.branch_id = any(v_scope)
     group by a.employee_id, e.code, e.first_name_ar, e.last_name_ar
     order by e.code;
end $$;

-- the HR dashboard: today's attendance (only employees who have ever punched are tracked)
create or replace function attendance_today()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := current_org_id(); v_scope uuid[] := branch_scope(); v_today date := local_today(); r jsonb;
begin
  if v_org is null or not has_perm('attendance.view') then return null; end if;
  select jsonb_build_object('date', v_today,
           'tracked', count(*),
           'present', count(*) filter (where a.punches > 0),
           'late', count(*) filter (where a.late_minutes > 0),
           'on_leave', count(*) filter (where a.status = 'on_leave'),
           'not_in', count(*) filter (where a.punches = 0 and a.status = 'none'),
           'flagged', (select count(*) from attendance_punches f where f.org_id = v_org and f.review_status = 'flagged'
                          and (v_scope is null or _employee_branch(f.employee_id) = any(v_scope))))
    into r
    from _attendance_days(v_org, v_today, v_today, null) a
   where (v_scope is null or a.branch_id = any(v_scope))
     and exists (select 1 from attendance_punches x where x.employee_id = a.employee_id);
  return r;
end $$;

-- ── 9. recording punches ────────────────────────────────────────────────
-- p_rows: [{employee_id | employee_code, at (ISO; no offset = Riyadh time) | date + time (Riyadh), work_date?, type?, device?}]
-- returns {inserted, duplicates, errors: [{row, error}]}; p_strict: any error fails the whole call
create or replace function record_punches(p_rows jsonb, p_source text default 'manual', p_strict boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := require_perm('attendance.manage'); r jsonb; i int := 0; v_emp uuid; v_at timestamptz; v_wd date; v_id uuid;
  n_ins int := 0; n_dup int := 0; v_err jsonb := '[]'::jsonb; v_s text;
begin
  if p_source not in ('manual', 'import', 'api') then raise exception 'unknown punch source'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'punches must be a JSON array'; end if;
  if jsonb_array_length(p_rows) > 5000 then raise exception 'at most 5000 punches per call'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    i := i + 1;
    begin
      v_emp := null;
      if nullif(r ->> 'employee_id', '') is not null then
        select id into v_emp from employees where id = (r ->> 'employee_id')::uuid and org_id = v_org;
      elsif nullif(trim(r ->> 'employee_code'), '') is not null then
        select id into v_emp from employees where org_id = v_org and lower(code) = lower(trim(r ->> 'employee_code'));
      end if;
      if v_emp is null then raise exception 'employee not found'; end if;
      v_s := nullif(trim(r ->> 'at'), '');
      if v_s is not null then
        v_at := case when v_s ~ '(Z|z|[+-][0-9]{2}(:?[0-9]{2})?)$' then v_s::timestamptz
                     else v_s::timestamp at time zone 'Asia/Riyadh' end;
      elsif nullif(r ->> 'date', '') is not null and nullif(r ->> 'time', '') is not null then
        v_at := ((r ->> 'date')::date + (r ->> 'time')::time) at time zone 'Asia/Riyadh';
      else
        raise exception 'a punch needs "at" or "date" and "time"';
      end if;
      if v_at > now() + interval '5 minutes' then raise exception 'a punch cannot be in the future'; end if;
      v_wd := coalesce(nullif(r ->> 'work_date', '')::date, nullif(r ->> 'date', '')::date);
      insert into attendance_punches (org_id, employee_id, punched_at, work_date, punch_type, source, device_ref)
      values (v_org, v_emp, v_at, v_wd, nullif(r ->> 'type', ''), p_source, nullif(left(r ->> 'device', 100), ''))
      on conflict (employee_id, punched_at) do nothing
      returning id into v_id;
      if v_id is null then n_dup := n_dup + 1; else n_ins := n_ins + 1; end if;
      v_id := null;
    exception when others then
      if p_strict then raise exception 'row %: %', i, sqlerrm using errcode = sqlstate; end if;
      v_err := v_err || jsonb_build_object('row', i, 'error', sqlerrm);
    end;
  end loop;
  perform log_audit(v_org, 'attendance.punches', 'attendance_punches', null,
                    jsonb_build_object('source', p_source, 'inserted', n_ins, 'duplicates', n_dup, 'errors', jsonb_array_length(v_err)));
  return jsonb_build_object('inserted', n_ins, 'duplicates', n_dup, 'errors', v_err);
end $$;

-- the daily entry grid: per employee and day the manual in / out (HH:MM, Riyadh; out before in = next day),
-- excused absence and a note. Imported / API / mobile punches of the day are kept.
-- p_rows: [{employee_id, work_date, check_in, check_out, excused, note}]
create or replace function save_attendance_day(p_rows jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('attendance.manage'); r jsonb; n int := 0; v_emp uuid; v_wd date; v_in timestamptz; v_out timestamptz;
begin
  for r in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    v_emp := (r ->> 'employee_id')::uuid; v_wd := (r ->> 'work_date')::date;
    if not exists (select 1 from employees where id = v_emp and org_id = v_org) then raise exception 'employee not found'; end if;
    if v_wd is null or v_wd > local_today() then raise exception 'attendance can only be entered for today or earlier'; end if;
    delete from attendance_punches where employee_id = v_emp and work_date = v_wd and source = 'manual';
    v_in := case when nullif(r ->> 'check_in', '') is not null then (v_wd + (r ->> 'check_in')::time) at time zone 'Asia/Riyadh' end;
    v_out := case when nullif(r ->> 'check_out', '') is not null then (v_wd + (r ->> 'check_out')::time) at time zone 'Asia/Riyadh' end;
    if v_in is not null and v_out is not null and v_out <= v_in then v_out := v_out + interval '1 day'; end if;
    if v_in is not null then
      insert into attendance_punches (org_id, employee_id, punched_at, work_date, punch_type, source)
      values (v_org, v_emp, v_in, v_wd, 'in', 'manual') on conflict (employee_id, punched_at) do nothing;
    end if;
    if v_out is not null then
      insert into attendance_punches (org_id, employee_id, punched_at, work_date, punch_type, source)
      values (v_org, v_emp, v_out, v_wd, 'out', 'manual') on conflict (employee_id, punched_at) do nothing;
    end if;
    if r ? 'excused' or r ? 'note' then
      insert into attendance_adjustments (org_id, employee_id, work_date, excused, note)
      values (v_org, v_emp, v_wd, coalesce((r ->> 'excused')::boolean, false), nullif(trim(r ->> 'note'), ''))
      on conflict (employee_id, work_date) do update
        set excused = coalesce((r ->> 'excused')::boolean, attendance_adjustments.excused),
            note = case when r ? 'note' then nullif(trim(r ->> 'note'), '') else attendance_adjustments.note end;
    end if;
    n := n + 1;
  end loop;
  perform log_audit(v_org, 'attendance.day', 'attendance_punches', null, jsonb_build_object('rows', n));
  return n;
end $$;

-- approve overtime: [{employee_id, work_date, minutes}] — minutes null = the computed overtime, 0 = none
create or replace function approve_overtime(p_rows jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('attendance.manage'); r jsonb; n int := 0; v_emp uuid; v_wd date; v_ot int; v_min int;
begin
  for r in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    v_emp := (r ->> 'employee_id')::uuid; v_wd := (r ->> 'work_date')::date;
    if not exists (select 1 from employees where id = v_emp and org_id = v_org) then raise exception 'employee not found'; end if;
    select overtime_minutes into v_ot from _attendance_days(v_org, v_wd, v_wd, array[v_emp]);
    v_min := coalesce(nullif(r ->> 'minutes', '')::int, v_ot, 0);
    if v_min < 0 then raise exception 'overtime minutes cannot be negative'; end if;
    if v_min > coalesce(v_ot, 0) then raise exception 'approved overtime on % exceeds the recorded overtime (% min)', v_wd, coalesce(v_ot, 0); end if;
    insert into attendance_adjustments (org_id, employee_id, work_date, ot_approved_minutes, ot_approved_by, ot_approved_at)
    values (v_org, v_emp, v_wd, v_min, auth.uid(), now())
    on conflict (employee_id, work_date) do update
      set ot_approved_minutes = excluded.ot_approved_minutes, ot_approved_by = auth.uid(), ot_approved_at = now();
    n := n + 1;
  end loop;
  perform log_audit(v_org, 'attendance.overtime', 'attendance_adjustments', null, jsonb_build_object('rows', n));
  return n;
end $$;

-- HR review of a flagged mobile punch
create or replace function review_attendance_punch(p_id uuid, p_accept boolean, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('attendance.manage');
begin
  if not coalesce(p_accept, false) and coalesce(trim(p_note), '') = '' then raise exception 'a rejection needs a reason'; end if;
  update attendance_punches set review_status = case when p_accept then 'accepted' else 'rejected' end,
         review_note = nullif(trim(p_note), ''), reviewed_by = auth.uid(), reviewed_at = now()
   where id = p_id and org_id = v_org and review_status = 'flagged';
  if not found then raise exception 'flagged punch not found'; end if;
  perform log_audit(v_org, 'attendance.review', 'attendance_punch', p_id::text, jsonb_build_object('accepted', p_accept, 'note', p_note));
end $$;

-- the review queue
create or replace function attendance_review_queue()
returns table (id uuid, employee_id uuid, employee_code text, employee_name text, punched_at timestamptz, work_date date,
               punch_type text, site_name text, distance_m double precision, accuracy_m double precision, client_ts timestamptz,
               flags text[], lat double precision, lng double precision)
language sql stable security definer set search_path = public as $$
  select p.id, p.employee_id, e.code, e.first_name_ar || ' ' || e.last_name_ar, p.punched_at, p.work_date, p.punch_type,
         s.name, round(p.distance_m::numeric, 1)::float8, p.accuracy_m, p.client_ts, p.flags, p.lat, p.lng
    from attendance_punches p join employees e on e.id = p.employee_id
    left join attendance_sites s on s.id = p.site_id
   where p.org_id = current_org_id() and p.review_status = 'flagged' and has_perm('attendance.manage')
     and ((select branch_scope()) is null or _employee_branch(p.employee_id) = any((select branch_scope())::uuid[]))
   order by p.punched_at
$$;

-- ── 10. mobile punches: devices, challenges, the signed punch ───────────
-- great-circle distance in metres (pure: schema-qualified)
create or replace function geo_distance_m(lat1 double precision, lng1 double precision, lat2 double precision, lng2 double precision)
returns double precision language sql immutable parallel safe as $$
  select 2 * 6371008.8 * pg_catalog.asin(least(1::double precision, pg_catalog.sqrt(
           pg_catalog.power(pg_catalog.sin(pg_catalog.radians(lat2 - lat1) / 2), 2)
           + pg_catalog.cos(pg_catalog.radians(lat1)) * pg_catalog.cos(pg_catalog.radians(lat2))
             * pg_catalog.power(pg_catalog.sin(pg_catalog.radians(lng2 - lng1) / 2), 2))))
$$;

-- the employee record of a login in a company
create or replace function _attendance_employee_of(p_org uuid, p_user uuid)
returns uuid language sql stable security definer set search_path = public as $$
  select e.id from employees e
   where e.org_id = p_org and e.status <> 'terminated' and p_user is not null and _employee_login(e.id) = p_user
   order by (e.user_id = p_user) desc nulls last, e.code limit 1
$$;
revoke execute on function _attendance_employee_of(uuid, uuid) from public, anon, authenticated;

create or replace function _attendance_service_only()
returns void language plpgsql stable as $$
begin
  if public.request_role() is distinct from 'service_role' then
    raise exception 'only the attendance service may call this' using errcode = '42501';
  end if;
end $$;

-- register the signed-in employee's device (called by the API with the verified user):
-- one active / pending device per user; a second is refused until an administrator unbinds the first
create or replace function attendance_register_device(p_org uuid, p_user uuid, p_public_key text,
                                                      p_label text default null, p_platform text default null, p_user_agent text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_emp uuid; v_key bytea; v_status text; v_id uuid;
begin
  perform _attendance_service_only();
  if not exists (select 1 from org_members m join organizations o on o.id = m.org_id
                  where m.org_id = p_org and m.user_id = p_user and m.active and o.status = 'active') then
    raise exception 'not a member of this company' using errcode = '42501';
  end if;
  v_emp := _attendance_employee_of(p_org, p_user);
  if v_emp is null then raise exception 'your login is not linked to an employee record'; end if;
  begin
    v_key := decode(p_public_key, 'base64');
  exception when others then
    raise exception 'invalid public key';
  end;
  -- ECDSA P-256 SubjectPublicKeyInfo (DER): fixed 26-byte header + 65-byte uncompressed point
  if length(v_key) <> 91 or encode(substring(v_key from 1 for 27), 'hex') <> '3059301306072a8648ce3d020106082a8648ce3d03010703420004' then
    raise exception 'invalid public key: an ECDSA P-256 key (SPKI) is required';
  end if;
  -- check-in / out is for the native app; the platform is declared by the client until native attestation is added
  if p_platform is null or p_platform not in ('ios', 'android', 'web') then raise exception 'platform must be ios or android'; end if;
  if p_platform = 'web' and not coalesce((select allow_web_punch from attendance_settings where org_id = p_org), false) then
    raise exception 'punching from the web is not allowed — use the mobile app';
  end if;
  if exists (select 1 from attendance_devices where org_id = p_org and user_id = p_user and status in ('active', 'pending')) then
    raise exception 'this account is already bound to another device — ask the administrator to unbind it (الحساب مرتبط بجهاز آخر — اطلب من الإدارة فك الربط)';
  end if;
  v_status := case when coalesce((select device_approval from attendance_settings where org_id = p_org), false) then 'pending' else 'active' end;
  insert into attendance_devices (org_id, user_id, employee_id, public_key, label, platform, user_agent, status)
  values (p_org, p_user, v_emp, encode(v_key, 'base64'), left(p_label, 100), p_platform, left(p_user_agent, 300), v_status)
  returning id into v_id;
  insert into audit_log (org_id, actor_id, action, entity, entity_id, details)
  values (p_org, p_user, 'attendance.device.register', 'attendance_device', v_id::text, jsonb_build_object('status', v_status, 'label', p_label));
  return jsonb_build_object('device_id', v_id, 'status', v_status);
end $$;

-- the device of a user (the API needs its public key to verify a signature)
create or replace function attendance_device_of(p_org uuid, p_user uuid)
returns table (id uuid, employee_id uuid, public_key text, status text, registered_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  perform _attendance_service_only();
  return query select d.id, d.employee_id, d.public_key, d.status, d.registered_at from attendance_devices d
                where d.org_id = p_org and d.user_id = p_user and d.status in ('active', 'pending') limit 1;
end $$;

-- a single-use nonce for the next punch (60 seconds, bound to the user and the device)
create or replace function attendance_challenge(p_org uuid, p_user uuid, p_device uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nonce text := encode(extensions.gen_random_bytes(24), 'hex'); v_exp timestamptz := clock_timestamp() + interval '60 seconds';
begin
  perform _attendance_service_only();
  if not exists (select 1 from attendance_devices where id = p_device and org_id = p_org and user_id = p_user and status = 'active') then
    raise exception 'device not registered or not active';
  end if;
  delete from attendance_challenges where expires_at < now() - interval '1 day';
  insert into attendance_challenges (org_id, user_id, device_id, nonce, expires_at) values (p_org, p_user, p_device, v_nonce, v_exp);
  return jsonb_build_object('nonce', v_nonce, 'expires_at', v_exp);
end $$;

-- the punch, after the API verified the device signature over nonce|type|lat|lng|accuracy|client_ts.
-- The punch time is the server's. Returns {ok, punch_id, status, flags, …} or {ok: false, error}: a refused
-- punch still consumes its nonce (it cannot be replayed).
create or replace function attendance_punch(p_org uuid, p_user uuid, p_device uuid, p_nonce text, p_type text,
                                            p_lat double precision, p_lng double precision, p_accuracy double precision,
                                            p_client_ts timestamptz default null, p_mock boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s attendance_settings%rowtype; dv attendance_devices%rowtype; v_ch attendance_challenges%rowtype; v_emp employees%rowtype;
  v_now timestamptz := now(); v_flags text[] := '{}'; v_site record; v_prev record; v_id uuid; v_status text; v_kmh double precision;
  v_br uuid;
begin
  perform _attendance_service_only();
  select * into dv from attendance_devices where id = p_device and org_id = p_org and user_id = p_user;
  if not found or dv.status <> 'active' then return jsonb_build_object('ok', false, 'error', 'device not registered or not active'); end if;
  -- the nonce: this user and device, unused, fresh — consumed whatever happens next
  update attendance_challenges set used_at = clock_timestamp()
   where nonce = p_nonce and org_id = p_org and user_id = p_user and device_id = p_device
     and used_at is null and expires_at >= clock_timestamp()
  returning * into v_ch;
  if v_ch.id is null then
    select * into v_ch from attendance_challenges where nonce = p_nonce and org_id = p_org and user_id = p_user and device_id = p_device;
    return jsonb_build_object('ok', false, 'error', case when v_ch.id is null then 'unknown challenge'
                                                          when v_ch.used_at is not null then 'challenge already used'
                                                          else 'challenge expired' end);
  end if;
  select * into v_emp from employees where id = dv.employee_id;
  if v_emp.status = 'terminated' then return jsonb_build_object('ok', false, 'error', 'employee is not in service'); end if;
  select * into s from attendance_settings where org_id = p_org;
  if s.org_id is null then s.geo_max_accuracy_m := 100; s.mock_location := 'reject'; s.punch_dedupe_minutes := 2; s.allow_web_punch := false; end if;
  if dv.platform = 'web' and not s.allow_web_punch then
    return jsonb_build_object('ok', false, 'error', 'punching from the web is not allowed — use the mobile app');
  end if;
  if p_type is null or p_type not in ('in', 'out') then return jsonb_build_object('ok', false, 'error', 'punch type must be in or out'); end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
    return jsonb_build_object('ok', false, 'error', 'location is required');
  end if;
  if p_accuracy is null or p_accuracy < 0 or p_accuracy > s.geo_max_accuracy_m then
    return jsonb_build_object('ok', false, 'error', format('location accuracy too low (%s m, at most %s m)', round(coalesce(p_accuracy, -1)::numeric), s.geo_max_accuracy_m));
  end if;
  if coalesce(p_mock, false) then
    if s.mock_location = 'reject' then return jsonb_build_object('ok', false, 'error', 'mock location detected'); end if;
    v_flags := array_append(v_flags, 'mock_location');
  end if;
  -- the geofence: the employee's sites, else the active sites of their branch (or of every branch)
  v_br := _employee_branch(v_emp.id);
  select st.id, st.name, geo_distance_m(p_lat, p_lng, st.lat, st.lng) as dist, st.radius_m
    into v_site
    from attendance_sites st
   where st.org_id = p_org and st.active
     and case when exists (select 1 from attendance_site_employees se where se.employee_id = v_emp.id)
              then exists (select 1 from attendance_site_employees se where se.employee_id = v_emp.id and se.site_id = st.id)
              else st.branch_id is null or st.branch_id = v_br end
   order by geo_distance_m(p_lat, p_lng, st.lat, st.lng) - st.radius_m
   limit 1;
  if v_site.id is null then return jsonb_build_object('ok', false, 'error', 'no work site is set up for this employee'); end if;
  if v_site.dist > v_site.radius_m + least(p_accuracy, 50) then
    return jsonb_build_object('ok', false, 'error', format('outside the allowed work sites (%s m from %s)', round(v_site.dist::numeric), v_site.name));
  end if;
  if s.punch_dedupe_minutes > 0 and exists (select 1 from attendance_punches where employee_id = v_emp.id and review_status <> 'rejected'
                                                and punched_at > v_now - make_interval(mins => s.punch_dedupe_minutes)) then
    return jsonb_build_object('ok', false, 'error', format('duplicate punch within %s minutes', s.punch_dedupe_minutes));
  end if;
  if p_client_ts is not null and abs(extract(epoch from p_client_ts - v_now)) > 300 then v_flags := array_append(v_flags, 'clock_skew'); end if;
  -- impossible travel: the implied speed from the previous located punch
  select punched_at, lat, lng into v_prev from attendance_punches
   where employee_id = v_emp.id and lat is not null and punched_at < v_now and review_status <> 'rejected'
   order by punched_at desc limit 1;
  if v_prev.punched_at is not null then
    -- 500 m of GPS noise tolerated; at least a minute between the two
    v_kmh := greatest(geo_distance_m(v_prev.lat, v_prev.lng, p_lat, p_lng) - 500, 0) / 1000
             / greatest(extract(epoch from v_now - v_prev.punched_at) / 3600, 1.0 / 60);
    if v_kmh > 200 then v_flags := array_append(v_flags, 'impossible_travel'); end if;
  end if;
  v_status := case when cardinality(v_flags) > 0 then 'flagged' else 'ok' end;
  insert into attendance_punches (org_id, employee_id, punched_at, punch_type, source, device_id, site_id, lat, lng, accuracy_m,
                                  distance_m, client_ts, flags, review_status, created_by)
  values (p_org, v_emp.id, v_now, p_type, 'mobile', dv.id, v_site.id, p_lat, p_lng, p_accuracy, v_site.dist, p_client_ts,
          v_flags, v_status, p_user)
  returning id into v_id;
  update attendance_devices set last_used_at = v_now where id = dv.id;
  return jsonb_build_object('ok', true, 'punch_id', v_id, 'punched_at', v_now, 'status', v_status, 'flags', to_jsonb(v_flags),
                            'site', v_site.name, 'distance_m', round(v_site.dist::numeric, 1));
end $$;

do $$
declare f text;
begin
  foreach f in array array['attendance_register_device(uuid, uuid, text, text, text, text)', 'attendance_device_of(uuid, uuid)',
                           'attendance_challenge(uuid, uuid, uuid)',
                           'attendance_punch(uuid, uuid, uuid, text, text, double precision, double precision, double precision, timestamptz, boolean)',
                           '_attendance_service_only()'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;

-- administrators: approve a pending device, unbind («فك الربط») an active one (audited)
create or replace function decide_attendance_device(p_id uuid, p_approve boolean, p_reason text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('attendance.devices');
begin
  update attendance_devices set status = case when p_approve then 'active' else 'rejected' end, decided_by = auth.uid(), decided_at = now(),
         revoke_reason = case when p_approve then null else nullif(trim(p_reason), '') end
   where id = p_id and org_id = v_org and status = 'pending';
  if not found then raise exception 'pending device not found'; end if;
  perform log_audit(v_org, 'attendance.device.' || case when p_approve then 'approve' else 'reject' end, 'attendance_device', p_id::text,
                    jsonb_build_object('reason', p_reason));
end $$;

create or replace function revoke_attendance_device(p_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('attendance.devices');
begin
  if coalesce(trim(p_reason), '') = '' then raise exception 'unbinding a device needs a reason'; end if;
  update attendance_devices set status = 'revoked', revoked_by = auth.uid(), revoked_at = now(), revoke_reason = trim(p_reason)
   where id = p_id and org_id = v_org and status in ('active', 'pending');
  if not found then raise exception 'bound device not found'; end if;
  delete from attendance_challenges where device_id = p_id;
  perform log_audit(v_org, 'attendance.device.revoke', 'attendance_device', p_id::text, jsonb_build_object('reason', trim(p_reason)));
end $$;

-- PDPL: locations are kept only for the retention period (daily cron, service role)
create or replace function purge_attendance_locations()
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  update attendance_punches p set lat = null, lng = null, accuracy_m = null
    from attendance_settings s
   where s.org_id = p.org_id and p.lat is not null
     and p.punched_at < now() - make_interval(months => s.location_retention_months);
  get diagnostics n = row_count;
  delete from attendance_challenges where expires_at < now() - interval '1 day';
  return n;
end $$;
revoke execute on function purge_attendance_locations() from public, anon, authenticated;
grant execute on function purge_attendance_locations() to service_role;

-- ── 10b. the employee's own attendance (portal, read only) ─────────────
-- my_attendance: the caller's own days in [p_from, p_to] (at most 62 days) with their punches;
-- nothing for a login without an employee record in the current company
create or replace function my_attendance(p_from date, p_to date)
returns table (work_date date, day_type text, status text, code text, holiday_name text, leave_type text,
               expected_minutes int, first_in timestamptz, last_out timestamptz, worked_minutes int,
               late_minutes int, early_minutes int, overtime_minutes int, ot_approved_minutes int, excused boolean,
               punches jsonb)
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := current_org_id(); v_emp uuid;
begin
  if v_org is null or auth.uid() is null or p_from is null or p_to is null then return; end if;
  if p_to < p_from or p_to - p_from > 62 then raise exception 'choose a period of at most 62 days'; end if;
  select e.id into v_emp from employees e where e.org_id = v_org and e.user_id = auth.uid() order by e.code limit 1;
  if v_emp is null then return; end if;
  return query
    select a.work_date, a.day_type, a.status, a.code, a.holiday_name, a.leave_type, a.expected_minutes, a.first_in, a.last_out,
           a.worked_minutes, a.late_minutes, a.early_minutes, a.overtime_minutes, a.ot_approved_minutes, a.excused,
           coalesce((select jsonb_agg(jsonb_build_object('at', p.punched_at, 'type', p.punch_type, 'source', p.source,
                                                         'site', st.name, 'review_status', p.review_status) order by p.punched_at)
                       from attendance_punches p left join attendance_sites st on st.id = p.site_id
                      where p.employee_id = v_emp and p.work_date = a.work_date), '[]'::jsonb)
      from _attendance_days(v_org, p_from, p_to, array[v_emp]) a
     order by a.work_date;
end $$;

-- my_attendance_summary: the caller's month ('YYYY-MM') in one row
create or replace function my_attendance_summary(p_month text)
returns table (month text, workdays int, present_days int, absent_days int, excused_days int, leave_days int,
               late_days int, late_minutes int, early_minutes int, worked_minutes int, overtime_minutes int, ot_approved_minutes int)
language plpgsql stable security definer set search_path = public as $$
declare v_from date; v_to date;
begin
  if p_month is null or p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then raise exception 'month must be YYYY-MM'; end if;
  v_from := to_date(p_month || '-01', 'YYYY-MM-DD');
  v_to := (v_from + interval '1 month - 1 day')::date;
  return query
    select p_month, (count(*) filter (where m.day_type = 'workday' and m.status <> 'on_leave'))::int,
           (count(*) filter (where m.status in ('present', 'late', 'early_leave', 'incomplete')))::int,
           (count(*) filter (where m.status = 'absent'))::int, (count(*) filter (where m.status = 'excused'))::int,
           (count(*) filter (where m.status = 'on_leave'))::int, (count(*) filter (where m.late_minutes > 0))::int,
           coalesce(sum(m.late_minutes), 0)::int, coalesce(sum(m.early_minutes), 0)::int, coalesce(sum(m.worked_minutes), 0)::int,
           coalesce(sum(m.overtime_minutes), 0)::int, coalesce(sum(m.ot_approved_minutes), 0)::int
      from my_attendance(v_from, v_to) m
    having count(*) > 0;
end $$;

-- ── 11. timesheets: who may enter / read ────────────────────────────────
-- the projects the caller manages (projects.manager_employee_id → that employee's login)
create or replace function _my_managed_projects()
returns uuid[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(p.id), '{}') from projects p
   where p.org_id = current_org_id() and p.manager_employee_id is not null and auth.uid() is not null
     and _employee_login(p.manager_employee_id) = auth.uid()
$$;

-- the caller's timesheet scope for an employee: NULL = every project (attendance.view / .manage), else the
-- projects the caller manages (project manager), refused when neither applies
create or replace function _timesheet_scope(p_employee uuid, p_write boolean)
returns uuid[] language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := current_org_id(); v_mine uuid[];
begin
  if v_org is null then perform require_perm('attendance.view'); end if;
  if not exists (select 1 from employees where id = p_employee and org_id = v_org) then raise exception 'employee not found'; end if;
  if not branch_allowed(_employee_branch(p_employee)) then
    raise exception 'branch access denied: this record belongs to a branch outside your access' using errcode = '42501';
  end if;
  if has_perm(case when p_write then 'attendance.manage' else 'attendance.view' end) then return null; end if;
  if has_perm(case when p_write then 'projects.manage' else 'projects.view' end) then
    v_mine := _my_managed_projects();
    if cardinality(v_mine) > 0 and exists (
         select 1 from employees e where e.id = p_employee and e.project_id = any(v_mine)
         union all select 1 from employee_project_allocations a where a.employee_id = p_employee and a.project_id = any(v_mine)
         union all select 1 from timesheet_entries t where t.employee_id = p_employee and t.project_id = any(v_mine)) then
      return v_mine;
    end if;
  end if;
  raise exception 'permission denied: %', case when p_write then 'attendance.manage' else 'attendance.view' end using errcode = '42501';
end $$;

-- employees the caller may keep timesheets for
create or replace function timesheet_employees()
returns table (id uuid, code text, first_name_ar text, last_name_ar text, department_id uuid, project_id uuid)
language sql stable security definer set search_path = public as $$
  select e.id, e.code, e.first_name_ar, e.last_name_ar, e.department_id, e.project_id from employees e
   where e.org_id = current_org_id() and e.status <> 'terminated'
     and ((select branch_scope()) is null or coalesce(e.branch_id, (select current_default_branch())) = any((select branch_scope())::uuid[]))
     and (has_perm('attendance.view')
          or (has_perm('projects.view') and (e.project_id = any(_my_managed_projects())
              or exists (select 1 from employee_project_allocations a where a.employee_id = e.id and a.project_id = any(_my_managed_projects())))))
   order by e.code
$$;

-- the worked hours per day an employee's timesheet may use
create or replace function _timesheet_cap_check(p_org uuid, p_employee uuid, p_week date)
returns void language plpgsql stable security definer set search_path = public as $$
declare x record;
begin
  for x in
    select t.work_date, sum(t.hours) as h, coalesce(max(a.worked_minutes), 0) as wm
      from timesheet_entries t
      join timesheets ts on ts.id = t.timesheet_id
      left join _attendance_days(p_org, p_week, p_week + 6, array[p_employee]) a on a.work_date = t.work_date
     where ts.employee_id = p_employee and ts.week_start = p_week
     group by t.work_date order by t.work_date
  loop
    if x.h * 60 > x.wm then
      raise exception 'timesheet hours on % (% h) exceed the worked hours recorded by attendance (% h)',
        x.work_date, x.h, round(x.wm / 60.0, 2);
    end if;
  end loop;
end $$;
revoke execute on function _timesheet_cap_check(uuid, uuid, date) from public, anon, authenticated;

-- a week of one employee: header, entries (the caller's projects only for a project manager) and attendance per day
create or replace function timesheet_week(p_employee uuid, p_week date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := current_org_id(); v_scope uuid[] := _timesheet_scope(p_employee, false); ts timesheets%rowtype;
begin
  if extract(dow from p_week) <> 0 then raise exception 'a timesheet week starts on Sunday'; end if;
  select * into ts from timesheets where employee_id = p_employee and week_start = p_week;
  return jsonb_build_object(
    'timesheet', case when ts.id is not null then to_jsonb(ts) end,
    'scope', to_jsonb(v_scope),
    'entries', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'work_date', t.work_date, 'project_id', t.project_id,
                     'boq_item_id', t.boq_item_id, 'cost_code', t.cost_code, 'hours', t.hours, 'note', t.note,
                     'editable', v_scope is null or t.project_id = any(v_scope)) order by t.project_id, t.work_date)
                   from timesheet_entries t where t.timesheet_id = ts.id), '[]'::jsonb),
    'days', coalesce((select jsonb_agg(jsonb_build_object('work_date', a.work_date, 'status', a.status, 'code', a.code,
                     'worked_minutes', a.worked_minutes, 'overtime_minutes', a.overtime_minutes, 'day_type', a.day_type) order by a.work_date)
                   from _attendance_days(v_org, p_week, p_week + 6, array[p_employee]) a), '[]'::jsonb));
end $$;

-- save a week (draft or rejected): replaces the entries the caller may edit
-- p_entries: [{work_date, project_id, boq_item_id?, cost_code?, hours, note?}]
create or replace function save_timesheet(p_employee uuid, p_week date, p_entries jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := current_org_id(); v_scope uuid[] := _timesheet_scope(p_employee, true); ts timesheets%rowtype; r jsonb;
        v_prj uuid; v_boq uuid; v_wd date;
begin
  if extract(dow from p_week) <> 0 then raise exception 'a timesheet week starts on Sunday'; end if;
  select * into ts from timesheets where employee_id = p_employee and week_start = p_week for update;
  if ts.id is null then
    insert into timesheets (org_id, employee_id, week_start) values (v_org, p_employee, p_week) returning * into ts;
  elsif ts.status not in ('draft', 'rejected') then
    raise exception 'only a draft or rejected timesheet can be changed';
  end if;
  delete from timesheet_entries where timesheet_id = ts.id and (v_scope is null or project_id = any(v_scope));
  for r in select * from jsonb_array_elements(coalesce(p_entries, '[]'::jsonb)) loop
    v_wd := (r ->> 'work_date')::date; v_prj := nullif(r ->> 'project_id', '')::uuid; v_boq := nullif(r ->> 'boq_item_id', '')::uuid;
    if v_wd is null or v_wd not between p_week and p_week + 6 then raise exception 'entry date % is outside the week', v_wd; end if;
    if v_wd > local_today() then raise exception 'hours cannot be entered for a future day (%)', v_wd; end if;
    if v_prj is null or not exists (select 1 from projects where id = v_prj and org_id = v_org and status <> 'closed') then
      raise exception 'project not found or closed';
    end if;
    if v_scope is not null and not (v_prj = any(v_scope)) then
      raise exception 'you can enter hours only on the projects you manage' using errcode = '42501';
    end if;
    if v_boq is not null and not exists (select 1 from project_boq_items where id = v_boq and project_id = v_prj) then
      raise exception 'BOQ item not found on this project';
    end if;
    if coalesce((r ->> 'hours')::numeric, 0) <= 0 then raise exception 'hours must be above zero'; end if;
    insert into timesheet_entries (org_id, timesheet_id, employee_id, work_date, project_id, boq_item_id, cost_code, hours, note)
    values (v_org, ts.id, p_employee, v_wd, v_prj, v_boq, nullif(trim(r ->> 'cost_code'), ''), (r ->> 'hours')::numeric, nullif(trim(r ->> 'note'), ''));
  end loop;
  perform _timesheet_cap_check(v_org, p_employee, p_week);
  update timesheets set total_hours = coalesce((select sum(hours) from timesheet_entries where timesheet_id = ts.id), 0) where id = ts.id;
  perform log_audit(v_org, 'timesheet.save', 'timesheet', ts.id::text, jsonb_build_object('week', p_week));
  return ts.id;
end $$;

-- submit: through the approval engine when the company turned the workflow on, else approved at once
create or replace function submit_timesheet(p_id uuid, p_note text default null)
returns text language plpgsql security definer set search_path = public as $$
declare ts timesheets%rowtype; v_org uuid := current_org_id();
begin
  select * into ts from timesheets where id = p_id and org_id = v_org;
  if not found then raise exception 'timesheet not found'; end if;
  perform _timesheet_scope(ts.employee_id, true);
  if ts.status not in ('draft', 'rejected') then raise exception 'only a draft or rejected timesheet can be submitted'; end if;
  if not exists (select 1 from timesheet_entries where timesheet_id = p_id) then raise exception 'the timesheet has no hours'; end if;
  perform _timesheet_cap_check(v_org, ts.employee_id, ts.week_start);
  if approval_enabled(v_org, 'timesheet') then
    perform submit_for_approval('timesheet', p_id, p_note);
  else
    update timesheets set status = 'approved', submitted_at = now(), approved_at = now(), approved_by = auth.uid(),
           approved_name = (select full_name from org_members where org_id = v_org and user_id = auth.uid()), decision_note = null
     where id = p_id;
    perform log_audit(v_org, 'timesheet.approve', 'timesheet', p_id::text, jsonb_build_object('workflow', false));
  end if;
  return (select status from timesheets where id = p_id);
end $$;

-- reopen an approved timesheet (corrections before payroll): attendance.manage only
create or replace function reopen_timesheet(p_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('attendance.manage');
begin
  if coalesce(trim(p_reason), '') = '' then raise exception 'reopening needs a reason'; end if;
  update timesheets set status = 'draft', approved_at = null, approved_by = null, approved_name = null, decision_note = trim(p_reason)
   where id = p_id and org_id = v_org and status = 'approved';
  if not found then raise exception 'approved timesheet not found'; end if;
  perform log_audit(v_org, 'timesheet.reopen', 'timesheet', p_id::text, jsonb_build_object('reason', trim(p_reason)));
end $$;

-- timesheets of a period for lists
create or replace function timesheet_list(p_from date, p_to date)
returns table (id uuid, employee_id uuid, employee_code text, employee_name text, week_start date, status text, total_hours numeric,
               submitted_at timestamptz, approved_name text, decision_note text)
language sql stable security definer set search_path = public as $$
  select ts.id, ts.employee_id, e.code, e.first_name_ar || ' ' || e.last_name_ar, ts.week_start, ts.status, ts.total_hours,
         ts.submitted_at, ts.approved_name, ts.decision_note
    from timesheets ts join employees e on e.id = ts.employee_id
   where ts.org_id = current_org_id() and ts.week_start between p_from - 6 and p_to
     and ((select branch_scope()) is null or coalesce(e.branch_id, (select current_default_branch())) = any((select branch_scope())::uuid[]))
     and (has_perm('attendance.view')
          or (has_perm('projects.view') and exists (select 1 from timesheet_entries t where t.timesheet_id = ts.id
                                                       and t.project_id = any(_my_managed_projects()))))
   order by ts.week_start desc, e.code
$$;

-- hours by project (report): approved by default
create or replace function timesheet_hours_by_project(p_from date, p_to date, p_approved_only boolean default true)
returns table (project_id uuid, project_code text, project_name text, employee_id uuid, employee_code text, employee_name text,
               boq_item_id uuid, cost_code text, hours numeric)
language sql stable security definer set search_path = public as $$
  select t.project_id, p.code, p.name_ar, t.employee_id, e.code, e.first_name_ar || ' ' || e.last_name_ar, t.boq_item_id, t.cost_code, sum(t.hours)
    from timesheet_entries t
    join timesheets ts on ts.id = t.timesheet_id
    join projects p on p.id = t.project_id
    join employees e on e.id = t.employee_id
   where t.org_id = current_org_id() and t.work_date between p_from and p_to
     and (not p_approved_only or ts.status = 'approved')
     and ((select branch_scope()) is null or coalesce(e.branch_id, (select current_default_branch())) = any((select branch_scope())::uuid[]))
     and (has_perm('attendance.view') or (has_perm('projects.view') and t.project_id = any(_my_managed_projects())))
   group by 1, 2, 3, 4, 5, 6, 7, 8
   order by p.code, e.code
$$;

-- ── 12. approvals: the timesheet document type (0044 definitions + one branch each) ─
alter table approval_settings drop constraint approval_settings_doc_type_check;
alter table approval_settings add constraint approval_settings_doc_type_check
  check (doc_type in ('progress_billing','payroll_run','purchase_request','purchase_order','timesheet'));

-- 0044 set_approval_workflow + timesheet
create or replace function set_approval_workflow(p_doc_type text, p_enabled boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('settings.manage');
begin
  if p_doc_type not in ('progress_billing','payroll_run','purchase_request','purchase_order','timesheet') then raise exception 'unknown document type for approvals'; end if;
  insert into approval_settings (org_id, doc_type, enabled) values (v_org, p_doc_type, coalesce(p_enabled, false))
  on conflict (org_id, doc_type) do update set enabled = excluded.enabled, updated_at = now();
  perform log_audit(v_org, 'approval.settings', 'approval_settings', p_doc_type, jsonb_build_object('enabled', p_enabled));
end $$;

-- 0044 _approval_doc_view_perm + timesheet
create or replace function _approval_doc_view_perm(p_doc_type text)
returns text language sql immutable as $$
  select case p_doc_type when 'progress_billing' then 'projects.view' when 'payroll_run' then 'payroll.view'
                         when 'purchase_request' then 'purchasing.view' when 'purchase_order' then 'purchasing.view'
                         when 'timesheet' then 'attendance.view' end
$$;

-- 0044 _approval_doc + timesheet (prepared with attendance.manage, or projects.manage by a project manager)
create or replace function _approval_doc(p_doc_type text, p_doc_id uuid,
                                         out org_id uuid, out is_draft boolean, out label text, out amount numeric,
                                         out manage_perm text, out link text)
language plpgsql stable security definer set search_path = public as $$
begin
  if p_doc_type = 'progress_billing' then
    select b.org_id, b.status = 'draft', 'مستخلص رقم ' || b.billing_no || ' — ' || p.name_ar,
           (select coalesce(sum(current_amount), 0) from progress_billing_lines where billing_id = b.id),
           'projects.manage', '/projects/' || b.project_id || '/billing/' || b.id
      into org_id, is_draft, label, amount, manage_perm, link
      from progress_billings b join projects p on p.id = b.project_id where b.id = p_doc_id;
  elsif p_doc_type = 'payroll_run' then
    select r.org_id, r.status = 'draft',
           'مسيّر ' || case r.run_type when 'overtime' then 'عمل إضافي' when 'bonus' then 'مكافآت'
                                       when 'other' then coalesce(r.title, 'إضافي') else 'رواتب' end || ' ' || r.period,
           r.total_net, 'payroll.manage', '/payroll/' || r.id
      into org_id, is_draft, label, amount, manage_perm, link
      from payroll_runs r where r.id = p_doc_id;
  elsif p_doc_type = 'purchase_request' then
    select r.org_id, r.status in ('draft','submitted','rejected'),
           'طلب شراء ' || coalesce(r.number, '(مسودة)') || coalesce(' — ' || p.name_ar, ''),
           (select coalesce(sum(round(l.quantity * l.est_unit_price, 2)), 0) from purchase_request_lines l where l.request_id = r.id),
           case when has_perm('purchasing.manage') then 'purchasing.manage' else 'projects.manage' end,
           '/purchasing/requests/' || r.id
      into org_id, is_draft, label, amount, manage_perm, link
      from purchase_requests r left join projects p on p.id = r.project_id where r.id = p_doc_id;
  elsif p_doc_type = 'purchase_order' then
    select o.org_id, o.status in ('draft','submitted','rejected'),
           'أمر شراء ' || coalesce(o.number, '(مسودة)') || ' — ' || v.name_ar, o.total,
           'purchasing.manage', '/purchasing/orders/' || o.id
      into org_id, is_draft, label, amount, manage_perm, link
      from purchase_orders o join vendors v on v.id = o.vendor_id where o.id = p_doc_id;
  elsif p_doc_type = 'timesheet' then
    select ts.org_id, ts.status in ('draft','submitted','rejected'),
           'جدول ساعات ' || e.code || ' — ' || e.first_name_ar || ' ' || e.last_name_ar || ' — أسبوع ' || to_char(ts.week_start, 'DD-MM-YYYY'),
           ts.total_hours,
           case when has_perm('attendance.manage') then 'attendance.manage' else 'projects.manage' end,
           '/attendance/timesheets?employee=' || ts.employee_id || '&week=' || ts.week_start
      into org_id, is_draft, label, amount, manage_perm, link
      from timesheets ts join employees e on e.id = ts.employee_id where ts.id = p_doc_id;
  else
    raise exception 'unknown document type for approvals';
  end if;
end $$;
revoke execute on function _approval_doc(text, uuid) from public, anon, authenticated;

-- 0044 _approval_build_steps + timesheet: one parallel step per approver — the project's manager, else the
-- employee's unit head, else holders of timesheets.approve; never the employee nor the submitter
create or replace function _approval_build_steps(r approval_requests)
returns void language plpgsql security definer set search_path = public as $$
declare g record; v_emp uuid; v_head uuid;
begin
  if r.doc_type = 'progress_billing' then
    insert into approval_steps (org_id, request_id, step_no, name_ar, name_en, approver_perm, approver_name, amount)
    values (r.org_id, r.id, 1, 'اعتماد المالية', 'Finance approval', 'approvals.billing', 'المالية', r.doc_amount);
  elsif r.doc_type = 'payroll_run' then
    for g in
      select e.department_id, _payroll_line_approver(e.id) as approver,
             array_agg(l.id order by e.code) as ids, sum(l.net) as amount
        from payroll_lines l join employees e on e.id = l.employee_id
       where l.run_id = r.doc_id
       group by 1, 2
    loop
      insert into approval_steps (org_id, request_id, step_no, name_ar, name_en, approver_employee_id, approver_name,
                                  department_id, scope_ids, amount)
      select r.org_id, r.id, 1, coalesce(d.name_ar, 'بدون قسم'), coalesce(d.name_en, d.name_ar, 'No department'),
             g.approver, m.first_name_ar || ' ' || m.last_name_ar, g.department_id, g.ids, g.amount
        from (select 1) x
        left join departments d on d.id = g.department_id
        left join employees m on m.id = g.approver;
    end loop;
  elsif r.doc_type in ('purchase_request', 'purchase_order') then
    insert into approval_steps (org_id, request_id, step_no, name_ar, name_en, approver_perm, approver_name, amount)
    values (r.org_id, r.id, 1, 'اعتماد المشتريات', 'Purchasing approval', 'purchasing.approve', 'معتمد المشتريات', r.doc_amount);
  elsif r.doc_type = 'timesheet' then
    select employee_id into v_emp from timesheets where id = r.doc_id;
    v_head := _payroll_line_approver(v_emp);
    if v_head is not null and (v_head = v_emp or _employee_login(v_head) is not distinct from r.submitted_by) then v_head := null; end if;
    for g in
      select x.approver, string_agg(coalesce(x.code || ' ', '') || x.name_ar, '، ' order by x.code) as names,
             array_agg(x.project_id order by x.code) as ids, sum(x.h) as h
        from (select t.project_id, p.code, p.name_ar, sum(t.hours) as h,
                     coalesce(case when p.manager_employee_id is not null and p.manager_employee_id <> v_emp
                                    and _employee_login(p.manager_employee_id) is distinct from r.submitted_by
                                   then p.manager_employee_id end, v_head) as approver
                from timesheet_entries t join projects p on p.id = t.project_id
               where t.timesheet_id = r.doc_id
               group by t.project_id, p.code, p.name_ar, p.manager_employee_id) x
       group by x.approver
    loop
      if g.approver is not null then
        insert into approval_steps (org_id, request_id, step_no, name_ar, name_en, approver_employee_id, approver_name, scope_ids, amount)
        select r.org_id, r.id, 1, g.names, g.names, g.approver, m.first_name_ar || ' ' || m.last_name_ar, g.ids, g.h
          from employees m where m.id = g.approver;
      else
        insert into approval_steps (org_id, request_id, step_no, name_ar, name_en, approver_perm, approver_name, scope_ids, amount)
        values (r.org_id, r.id, 1, g.names, g.names, 'timesheets.approve', 'معتمد جداول الساعات', g.ids, g.h);
      end if;
    end loop;
  end if;
end $$;
revoke execute on function _approval_build_steps(approval_requests) from public, anon, authenticated;

-- 0044 approval_step_details + the hours of a timesheet (the step's projects)
create or replace function approval_step_details(p_step uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s approval_steps%rowtype; r approval_requests%rowtype;
begin
  select * into s from approval_steps where id = p_step and org_id = current_org_id();
  if not found then raise exception 'approval step not found'; end if;
  select * into r from approval_requests where id = s.request_id;
  if _approval_can_decide(s) is null and not has_perm(_approval_doc_view_perm(r.doc_type)) then
    raise exception 'permission denied: %', _approval_doc_view_perm(r.doc_type) using errcode = '42501';
  end if;
  if r.doc_type = 'progress_billing' then
    return coalesce((select jsonb_agg(jsonb_build_object('item_no', b.item_no, 'description', b.description, 'unit', b.unit,
                     'contract_qty', b.quantity, 'previous_qty', l.previous_qty, 'cumulative_qty', l.cumulative_qty,
                     'unit_price', l.unit_price, 'amount', l.current_amount) order by b.sort, b.item_no)
                       from progress_billing_lines l join project_boq_items b on b.id = l.boq_item_id
                      where l.billing_id = r.doc_id and l.cumulative_qty <> l.previous_qty), '[]'::jsonb);
  elsif r.doc_type = 'payroll_run' then
    return coalesce((select jsonb_agg(jsonb_build_object('code', e.code, 'name', e.first_name_ar || ' ' || e.last_name_ar,
                     'job_title', e.job_title, 'gross', l.gross, 'deductions', l.gosi_employee + l.advance_deduction + l.other_deductions,
                     'net', l.net) order by e.code)
                       from payroll_lines l join employees e on e.id = l.employee_id
                      where l.id = any(s.scope_ids)), '[]'::jsonb);
  elsif r.doc_type = 'purchase_request' then
    return coalesce((select jsonb_agg(jsonb_build_object('item_no', l.line_no, 'description', l.description, 'unit', l.unit,
                     'quantity', l.quantity, 'unit_price', l.est_unit_price, 'amount', round(l.quantity * l.est_unit_price, 2),
                     'needed_by', l.needed_by) order by l.line_no)
                       from purchase_request_lines l where l.request_id = r.doc_id), '[]'::jsonb);
  elsif r.doc_type = 'purchase_order' then
    return coalesce((select jsonb_agg(jsonb_build_object('item_no', l.line_no, 'description', l.description, 'unit', l.unit,
                     'quantity', l.quantity, 'unit_price', l.unit_price, 'amount', l.line_net) order by l.line_no)
                       from purchase_order_lines l where l.order_id = r.doc_id), '[]'::jsonb);
  elsif r.doc_type = 'timesheet' then
    return coalesce((select jsonb_agg(jsonb_build_object('work_date', t.work_date, 'project', coalesce(p.code || ' — ', '') || p.name_ar,
                     'boq_item', b.item_no, 'cost_code', t.cost_code, 'hours', t.hours, 'note', t.note) order by t.work_date, p.code)
                       from timesheet_entries t join projects p on p.id = t.project_id left join project_boq_items b on b.id = t.boq_item_id
                      where t.timesheet_id = r.doc_id and (cardinality(s.scope_ids) = 0 or t.project_id = any(s.scope_ids))), '[]'::jsonb);
  end if;
  return '[]'::jsonb;
end $$;

-- the engine moves the timesheet: submitted → approved / rejected / back to draft
create or replace function timesheet_approval_sync()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    update timesheets set status = 'submitted', submitted_at = now(), decision_note = null where id = new.doc_id;
  elsif new.status = 'approved' then
    update timesheets set status = 'approved', approved_at = now(), approved_by = auth.uid(),
           approved_name = (select full_name from org_members where org_id = new.org_id and user_id = auth.uid())
     where id = new.doc_id and status = 'submitted';
  elsif new.status = 'rejected' then
    update timesheets set status = 'rejected', decision_note = new.decision_note where id = new.doc_id and status = 'submitted';
  elsif new.status = 'cancelled' then
    update timesheets set status = 'draft' where id = new.doc_id and status = 'submitted';
  end if;
  return null;
end $$;
create trigger approval_requests_timesheet after insert or update of status on approval_requests
  for each row when (new.doc_type = 'timesheet') execute function timesheet_approval_sync();
revoke execute on function timesheet_approval_sync() from public, anon, authenticated;

-- ── 13. payroll ─────────────────────────────────────────────────────────
alter table payroll_lines
  add column absence_days     numeric(5,2) not null default 0,
  add column overtime_minutes int not null default 0,
  add column late_minutes     int not null default 0;
alter table payroll_line_allocations add column basis text check (basis in ('timesheet', 'allocation', 'default'));

-- 0017 _payroll_add_line + attendance (regular runs, when the company counts attendance in payroll):
-- unexcused absence days → unpaid days; approved overtime → overtime; optional late deduction
create or replace function _payroll_add_line(p_run uuid, p_employee uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  r payroll_runs%rowtype; s payroll_settings%rowtype; e record;
  v_emp_days numeric; v_unpaid numeric; v_factor numeric; v_wage numeric; v_ann numeric;
  a attendance_settings%rowtype; v_abs numeric := 0; v_ot_min int := 0; v_late_min int := 0; v_ot numeric := 0; v_late numeric := 0;
begin
  select * into r from payroll_runs where id = p_run;
  select * into s from payroll_settings where org_id = r.org_id;
  select emp.*, coalesce(pay.basic_salary, 0) as basic_salary, coalesce(pay.housing_allowance, 0) as housing_allowance,
         coalesce(pay.transport_allowance, 0) as transport_allowance, coalesce(pay.other_allowances, 0) as other_allowances
    into e from employees emp left join employee_pay pay on pay.employee_id = emp.id
   where emp.id = p_employee and emp.org_id = r.org_id;
  if not found then raise exception 'employee not found'; end if;

  if r.run_type <> 'regular' then
    insert into payroll_lines (org_id, run_id, employee_id, project_id, is_saudi, worked_days)
    values (r.org_id, p_run, e.id, e.project_id, e.is_saudi, 0);
    return;
  end if;

  -- days employed within the month on a 30-day basis
  v_emp_days := least(s.month_days,
                      (least(coalesce(e.termination_date, r.period_end), r.period_end) - greatest(e.hire_date, r.period_start) + 1)
                      * s.month_days::numeric / (r.period_end - r.period_start + 1));
  if greatest(e.hire_date, r.period_start) = r.period_start and least(coalesce(e.termination_date, r.period_end), r.period_end) = r.period_end then
    v_emp_days := s.month_days;
  end if;
  if v_emp_days <= 0 then raise exception 'employee was not in service during %', r.period; end if;
  select coalesce(sum(least(end_date, r.period_end) - greatest(start_date, r.period_start) + 1), 0) into v_unpaid
    from leave_requests
   where employee_id = e.id and status = 'approved' and leave_type = 'unpaid'
     and start_date <= r.period_end and end_date >= r.period_start;
  -- attendance (0046)
  select * into a from attendance_settings where org_id = r.org_id;
  if coalesce(a.payroll_enabled, false) and not e.attendance_exempt then
    select count(*) filter (where d.status = 'absent'), coalesce(sum(d.ot_approved_minutes), 0), coalesce(sum(d.late_minutes), 0)
      into v_abs, v_ot_min, v_late_min
      from _attendance_days(r.org_id, r.period_start, r.period_end, array[e.id]) d;
    v_unpaid := v_unpaid + v_abs;
    v_ot := round(v_ot_min * e.basic_salary * a.overtime_rate / (a.hourly_month_days * a.hourly_day_hours * 60), 2);
    if a.late_deduction then
      v_late := round(v_late_min * e.basic_salary / (a.hourly_month_days * a.hourly_day_hours * 60), 2);
    end if;
  end if;
  v_unpaid := least(v_unpaid, v_emp_days);
  v_factor := (v_emp_days - v_unpaid) / s.month_days;

  -- no salary on file (e.g. pay not entered yet) → no contribution rather than a negative net on the minimum wage
  v_wage := case when e.gosi_registered and e.basic_salary + e.housing_allowance > 0
                 then least(greatest(e.basic_salary + e.housing_allowance, s.gosi_min_wage), s.gosi_max_wage)
                 else 0 end;
  v_ann := gosi_annuity_rate(e.gosi_scheme, r.period_end, s.legacy_annuity_rate);
  -- partial month (joined/left mid-month): contributions follow the days employed
  v_wage := round(v_wage * v_emp_days / s.month_days, 2);

  insert into payroll_lines (org_id, run_id, employee_id, project_id, is_saudi, worked_days, unpaid_days,
                             basic, housing, transport, other_allowances, gosi_wage, gosi_employee, gosi_employer,
                             overtime, other_deductions, absence_days, overtime_minutes, late_minutes, notes)
  select x.*,
         -- the late deduction never makes the net negative
         least(v_late, greatest(x.b + x.h + x.t + x.o + x.ot_amt - x.ge, 0)), least(v_abs, v_emp_days), v_ot_min, v_late_min,
         case when v_abs > 0 or v_ot_min > 0 or v_late > 0 then
           concat_ws(' · ', case when v_abs > 0 then 'غياب ' || v_abs || ' يوم' end,
                            case when v_ot_min > 0 then 'إضافي ' || round(v_ot_min / 60.0, 2) || ' ساعة' end,
                            case when v_late > 0 then 'خصم تأخير ' || v_late_min || ' دقيقة' end) end
    from (select r.org_id as o_id, p_run as run_id, e.id as emp_id, e.project_id as prj_id, e.is_saudi as saudi,
                 round(v_emp_days - v_unpaid, 2) as wd, v_unpaid as ud,
                 round(e.basic_salary * v_factor, 2) as b, round(e.housing_allowance * v_factor, 2) as h,
                 round(e.transport_allowance * v_factor, 2) as t, round(e.other_allowances * v_factor, 2) as o,
                 v_wage as wage,
                 case when e.is_saudi then round(v_wage * (v_ann + s.saned_rate) / 100, 2) else 0 end as ge,
                 case when e.is_saudi then round(v_wage * (v_ann + s.saned_rate + s.hazards_rate) / 100, 2)
                      else round(v_wage * s.hazards_rate / 100, 2) end as gr,
                 v_ot as ot_amt) x;
end $$;
revoke execute on function _payroll_add_line(uuid, uuid) from public, anon, authenticated;

-- approved timesheet hours of an employee per project within a period
create or replace function _payroll_timesheet_hours(p_employee uuid, p_from date, p_to date)
returns table (project_id uuid, hours numeric)
language sql stable security definer set search_path = public as $$
  select t.project_id, sum(t.hours) from timesheet_entries t join timesheets ts on ts.id = t.timesheet_id
   where t.employee_id = p_employee and ts.status = 'approved' and t.work_date between p_from and p_to
   group by t.project_id
$$;
revoke execute on function _payroll_timesheet_hours(uuid, date, date) from public, anon, authenticated;

-- 0033 _payroll_line_shares + timesheet hours: with approved timesheets in the run's period the line is split
-- by each project's share of the hours (exact ratios; rounding difference to the largest share), else as before
create or replace function _payroll_line_shares(p_line uuid, p_on date, p_use_alloc boolean, p_to_projects boolean)
returns table (share_project uuid, share_pct numeric, share_account text, share_amount numeric, share_gosi numeric)
language plpgsql stable security definer set search_path = public as $$
declare
  l payroll_lines%rowtype; v_base numeric; v_gosi numeric; v_sum numeric;
  v_prj uuid[]; v_pct numeric[]; v_amt numeric[] := '{}'; v_gos numeric[] := '{}'; n int; i int; v_big int := 1;
  v_from date; v_to date;
begin
  select * into l from payroll_lines where id = p_line;
  if not found then return; end if;
  v_base := l.gross - l.other_deductions;
  v_gosi := l.gosi_employer;
  if p_use_alloc then
    select period_start, period_end into v_from, v_to from payroll_runs where id = l.run_id;
    select array_agg(h.project_id order by h.hours desc, h.project_id), array_agg(h.hours * 100 / h.tot order by h.hours desc, h.project_id)
      into v_prj, v_pct
      from (select x.project_id, x.hours, sum(x.hours) over () as tot from _payroll_timesheet_hours(l.employee_id, v_from, v_to) x) h
     where h.tot > 0;
    if v_prj is null then
      select array_agg(a.project_id order by a.pct desc, a.valid_from, a.id), array_agg(a.pct order by a.pct desc, a.valid_from, a.id)
        into v_prj, v_pct
        from employee_project_allocations a
       where a.employee_id = l.employee_id and a.org_id = l.org_id
         and a.valid_from <= p_on and (a.valid_to is null or a.valid_to >= p_on);
      if v_prj is not null then
        select sum(x) into v_sum from unnest(v_pct) x;
        if v_sum < 100 then v_prj := array_append(v_prj, null::uuid); v_pct := array_append(v_pct, 100 - v_sum); end if;
      end if;
    end if;
  end if;
  if v_prj is null then
    v_prj := array[l.project_id]; v_pct := array[100::numeric];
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
    share_pct := round(v_pct[i], 2);
    share_account := case when coalesce(p_to_projects, false) and v_prj[i] is not null then 'cost_labour' else 'salaries_expense' end;
    share_amount := v_amt[i];
    share_gosi := v_gos[i];
    return next;
  end loop;
end $$;
revoke execute on function _payroll_line_shares(uuid, date, boolean, boolean) from public, anon, authenticated;

-- 0043 _payroll_write_snapshot + the basis of each line's split (timesheet hours / % table / default project)
create or replace function _payroll_write_snapshot(p_run uuid, p_kind text, p_je uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare r payroll_runs%rowtype; v_flag boolean; v_id uuid; v_ver int; v_prev uuid; v_legacy uuid; v_def uuid;
begin
  select * into r from payroll_runs where id = p_run;
  select labour_cost_to_projects into v_flag from payroll_settings where org_id = r.org_id;
  select coalesce(max(version), 0) + 1 into v_ver from payroll_allocation_snapshots where run_id = p_run;
  select id into v_prev from payroll_allocation_snapshots where run_id = p_run and is_current;
  if p_kind = 'legacy' then
    select branch_id into v_legacy from journal_entries where id = coalesce(p_je, r.journal_entry_id);
  end if;
  v_def := default_branch_id(r.org_id);
  update payroll_allocation_snapshots set is_current = false where run_id = p_run and is_current;
  insert into payroll_allocation_snapshots (org_id, run_id, version, kind, alloc_date, journal_entry_id)
  values (r.org_id, p_run, v_ver, p_kind, r.period_end, p_je) returning id into v_id;
  insert into payroll_line_allocations (org_id, snapshot_id, run_id, line_id, employee_id, project_id, account_key, pct, amount, gosi_amount, branch_id, basis)
  select r.org_id, v_id, p_run, l.id, l.employee_id, s.share_project, s.share_account, s.share_pct, s.share_amount, s.share_gosi,
         coalesce((select a.branch_id from payroll_line_allocations a where a.snapshot_id = v_prev and a.line_id = l.id limit 1),
                  v_legacy, e.branch_id, v_def),
         case when p_kind = 'legacy' then 'default'
              when exists (select 1 from _payroll_timesheet_hours(l.employee_id, r.period_start, r.period_end)) then 'timesheet'
              when exists (select 1 from employee_project_allocations a where a.employee_id = l.employee_id
                              and a.valid_from <= r.period_end and (a.valid_to is null or a.valid_to >= r.period_end)) then 'allocation'
              else 'default' end
    from payroll_lines l
    join employees e on e.id = l.employee_id
   cross join lateral _payroll_line_shares(l.id, r.period_end, p_kind <> 'legacy', v_flag) s
   where l.run_id = p_run;
  return v_id;
end $$;
revoke execute on function _payroll_write_snapshot(uuid, text, uuid) from public, anon, authenticated;

-- the basis of a run's split per employee (preview or posted)
create or replace function payroll_run_basis(p_run uuid)
returns table (basis text, employees int)
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('payroll.view'); r payroll_runs%rowtype; v_snap uuid;
begin
  select * into r from payroll_runs where id = p_run and org_id = v_org;
  if not found then raise exception 'payroll run not found'; end if;
  select id into v_snap from payroll_allocation_snapshots where run_id = p_run and is_current;
  if v_snap is not null then
    return query select coalesce(a.basis, 'default'), count(distinct a.employee_id)::int from payroll_line_allocations a
                  where a.snapshot_id = v_snap group by 1 order by 1;
  else
    return query
      select x.b, count(*)::int from (
        select case when exists (select 1 from _payroll_timesheet_hours(l.employee_id, r.period_start, r.period_end)) then 'timesheet'
                    when exists (select 1 from employee_project_allocations a where a.employee_id = l.employee_id
                                    and a.valid_from <= r.period_end and (a.valid_to is null or a.valid_to >= r.period_end)) then 'allocation'
                    else 'default' end as b
          from payroll_lines l where l.run_id = p_run) x
       group by 1 order by 1;
  end if;
end $$;

-- ── 14. attention items (0044 + timesheets waiting > 7 days, absent 3+ days) ─
create or replace function attention_items()
returns table (kind text, severity text, title_ar text, title_en text, amount numeric, count int,
               link text, action_ar text, action_en text)
language sql stable security definer set search_path = public as $$
  with
  sc as materialized (select branch_scope() as s, current_default_branch() as d),
  -- ── customer invoices past due (same basis as ar_aging) ──────────────
  ar as (
    select count(*)::int as n, sum(i.net_payable - i.amount_paid) as amt,
           max(local_today() - coalesce(i.due_date, i.issue_date))::int as oldest
      from invoices i
     where i.org_id = current_org_id() and i.status = 'issued' and i.doc_type <> 'credit_note'
       and i.net_payable - i.amount_paid > 0 and coalesce(i.due_date, i.issue_date) < local_today()
       and has_perm('sales.view')
       and ((select s from sc) is null or i.branch_id = any((select s from sc)::uuid[]))),
  -- ── vendor bills overdue or due within 7 days (same basis as ap_aging) ─
  ap as (
    select count(*)::int as n, sum(b.bal) as amt,
           count(*) filter (where b.due < local_today())::int as late,
           count(*) filter (where b.due < local_today() - 30)::int as very_late
      from (select net_payable - amount_paid as bal, coalesce(due_date, bill_date) as due
              from bills where org_id = current_org_id() and status = 'posted' and has_perm('finance.view')
               and ((select s from sc) is null or branch_id = any((select s from sc)::uuid[]))) b
     where b.bal > 0 and b.due <= local_today() + 7),
  -- ── projects with red / amber health warnings ─────────────────────────
  ph as (
    select s.project_id, s.danger, s.warning, s.items -> 0 as top, p.code
      from projects_health_summary() s join projects p on p.id = s.project_id
     where s.danger + s.warning > 0 and has_perm('projects.view')),
  ph_n as (select count(*)::int as n, count(*) filter (where danger > 0)::int as nd from ph),
  -- ── posted payroll whose whole cost stayed general expense ───────────
  --    (labour cost to projects on, the company has active projects, the
  --    period is not closed — a closed period cannot be redistributed)
  pr as (
    select r.id, r.period, r.total_gross
      from payroll_runs r
     where r.org_id = current_org_id() and r.status = 'posted' and has_perm('payroll.view')
       and (select s from sc) is null
       and coalesce((select s.labour_cost_to_projects from payroll_settings s where s.org_id = r.org_id), true)
       and exists (select 1 from projects p where p.org_id = r.org_id and p.status = 'active')
       and not exists (select 1 from fiscal_periods f where f.org_id = r.org_id and f.status = 'closed'
                          and r.period_end between f.start_date and f.end_date)
       and case when exists (select 1 from payroll_allocation_snapshots s where s.run_id = r.id and s.is_current)
                then not exists (select 1 from payroll_allocation_snapshots s join payroll_line_allocations a on a.snapshot_id = s.id
                                  where s.run_id = r.id and s.is_current and a.project_id is not null)
                else not exists (select 1 from payroll_lines l where l.run_id = r.id and l.project_id is not null) end),
  pr_n as (select count(*)::int as n, sum(total_gross) as amt, min(id::text)::uuid as one, min(period) as period from pr),
  -- ── employees outside the structure (only when the company uses units) ─
  --    no unit, or no direct manager — except the head of a top-level unit
  emp as (
    select count(*) filter (where e.department_id is null)::int as no_unit,
           count(*) filter (where e.manager_id is null
                              and not exists (select 1 from departments d where d.org_id = e.org_id and d.head_employee_id = e.id
                                                 and d.parent_id is null))::int as no_mgr,
           count(*) filter (where e.department_id is null or (e.manager_id is null
                              and not exists (select 1 from departments d where d.org_id = e.org_id and d.head_employee_id = e.id
                                                 and d.parent_id is null)))::int as n
      from employees e
     where e.org_id = current_org_id() and e.status <> 'terminated' and has_perm('hr.view')
       and ((select s from sc) is null or coalesce(e.branch_id, (select d from sc)) = any((select s from sc)::uuid[]))
       and exists (select 1 from departments d where d.org_id = e.org_id)),
  -- ── ID / iqama, passport and fixed-term contracts: expired or ≤ 30 days ─
  docs as (
    select d.doc, d.exp
      from employees e
     cross join lateral (values ('id', e.id_expiry), ('passport', e.passport_expiry),
                                ('contract', case when e.contract_type = 'limited' then e.contract_end_date end)) d(doc, exp)
     where e.org_id = current_org_id() and e.status <> 'terminated' and has_perm('hr.view')
       and ((select s from sc) is null or coalesce(e.branch_id, (select d from sc)) = any((select s from sc)::uuid[]))
       and d.exp is not null and d.exp <= local_today() + 30),
  doc_n as (
    select count(*) filter (where doc <> 'contract')::int as n, count(*) filter (where doc <> 'contract' and exp < local_today())::int as expired,
           count(*) filter (where doc = 'contract')::int as cn, count(*) filter (where doc = 'contract' and exp < local_today())::int as c_expired
      from docs),
  -- ── Ajeer contracts ending (ajeer_expiring checks hr.view) ────────────
  aj as (select count(*)::int as n, min(days_left) as soonest from ajeer_expiring(30)),
  -- ── approvals waiting for me (people, not a permission) ──────────────
  apr as (select count(*)::int as n, sum(amount) as amt from my_approvals() where current_org_id() is not null),
  -- ── open fiscal periods older than last month, with entries in them ───
  fp as (
    select count(*)::int as n, min(f.name) as oldest
      from fiscal_periods f
     where f.org_id = current_org_id() and f.status = 'open' and has_perm('accounting.view')
       and f.end_date < (date_trunc('month', local_today()) - interval '1 month')::date
       and exists (select 1 from journal_entries j where j.org_id = f.org_id and j.entry_date between f.start_date and f.end_date
                      and ((select s from sc) is null or j.branch_id = any((select s from sc)::uuid[])))),
  -- ── ZATCA phase 2 active: issued invoices not reported / cleared ─────
  zt as (
    select count(*)::int as n, sum(i.total) as amt, count(*) filter (where i.zatca_status = 'rejected')::int as rejected
      from invoices i
      join zatca_egs g on g.org_id = i.org_id and g.status = 'active'
     where i.org_id = current_org_id() and i.status = 'issued' and has_perm('sales.view')
       and i.zatca_status in ('not_submitted', 'rejected')
       and ((select s from sc) is null or i.branch_id = any((select s from sc)::uuid[]))
       and coalesce(i.issued_at, i.created_at) >= coalesce(g.activated_at, g.created_at)),   -- issued once phase 2 was on
  -- ── commission agreements ending within 30 days ───────────────────────
  ca as (
    select count(*)::int as n, min(a.valid_to - local_today())::int as soonest
      from commission_agreements a
     where a.org_id = current_org_id() and a.status = 'active' and has_perm('commissions.view')
       and a.valid_to between local_today() and local_today() + 30),
  -- ── approved commissions not paid yet ─────────────────────────────────
  cu as (
    select count(*)::int as n, sum(e.amount) as amt, count(*) filter (where e.due_date < local_today())::int as late
      from commission_entries e
     where e.org_id = current_org_id() and e.status = 'approved' and has_perm('commissions.view')
       and ((select s from sc) is null or e.branch_id = any((select s from sc)::uuid[]))),
  -- ── purchase requests waiting for approval (approvers) ────────────────
  prq as (
    select count(*)::int as n, sum((select sum(round(l.quantity * l.est_unit_price, 2)) from purchase_request_lines l where l.request_id = r.id)) as amt
      from purchase_requests r
     where r.org_id = current_org_id() and r.status = 'submitted' and has_perm('purchasing.approve')
       and ((select s from sc) is null or r.branch_id = any((select s from sc)::uuid[]))),
  -- ── purchase orders past their delivery date ──────────────────────────
  pod as (
    select count(*)::int as n, sum(o.total) as amt, max(local_today() - o.delivery_date)::int as oldest
      from purchase_orders o
     where o.org_id = current_org_id() and o.status in ('approved', 'sent', 'partially_received')
       and o.delivery_date < local_today() and has_perm('purchasing.view')
       and ((select s from sc) is null or o.branch_id = any((select s from sc)::uuid[]))),
  -- ── received more than 30 days ago and not billed (oldest receipts billed first) ─
  rnb as (
    select count(distinct x.order_id)::int as n, sum(round(x.q * x.unit_price, 2)) as amt
      from (select l.order_id, l.unit_price,
                   greatest(coalesce((select sum(rl.quantity) from purchase_receipt_lines rl join purchase_receipts rc on rc.id = rl.receipt_id
                                       where rl.order_line_id = l.id and rc.receipt_date < local_today() - 30), 0) - l.billed_qty, 0) as q
              from purchase_order_lines l join purchase_orders o on o.id = l.order_id
             where o.org_id = current_org_id() and o.status in ('approved', 'sent', 'partially_received', 'received')
               and l.received_qty > l.billed_qty and (has_perm('purchasing.view') or has_perm('finance.view'))
               and ((select s from sc) is null or o.branch_id = any((select s from sc)::uuid[]))) x
     where x.q > 0),
  -- ── timesheets waiting for my approval for more than 7 days ───────────
  tsw as (
    select count(distinct m.request_id)::int as n, sum(m.amount) as hrs
      from my_approvals() m
     where current_org_id() is not null and m.doc_type = 'timesheet' and m.submitted_at < now() - interval '7 days'),
  -- ── employees absent 3+ working days in a row up to yesterday, without leave ─
  --    (tracked employees only: those with at least one punch; weekends / holidays do not break a streak)
  abs3 as (
    select count(*)::int as n, max(z.streak)::int as longest
      from (select a.employee_id, count(*) as streak
              from (select d.employee_id, d.status, d.work_date,
                           row_number() over (partition by d.employee_id order by d.work_date desc) as rn,
                           row_number() over (partition by d.employee_id, d.status = 'absent' order by d.work_date desc) as rs
                      from _attendance_days(current_org_id(), local_today() - 21, local_today() - 1, null) d
                     where d.day_type = 'workday'
                       and ((select s from sc) is null or d.branch_id = any((select s from sc)::uuid[]))
                       and exists (select 1 from attendance_punches x where x.employee_id = d.employee_id)
                       and not exists (select 1 from employees ex where ex.id = d.employee_id and ex.attendance_exempt)) a
             where a.status = 'absent' and a.rn = a.rs        -- the run of absences that reaches the latest working day
             group by a.employee_id
            having count(*) >= 3) z
     where current_org_id() is not null and has_perm('attendance.view')),
  x as (
    select 1 as ord, 'ar_overdue'::text as kind, case when oldest > 60 then 'danger' else 'warning' end as severity,
           'فواتير عملاء متأخرة السداد: ' || n || ' — أقدمها متأخرة ' || oldest || ' يوم' as title_ar,
           'Overdue customer invoices: ' || n || ' — the oldest is ' || oldest || ' days late' as title_en,
           amt as amount, n as count, '/reports/overdue'::text as link, 'تحصيل'::text as action_ar, 'Collect'::text as action_en
      from ar where n > 0
    union all
    select 2, 'bills_due', case when very_late > 0 then 'danger' when late > 0 then 'warning' else 'info' end,
           'فواتير موردين مستحقة خلال 7 أيام: ' || n || case when late > 0 then ' (منها ' || late || ' متأخرة)' else '' end,
           'Vendor bills due within 7 days: ' || n || case when late > 0 then ' (' || late || ' overdue)' else '' end,
           amt, n, '/finance/bills', 'سداد', 'Pay'
      from ap where n > 0
    union all
    select 3, 'project_health', case when ph.danger > 0 then 'danger' else 'warning' end,
           case ph.top ->> 'code'
             when 'boq_over_contract'     then 'جدول كميات ' || ph.code || ' يتجاوز العقد'
             when 'boq_under_contract'    then 'جدول كميات ' || ph.code || ' أقل من العقد'
             when 'billed_over_boq'       then 'المفوتر في ' || ph.code || ' يتجاوز جدول الكميات'
             when 'billed_over_completed' then 'فواتير ' || ph.code || ' أكبر من الأعمال المنجزة'
             when 'billed_over_contract'  then 'المفوتر في ' || ph.code || ' تجاوز قيمة العقد'
             when 'invoices_overdue'      then 'مستحقات متأخرة على ' || ph.code
             when 'budget_exceeded'       then 'تكاليف ' || ph.code || ' تجاوزت الميزانية'
             when 'budget_near_limit'     then 'تكاليف ' || ph.code || ' قاربت الميزانية'
             when 'committed_over_budget' then 'تكاليف ' || ph.code || ' مع أوامر الشراء تتجاوز الميزانية'
             when 'no_cost_recorded'      then ph.code || ' بلا تكاليف مسجّلة'
             when 'retention_held'        then 'محتجزات ' || ph.code || ' لدى العميل'
             else 'تنبيهات على المشروع ' || ph.code end
             || case when ph.danger + ph.warning > 1 then ' (+' || (ph.danger + ph.warning - 1) || ')' else '' end,
           case ph.top ->> 'code'
             when 'boq_over_contract'     then ph.code || ' BOQ exceeds the contract'
             when 'boq_under_contract'    then ph.code || ' BOQ is below the contract'
             when 'billed_over_boq'       then ph.code || ' billed beyond the BOQ'
             when 'billed_over_completed' then ph.code || ' billed above the certified work'
             when 'billed_over_contract'  then ph.code || ' billed beyond the contract'
             when 'invoices_overdue'      then ph.code || ' has overdue invoices'
             when 'budget_exceeded'       then ph.code || ' cost is over budget'
             when 'budget_near_limit'     then ph.code || ' cost is near the budget'
             when 'committed_over_budget' then ph.code || ' cost with purchase orders exceeds the budget'
             when 'no_cost_recorded'      then ph.code || ' has no recorded cost'
             when 'retention_held'        then ph.code || ' retention held by the customer'
             else 'Warnings on project ' || ph.code end
             || case when ph.danger + ph.warning > 1 then ' (+' || (ph.danger + ph.warning - 1) || ')' else '' end,
           abs(coalesce((ph.top ->> 'difference')::numeric, (ph.top ->> 'amount')::numeric)),
           ph.danger + ph.warning, '/projects/' || ph.project_id, 'مراجعة', 'Review'
      from ph, ph_n where ph_n.n = 1
    union all
    select 3, 'projects_health', case when nd > 0 then 'danger' else 'warning' end,
           'مشاريع فيها تنبيهات: ' || n, 'Projects with warnings: ' || n,
           null::numeric, n, '/projects', 'مراجعة', 'Review'
      from ph_n where n > 1
    union all
    select 4, 'payroll_unallocated', 'warning',
           case when n = 1 then 'رواتب ' || period || ' حُمّلت كلها على المصروفات العامة لا على المشاريع'
                else 'مسيّرات رواتب لم تُوزّع على المشاريع: ' || n end,
           case when n = 1 then 'Payroll ' || period || ' was charged to general expense, not to projects'
                else 'Payroll runs not allocated to projects: ' || n end,
           amt, n, case when n = 1 then '/payroll/' || one else '/payroll/allocations' end, 'توزيع', 'Allocate'
      from pr_n where n > 0
    union all
    select 5, 'documents_expiring', case when expired > 0 then 'danger' else 'warning' end,
           'هويات وإقامات وجوازات منتهية أو تنتهي خلال 30 يوماً: ' || n || case when expired > 0 then ' (منها ' || expired || ' منتهية)' else '' end,
           'IDs / iqamas / passports expired or expiring within 30 days: ' || n || case when expired > 0 then ' (' || expired || ' expired)' else '' end,
           null::numeric, n, '/reports/expiry', 'تجديد', 'Renew'
      from doc_n where n > 0
    union all
    select 6, 'contracts_expiring', case when c_expired > 0 then 'danger' else 'warning' end,
           'عقود عمل منتهية أو تنتهي خلال 30 يوماً: ' || cn || case when c_expired > 0 then ' (منها ' || c_expired || ' منتهية)' else '' end,
           'Employment contracts expired or ending within 30 days: ' || cn || case when c_expired > 0 then ' (' || c_expired || ' expired)' else '' end,
           null::numeric, cn, '/reports/expiry', 'تجديد', 'Renew'
      from doc_n where cn > 0
    union all
    select 7, 'ajeer_expiring', case when soonest <= 7 then 'warning' else 'info' end,
           'عقود عمالة مؤقتة (أجير) تنتهي خلال 30 يوماً: ' || n,
           'Temporary-worker (Ajeer) contracts ending within 30 days: ' || n,
           null::numeric, n, '/hr/ajeer', 'تجديد', 'Renew'
      from aj where n > 0
    union all
    select 8, 'approvals_pending', 'warning',
           'اعتمادات بانتظارك: ' || n, 'Approvals waiting for you: ' || n,
           amt, n, '/approvals', 'اعتماد', 'Approve'
      from apr where n > 0
    union all
    select 9, 'employees_structure', 'info',
           case when no_unit > 0 and no_mgr > 0 then 'موظفون بلا وحدة تنظيمية (' || no_unit || ') أو بلا مدير مباشر (' || no_mgr || ')'
                when no_unit > 0 then 'موظفون بلا وحدة تنظيمية: ' || no_unit
                else 'موظفون بلا مدير مباشر: ' || no_mgr end,
           case when no_unit > 0 and no_mgr > 0 then 'Employees without a unit (' || no_unit || ') or a direct manager (' || no_mgr || ')'
                when no_unit > 0 then 'Employees without a unit: ' || no_unit
                else 'Employees without a direct manager: ' || no_mgr end,
           null::numeric, n, '/hr/employees', 'إكمال', 'Complete'
      from emp where n > 0
    union all
    select 10, 'periods_open', 'info',
           'فترات مالية مفتوحة أقدم من الشهر السابق: ' || n || ' (أقدمها ' || oldest || ')',
           'Open fiscal periods older than last month: ' || n || ' (oldest ' || oldest || ')',
           null::numeric, n, '/accounting/periods', 'إقفال', 'Close'
      from fp where n > 0
    union all
    select 11, 'zatca_unreported', case when rejected > 0 then 'danger' else 'warning' end,
           'فواتير لم تُبلَّغ إلى زاتكا بعد: ' || n || case when rejected > 0 then ' (منها ' || rejected || ' مرفوضة)' else '' end,
           'Invoices not yet reported to ZATCA: ' || n || case when rejected > 0 then ' (' || rejected || ' rejected)' else '' end,
           amt, n, '/sales/invoices', 'إرسال', 'Submit'
      from zt where n > 0
    union all
    select 12, 'commission_agreements_expiring', case when soonest <= 7 then 'warning' else 'info' end,
           'اتفاقيات عمولة وسطاء تنتهي خلال 30 يوماً: ' || n,
           'Referral commission agreements ending within 30 days: ' || n,
           null::numeric, n, '/finance/commissions?tab=agreements', 'تجديد', 'Renew'
      from ca where n > 0
    union all
    select 13, 'commissions_unpaid', case when late > 0 then 'warning' else 'info' end,
           'عمولات وسطاء معتمدة لم تُصرف: ' || n || case when late > 0 then ' (منها ' || late || ' مستحقة)' else '' end,
           'Approved referral commissions not paid: ' || n || case when late > 0 then ' (' || late || ' due)' else '' end,
           amt, n, '/finance/commissions?tab=entries&status=approved', 'صرف', 'Pay'
      from cu where n > 0
    union all
    select 14, 'purchase_requests_pending', 'warning',
           'طلبات شراء بانتظار الاعتماد: ' || n, 'Purchase requests awaiting approval: ' || n,
           amt, n, '/purchasing/requests?status=submitted', 'اعتماد', 'Approve'
      from prq where n > 0
    union all
    select 15, 'purchase_orders_overdue', case when oldest > 14 then 'danger' else 'warning' end,
           'أوامر شراء تأخر توريدها: ' || n || ' — أقدمها متأخر ' || oldest || ' يوم',
           'Purchase orders past their delivery date: ' || n || ' — the oldest is ' || oldest || ' days late',
           amt, n, '/purchasing/orders?status=overdue', 'متابعة المورد', 'Chase the vendor'
      from pod where n > 0
    union all
    select 16, 'received_not_billed', 'warning',
           'مستلمات لم تصل فاتورتها منذ أكثر من 30 يوماً: ' || n || ' أمر شراء',
           'Received more than 30 days ago and not billed: ' || n || ' purchase order(s)',
           amt, n, '/purchasing/orders?status=unbilled', 'طلب الفاتورة', 'Get the bill'
      from rnb where n > 0
    union all
    select 17, 'timesheets_waiting', 'warning',
           'جداول ساعات بانتظار اعتمادك منذ أكثر من 7 أيام: ' || n,
           'Timesheets waiting for your approval for more than 7 days: ' || n,
           hrs, n, '/approvals?type=timesheet', 'اعتماد', 'Approve'
      from tsw where n > 0
    union all
    select 18, 'employees_absent', case when longest >= 10 then 'danger' else 'warning' end,
           'موظفون غائبون 3 أيام عمل متتالية أو أكثر دون إجازة: ' || n,
           'Employees absent 3 or more working days in a row without leave: ' || n,
           null::numeric, n, '/attendance/reports?tab=absence', 'متابعة', 'Follow up'
      from abs3 where n > 0)
  select r.kind, r.severity, r.title_ar, r.title_en, round(r.amount, 2), r.count, r.link, r.action_ar, r.action_en
    from x r
   where current_org_id() is not null
   order by case r.severity when 'danger' then 0 when 'warning' then 1 when 'info' then 2 else 3 end, r.ord
$$;
