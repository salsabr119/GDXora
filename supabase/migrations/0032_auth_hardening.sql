-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0032 — Auth hardening: two-factor enforcement, invite-only sign-up
-- ════════════════════════════════════════════════════════════════════════
--  • auth_aal_ok(): the request's session passed a second factor (JWT aal = aal2)
--  • org_mfa_policy: per-company switch «إلزام التحقق بخطوتين»
--      mfa_owner   → the company owner
--      mfa_finance → every member who effectively holds a financial
--                    permission (financial_permissions(); the owner holds
--                    all permissions implicitly, so is included)
--    Enforced in current_org_id(): a member the policy applies to, on an
--    aal1 session, gets NO current org → has_perm()/require_perm() and every
--    org-scoped RLS policy deny. The service context (service_role + x-org-id,
--    used by /api/v1 API keys) is untouched.
--  • platform_settings.signup_open: platform-wide self sign-up switch
--    (default OFF = invite-only). Writable only by the platform operator
--    (service role / SQL editor). create_organization() refuses a user who
--    was not invited while it is off.
-- ════════════════════════════════════════════════════════════════════════

-- ── assurance level of the current request ──────────────────────────────
-- read like request_role() (0009): PostgREST exposes the verified JWT both as
-- request.jwt.claims (JSON) and, on older versions, as request.jwt.claim.<name>
create or replace function request_aal()
returns text language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claim.aal', true), ''),
                  nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'aal')
$$;

create or replace function auth_aal_ok()
returns boolean language sql stable as $$
  select coalesce(request_aal() = 'aal2', false)
$$;

-- ── which permissions count as "financial" ──────────────────────────────
-- everything in the accounting, finance and payroll modules (view included:
-- ledgers, bank balances, payroll amounts), plus salaries & IBANs, issuing tax
-- invoices (posts to the ledger), approving budget changes, and managing API
-- keys (an API key reads every module in the service context).
create or replace function financial_permissions()
returns setof text language sql stable set search_path = public as $$
  select key from permissions
   where module in ('accounting', 'finance', 'payroll')
      or key in ('hr.salaries', 'sales.issue', 'budget.approve', 'integrations.manage',
                 'approvals.billing', 'approvals.override')
$$;

-- ── per-company policy ──────────────────────────────────────────────────
create table org_mfa_policy (
  org_id      uuid primary key references organizations(id) on delete cascade,
  mfa_owner   boolean not null default false,
  mfa_finance boolean not null default false,
  updated_at  timestamptz not null default now(),
  updated_by  uuid
);
alter table org_mfa_policy enable row level security;
create policy org_mfa_policy_read on org_mfa_policy for select to authenticated
  using (is_org_member(org_id));
-- written only through set_org_mfa_policy()
revoke insert, update, delete, truncate on org_mfa_policy from public, anon, authenticated;

-- does the company require a second factor from this member?
create or replace function mfa_required_for(p_org uuid, p_user uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from org_mfa_policy s
      join org_members m on m.org_id = s.org_id and m.user_id = p_user and m.active
     where s.org_id = p_org
       and ((s.mfa_owner and m.is_owner)
            or (s.mfa_finance and (m.is_owner or exists (
                  select 1 from role_permissions rp
                   where rp.org_id = m.org_id and rp.role_key = m.role_key
                     and rp.perm_key in (select financial_permissions()))))))
$$;

-- the member may act in the org with this session
create or replace function mfa_satisfied(p_org uuid, p_user uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select auth_aal_ok() or not mfa_required_for(p_org, p_user)
$$;

-- ── the permission check: enforce in current_org_id() ──────────────────
-- (has_perm() and require_perm() both start from current_org_id(), so a
-- blocked member holds no permission and every org policy denies)
create or replace function current_org_id()
returns uuid language sql stable security definer set search_path = public as $$
  select case
    when request_role() = 'service_role' then
      (select o.id from organizations o where o.id = request_org_header() and o.status = 'active')
    else
      (select m.org_id from org_members m
        where m.org_id = request_org_header() and m.user_id = auth.uid() and m.active
          and mfa_satisfied(m.org_id, m.user_id))
  end
$$;

-- same as 0001, with a clear error when the second factor is what is missing
create or replace function require_perm(p_perm text)
returns uuid language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := current_org_id();
begin
  if v_org is null then
    if request_role() is distinct from 'service_role'
       and exists (select 1 from org_members m
                    where m.org_id = request_org_header() and m.user_id = auth.uid() and m.active
                      and not mfa_satisfied(m.org_id, m.user_id)) then
      raise exception 'two-factor authentication required' using errcode = '42501';
    end if;
    raise exception 'no active organization' using errcode = '42501';
  end if;
  if not has_perm(p_perm) then
    raise exception 'permission denied: %', p_perm using errcode = '42501';
  end if;
  return v_org;
end $$;

-- the signed-in user's companies with their requirement — the UI routes a
-- member who needs it to enrol / verify before loading the company
create or replace function my_mfa_requirements()
returns table (org_id uuid, required boolean, mfa_owner boolean, mfa_finance boolean)
language sql stable security definer set search_path = public as $$
  select m.org_id, mfa_required_for(m.org_id, m.user_id),
         coalesce(s.mfa_owner, false), coalesce(s.mfa_finance, false)
    from org_members m left join org_mfa_policy s on s.org_id = m.org_id
   where m.user_id = auth.uid() and m.active
$$;

-- change the policy: settings.manage, from a session that itself passed 2FA
-- (so whoever switches it on has already enrolled, and a stolen aal1 session
-- cannot switch it off)
create or replace function set_org_mfa_policy(p_owner boolean, p_finance boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_org uuid := require_perm('settings.manage');
begin
  if request_role() is distinct from 'service_role' and not auth_aal_ok() then
    raise exception 'enable two-factor authentication on your own account first (aal2 session required)' using errcode = '42501';
  end if;
  insert into org_mfa_policy (org_id, mfa_owner, mfa_finance, updated_at, updated_by)
  values (v_org, coalesce(p_owner, false), coalesce(p_finance, false), now(), auth.uid())
  on conflict (org_id) do update set mfa_owner = excluded.mfa_owner, mfa_finance = excluded.mfa_finance,
                                     updated_at = now(), updated_by = excluded.updated_by;
  perform log_audit(v_org, 'security.mfa_policy', 'organization', v_org::text,
                    jsonb_build_object('mfa_owner', coalesce(p_owner, false), 'mfa_finance', coalesce(p_finance, false)));
end $$;

revoke execute on function mfa_required_for(uuid, uuid) from public, anon, authenticated;
revoke execute on function mfa_satisfied(uuid, uuid)    from public, anon, authenticated;
grant  execute on function mfa_required_for(uuid, uuid) to service_role;   -- api/_lib.js requireMember()
revoke execute on function my_mfa_requirements()        from public, anon;
revoke execute on function set_org_mfa_policy(boolean, boolean) from public, anon;

-- ── platform settings (one row; the platform operator only) ─────────────
-- flip with the SQL editor / service role:
--   update platform_settings set signup_open = true, updated_at = now();
create table platform_settings (
  id          boolean primary key default true constraint platform_settings_one_row check (id),
  signup_open boolean not null default false,
  updated_at  timestamptz not null default now()
);
insert into platform_settings (id) values (true) on conflict do nothing;
alter table platform_settings enable row level security;          -- no policies: clients get nothing
revoke all on platform_settings from public, anon, authenticated;
grant all on platform_settings to service_role;

-- is public self sign-up open? (the sign-in page asks before showing «إنشاء حساب»)
create or replace function platform_signup_open()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select signup_open from platform_settings where id), false)
$$;
grant execute on function platform_signup_open() to anon, authenticated;

-- may the signed-in user create a new company? open sign-up, or an invited
-- user: a member of some company (added via /api/invite or add_member), or
-- invited by the platform operator (Supabase dashboard → Invite user)
create or replace function can_create_organization()
returns boolean language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and (
    platform_signup_open()
    or exists (select 1 from org_members where user_id = auth.uid())
    or exists (select 1 from auth.users where id = auth.uid() and invited_at is not null))
$$;
revoke execute on function can_create_organization() from public, anon;

-- same as 0008, plus the invite-only gate
create or replace function create_organization(p_name_ar text, p_name_en text default null,
                                               p_vat_number text default null, p_cr_number text default null,
                                               p_full_name text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid;
begin
  if auth.uid() is null then raise exception 'authentication required' using errcode = '42501'; end if;
  if not can_create_organization() then
    raise exception 'sign-up is by invitation only' using errcode = '42501';
  end if;
  if coalesce(trim(p_name_ar), '') = '' then raise exception 'company name is required'; end if;

  insert into organizations (name_ar, name_en, vat_number, cr_number)
  values (trim(p_name_ar), nullif(trim(p_name_en), ''), nullif(trim(p_vat_number), ''), nullif(trim(p_cr_number), ''))
  returning id into v_org;

  perform seed_org_defaults(v_org);

  insert into org_members (org_id, user_id, role_key, is_owner, full_name, email)
  select v_org, u.id, 'admin', true, coalesce(p_full_name, u.raw_user_meta_data->>'full_name', u.email), u.email
    from auth.users u where u.id = auth.uid();

  insert into audit_log (org_id, actor_id, action, entity, entity_id)
  values (v_org, auth.uid(), 'org.create', 'organization', v_org::text);
  perform emit_event(v_org, 'organization.created', 'organization', v_org, jsonb_build_object('name', p_name_ar));
  return v_org;
end $$;
