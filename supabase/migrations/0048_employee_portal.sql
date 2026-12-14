-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0048 — Employee self-service portal (بوابة الموظف)
-- ════════════════════════════════════════════════════════════════════════
-- Until now every login was a management user. The portal serves every
-- employee: their own profile, payslips, leave, letters, advances, other
-- requests, announcements (and later attendance, from the mobile app).
--
-- 1. Accounts (linked model)
--   • employee_portal_accounts: one row per employee, created automatically
--     for every new employee (trigger) and backfilled for the existing ones —
--     status inactive | active | suspended. No login and no membership exist
--     until HR activates the account.
--   • activation is from the management side only («تفعيل حساب البوابة», the
--     new permission hr.portal): /api/invite invites / finds the login
--     by the employee's e-mail (service role), then portal_activate_account()
--     links it: org membership with the built-in role `employee` (holds only
--     ess.self) scoped to the employee's branch, employees.user_id, status
--     active. A management user who is also an employee keeps their role and
--     their branch access; only the link is added — and only the company owner
--     may link such an existing management login (it would read that employee's
--     payslips). A login the portal brought in (ess_portal_logins) is not
--     «invited» for can_create_organization(): a self-service user cannot
--     create a company while sign-up is invite-only.
--   • suspend / reactivate (portal_set_account_status): the membership of an
--     `employee`-role login goes inactive / active again (current_org_id() is
--     null for an inactive member, so every request of theirs is refused).
--   • kept in sync with the employee record (triggers on employees): a branch
--     change moves the account and the membership scope; termination
--     (status terminated, or a termination date reached — also caught by the
--     daily job and checked on every portal call) suspends the account; the
--     e-mail of a linked account changes only through the service path
--     (portal_change_email, which /api/invite calls after changing the
--     login e-mail); employees.user_id changes only through activation (or by
--     the company owner, as before); deleting an employee deactivates an
--     `employee`-role membership and the account goes with the record.
-- 2. Self-only access: my_employee_id() — the caller's employee in the current
--   company, only with an active account. Every portal read and write is a
--   security-definer function keyed on it; no table policy is widened. A
--   self-service member holds no module permission, so every management table
--   and RPC already answers nothing; the member list (org_members) is narrowed
--   to their own row for self-service roles (restrictive policy).
-- 3. Requests go through the approval engine (0028) as two document types:
--   leave_request (the employee's leave: direct manager → HR) and ess_request
--   (letters, data changes, advances, other: HR — IBAN changes need
--   hr.salaries; advances: manager → finance). The engine's inbox, e-mails and
--   history apply unchanged; ess_approval_sync() carries the outcome out:
--   leave approved / rejected, a letter issued (numbered LTR-…, verification
--   token), data applied (audited), an advance recorded. HR deciding a portal
--   leave in the leave screen (decide_leave) closes its approval request too.
-- 4. Letters: number from next_doc_number(org, 'LTR'), random token, public
--   verify_letter(token) (anon) that reveals no salary; HR can revoke.
-- 5. Advances: employee_advances + installments deducted into a draft payroll
--   run's advance_deduction by apply_advance_installments(); an advance is
--   settled when the deducted installments of posted runs reach the amount.
-- 6. Announcements by audience (all / branch / unit), HR inbox, settings,
--   attention item, e-mail on decisions (kind ess_decision).
-- Functions redefined (latest copied, minimal change):
--   can_create_organization (0032) · org_members_branch_check (0043) · decide_leave (0006) · _approval_doc_view_perm,
--   _approval_doc, _approval_build_steps, approval_step_details (latest: 0046) ·
--   attention_items (latest: 0047) — the addition is delimited by «0048 ESS».
-- ════════════════════════════════════════════════════════════════════════

-- ── 1. permissions and the built-in role ────────────────────────────────
insert into permissions (key, module, name_ar, name_en) values
  ('ess.self',  'ess', 'استخدام بوابة الموظف (الخدمة الذاتية)', 'Use the employee self-service portal'),
  ('hr.portal', 'hr',  'تفعيل وإيقاف حسابات بوابة الموظفين',    'Activate and suspend employee portal accounts')
on conflict do nothing;
-- hr.portal: new companies through 'hr.%' (HR) and '%' (admin); existing companies here
insert into role_permissions (org_id, role_key, perm_key)
select r.org_id, r.key, 'hr.portal' from roles r where r.key in ('admin', 'hr')
on conflict do nothing;

-- the self-service role: created with every company's roles (after the admin
-- role, so no seed function is redefined) and for the existing companies
create or replace function _ess_seed_employee_role()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into roles (org_id, key, name_ar, name_en) values (new.org_id, 'employee', 'موظف (بوابة الموظف)', 'Employee (self-service)')
  on conflict do nothing;
  insert into role_permissions (org_id, role_key, perm_key) values (new.org_id, 'employee', 'ess.self')
  on conflict do nothing;
  return null;
end $$;
create trigger roles_zess_employee after insert on roles
  for each row when (new.key = 'admin') execute function _ess_seed_employee_role();
insert into roles (org_id, key, name_ar, name_en)
select id, 'employee', 'موظف (بوابة الموظف)', 'Employee (self-service)' from organizations on conflict do nothing;
insert into role_permissions (org_id, role_key, perm_key)
select id, 'employee', 'ess.self' from organizations on conflict do nothing;

-- a self-service member: holds ess.self and no other permission (never the owner)
create or replace function _ess_portal_only()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select not m.is_owner
                          and exists (select 1 from role_permissions rp where rp.org_id = m.org_id and rp.role_key = m.role_key and rp.perm_key = 'ess.self')
                          and not exists (select 1 from role_permissions rp where rp.org_id = m.org_id and rp.role_key = m.role_key and rp.perm_key <> 'ess.self')
                     from org_members m
                    where m.org_id = public.current_org_id() and m.user_id = auth.uid() and m.active), false)
$$;
-- self-service members see their own membership only (not the company's users and e-mails)
create policy members_ess_self on org_members as restrictive for select to authenticated
  using (user_id = (select auth.uid()) or not (select _ess_portal_only()));

-- ── 2. employee fields the portal updates ───────────────────────────────
alter table employees
  add column address                    text,
  add column emergency_contact_name     text,
  add column emergency_contact_phone    text,
  add column emergency_contact_relation text;
-- one employee per login in a company
create unique index if not exists employees_org_user_unique on employees(org_id, user_id) where user_id is not null;

-- ── 3. settings ─────────────────────────────────────────────────────────
create table ess_settings (
  org_id               uuid primary key references organizations(id) on delete cascade,
  enabled              boolean not null default true,
  services             jsonb   not null default '{"payslips":true,"leave":true,"letters":true,"advances":true,"data_change":true,"other":true,"announcements":true,"attendance":true}'::jsonb,
  letter_templates     jsonb   not null default '{}'::jsonb,       -- { "salary_ar": "…", "salary_en": "…", … } — empty: the built-in text
  signer_name          text,
  signer_title         text,
  signer_name_en       text,
  signer_title_en      text,
  payday               int check (payday between 1 and 31),        -- null: the last day of the month
  max_pending_letters  int     not null default 5 check (max_pending_letters between 1 and 50),
  advance_max_months   int     not null default 12 check (advance_max_months between 1 and 60),
  advance_max_salaries numeric(6,2) not null default 3 check (advance_max_salaries > 0),
  updated_at           timestamptz not null default now(),
  updated_by           uuid
);
alter table ess_settings enable row level security;
create policy ess_settings_read on ess_settings for select to authenticated
  using (org_id = (select current_org_id()) and (select has_perm('hr.view')));
revoke insert, update, delete on ess_settings from authenticated, anon;   -- save_ess_settings()

create or replace function _ess_settings(p_org uuid)
returns ess_settings language sql stable security definer set search_path = public as $$
  select coalesce((select s from ess_settings s where s.org_id = p_org), row(p_org, true,
    '{"payslips":true,"leave":true,"letters":true,"advances":true,"data_change":true,"other":true,"announcements":true,"attendance":true}'::jsonb,
    '{}'::jsonb, null, null, null, null, null, 5, 12, 3, now(), null)::ess_settings)
$$;

create or replace function save_ess_settings(p jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('hr.manage'); s ess_settings;
begin
  s := _ess_settings(v_org);
  insert into ess_settings (org_id, enabled, services, letter_templates, signer_name, signer_title, signer_name_en, signer_title_en,
                            payday, max_pending_letters, advance_max_months, advance_max_salaries, updated_at, updated_by)
  values (v_org,
          coalesce((p ->> 'enabled')::boolean, s.enabled),
          case when jsonb_typeof(p -> 'services') = 'object' then s.services || (p -> 'services') else s.services end,
          case when jsonb_typeof(p -> 'letter_templates') = 'object' then p -> 'letter_templates' else s.letter_templates end,
          case when p ? 'signer_name' then nullif(trim(p ->> 'signer_name'), '') else s.signer_name end,
          case when p ? 'signer_title' then nullif(trim(p ->> 'signer_title'), '') else s.signer_title end,
          case when p ? 'signer_name_en' then nullif(trim(p ->> 'signer_name_en'), '') else s.signer_name_en end,
          case when p ? 'signer_title_en' then nullif(trim(p ->> 'signer_title_en'), '') else s.signer_title_en end,
          case when p ? 'payday' then nullif(p ->> 'payday', '')::int else s.payday end,
          coalesce(nullif(p ->> 'max_pending_letters', '')::int, s.max_pending_letters),
          coalesce(nullif(p ->> 'advance_max_months', '')::int, s.advance_max_months),
          coalesce(nullif(p ->> 'advance_max_salaries', '')::numeric, s.advance_max_salaries),
          now(), auth.uid())
  on conflict (org_id) do update set enabled = excluded.enabled, services = excluded.services, letter_templates = excluded.letter_templates,
    signer_name = excluded.signer_name, signer_title = excluded.signer_title, signer_name_en = excluded.signer_name_en,
    signer_title_en = excluded.signer_title_en, payday = excluded.payday, max_pending_letters = excluded.max_pending_letters,
    advance_max_months = excluded.advance_max_months, advance_max_salaries = excluded.advance_max_salaries,
    updated_at = now(), updated_by = auth.uid();
  perform log_audit(v_org, 'ess.settings', 'ess_settings', v_org::text, p - 'letter_templates');
end $$;

-- ── 4. portal accounts ──────────────────────────────────────────────────
create table employee_portal_accounts (
  employee_id         uuid primary key references employees(id) on delete cascade,
  org_id              uuid not null references organizations(id) on delete cascade,
  branch_id           uuid,                         -- the employee's branch (kept in sync)
  status              text not null default 'inactive' check (status in ('inactive','active','suspended')),
  user_id             uuid,                         -- the linked login (from activation on)
  activated_at        timestamptz,
  activated_by        uuid,
  deactivated_at      timestamptz,
  deactivated_by      uuid,
  deactivation_reason text,
  last_seen_at        timestamptz,                  -- last portal visit (my_portal_home)
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);
create index on employee_portal_accounts(org_id, status);
alter table employee_portal_accounts enable row level security;
create policy employee_portal_accounts_read on employee_portal_accounts for select to authenticated
  using (org_id = (select current_org_id()) and (select has_perm('hr.view')));
create policy employee_portal_accounts_branch_scope on employee_portal_accounts as restrictive for all to authenticated
  using ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]))
  with check ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]));
revoke insert, update, delete on employee_portal_accounts from authenticated, anon;   -- functions only
create trigger employee_portal_accounts_zzscope before insert or update or delete on employee_portal_accounts
  for each row execute function branch_scope_guard('employee');
create trigger employee_portal_accounts_upd_at before update on employee_portal_accounts for each row execute function set_updated_at();

-- backfill: every existing employee gets an inactive account
insert into employee_portal_accounts (employee_id, org_id, branch_id)
select e.id, e.org_id, coalesce(e.branch_id, (select b.id from branches b where b.org_id = e.org_id and b.is_default)) from employees e
on conflict do nothing;

-- internal: is a link / e-mail change coming from the portal functions? (a transaction-local flag)
create or replace function _ess_syncing()
returns boolean language sql stable as $$
  select coalesce(current_setting('gdxora.ess_sync', true), '') = 'on'
$$;

-- every new employee → an inactive account
create or replace function _ess_employee_created()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into employee_portal_accounts (employee_id, org_id, branch_id)
  values (new.id, new.org_id, public._employee_branch(new.id))
  on conflict do nothing;
  return null;
end $$;
create trigger employees_zess_account after insert on employees for each row execute function _ess_employee_created();

-- the login link and a linked login's e-mail change only through the portal functions
-- (the owner may still set the link directly, as before; the service role is trusted)
create or replace function _ess_employee_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if _ess_syncing() or request_role() = 'service_role' then return new; end if;
  if (tg_op = 'INSERT' and new.user_id is not null) or (tg_op = 'UPDATE' and new.user_id is distinct from old.user_id) then
    if not exists (select 1 from org_members m where m.org_id = new.org_id and m.user_id = auth.uid() and m.active and m.is_owner) then
      raise exception 'the portal login is linked through «تفعيل حساب البوابة» (activate the portal account)' using errcode = '42501';
    end if;
  end if;
  if tg_op = 'UPDATE' and lower(trim(coalesce(new.email, ''))) is distinct from lower(trim(coalesce(old.email, '')))
     and exists (select 1 from employee_portal_accounts a where a.employee_id = new.id and a.user_id is not null and a.status <> 'inactive') then
    raise exception 'this e-mail is the employee''s portal login — change it from «حساب البوابة» → «تغيير البريد»' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger employees_ess_guard before insert or update on employees for each row execute function _ess_employee_guard();

-- suspend (internal): the account, and an `employee`-role membership
create or replace function _ess_suspend(p_employee uuid, p_reason text, p_actor uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare a employee_portal_accounts%rowtype;
begin
  select * into a from employee_portal_accounts where employee_id = p_employee for update;
  if not found or a.status <> 'active' then return false; end if;
  update employee_portal_accounts set status = 'suspended', deactivated_at = now(), deactivated_by = p_actor, deactivation_reason = p_reason
   where employee_id = p_employee;
  if a.user_id is not null then
    update org_members set active = false where org_id = a.org_id and user_id = a.user_id and role_key = 'employee' and not is_owner;
  end if;
  insert into audit_log (org_id, actor_id, actor_name, action, entity, entity_id, details)
  values (a.org_id, p_actor, (select full_name from org_members where org_id = a.org_id and user_id = p_actor),
          'portal.suspend', 'employee', p_employee::text, jsonb_build_object('reason', p_reason));
  return true;
end $$;

-- branch change → the account and the self-service membership follow; termination → suspended
create or replace function _ess_employee_changed()
returns trigger language plpgsql security definer set search_path = public as $$
declare a employee_portal_accounts%rowtype; v_branch uuid;
begin
  select * into a from employee_portal_accounts where employee_id = new.id;
  if not found then return null; end if;
  if new.branch_id is distinct from old.branch_id then
    v_branch := public._employee_branch(new.id);
    update employee_portal_accounts set branch_id = v_branch where employee_id = new.id;
    if a.user_id is not null then
      perform set_config('gdxora.ess_sync', 'on', true);
      update org_members set default_branch_id = v_branch, branch_ids = array[v_branch]
       where org_id = new.org_id and user_id = a.user_id and role_key = 'employee' and not is_owner;
      perform set_config('gdxora.ess_sync', '', true);
    end if;
  end if;
  if a.status = 'active'
     and ((new.status = 'terminated' and old.status is distinct from 'terminated')
          or (new.termination_date is distinct from old.termination_date and new.termination_date < local_today())) then
    perform _ess_suspend(new.id, 'terminated', auth.uid());
  end if;
  return null;
end $$;
create trigger employees_zess_sync after update on employees for each row execute function _ess_employee_changed();

-- deleting an employee: their self-service membership goes inactive (the account is removed with the record)
create or replace function _ess_employee_deleted()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.user_id is not null and exists (select 1 from organizations where id = old.org_id) then
    update org_members set active = false where org_id = old.org_id and user_id = old.user_id and role_key = 'employee' and not is_owner;
  end if;
  return old;
end $$;
create trigger employees_ess_delete before delete on employees for each row execute function _ess_employee_deleted();

-- 0043 org_members_branch_check — the portal sync (branch change of a self-service member) passes
create or replace function org_members_branch_check()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.branch_ids is not null then
    if exists (select 1 from unnest(new.branch_ids) x where not exists (select 1 from branches b where b.id = x and b.org_id = new.org_id)) then
      raise exception 'allowed branches must be branches of this company';
    end if;
    if new.default_branch_id is not null and not (new.default_branch_id = any(new.branch_ids)) then
      raise exception 'the default branch must be one of the allowed branches';
    end if;
  end if;
  if tg_op = 'UPDATE' and new.branch_ids is distinct from old.branch_ids and public.branch_scope() is not null
     and not public._ess_syncing() then
    raise exception 'only a user with access to every branch can change branch access' using errcode = '42501';
  end if;
  return new;
end $$;

-- logins that came into the system through a portal activation (no membership anywhere before it):
-- their GoTrue invitation (auth.users.invited_at) is not an invitation to create a company
create table ess_portal_logins (
  user_id    uuid primary key,
  org_id     uuid not null references organizations(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table ess_portal_logins enable row level security;            -- no policy: functions only
revoke all on ess_portal_logins from anon, authenticated;

-- 0032 can_create_organization — a self-service (employee-role) membership is not an invitation,
-- and neither is the invitation e-mail a portal activation sent (sign-up stays invite-only for them)
create or replace function can_create_organization()
returns boolean language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and (
    platform_signup_open()
    or exists (select 1 from org_members where user_id = auth.uid() and (role_key <> 'employee' or is_owner))
    or exists (select 1 from auth.users where id = auth.uid() and invited_at is not null
                  and not exists (select 1 from ess_portal_logins p where p.user_id = auth.uid())))
$$;

-- activation (service role: /api/invite, after inviting / finding the login by e-mail)
create or replace function portal_activate_account(p_employee uuid, p_actor uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_org uuid := current_org_id(); e employees%rowtype; a employee_portal_accounts%rowtype; m org_members%rowtype;
        v_email text; v_user uuid; v_branch uuid; v_kept boolean := false; v_other text; v_member boolean;
begin
  if request_role() is distinct from 'service_role' then raise exception 'activation runs on the server' using errcode = '42501'; end if;
  if v_org is null then raise exception 'no active organization' using errcode = '42501'; end if;
  select * into e from employees where id = p_employee and org_id = v_org for update;
  if not found then raise exception 'employee not found'; end if;
  if e.status = 'terminated' or (e.termination_date is not null and e.termination_date < local_today()) then
    raise exception 'a terminated employee cannot get a portal account';
  end if;
  v_email := lower(trim(coalesce(e.email, '')));
  if not _notif_email_ok(v_email) then
    raise exception 'the employee has no valid e-mail — add a work or personal e-mail on the employee record first';
  end if;
  select id into v_user from auth.users where lower(email) = v_email;
  if v_user is null then raise exception 'no login with this e-mail yet — send the invitation first'; end if;
  if p_actor is not null and p_actor = v_user then
    raise exception 'you cannot link a portal account to your own login — another HR user activates it' using errcode = '42501';
  end if;
  select first_name_ar || ' ' || last_name_ar || ' (' || coalesce(code, '') || ')' into v_other
    from employees where org_id = v_org and user_id = v_user and id <> e.id;
  if v_other is not null then raise exception 'this login is already linked to another employee: %', v_other; end if;
  select * into a from employee_portal_accounts where employee_id = e.id for update;
  if not found then
    insert into employee_portal_accounts (employee_id, org_id, branch_id) values (e.id, v_org, _employee_branch(e.id)) returning * into a;
  end if;
  v_branch := _employee_branch(e.id);
  select * into m from org_members where org_id = v_org and user_id = v_user;
  v_member := found;
  -- linking an existing management login of this company (it would see this employee's payslips) is for the owner only
  if v_member and (m.role_key <> 'employee' or m.is_owner)
     and not exists (select 1 from org_members o where o.org_id = v_org and o.user_id = p_actor and o.is_owner and o.active) then
    raise exception 'this e-mail belongs to an existing user of the company — only the company owner can link it to an employee' using errcode = '42501';
  end if;
  -- a login new to every company: its invitation came from the portal (no company creation, see can_create_organization)
  if not exists (select 1 from org_members where user_id = v_user) then
    insert into ess_portal_logins (user_id, org_id) values (v_user, v_org) on conflict do nothing;
  end if;

  perform set_config('gdxora.ess_sync', 'on', true);
  if not v_member then
    insert into org_members (org_id, user_id, role_key, full_name, email, default_branch_id, branch_ids)
    values (v_org, v_user, 'employee', e.first_name_ar || ' ' || e.last_name_ar, v_email, v_branch, case when v_branch is not null then array[v_branch] end);
  elsif m.role_key = 'employee' and not m.is_owner then
    update org_members set active = true, default_branch_id = v_branch, branch_ids = case when v_branch is not null then array[v_branch] end
     where org_id = v_org and user_id = v_user;
  else
    v_kept := true;                       -- a management user: role and branch access stay as they are
  end if;
  update employees set user_id = v_user where id = e.id;
  perform set_config('gdxora.ess_sync', '', true);

  update employee_portal_accounts set status = 'active', user_id = v_user, branch_id = v_branch, activated_at = now(), activated_by = p_actor,
         deactivated_at = null, deactivated_by = null, deactivation_reason = null
   where employee_id = e.id;
  insert into audit_log (org_id, actor_id, actor_name, action, entity, entity_id, details)
  values (v_org, p_actor, (select full_name from org_members where org_id = v_org and user_id = p_actor),
          'portal.activate', 'employee', e.id::text, jsonb_build_object('email', v_email, 'kept_role', v_kept));
  return jsonb_build_object('employee_id', e.id, 'user_id', v_user, 'email', v_email, 'kept_role', v_kept,
                            'role', case when v_kept then m.role_key else 'employee' end);
end $$;

-- suspend / reactivate from the management side
create or replace function portal_set_account_status(p_employee uuid, p_status text, p_reason text default null)
returns text language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('hr.portal'); a employee_portal_accounts%rowtype; e employees%rowtype;
begin
  select * into e from employees where id = p_employee and org_id = v_org;
  if not found or not branch_allowed(_employee_branch(p_employee)) then raise exception 'employee not found'; end if;
  select * into a from employee_portal_accounts where employee_id = p_employee for update;
  if not found then raise exception 'portal account not found'; end if;
  if p_status = 'suspended' then
    if a.status <> 'active' then raise exception 'only an active portal account can be suspended'; end if;
    perform _ess_suspend(p_employee, coalesce(nullif(trim(p_reason), ''), 'suspended'), auth.uid());
  elsif p_status = 'active' then
    if a.status <> 'suspended' or a.user_id is null then raise exception 'only a suspended account can be reactivated — activate it first'; end if;
    if e.status = 'terminated' or (e.termination_date is not null and e.termination_date < local_today()) then
      raise exception 'a terminated employee cannot get a portal account';
    end if;
    if e.user_id is distinct from a.user_id then raise exception 'the login link changed — activate the account again'; end if;
    update org_members set active = true where org_id = v_org and user_id = a.user_id and role_key = 'employee' and not is_owner;
    update employee_portal_accounts set status = 'active', activated_at = now(), activated_by = auth.uid(),
           deactivated_at = null, deactivated_by = null, deactivation_reason = null
     where employee_id = p_employee;
    perform log_audit(v_org, 'portal.reactivate', 'employee', p_employee::text);
  else
    raise exception 'unknown portal account status';
  end if;
  return (select status from employee_portal_accounts where employee_id = p_employee);
end $$;

-- the login e-mail changed by the server (after updating the login itself)
create or replace function portal_change_email(p_employee uuid, p_email text, p_actor uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := current_org_id(); a employee_portal_accounts%rowtype; v_old text;
begin
  if request_role() is distinct from 'service_role' then raise exception 'the login e-mail changes on the server' using errcode = '42501'; end if;
  if not _notif_email_ok(lower(trim(p_email))) then raise exception 'a valid e-mail is required'; end if;
  select a2.* into a from employee_portal_accounts a2 join employees e on e.id = a2.employee_id where a2.employee_id = p_employee and e.org_id = v_org;
  if not found then raise exception 'employee not found'; end if;
  select email into v_old from employees where id = p_employee;
  perform set_config('gdxora.ess_sync', 'on', true);
  update employees set email = lower(trim(p_email)) where id = p_employee;
  perform set_config('gdxora.ess_sync', '', true);
  if a.user_id is not null then update org_members set email = lower(trim(p_email)) where user_id = a.user_id; end if;
  insert into audit_log (org_id, actor_id, actor_name, action, entity, entity_id, details)
  values (v_org, p_actor, (select full_name from org_members where org_id = v_org and user_id = p_actor),
          'portal.email', 'employee', p_employee::text, jsonb_build_object('from', v_old, 'to', lower(trim(p_email))));
end $$;

-- the daily job: accounts of employees whose termination date has passed (service role, every company)
create or replace function portal_suspend_leavers(p_as_of date default null)
returns int language plpgsql security definer set search_path = public as $$
declare x record; n int := 0;
begin
  if request_role() is distinct from 'service_role' then
    raise exception 'the daily job runs on the server' using errcode = '42501';
  end if;
  for x in select a.employee_id from employee_portal_accounts a join employees e on e.id = a.employee_id
            where a.status = 'active' and (e.status = 'terminated' or e.termination_date < coalesce(p_as_of, local_today())) loop
    if _ess_suspend(x.employee_id, 'terminated', null) then n := n + 1; end if;
  end loop;
  return n;
end $$;

-- ── 5. who am I (self-only key) ─────────────────────────────────────────
-- the caller's employee in the current company: linked login, active account, not a leaver
create or replace function my_employee_id()
returns uuid language sql stable security definer set search_path = public as $$
  select e.id from employees e join employee_portal_accounts a on a.employee_id = e.id
   where e.org_id = public.current_org_id() and auth.uid() is not null and e.user_id = auth.uid()
     and a.status = 'active' and a.user_id = auth.uid()
     and e.status <> 'terminated' and (e.termination_date is null or e.termination_date >= public.local_today())
   limit 1
$$;

-- the caller's employee row, the portal on, the service enabled — or an error
create or replace function _ess_me(p_service text default null)
returns employees language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype; s ess_settings;
begin
  select * into e from employees where id = my_employee_id();
  if not found then raise exception 'your login is not linked to an active employee portal account' using errcode = '42501'; end if;
  s := _ess_settings(e.org_id);
  if not s.enabled then raise exception 'the employee portal is turned off for this company' using errcode = '42501'; end if;
  if p_service is not null and coalesce((s.services ->> p_service)::boolean, true) = false then
    raise exception 'this service is turned off in the employee portal' using errcode = '42501';
  end if;
  return e;
end $$;

-- for the shell: am I a linked employee, is the portal on, which services, do I only have the portal
create or replace function my_portal_status()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_emp uuid := my_employee_id(); s ess_settings; e employees%rowtype;
begin
  if current_org_id() is null then return jsonb_build_object('linked', false); end if;
  s := _ess_settings(current_org_id());
  select * into e from employees where id = v_emp;
  return jsonb_build_object('linked', v_emp is not null, 'employee_id', v_emp, 'enabled', s.enabled, 'services', s.services,
                            'portal_only', _ess_portal_only(),
                            'name_ar', case when v_emp is not null then e.first_name_ar || ' ' || e.last_name_ar end,
                            'name_en', case when v_emp is not null then nullif(trim(coalesce(e.first_name_en, '') || ' ' || coalesce(e.last_name_en, '')), '') end);
end $$;

create or replace function _ess_mask_iban(p text)
returns text language sql immutable as $$
  select case when p is null or length(p) < 8 then p else left(p, 4) || repeat('•', length(p) - 8) || right(p, 4) end
$$;

create or replace function _ess_name(e employees)
returns text language sql immutable as $$ select e.first_name_ar || ' ' || e.last_name_ar $$;

-- the employee's manager for approvals: the direct manager, else the head of their unit (never themself)
create or replace function _ess_manager(p_employee uuid)
returns uuid language sql stable security definer set search_path = public as $$
  select nullif(coalesce(e.manager_id, public._payroll_line_approver(e.id)), e.id) from employees e where e.id = p_employee
$$;

-- ── 6. requests, letters, advances, announcements ───────────────────────
create table ess_requests (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references organizations(id) on delete cascade,
  employee_id   uuid not null references employees(id) on delete cascade,
  kind          text not null check (kind in ('letter','data_change','advance','other')),
  subtype       text,                        -- letter type / other: category
  payload       jsonb not null default '{}'::jsonb,
  note          text,
  status        text not null default 'pending' check (status in ('pending','approved','rejected','cancelled')),
  result_id     uuid,                        -- the letter / advance created on approval
  created_by    uuid default auth.uid(),
  created_at    timestamptz not null default now(),
  decided_at    timestamptz,
  decided_by    uuid,
  decided_name  text,
  decision_note text
);
create index on ess_requests(org_id, status, created_at desc);
create index on ess_requests(employee_id, created_at desc);
alter table ess_requests enable row level security;
-- HR reads; a requested IBAN only with hr.salaries
create policy ess_requests_read on ess_requests for select to authenticated
  using (org_id = (select current_org_id()) and (select has_perm('hr.view'))
         and (kind <> 'data_change' or not (payload ? 'iban') or (select has_perm('hr.salaries'))));
create policy ess_requests_branch_scope on ess_requests as restrictive for all to authenticated
  using ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]))
  with check ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]));
revoke insert, update, delete on ess_requests from authenticated, anon;
create trigger ess_requests_zzscope before insert or update or delete on ess_requests
  for each row execute function branch_scope_guard('employee');

create table ess_letters (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references organizations(id) on delete cascade,
  employee_id    uuid not null references employees(id) on delete cascade,
  request_id     uuid references ess_requests(id) on delete set null,
  letter_type    text not null check (letter_type in ('salary','employment','to_whom','experience')),
  lang           text not null default 'ar' check (lang in ('ar','en')),
  include_salary boolean not null default false,
  addressee      text,
  number         text not null,
  issue_date     date not null default local_today(),
  token          text not null unique,
  status         text not null default 'valid' check (status in ('valid','revoked')),
  employee       jsonb not null,             -- snapshot: names, ID, nationality, job, hire / end date
  salary         jsonb,                      -- snapshot when the letter states the salary
  branch_id      uuid,
  template       text,                       -- the company's template text at issue (null: built-in text)
  signer_name    text,
  signer_title   text,
  issued_by      uuid default auth.uid(),
  issued_at      timestamptz not null default now(),
  revoked_at     timestamptz,
  revoked_by     uuid,
  revoke_reason  text,
  unique (org_id, number),
  check (salary is null or include_salary)
);
create index on ess_letters(employee_id, issued_at desc);
alter table ess_letters enable row level security;
create policy ess_letters_read on ess_letters for select to authenticated
  using (org_id = (select current_org_id()) and (select has_perm('hr.view')) and (salary is null or (select has_perm('hr.salaries'))));
create policy ess_letters_branch_scope on ess_letters as restrictive for all to authenticated
  using ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]))
  with check ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]));
revoke insert, update, delete on ess_letters from authenticated, anon;
create trigger ess_letters_zzscope before insert or update or delete on ess_letters
  for each row execute function branch_scope_guard('employee');

-- advances (سلف): recorded on approval, paid by finance (a payment voucher to «سلف وعهد الموظفين»),
-- recovered by installments deducted in payroll runs
create table employee_advances (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references organizations(id) on delete cascade,
  employee_id  uuid not null references employees(id) on delete cascade,
  request_id   uuid references ess_requests(id) on delete set null,
  amount       numeric(18,2) not null check (amount > 0),
  months       int not null check (months between 1 and 60),
  installment  numeric(18,2) not null check (installment > 0),
  start_period text check (start_period ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),   -- first payroll month deducting it
  status       text not null default 'approved' check (status in ('approved','active','settled','cancelled')),
  paid_on      date,
  reason       text,
  recorded_by  uuid,
  created_at   timestamptz not null default now()
);
create index on employee_advances(org_id, status);
create index on employee_advances(employee_id);
create table employee_advance_deductions (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references organizations(id) on delete cascade,
  advance_id  uuid not null references employee_advances(id) on delete cascade,
  run_id      uuid not null references payroll_runs(id) on delete cascade,
  employee_id uuid not null references employees(id) on delete cascade,
  amount      numeric(18,2) not null check (amount > 0),
  unique (advance_id, run_id)
);
create index on employee_advance_deductions(run_id);
alter table employee_advances enable row level security;
alter table employee_advance_deductions enable row level security;
create policy employee_advances_read on employee_advances for select to authenticated
  using (org_id = (select current_org_id()) and ((select has_perm('hr.view')) or (select has_perm('payroll.view'))));
create policy employee_advance_deductions_read on employee_advance_deductions for select to authenticated
  using (org_id = (select current_org_id()) and ((select has_perm('hr.view')) or (select has_perm('payroll.view'))));
create policy employee_advances_branch_scope on employee_advances as restrictive for all to authenticated
  using ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]))
  with check ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]));
create policy employee_advance_deductions_branch_scope on employee_advance_deductions as restrictive for all to authenticated
  using ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]))
  with check ((select branch_scope()) is null or _employee_branch(employee_id) = any((select branch_scope())::uuid[]));
revoke insert, update, delete on employee_advances, employee_advance_deductions from authenticated, anon;
create trigger employee_advances_zzscope before insert or update or delete on employee_advances
  for each row execute function branch_scope_guard('employee');
create trigger employee_advance_deductions_zzscope before insert or update or delete on employee_advance_deductions
  for each row execute function branch_scope_guard('employee');

-- recovered so far: installments of posted runs
create or replace function _advance_recovered(p_advance uuid)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(sum(d.amount), 0) from employee_advance_deductions d join payroll_runs r on r.id = d.run_id
   where d.advance_id = p_advance and r.status = 'posted'
$$;

-- a run posted → advances fully recovered are settled
create or replace function _advances_settle_on_post()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  update employee_advances a set status = 'settled'
   where a.status = 'active' and a.id in (select advance_id from employee_advance_deductions where run_id = new.id)
     and _advance_recovered(a.id) >= a.amount;
  return null;
end $$;
create trigger payroll_runs_zess_advances after update of status on payroll_runs
  for each row when (new.status = 'posted' and old.status is distinct from 'posted') execute function _advances_settle_on_post();

-- announcements (الإعلانات): HR posts, employees read through my_announcements()
create table announcements (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references organizations(id) on delete cascade,
  title       text not null check (length(trim(title)) between 1 and 200),
  body        text not null default '' check (length(body) <= 5000),
  audience    text not null default 'all' check (audience in ('all','branch','unit')),
  branch_id   uuid,
  unit_id     uuid references departments(id) on delete cascade,
  publish_on  date not null default local_today(),
  expire_on   date,
  pinned      boolean not null default false,
  created_by  uuid default auth.uid(),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  check (expire_on is null or expire_on >= publish_on),
  check ((audience = 'all' and branch_id is null and unit_id is null)
      or (audience = 'branch' and branch_id is not null and unit_id is null)
      or (audience = 'unit' and unit_id is not null))
);
create index on announcements(org_id, publish_on desc);
select apply_org_policies('announcements', 'hr.view', 'hr.manage');
create policy announcements_branch_scope on announcements as restrictive for all to authenticated
  using ((select branch_scope()) is null or branch_id is null or branch_id = any((select branch_scope())::uuid[]))
  with check ((select branch_scope()) is null or branch_id = any((select branch_scope())::uuid[]));
create trigger announcements_upd_at before update on announcements for each row execute function set_updated_at();
-- the branch belongs to the company; a branch-restricted HR user posts to their branches only
create or replace function announcements_check()
returns trigger language plpgsql security definer set search_path = public as $$
declare s uuid[] := branch_scope();
begin
  if tg_op <> 'INSERT' and s is not null and (old.branch_id is null or not old.branch_id = any(s)) then
    raise exception 'branch access denied: this record belongs to a branch outside your access' using errcode = '42501';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  if new.branch_id is not null and not exists (select 1 from branches where id = new.branch_id and org_id = new.org_id) then
    raise exception 'branch not found';
  end if;
  if new.unit_id is not null and not exists (select 1 from departments where id = new.unit_id and org_id = new.org_id) then
    raise exception 'unit not found';
  end if;
  if s is not null and (new.branch_id is null or not new.branch_id = any(s)) then
    raise exception 'branch access denied: announce to a branch you have access to' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger announcements_zzscope before insert or update or delete on announcements
  for each row execute function announcements_check();

-- ── 7. approvals: two document types in the engine (0028 / 0044) ────────
create or replace function _ess_leave_type_ar(p text)
returns text language sql immutable as $$
  select case p when 'annual' then 'سنوية' when 'sick' then 'مرضية' when 'unpaid' then 'بدون راتب' when 'maternity' then 'وضع'
                when 'hajj' then 'حج' when 'marriage' then 'زواج' when 'bereavement' then 'وفاة قريب' else 'أخرى' end
$$;
create or replace function _ess_kind_ar(p_kind text, p_subtype text)
returns text language sql immutable as $$
  select case p_kind
    when 'letter' then case p_subtype when 'salary' then 'خطاب تعريف بالراتب' when 'employment' then 'شهادة عمل'
                                      when 'to_whom' then 'خطاب إلى من يهمه الأمر' when 'experience' then 'شهادة خبرة' else 'خطاب' end
    when 'data_change' then 'طلب تحديث بيانات'
    when 'advance' then 'طلب سلفة'
    else 'طلب: ' || coalesce(nullif(p_subtype, ''), 'أخرى') end
$$;

-- the steps of a portal request: leave → direct manager (if any) → HR; letters / other → HR;
-- data change → HR (an IBAN → hr.salaries); advance → direct manager (if any) → finance
create or replace function _ess_build_steps(r approval_requests)
returns void language plpgsql security definer set search_path = public as $$
declare v_emp uuid; v_mgr uuid; v_kind text; v_iban boolean := false; n int := 1;
begin
  if r.doc_type = 'leave_request' then
    select employee_id into v_emp from leave_requests where id = r.doc_id;
    v_kind := 'leave';
  else
    select employee_id, kind, payload ? 'iban' into v_emp, v_kind, v_iban from ess_requests where id = r.doc_id;
  end if;
  if v_kind in ('leave', 'advance') then
    v_mgr := _ess_manager(v_emp);
    if v_mgr is not null then
      insert into approval_steps (org_id, request_id, step_no, name_ar, name_en, approver_employee_id, approver_name)
      select r.org_id, r.id, 1, 'المدير المباشر', 'Direct manager', v_mgr, m.first_name_ar || ' ' || m.last_name_ar
        from employees m where m.id = v_mgr;
      n := 2;
    end if;
  end if;
  if v_kind = 'advance' then
    insert into approval_steps (org_id, request_id, step_no, name_ar, name_en, approver_perm, approver_name, amount)
    values (r.org_id, r.id, n, 'اعتماد المالية', 'Finance approval', 'finance.approve', 'المالية', r.doc_amount);
  elsif v_kind = 'data_change' and v_iban then
    insert into approval_steps (org_id, request_id, step_no, name_ar, name_en, approver_perm, approver_name)
    values (r.org_id, r.id, n, 'الموارد البشرية (الرواتب والبنك)', 'HR (salaries & bank)', 'hr.salaries', 'الموارد البشرية');
  else
    insert into approval_steps (org_id, request_id, step_no, name_ar, name_en, approver_perm, approver_name)
    values (r.org_id, r.id, n, 'الموارد البشرية', 'Human resources', 'hr.manage', 'الموارد البشرية');
  end if;
end $$;

-- what an approver sees: label / value pairs (an IBAN masked unless the approver holds hr.salaries)
create or replace function _ess_approval_details(p_doc_type text, p_doc_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l leave_requests%rowtype; q ess_requests%rowtype; e employees%rowtype; out jsonb := '[]'::jsonb; k text;
begin
  if p_doc_type = 'leave_request' then
    select * into l from leave_requests where id = p_doc_id;
    select * into e from employees where id = l.employee_id;
    out := jsonb_build_array(
      jsonb_build_object('label_ar', 'الموظف', 'label_en', 'Employee', 'value', e.code || ' — ' || e.first_name_ar || ' ' || e.last_name_ar),
      jsonb_build_object('label_ar', 'المسمى', 'label_en', 'Job title', 'value', e.job_title),
      jsonb_build_object('label_ar', 'النوع', 'label_en', 'Type', 'value', _ess_leave_type_ar(l.leave_type)),
      jsonb_build_object('label_ar', 'من', 'label_en', 'From', 'value', to_char(l.start_date, 'DD-MM-YYYY')),
      jsonb_build_object('label_ar', 'إلى', 'label_en', 'To', 'value', to_char(l.end_date, 'DD-MM-YYYY')),
      jsonb_build_object('label_ar', 'الأيام', 'label_en', 'Days', 'value', l.days::text),
      jsonb_build_object('label_ar', 'رصيد السنوية', 'label_en', 'Annual balance', 'value', (leave_balance(l.employee_id, l.end_date) ->> 'balance')),
      jsonb_build_object('label_ar', 'ملاحظة', 'label_en', 'Note', 'value', l.notes));
  else
    select * into q from ess_requests where id = p_doc_id;
    select * into e from employees where id = q.employee_id;
    out := jsonb_build_array(
      jsonb_build_object('label_ar', 'الموظف', 'label_en', 'Employee', 'value', e.code || ' — ' || e.first_name_ar || ' ' || e.last_name_ar),
      jsonb_build_object('label_ar', 'المسمى', 'label_en', 'Job title', 'value', e.job_title),
      jsonb_build_object('label_ar', 'الطلب', 'label_en', 'Request', 'value', _ess_kind_ar(q.kind, q.subtype)));
    for k in select jsonb_object_keys(q.payload) loop
      out := out || jsonb_build_object('label_ar', k, 'label_en', k, 'key', k,
        'value', case when k = 'iban' and not has_perm('hr.salaries') then _ess_mask_iban(q.payload ->> k) else q.payload ->> k end);
    end loop;
    out := out || jsonb_build_object('label_ar', 'ملاحظة', 'label_en', 'Note', 'value', q.note);
  end if;
  return out;
end $$;

-- 0046 _approval_doc_view_perm + the portal types (0048 ESS)
create or replace function _approval_doc_view_perm(p_doc_type text)
returns text language sql immutable as $$
  select case p_doc_type when 'progress_billing' then 'projects.view' when 'payroll_run' then 'payroll.view'
                         when 'purchase_request' then 'purchasing.view' when 'purchase_order' then 'purchasing.view'
                         when 'timesheet' then 'attendance.view'
                         when 'leave_request' then 'hr.view' when 'ess_request' then 'hr.view' end   -- 0048 ESS
$$;


-- 0046 _approval_doc + the portal types (0048 ESS)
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
  elsif p_doc_type = 'leave_request' then                                  -- 0048 ESS
    select l.org_id, l.status = 'pending',
           'إجازة ' || _ess_leave_type_ar(l.leave_type) || ' — ' || e.first_name_ar || ' ' || e.last_name_ar || ' (' || l.days || ' يوم)',
           null::numeric, 'hr.manage', '/hr/ess?leave=' || l.id
      into org_id, is_draft, label, amount, manage_perm, link
      from leave_requests l join employees e on e.id = l.employee_id where l.id = p_doc_id;
  elsif p_doc_type = 'ess_request' then                                    -- 0048 ESS
    select q.org_id, q.status = 'pending',
           _ess_kind_ar(q.kind, q.subtype) || ' — ' || e.first_name_ar || ' ' || e.last_name_ar,
           case when q.kind = 'advance' then nullif(q.payload ->> 'amount', '')::numeric end, 'hr.manage', '/hr/ess?open=' || q.id
      into org_id, is_draft, label, amount, manage_perm, link
      from ess_requests q join employees e on e.id = q.employee_id where q.id = p_doc_id;
  else
    raise exception 'unknown document type for approvals';
  end if;
end $$;
revoke execute on function _approval_doc(text, uuid) from public, anon, authenticated;

-- 0046 _approval_build_steps + the portal types (0048 ESS)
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
  elsif r.doc_type in ('leave_request', 'ess_request') then              -- 0048 ESS
    perform _ess_build_steps(r);
  end if;
end $$;
revoke execute on function _approval_build_steps(approval_requests) from public, anon, authenticated;

-- 0046 approval_step_details + the portal types (0048 ESS)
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
  elsif r.doc_type in ('leave_request', 'ess_request') then              -- 0048 ESS: label / value pairs
    return _ess_approval_details(r.doc_type, r.doc_id);
  end if;
  return '[]'::jsonb;
end $$;


-- a portal request enters the engine (the employee submits; no module permission needed)
create or replace function _ess_submit(p_doc_type text, p_doc_id uuid, p_note text)
returns uuid language plpgsql security definer set search_path = public as $$
declare d record; r approval_requests%rowtype;
begin
  select * into d from _approval_doc(p_doc_type, p_doc_id);
  insert into approval_requests (org_id, doc_type, doc_id, doc_label, doc_amount, submitted_name, submit_note)
  values (d.org_id, p_doc_type, p_doc_id, d.label, d.amount,
          (select full_name from org_members where org_id = d.org_id and user_id = auth.uid()), nullif(trim(p_note), ''))
  returning * into r;
  perform _approval_build_steps(r);
  perform _approval_event(r, null, 'submit', nullif(trim(p_note), ''));
  perform emit_event(d.org_id, 'approval.requested', p_doc_type, p_doc_id, jsonb_build_object('request_id', r.id, 'label', d.label));
  return r.id;
end $$;

-- ── 8. carrying out a decision ──────────────────────────────────────────
-- issue a letter: number LTR-…, verification token, snapshots (the salary only when the letter states it)
create or replace function _ess_issue_letter(p_employee uuid, p_type text, p_lang text, p_include_salary boolean,
                                             p_addressee text, p_request uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare e employees%rowtype; s ess_settings; p employee_pay%rowtype; v_id uuid; v_sal jsonb; v_lang text := coalesce(nullif(p_lang, ''), 'ar');
        v_incl boolean := coalesce(p_include_salary, false) and p_type in ('salary', 'to_whom');
begin
  select * into e from employees where id = p_employee;
  if p_type not in ('salary','employment','to_whom','experience') then raise exception 'unknown letter type'; end if;
  if v_lang not in ('ar', 'en') then raise exception 'letter language is ar or en'; end if;
  if p_type = 'experience' and e.status <> 'terminated' and e.termination_date is null then
    raise exception 'an experience letter is for an employee whose service has ended';
  end if;
  s := _ess_settings(e.org_id);
  if v_incl then
    select * into p from employee_pay where employee_id = e.id;
    v_sal := jsonb_build_object('basic', coalesce(p.basic_salary, 0), 'housing', coalesce(p.housing_allowance, 0),
                                'transport', coalesce(p.transport_allowance, 0), 'other', coalesce(p.other_allowances, 0),
                                'total', coalesce(p.basic_salary, 0) + coalesce(p.housing_allowance, 0) + coalesce(p.transport_allowance, 0) + coalesce(p.other_allowances, 0));
  end if;
  insert into ess_letters (org_id, employee_id, request_id, letter_type, lang, include_salary, addressee, number, token,
                           employee, salary, branch_id, template, signer_name, signer_title)
  values (e.org_id, e.id, p_request, p_type, v_lang, v_incl, nullif(trim(p_addressee), ''), next_doc_number(e.org_id, 'LTR'),
          encode(extensions.gen_random_bytes(16), 'hex'),
          jsonb_build_object('code', e.code, 'name_ar', e.first_name_ar || ' ' || e.last_name_ar,
                             'name_en', nullif(trim(coalesce(e.first_name_en, '') || ' ' || coalesce(e.last_name_en, '')), ''),
                             'national_id', e.national_id, 'nationality', e.nationality, 'gender', e.gender, 'job_title', e.job_title,
                             'hire_date', e.hire_date, 'termination_date', e.termination_date,
                             'department_ar', (select name_ar from departments where id = e.department_id),
                             'department_en', (select coalesce(name_en, name_ar) from departments where id = e.department_id)),
          v_sal, _employee_branch(e.id), nullif(s.letter_templates ->> (p_type || '_' || v_lang), ''),
          coalesce(case when v_lang = 'en' then s.signer_name_en end, s.signer_name,
                   (select full_name from org_members where org_id = e.org_id and user_id = auth.uid())),
          coalesce(case when v_lang = 'en' then s.signer_title_en end, s.signer_title, case when v_lang = 'en' then 'Human Resources' else 'الموارد البشرية' end))
  returning id into v_id;
  perform log_audit(e.org_id, 'ess.letter.issue', 'ess_letter', v_id::text,
                    jsonb_build_object('employee_id', e.id, 'type', p_type, 'number', (select number from ess_letters where id = v_id), 'salary', v_incl));
  return v_id;
end $$;

-- apply an approved data change (audited, the IBAN masked in the log)
create or replace function _ess_apply_data_change(q ess_requests)
returns void language plpgsql security definer set search_path = public as $$
declare e employees%rowtype; p employee_pay%rowtype; ch jsonb := '{}'::jsonb; k text;
begin
  select * into e from employees where id = q.employee_id for update;
  foreach k in array array['phone','address','emergency_contact_name','emergency_contact_phone','emergency_contact_relation'] loop
    if q.payload ? k then
      ch := ch || jsonb_build_object(k, jsonb_build_object('from', to_jsonb(e) ->> k, 'to', q.payload ->> k));
    end if;
  end loop;
  update employees set
    phone = case when q.payload ? 'phone' then nullif(trim(q.payload ->> 'phone'), '') else phone end,
    address = case when q.payload ? 'address' then nullif(trim(q.payload ->> 'address'), '') else address end,
    emergency_contact_name = case when q.payload ? 'emergency_contact_name' then nullif(trim(q.payload ->> 'emergency_contact_name'), '') else emergency_contact_name end,
    emergency_contact_phone = case when q.payload ? 'emergency_contact_phone' then nullif(trim(q.payload ->> 'emergency_contact_phone'), '') else emergency_contact_phone end,
    emergency_contact_relation = case when q.payload ? 'emergency_contact_relation' then nullif(trim(q.payload ->> 'emergency_contact_relation'), '') else emergency_contact_relation end
   where id = e.id;
  if q.payload ?| array['iban', 'bank_name'] then
    insert into employee_pay (employee_id, org_id) values (e.id, e.org_id) on conflict (employee_id) do nothing;
    select * into p from employee_pay where employee_id = e.id;
    if q.payload ? 'iban' then ch := ch || jsonb_build_object('iban', jsonb_build_object('from', _ess_mask_iban(p.iban), 'to', _ess_mask_iban(q.payload ->> 'iban'))); end if;
    if q.payload ? 'bank_name' then ch := ch || jsonb_build_object('bank_name', jsonb_build_object('from', p.bank_name, 'to', q.payload ->> 'bank_name')); end if;
    update employee_pay set
      iban = case when q.payload ? 'iban' then q.payload ->> 'iban' else iban end,
      bank_name = case when q.payload ? 'bank_name' then nullif(trim(q.payload ->> 'bank_name'), '') else bank_name end
     where employee_id = e.id;
  end if;
  perform log_audit(e.org_id, 'ess.data_change.apply', 'employee', e.id::text, jsonb_build_object('request_id', q.id, 'changes', ch));
end $$;

-- e-mail to the employee about a decision (company notification settings; no provider → skipped by the sender)
create or replace function _ess_notify_decision(p_org uuid, p_employee uuid, p_label text, p_status text, p_note text, p_related uuid)
returns void language plpgsql security definer set search_path = public as $$
declare s notification_settings%rowtype; e employees%rowtype; v_to text;
begin
  select * into s from notification_settings where org_id = p_org;
  if not coalesce(s.enabled and s.approvals_enabled, false) then return; end if;
  select * into e from employees where id = p_employee;
  v_to := coalesce((select m.email from org_members m where m.org_id = p_org and m.user_id = e.user_id), e.email);
  perform _notif_queue(p_org, 'ess_decision', v_to, e.first_name_ar || ' ' || e.last_name_ar, 'ess_request', p_related,
                       'ess:' || p_related || ':' || p_status,
                       jsonb_build_object('employee_name', e.first_name_ar || ' ' || e.last_name_ar, 'request_label', p_label,
                                          'status', p_status, 'note', p_note, 'link', '/me/requests'));
exception when others then
  raise warning 'portal decision e-mail not queued: %', sqlerrm;
end $$;
alter table notification_outbox drop constraint notification_outbox_kind_check;
alter table notification_outbox add constraint notification_outbox_kind_check
  check (kind in ('ar_reminder','digest','doc_expiry','approval_request','test','ess_decision'));

-- the engine decided → the leave / request follows
create or replace function ess_approval_sync()
returns trigger language plpgsql security definer set search_path = public as $$
declare q ess_requests%rowtype; l leave_requests%rowtype; v_res uuid; v_name text;
begin
  if new.status = old.status or new.status = 'pending' then return null; end if;
  v_name := (select full_name from org_members where org_id = new.org_id and user_id = auth.uid());
  if new.doc_type = 'leave_request' then
    update leave_requests set status = case new.status when 'approved' then 'approved' when 'rejected' then 'rejected' else 'cancelled' end,
           decided_by = auth.uid(), decided_at = now()
     where id = new.doc_id and status = 'pending'
    returning * into l;
    if found then
      perform log_audit(new.org_id, 'leave.decide', 'leave_request', l.id::text,
                        jsonb_build_object('status', l.status, 'via', 'approval', 'request_id', new.id, 'note', new.decision_note));
      if new.status <> 'cancelled' then
        perform _ess_notify_decision(new.org_id, l.employee_id, new.doc_label, new.status, new.decision_note, l.id);
      end if;
    end if;
  else
    select * into q from ess_requests where id = new.doc_id for update;
    if not found or q.status <> 'pending' then return null; end if;
    if new.status = 'approved' then
      if q.kind = 'letter' then
        v_res := _ess_issue_letter(q.employee_id, q.subtype, q.payload ->> 'lang', (q.payload ->> 'include_salary')::boolean,
                                   q.payload ->> 'addressee', q.id);
      elsif q.kind = 'data_change' then
        perform _ess_apply_data_change(q);
      elsif q.kind = 'advance' then
        insert into employee_advances (org_id, employee_id, request_id, amount, months, installment, reason)
        values (q.org_id, q.employee_id, q.id, (q.payload ->> 'amount')::numeric, (q.payload ->> 'months')::int,
                round((q.payload ->> 'amount')::numeric / (q.payload ->> 'months')::int, 2), q.payload ->> 'reason')
        returning id into v_res;
      end if;
    end if;
    update ess_requests set status = case new.status when 'approved' then 'approved' when 'rejected' then 'rejected' else 'cancelled' end,
           result_id = v_res, decided_at = now(), decided_by = auth.uid(), decided_name = v_name, decision_note = new.decision_note
     where id = q.id;
    perform log_audit(new.org_id, 'ess.request.' || new.status, 'ess_request', q.id::text,
                      jsonb_build_object('kind', q.kind, 'subtype', q.subtype, 'result_id', v_res, 'note', new.decision_note));
    if new.status <> 'cancelled' then
      perform _ess_notify_decision(new.org_id, q.employee_id, new.doc_label, new.status, new.decision_note, q.id);
    end if;
  end if;
  return null;
end $$;
create trigger approval_requests_zess after update of status on approval_requests
  for each row when (new.doc_type in ('leave_request', 'ess_request')) execute function ess_approval_sync();

-- 0006 decide_leave — a portal leave decided here closes its approval request too
create or replace function decide_leave(p_leave uuid, p_approve boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('hr.manage'); r approval_requests%rowtype;
begin
  update leave_requests set status = case when p_approve then 'approved' else 'rejected' end,
                            decided_by = auth.uid(), decided_at = now()
   where id = p_leave and org_id = v_org and status = 'pending';
  if not found then raise exception 'pending leave request not found'; end if;
  perform log_audit(v_org, 'leave.decide', 'leave_request', p_leave::text, jsonb_build_object('approved', p_approve));
  -- 0048 ESS: the request in the approval engine follows the decision
  select * into r from approval_requests where doc_type = 'leave_request' and doc_id = p_leave and status = 'pending' for update;
  if found then
    update approval_steps set status = 'skipped' where request_id = r.id and status = 'pending';
    update approval_requests set status = case when p_approve then 'approved' else 'rejected' end, decided_at = now(),
           decision_note = 'قرار مباشر من الموارد البشرية' where id = r.id;
    perform _approval_event(r, null, case when p_approve then 'approve' else 'reject' end, 'قرار مباشر من الموارد البشرية');
    perform _ess_notify_decision(v_org, (select employee_id from leave_requests where id = p_leave), r.doc_label,
                                 case when p_approve then 'approved' else 'rejected' end, null, p_leave);
  end if;
end $$;

-- ── 9. the portal (self only) ───────────────────────────────────────────
-- every portal leave and request of a company, with its approval state (internal)
create or replace function _ess_items(p_org uuid)
returns table (source text, id uuid, employee_id uuid, kind text, subtype text, label_ar text, payload jsonb, note text,
               start_date date, end_date date, days int, status text, created_at timestamptz, decided_at timestamptz,
               decision_note text, result_id uuid, approval_id uuid, step_name_ar text, step_name_en text)
language sql stable security definer set search_path = public as $$
  select 'leave', l.id, l.employee_id, 'leave', l.leave_type, 'إجازة ' || public._ess_leave_type_ar(l.leave_type),
         jsonb_build_object('leave_type', l.leave_type), l.notes, l.start_date, l.end_date, l.days, l.status, l.created_at, l.decided_at,
         a.decision_note, null::uuid, a.id, st.name_ar, st.name_en
    from leave_requests l
    join lateral (select * from approval_requests x where x.doc_type = 'leave_request' and x.doc_id = l.id
                   order by x.submitted_at desc limit 1) a on true
    left join lateral (select s.name_ar, s.name_en from approval_steps s where s.request_id = a.id and s.status = 'pending'
                        order by s.step_no limit 1) st on a.status = 'pending'
   where l.org_id = p_org
  union all
  select 'request', q.id, q.employee_id, q.kind, q.subtype, public._ess_kind_ar(q.kind, q.subtype),
         q.payload, q.note, null, null, null, q.status, q.created_at, q.decided_at, q.decision_note, q.result_id, a.id, st.name_ar, st.name_en
    from ess_requests q
    left join lateral (select * from approval_requests x where x.doc_type = 'ess_request' and x.doc_id = q.id
                        order by x.submitted_at desc limit 1) a on true
    left join lateral (select s.name_ar, s.name_en from approval_steps s where s.request_id = a.id and s.status = 'pending'
                        order by s.step_no limit 1) st on a.status = 'pending'
   where q.org_id = p_org
$$;

-- the next payday: the company's day of the month (null = the last day), this month or the next
create or replace function _ess_next_payday(p_org uuid, p_today date default null)
returns date language plpgsql stable security definer set search_path = public as $$
declare d date := coalesce(p_today, local_today()); v int := (_ess_settings(p_org)).payday; m date := date_trunc('month', d)::date; x date;
begin
  for i in 0..1 loop
    x := case when v is null then (m + interval '1 month - 1 day')::date
              else least(m + (v - 1), (m + interval '1 month - 1 day')::date) end;
    if x >= d then return x; end if;
    m := (m + interval '1 month')::date;
  end loop;
  return x;
end $$;

-- «ملفي»: personal and job data (read only), documents, bank details masked
create or replace function my_profile()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype; p employee_pay%rowtype; b branches%rowtype;
begin
  e := _ess_me();
  select * into p from employee_pay where employee_id = e.id;
  select * into b from branches where id = _employee_branch(e.id);
  return (to_jsonb(e) - 'notes' - 'user_id' - 'project_id' - 'created_at' - 'updated_at' - 'org_id')
    || jsonb_build_object(
      'department_ar', (select name_ar from departments where id = e.department_id),
      'department_en', (select coalesce(name_en, name_ar) from departments where id = e.department_id),
      'manager_name', (select m.first_name_ar || ' ' || m.last_name_ar from employees m where m.id = _ess_manager(e.id)),
      'branch_name_ar', b.name_ar, 'branch_name_en', b.name_en,
      'bank_name', p.bank_name, 'iban_masked', _ess_mask_iban(p.iban),
      'documents', jsonb_build_array(
         jsonb_build_object('doc', 'id', 'number', e.national_id, 'expiry', e.id_expiry, 'days_left', e.id_expiry - local_today()),
         jsonb_build_object('doc', 'passport', 'number', e.passport_no, 'expiry', e.passport_expiry, 'days_left', e.passport_expiry - local_today()),
         jsonb_build_object('doc', 'contract', 'number', null, 'expiry', case when e.contract_type = 'limited' then e.contract_end_date end,
                            'days_left', case when e.contract_type = 'limited' then e.contract_end_date - local_today() end)),
      'pending_change', exists (select 1 from ess_requests q where q.employee_id = e.id and q.kind = 'data_change' and q.status = 'pending'));
end $$;

-- «رواتبي»: payslips of posted runs
create or replace function my_payslips()
returns table (line_id uuid, run_id uuid, number text, period text, run_type text, title text, period_end date,
               gross numeric, deductions numeric, net numeric)
language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype;
begin
  e := _ess_me('payslips');
  return query
  select l.id, r.id, r.number, r.period, r.run_type, r.title, r.period_end, l.gross,
         l.gosi_employee + l.advance_deduction + l.other_deductions, l.net
    from payroll_lines l join payroll_runs r on r.id = l.run_id
   where l.employee_id = e.id and r.status = 'posted'
   order by r.period desc, r.created_at desc;
end $$;

-- one payslip: the employee's own (posted runs) or HR with hr.salaries (any run, their branches)
create or replace function payslip_document(p_line uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l payroll_lines%rowtype; r payroll_runs%rowtype; e employees%rowtype; p employee_pay%rowtype; v_org uuid := current_org_id();
begin
  select * into l from payroll_lines where id = p_line and org_id = v_org;
  if not found then raise exception 'payslip not found'; end if;
  select * into r from payroll_runs where id = l.run_id;
  if l.employee_id = my_employee_id() then
    perform _ess_me('payslips');
    if r.status <> 'posted' then raise exception 'payslip not found'; end if;
  elsif not (has_perm('hr.salaries') and branch_allowed(_employee_branch(l.employee_id))) then
    raise exception 'payslip not found';
  end if;
  select * into e from employees where id = l.employee_id;
  select * into p from employee_pay where employee_id = e.id;
  return jsonb_build_object(
    'line', to_jsonb(l) - 'org_id' - 'project_id',
    'run', jsonb_build_object('id', r.id, 'number', r.number, 'period', r.period, 'period_start', r.period_start, 'period_end', r.period_end,
                              'run_type', r.run_type, 'title', r.title, 'status', r.status),
    'employee', jsonb_build_object('code', e.code, 'name_ar', e.first_name_ar || ' ' || e.last_name_ar,
                                   'name_en', nullif(trim(coalesce(e.first_name_en, '') || ' ' || coalesce(e.last_name_en, '')), ''),
                                   'job_title', e.job_title, 'national_id', e.national_id, 'hire_date', e.hire_date, 'gosi_number', e.gosi_number,
                                   'department_ar', (select name_ar from departments where id = e.department_id),
                                   'bank_name', p.bank_name, 'iban_masked', _ess_mask_iban(p.iban)),
    'branch_id', _employee_branch(e.id));
end $$;

-- «إجازاتي»: balance, taken by type this year, history
create or replace function my_leave_overview()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype; b jsonb; v_pending numeric;
begin
  e := _ess_me('leave');
  b := leave_balance(e.id, local_today());
  select coalesce(sum(days), 0) into v_pending from leave_requests where employee_id = e.id and leave_type = 'annual' and status = 'pending';
  return jsonb_build_object(
    'annual', b || jsonb_build_object('pending', v_pending, 'available', (b ->> 'balance')::numeric - v_pending,
                                      'yearly_days', e.annual_leave_days),
    'taken_this_year', coalesce((select jsonb_object_agg(leave_type, d) from (
        select leave_type, sum(least(end_date, make_date(extract(year from local_today())::int, 12, 31))
                               - greatest(start_date, make_date(extract(year from local_today())::int, 1, 1)) + 1) d
          from leave_requests where employee_id = e.id and status = 'approved'
           and end_date >= make_date(extract(year from local_today())::int, 1, 1)
           and start_date <= make_date(extract(year from local_today())::int, 12, 31)
         group by leave_type) x), '{}'::jsonb),
    'history', coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'leave_type', l.leave_type, 'start_date', l.start_date, 'end_date', l.end_date,
                                'days', l.days, 'status', l.status, 'notes', l.notes, 'created_at', l.created_at,
                                'portal', exists (select 1 from approval_requests a where a.doc_type = 'leave_request' and a.doc_id = l.id),
                                'step_name_ar', (select s.name_ar from approval_requests a join approval_steps s on s.request_id = a.id
                                                  where a.doc_type = 'leave_request' and a.doc_id = l.id and a.status = 'pending' and s.status = 'pending'
                                                  order by s.step_no limit 1),
                                'step_name_en', (select s.name_en from approval_requests a join approval_steps s on s.request_id = a.id
                                                  where a.doc_type = 'leave_request' and a.doc_id = l.id and a.status = 'pending' and s.status = 'pending'
                                                  order by s.step_no limit 1),
                                'decision_note', (select a.decision_note from approval_requests a where a.doc_type = 'leave_request' and a.doc_id = l.id
                                                   order by a.submitted_at desc limit 1))
                              order by l.start_date desc)
                           from leave_requests l where l.employee_id = e.id), '[]'::jsonb));
end $$;

-- a leave request: dates, overlap, annual balance (pending annual days count against it), at most 5 pending
create or replace function my_leave_request(p_type text, p_start date, p_end date, p_note text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare e employees%rowtype; v_id uuid; v_days int; v_avail numeric;
begin
  e := _ess_me('leave');
  if p_type is null or p_type not in ('annual','sick','unpaid','maternity','hajj','marriage','bereavement','other') then
    raise exception 'unknown leave type';
  end if;
  if p_start is null or p_end is null then raise exception 'start and end dates are required'; end if;
  if p_end < p_start then raise exception 'the end date is before the start date'; end if;
  v_days := p_end - p_start + 1;
  if v_days > 180 then raise exception 'a leave request covers at most 180 days'; end if;
  if p_start < local_today() - 30 then raise exception 'the leave starts more than 30 days ago — ask HR'; end if;
  if p_start < e.hire_date then raise exception 'the leave starts before the hire date'; end if;
  if exists (select 1 from leave_requests where employee_id = e.id and status in ('pending','approved')
                and start_date <= p_end and end_date >= p_start) then
    raise exception 'these dates overlap another leave request';
  end if;
  if (select count(*) from leave_requests where employee_id = e.id and status = 'pending') >= 5 then
    raise exception 'you already have 5 pending leave requests';
  end if;
  if p_type = 'annual' then
    v_avail := (leave_balance(e.id, p_end) ->> 'balance')::numeric
               - coalesce((select sum(days) from leave_requests where employee_id = e.id and leave_type = 'annual' and status = 'pending'), 0);
    if v_days > v_avail then
      raise exception 'not enough annual leave balance: % days available, % requested', greatest(floor(v_avail), 0), v_days;
    end if;
  end if;
  insert into leave_requests (org_id, employee_id, leave_type, start_date, end_date, notes)
  values (e.org_id, e.id, p_type, p_start, p_end, nullif(trim(p_note), ''))
  returning id into v_id;
  perform _ess_submit('leave_request', v_id, p_note);
  perform log_audit(e.org_id, 'ess.leave.request', 'leave_request', v_id::text, jsonb_build_object('type', p_type, 'days', v_days));
  return v_id;
end $$;

-- withdraw a pending leave request
create or replace function my_leave_cancel(p_leave uuid)
returns void language plpgsql security definer set search_path = public as $$
declare e employees%rowtype; l leave_requests%rowtype; v_req uuid;
begin
  e := _ess_me('leave');
  select * into l from leave_requests where id = p_leave and employee_id = e.id for update;
  if not found or l.status <> 'pending' then raise exception 'pending leave request not found'; end if;
  select id into v_req from approval_requests where doc_type = 'leave_request' and doc_id = l.id and status = 'pending';
  if v_req is not null then
    perform cancel_approval(v_req, 'سحبه الموظف');          -- → cancelled (ess_approval_sync)
  else
    update leave_requests set status = 'cancelled' where id = l.id;
  end if;
  perform log_audit(e.org_id, 'ess.leave.cancel', 'leave_request', l.id::text);
end $$;

-- «الطلبات والخطابات» / «السلف» / «طلبات أخرى» / «طلب تحديث بيانات»
-- p_kind letter:      p_subtype salary | employment | to_whom | experience; payload { lang: ar|en, include_salary, addressee }
-- p_kind data_change: payload { phone, address, emergency_contact_name, emergency_contact_phone, emergency_contact_relation, bank_name, iban }
-- p_kind advance:     payload { amount, months, reason }
-- p_kind other:       p_subtype = category; payload { text }
create or replace function my_request_create(p_kind text, p_subtype text, p_payload jsonb, p_note text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare e employees%rowtype; s ess_settings; v_id uuid; v jsonb := '{}'::jsonb; k text; v_amt numeric; v_months int; v_pay numeric;
        v_service text := case p_kind when 'letter' then 'letters' when 'data_change' then 'data_change' when 'advance' then 'advances' else 'other' end;
begin
  if p_kind is null or p_kind not in ('letter','data_change','advance','other') then raise exception 'unknown request type'; end if;
  e := _ess_me(v_service);
  s := _ess_settings(e.org_id);
  p_payload := coalesce(p_payload, '{}'::jsonb);
  if (select count(*) from ess_requests where employee_id = e.id and status = 'pending') >= 10 then
    raise exception 'you already have 10 pending requests — wait for a decision first';
  end if;
  if p_kind = 'letter' then
    if p_subtype is null or p_subtype not in ('salary','employment','to_whom','experience') then raise exception 'unknown letter type'; end if;
    if coalesce(p_payload ->> 'lang', 'ar') not in ('ar','en') then raise exception 'letter language is ar or en'; end if;
    if p_subtype = 'experience' and e.status <> 'terminated' and e.termination_date is null then
      raise exception 'an experience letter is for an employee whose service has ended';
    end if;
    if (select count(*) from ess_requests where employee_id = e.id and kind = 'letter' and status = 'pending') >= s.max_pending_letters then
      raise exception 'you already have % pending letter requests', s.max_pending_letters;
    end if;
    v := jsonb_build_object('lang', coalesce(p_payload ->> 'lang', 'ar'),
                            'include_salary', p_subtype in ('salary','to_whom') and coalesce((p_payload ->> 'include_salary')::boolean, p_subtype = 'salary'),
                            'addressee', nullif(left(trim(coalesce(p_payload ->> 'addressee', '')), 200), ''));
  elsif p_kind = 'data_change' then
    p_subtype := null;
    foreach k in array array['phone','address','emergency_contact_name','emergency_contact_phone','emergency_contact_relation','bank_name','iban'] loop
      if p_payload ? k and nullif(trim(p_payload ->> k), '') is not null then
        v := v || jsonb_build_object(k, left(trim(p_payload ->> k), 300));
      end if;
    end loop;
    if v = '{}'::jsonb then raise exception 'nothing to change'; end if;
    if v ? 'iban' then
      v := jsonb_set(v, '{iban}', to_jsonb(upper(regexp_replace(v ->> 'iban', '\s', '', 'g'))));
      if (v ->> 'iban') !~ '^SA[0-9]{22}$' then raise exception 'invalid IBAN — SA followed by 22 digits'; end if;
    end if;
    if v ? 'phone' and (v ->> 'phone') !~ '^\+?[0-9 ()-]{7,20}$' then raise exception 'invalid phone number'; end if;
    if exists (select 1 from ess_requests where employee_id = e.id and kind = 'data_change' and status = 'pending') then
      raise exception 'you already have a pending data change request';
    end if;
  elsif p_kind = 'advance' then
    p_subtype := null;
    v_amt := round(nullif(p_payload ->> 'amount', '')::numeric, 2);
    v_months := nullif(p_payload ->> 'months', '')::int;
    if v_amt is null or v_amt <= 0 then raise exception 'the advance amount must be above zero'; end if;
    if v_months is null or v_months < 1 or v_months > s.advance_max_months then
      raise exception 'repay the advance in 1 to % months', s.advance_max_months;
    end if;
    select basic_salary + housing_allowance + transport_allowance + other_allowances into v_pay from employee_pay where employee_id = e.id;
    if v_pay is not null and v_pay > 0 and v_amt > v_pay * s.advance_max_salaries then
      raise exception 'the advance exceeds % monthly salaries', s.advance_max_salaries;
    end if;
    if exists (select 1 from ess_requests where employee_id = e.id and kind = 'advance' and status = 'pending')
       or exists (select 1 from employee_advances where employee_id = e.id and status in ('approved','active')) then
      raise exception 'you already have an open advance';
    end if;
    v := jsonb_build_object('amount', v_amt, 'months', v_months, 'installment', round(v_amt / v_months, 2),
                            'reason', nullif(left(trim(coalesce(p_payload ->> 'reason', '')), 500), ''));
  else
    p_subtype := coalesce(nullif(left(trim(coalesce(p_subtype, '')), 60), ''), 'أخرى');
    if nullif(trim(coalesce(p_payload ->> 'text', '')), '') is null then raise exception 'write what you need'; end if;
    v := jsonb_build_object('text', left(trim(p_payload ->> 'text'), 2000));
  end if;
  insert into ess_requests (org_id, employee_id, kind, subtype, payload, note)
  values (e.org_id, e.id, p_kind, p_subtype, v, nullif(left(trim(coalesce(p_note, '')), 1000), ''))
  returning id into v_id;
  perform _ess_submit('ess_request', v_id, p_note);
  perform log_audit(e.org_id, 'ess.request.create', 'ess_request', v_id::text, jsonb_build_object('kind', p_kind, 'subtype', p_subtype));
  return v_id;
end $$;

create or replace function my_request_cancel(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare e employees%rowtype; q ess_requests%rowtype; v_req uuid;
begin
  e := _ess_me();
  select * into q from ess_requests where id = p_id and employee_id = e.id;
  if not found or q.status <> 'pending' then raise exception 'pending request not found'; end if;
  select id into v_req from approval_requests where doc_type = 'ess_request' and doc_id = q.id and status = 'pending';
  if v_req is null then raise exception 'pending request not found'; end if;
  perform cancel_approval(v_req, 'سحبه الموظف');            -- → cancelled (ess_approval_sync)
end $$;

-- «طلباتي»: every portal request and leave of the caller with its state (a requested IBAN masked)
create or replace function my_requests()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype;
begin
  e := _ess_me();
  return coalesce((select jsonb_agg(jsonb_build_object('source', i.source, 'id', i.id, 'kind', i.kind, 'subtype', i.subtype, 'label_ar', i.label_ar,
            'payload', case when i.payload ? 'iban' then jsonb_set(i.payload, '{iban}', to_jsonb(_ess_mask_iban(i.payload ->> 'iban'))) else i.payload end,
            'note', i.note, 'start_date', i.start_date, 'end_date', i.end_date, 'days', i.days, 'status', i.status,
            'created_at', i.created_at, 'decided_at', i.decided_at, 'decision_note', i.decision_note, 'result_id', i.result_id,
            'step_name_ar', i.step_name_ar, 'step_name_en', i.step_name_en) order by i.created_at desc)
     from _ess_items(e.org_id) i where i.employee_id = e.id), '[]'::jsonb);
end $$;

-- «خطاباتي»
create or replace function my_letters()
returns table (id uuid, number text, letter_type text, lang text, include_salary boolean, addressee text, issue_date date, status text)
language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype;
begin
  e := _ess_me('letters');
  return query select l.id, l.number, l.letter_type, l.lang, l.include_salary, l.addressee, l.issue_date, l.status
                 from ess_letters l where l.employee_id = e.id order by l.issued_at desc;
end $$;

-- a letter to print: its employee, or HR (hr.view; a letter stating the salary needs hr.salaries)
create or replace function letter_document(p_letter uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l ess_letters%rowtype;
begin
  select * into l from ess_letters where id = p_letter and org_id = current_org_id();
  if not found then raise exception 'letter not found'; end if;
  if l.employee_id = my_employee_id() then
    perform _ess_me('letters');
  elsif not (has_perm('hr.view') and (l.salary is null or has_perm('hr.salaries')) and branch_allowed(_employee_branch(l.employee_id))) then
    raise exception 'letter not found';
  end if;
  return to_jsonb(l) - 'org_id';
end $$;

-- public verification (/#/verify/<token>): company, letter type, employee name, issue date, valid / revoked — never a salary
create or replace function verify_letter(p_token text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce((
    select jsonb_build_object('found', true, 'valid', l.status = 'valid', 'status', l.status, 'number', l.number,
                              'letter_type', l.letter_type, 'issue_date', l.issue_date,
                              'company_name_ar', coalesce(o.legal_name, o.name_ar), 'company_name_en', o.name_en,
                              'employee_name_ar', l.employee ->> 'name_ar', 'employee_name_en', l.employee ->> 'name_en',
                              'revoked_at', l.revoked_at::date)
      from ess_letters l join organizations o on o.id = l.org_id
     where p_token ~ '^[0-9a-f]{32}$' and l.token = p_token), jsonb_build_object('found', false))
$$;

-- HR: revoke a letter (reason required) / issue one directly (e.g. for a leaver without a portal account)
create or replace function revoke_letter(p_letter uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('hr.manage'); l ess_letters%rowtype;
begin
  select * into l from ess_letters where id = p_letter and org_id = v_org for update;
  if not found or not branch_allowed(_employee_branch(l.employee_id)) then raise exception 'letter not found'; end if;
  if l.status = 'revoked' then raise exception 'the letter is already revoked'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'a revocation needs a reason'; end if;
  update ess_letters set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(), revoke_reason = trim(p_reason) where id = l.id;
  perform log_audit(v_org, 'ess.letter.revoke', 'ess_letter', l.id::text, jsonb_build_object('number', l.number, 'reason', trim(p_reason)));
end $$;

create or replace function hr_issue_letter(p_employee uuid, p_type text, p_lang text default 'ar', p_include_salary boolean default false,
                                           p_addressee text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('hr.manage');
begin
  if not exists (select 1 from employees where id = p_employee and org_id = v_org) or not branch_allowed(_employee_branch(p_employee)) then
    raise exception 'employee not found';
  end if;
  if coalesce(p_include_salary, false) and not has_perm('hr.salaries') then raise exception 'permission denied: hr.salaries' using errcode = '42501'; end if;
  return _ess_issue_letter(p_employee, p_type, p_lang, p_include_salary, p_addressee, null);
end $$;

-- «السلف»
create or replace function my_advances()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype;
begin
  e := _ess_me('advances');
  return coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'amount', a.amount, 'months', a.months, 'installment', a.installment,
            'start_period', a.start_period, 'status', a.status, 'paid_on', a.paid_on, 'reason', a.reason, 'created_at', a.created_at,
            'recovered', _advance_recovered(a.id), 'remaining', a.amount - _advance_recovered(a.id)) order by a.created_at desc)
     from employee_advances a where a.employee_id = e.id), '[]'::jsonb);
end $$;

-- «الإعلانات»: published, not expired, for everyone / the employee's branch / their unit or a unit above it
create or replace function my_announcements()
returns table (id uuid, title text, body text, audience text, publish_on date, expire_on date, pinned boolean)
language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype; v_branch uuid;
begin
  e := _ess_me('announcements');
  v_branch := _employee_branch(e.id);
  return query
  with recursive up(id, depth) as (
    select d.id, 0 from departments d where d.id = e.department_id
    union all
    select d.parent_id, up.depth + 1 from up join departments d on d.id = up.id where d.parent_id is not null and up.depth < 50)
  select a.id, a.title, a.body, a.audience, a.publish_on, a.expire_on, a.pinned
    from announcements a
   where a.org_id = e.org_id and a.publish_on <= local_today() and (a.expire_on is null or a.expire_on >= local_today())
     and (a.branch_id is null or a.branch_id = v_branch)
     and (a.unit_id is null or a.unit_id in (select up.id from up))
   order by a.pinned desc, a.publish_on desc, a.created_at desc;
end $$;

-- «فريقي»: the employees the caller approves for (direct reports, or the units they head)
create or replace function my_team()
returns table (employee_id uuid, code text, name_ar text, name_en text, job_title text, status text, on_leave_today boolean)
language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype;
begin
  e := _ess_me();
  return query
  select t.id, t.code, t.first_name_ar || ' ' || t.last_name_ar, nullif(trim(coalesce(t.first_name_en, '') || ' ' || coalesce(t.last_name_en, '')), ''),
         t.job_title, t.status,
         exists (select 1 from leave_requests l where l.employee_id = t.id and l.status = 'approved' and local_today() between l.start_date and l.end_date)
    from employees t
   where t.org_id = e.org_id and t.id <> e.id and t.status <> 'terminated' and _ess_manager(t.id) = e.id
   order by t.code;
end $$;

-- the team's portal requests (last 90 days and everything pending), with the step the caller may decide
create or replace function my_team_requests()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare e employees%rowtype;
begin
  e := _ess_me();
  return coalesce((select jsonb_agg(jsonb_build_object('source', i.source, 'id', i.id, 'kind', i.kind, 'subtype', i.subtype, 'label_ar', i.label_ar,
            'employee_name', t.first_name_ar || ' ' || t.last_name_ar, 'employee_code', t.code,
            'payload', case when i.kind = 'data_change' then '{}'::jsonb else i.payload end,
            'note', i.note, 'start_date', i.start_date, 'end_date', i.end_date, 'days', i.days, 'status', i.status, 'created_at', i.created_at,
            'step_name_ar', i.step_name_ar, 'step_name_en', i.step_name_en,
            'my_step_id', (select m.step_id from my_approvals() m where m.request_id = i.approval_id limit 1)) order by i.created_at desc)
     from _ess_items(e.org_id) i join employees t on t.id = i.employee_id
    where t.id <> e.id and _ess_manager(t.id) = e.id and i.kind in ('leave', 'advance', 'letter', 'other')
      and (i.status = 'pending' or i.created_at >= now() - interval '90 days')), '[]'::jsonb);
end $$;

-- the home screen in one call
create or replace function my_portal_home()
returns jsonb language plpgsql security definer set search_path = public as $$
declare e employees%rowtype; s ess_settings; v_last record;
begin
  e := _ess_me();
  s := _ess_settings(e.org_id);
  update employee_portal_accounts set last_seen_at = now() where employee_id = e.id;
  select r.period, l.net, l.id into v_last from payroll_lines l join payroll_runs r on r.id = l.run_id
   where l.employee_id = e.id and r.status = 'posted' and coalesce((s.services ->> 'payslips')::boolean, true)
   order by r.period desc, r.created_at desc limit 1;
  return jsonb_build_object(
    'employee', jsonb_build_object('id', e.id, 'code', e.code, 'first_name_ar', e.first_name_ar, 'first_name_en', e.first_name_en,
                                   'name_ar', e.first_name_ar || ' ' || e.last_name_ar,
                                   'name_en', nullif(trim(coalesce(e.first_name_en, '') || ' ' || coalesce(e.last_name_en, '')), ''),
                                   'job_title', e.job_title, 'gender', e.gender, 'branch_id', _employee_branch(e.id)),
    'services', s.services,
    'next_payday', _ess_next_payday(e.org_id), 'payday_set', s.payday is not null,
    'last_payslip', case when v_last.id is not null then jsonb_build_object('line_id', v_last.id, 'period', v_last.period, 'net', v_last.net) end,
    'leave', case when coalesce((s.services ->> 'leave')::boolean, true) then
               leave_balance(e.id, local_today()) || jsonb_build_object('pending',
                 coalesce((select sum(days) from leave_requests where employee_id = e.id and leave_type = 'annual' and status = 'pending'), 0)) end,
    'pending', coalesce((select jsonb_agg(x) from (
        select jsonb_build_object('source', i.source, 'id', i.id, 'kind', i.kind, 'subtype', i.subtype, 'label_ar', i.label_ar,
                                  'status', i.status, 'created_at', i.created_at, 'step_name_ar', i.step_name_ar, 'step_name_en', i.step_name_en,
                                  'start_date', i.start_date, 'end_date', i.end_date) x
          from _ess_items(e.org_id) i where i.employee_id = e.id and (i.status = 'pending' or i.decided_at >= now() - interval '7 days')
         order by i.created_at desc limit 5) y), '[]'::jsonb),
    'announcements', case when coalesce((s.services ->> 'announcements')::boolean, true) then
        coalesce((select jsonb_agg(to_jsonb(a)) from (select * from my_announcements() limit 3) a), '[]'::jsonb) end,
    'is_manager', exists (select 1 from employees t where t.org_id = e.org_id and t.id <> e.id and t.status <> 'terminated' and _ess_manager(t.id) = e.id),
    'team_pending', (select count(*) from my_approvals() m where m.doc_type in ('leave_request', 'ess_request')));
end $$;

-- ── 10. HR side ─────────────────────────────────────────────────────────
-- the inbox of every portal request and leave (filters: status, kind, branch), the caller's branches only
create or replace function ess_inbox(p_status text default null, p_kind text default null, p_branch uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := require_perm('hr.view'); v_sal boolean := has_perm('hr.salaries');
begin
  return coalesce((select jsonb_agg(jsonb_build_object('source', i.source, 'id', i.id, 'kind', i.kind, 'subtype', i.subtype, 'label_ar', i.label_ar,
            'employee_id', e.id, 'employee_code', e.code, 'employee_name', e.first_name_ar || ' ' || e.last_name_ar, 'branch_id', b.branch_id,
            'payload', case when i.payload ? 'iban' and not v_sal then jsonb_set(i.payload, '{iban}', to_jsonb(_ess_mask_iban(i.payload ->> 'iban'))) else i.payload end,
            'note', i.note, 'start_date', i.start_date, 'end_date', i.end_date, 'days', i.days, 'status', i.status,
            'created_at', i.created_at, 'decided_at', i.decided_at, 'decision_note', i.decision_note, 'result_id', i.result_id,
            'approval_id', i.approval_id, 'step_name_ar', i.step_name_ar, 'step_name_en', i.step_name_en,
            'my_step_id', (select m.step_id from my_approvals() m where m.request_id = i.approval_id limit 1)) order by i.created_at desc)
     from _ess_items(v_org) i join employees e on e.id = i.employee_id
     cross join lateral (select _employee_branch(e.id) as branch_id) b
    where (p_status is null or i.status = p_status) and (p_kind is null or i.kind = p_kind)
      and (p_branch is null or b.branch_id = p_branch) and branch_allowed(b.branch_id)), '[]'::jsonb);
end $$;

-- payroll records the payment of an approved advance and the first month that deducts it
create or replace function record_advance(p_advance uuid, p_paid_on date default null, p_start_period text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('payroll.manage'); a employee_advances%rowtype; v_paid date := coalesce(p_paid_on, local_today());
begin
  select * into a from employee_advances where id = p_advance and org_id = v_org for update;
  if not found or a.status <> 'approved' then raise exception 'approved advance not found'; end if;
  update employee_advances set status = 'active', paid_on = v_paid, recorded_by = auth.uid(),
         start_period = coalesce(nullif(p_start_period, ''), to_char(v_paid + interval '1 month', 'YYYY-MM'))
   where id = a.id;
  perform log_audit(v_org, 'ess.advance.record', 'employee_advance', a.id::text,
                    jsonb_build_object('amount', a.amount, 'paid_on', v_paid, 'start_period', coalesce(nullif(p_start_period, ''), to_char(v_paid + interval '1 month', 'YYYY-MM'))));
end $$;

-- fill a draft regular run's advance deductions from the active advances (installment, capped by what is left
-- and by the line's net); the employee's advance_deduction is replaced by the sum of their installments
create or replace function apply_advance_installments(p_run uuid)
returns int language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('payroll.manage'); r payroll_runs%rowtype; x record; l payroll_lines%rowtype; v_left numeric; v_inst numeric; n int := 0;
begin
  select * into r from payroll_runs where id = p_run and org_id = v_org for update;
  if not found or r.status <> 'draft' then raise exception 'draft payroll run not found'; end if;
  if r.run_type <> 'regular' then raise exception 'advance installments are deducted in the regular monthly run'; end if;
  delete from employee_advance_deductions where run_id = p_run;
  for l in select * from payroll_lines where run_id = p_run and employee_id in (
             select employee_id from employee_advances where org_id = v_org and status = 'active' and coalesce(start_period, r.period) <= r.period) loop
    v_left := l.net + l.advance_deduction;                 -- what the line can carry
    for x in select * from employee_advances where employee_id = l.employee_id and status = 'active'
                and coalesce(start_period, r.period) <= r.period order by created_at loop
      v_inst := least(x.installment, x.amount - _advance_recovered(x.id), v_left);
      if v_inst > 0 then
        insert into employee_advance_deductions (org_id, advance_id, run_id, employee_id, amount) values (v_org, x.id, p_run, l.employee_id, v_inst);
        v_left := v_left - v_inst;
      end if;
    end loop;
    update payroll_lines set advance_deduction = coalesce((select sum(amount) from employee_advance_deductions where run_id = p_run and employee_id = l.employee_id), 0)
     where id = l.id;
    n := n + 1;
  end loop;
  perform log_audit(v_org, 'ess.advance.deduct', 'payroll_run', p_run::text, jsonb_build_object('employees', n));
  return n;
end $$;

-- ── 11. attention items (0047 + «طلبات موظفين بانتظار المعالجة», delimited by 0048 ESS) ──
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
  -- ── 0047: depreciation of last month not posted (assets in service that it would charge) ──
  fad as (
    select count(*)::int as n, to_char(date_trunc('month', local_today()) - interval '1 month', 'YYYY-MM') as period
      from fixed_assets a
     where a.org_id = current_org_id() and a.status = 'in_service' and a.method <> 'none' and has_perm('assets.view')
       and ((select s from sc) is null or a.branch_id = any((select s from sc)::uuid[]))
       and a.accum_depreciation < a.cost - a.residual_value
       and a.in_service_date <= case when a.proration = 'next_month' then (date_trunc('month', local_today()) - interval '1 month' - interval '1 day')::date
                                     else (date_trunc('month', local_today()) - interval '1 day')::date end
       and coalesce(a.base_date, '0001-01-01') < (date_trunc('month', local_today()) - interval '1 day')::date
       and not exists (select 1 from asset_depreciation_runs r where r.org_id = a.org_id and r.status = 'posted'
                          and r.period >= (date_trunc('month', local_today()) - interval '1 month')::date)),
  -- ── 0047: movable assets in service without a custodian ──
  fnc as (
    select count(*)::int as n
      from fixed_assets a join asset_categories c on c.id = a.category_id
     where a.org_id = current_org_id() and a.status in ('in_service', 'fully_depreciated') and a.custodian_id is null
       and c.track_custodian and has_perm('assets.view')
       and ((select s from sc) is null or a.branch_id = any((select s from sc)::uuid[]))),
  -- ── 0047: posted bill lines on an asset cost account not in the register ──
  fbl as (
    select count(*)::int as n, sum(y.rem) as amt
      from (select l.line_net - coalesce((select sum(fa.cost) from fixed_assets fa where fa.source_bill_line_id = l.id), 0) as rem
              from bill_lines l join bills b on b.id = l.bill_id
             where b.org_id = current_org_id() and b.status = 'posted' and has_perm('assets.manage')
               and l.account_id in (select c.asset_account_id from asset_categories c where c.org_id = b.org_id)
               and ((select s from sc) is null or b.branch_id = any((select s from sc)::uuid[]))) y
     where y.rem > 0),
  -- ── end 0047 ──
  -- ── 0048 ESS: portal requests and leave waiting for HR (begin) ────────
  ess as (
    select count(*)::int as n, max(local_today() - i.created_at::date)::int as oldest
      from _ess_items(current_org_id()) i
     where i.status = 'pending' and has_perm('hr.manage')
       and ((select s from sc) is null or _employee_branch(i.employee_id) = any((select s from sc)::uuid[]))),
  -- ── 0048 ESS (end) ────────────────────────────────────────────────────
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
      from abs3 where n > 0
    -- ── 0047 ──
    union all
    select 19, 'depreciation_not_run', 'warning',
           'إهلاك شهر ' || period || ' لم يُرحّل بعد: ' || n || ' أصل',
           'Depreciation for ' || period || ' not posted yet: ' || n || ' asset(s)',
           null::numeric, n, '/assets/depreciation', 'تشغيل الإهلاك', 'Run depreciation'
      from fad where n > 0
    union all
    select 20, 'asset_bill_lines_unregistered', 'warning',
           'بنود فواتير موردين على حسابات الأصول لم تُسجّل في سجل الأصول: ' || n,
           'Vendor bill lines on asset accounts not in the asset register: ' || n,
           amt, n, '/assets?view=bills', 'رسملة', 'Capitalise'
      from fbl where n > 0
    union all
    select 21, 'assets_no_custodian', 'info',
           'أصول في الخدمة بلا عهدة (موظف مسؤول): ' || n, 'Assets in service without a custodian: ' || n,
           null::numeric, n, '/assets?status=no_custodian', 'تعيين العهدة', 'Assign'
      from fnc where n > 0
    -- ── end 0047 ──
    -- 0048 ESS (begin)
    union all
    select 9048, 'ess_requests_pending', case when oldest > 3 then 'warning' else 'info' end,
           'طلبات موظفين بانتظار المعالجة: ' || n, 'Employee requests awaiting processing: ' || n,
           null::numeric, n, '/hr/ess?status=pending', 'معالجة', 'Process'
      from ess where n > 0
    -- 0048 ESS (end)
    )
  select r.kind, r.severity, r.title_ar, r.title_en, round(r.amount, 2), r.count, r.link, r.action_ar, r.action_en
    from x r
   where current_org_id() is not null
   order by case r.severity when 'danger' then 0 when 'warning' then 1 when 'info' then 2 else 3 end, r.ord
$$;



-- ── 12. who may call what ───────────────────────────────────────────────
revoke execute on function _ess_seed_employee_role(), _ess_settings(uuid), _ess_syncing(), _ess_employee_created(), _ess_employee_guard(),
  _ess_suspend(uuid, text, uuid), _ess_employee_changed(), _ess_employee_deleted(), _ess_me(text), _ess_mask_iban(text), _ess_name(employees),
  _ess_manager(uuid), _advance_recovered(uuid), _advances_settle_on_post(), announcements_check(), _ess_leave_type_ar(text),
  _ess_kind_ar(text, text), _ess_build_steps(approval_requests), _ess_approval_details(text, uuid), _ess_submit(text, uuid, text),
  _ess_issue_letter(uuid, text, text, boolean, text, uuid), _ess_apply_data_change(ess_requests),
  _ess_notify_decision(uuid, uuid, text, text, text, uuid), ess_approval_sync(), _ess_items(uuid), _ess_next_payday(uuid, date),
  org_members_branch_check()
  from public, anon, authenticated;
-- in a policy: evaluated as the caller (answers about the caller only)
revoke execute on function _ess_portal_only() from public, anon;
grant  execute on function _ess_portal_only() to authenticated, service_role;
-- the server only (service role): activation, login e-mail, the daily leaver sweep
revoke execute on function portal_activate_account(uuid, uuid), portal_change_email(uuid, text, uuid), portal_suspend_leavers(date)
  from public, anon, authenticated;
grant  execute on function portal_activate_account(uuid, uuid), portal_change_email(uuid, text, uuid), portal_suspend_leavers(date) to service_role;
-- signed-in users (each checks its own rules)
revoke execute on function save_ess_settings(jsonb), portal_set_account_status(uuid, text, text), my_employee_id(), my_portal_status(),
  my_profile(), my_payslips(), payslip_document(uuid), my_leave_overview(), my_leave_request(text, date, date, text), my_leave_cancel(uuid),
  my_request_create(text, text, jsonb, text), my_request_cancel(uuid), my_requests(), my_letters(), letter_document(uuid),
  revoke_letter(uuid, text), hr_issue_letter(uuid, text, text, boolean, text), my_advances(), my_announcements(), my_team(),
  my_team_requests(), my_portal_home(), ess_inbox(text, text, uuid), record_advance(uuid, date, text), apply_advance_installments(uuid)
  from public, anon;
grant execute on function save_ess_settings(jsonb), portal_set_account_status(uuid, text, text), my_employee_id(), my_portal_status(),
  my_profile(), my_payslips(), payslip_document(uuid), my_leave_overview(), my_leave_request(text, date, date, text), my_leave_cancel(uuid),
  my_request_create(text, text, jsonb, text), my_request_cancel(uuid), my_requests(), my_letters(), letter_document(uuid),
  revoke_letter(uuid, text), hr_issue_letter(uuid, text, text, boolean, text), my_advances(), my_announcements(), my_team(),
  my_team_requests(), my_portal_home(), ess_inbox(text, text, uuid), record_advance(uuid, date, text), apply_advance_installments(uuid)
  to authenticated, service_role;
-- the public verification page (no sign-in)
revoke execute on function verify_letter(text) from public;
grant  execute on function verify_letter(text) to anon, authenticated, service_role;
