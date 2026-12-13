-- two-factor enforcement in the database (per-company policy, aal from the
-- JWT) and invite-only onboarding
\set QUIET on
set client_min_messages = warning;

insert into auth.users (id, email, raw_user_meta_data, invited_at) values
  ('00000000-0000-0000-0000-0000000001e1', 'owner@kaf.test',   '{}', null),
  ('00000000-0000-0000-0000-0000000001e2', 'acct@kaf.test',    '{}', null),
  ('00000000-0000-0000-0000-0000000001e3', 'pm@kaf.test',      '{}', null),
  ('00000000-0000-0000-0000-0000000001e4', 'owner@noon.test',   '{}', null),
  ('00000000-0000-0000-0000-0000000001e5', 'stranger@out.test','{}', null),
  ('00000000-0000-0000-0000-0000000001e6', 'invited@out.test', '{}', now());

-- the session's assurance level, as PostgREST exposes the JWT
create or replace function t.aal(p text) returns void language sql as $$
  select set_config('request.jwt.claim.aal', coalesce(p, ''), false);
$$;
grant execute on function t.aal(text) to authenticated, service_role;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select t.aal('aal1');
select t.act('00000000-0000-0000-0000-0000000001e1', null);
insert into t.v select 'orgK', create_organization('شركة كاف', 'Kaf Co');
select t.act('00000000-0000-0000-0000-0000000001e4', null);
insert into t.v select 'orgN', create_organization('شركة نون', 'Noon Co');
select t.act('00000000-0000-0000-0000-0000000001e1', (select id from t.v where k = 'orgK'));
select add_member('acct@kaf.test', 'accountant');
select add_member('pm@kaf.test', 'project_manager');

-- nothing required yet: aal1 works for everyone
select t.ok(current_org_id() = (select id from t.v where k = 'orgK'), 'no policy: owner works at aal1');
select t.ok(not (select required from my_mfa_requirements() where org_id = (select id from t.v where k = 'orgK')), 'no policy: not required');

-- switching it on needs the caller's own second factor
select t.fails($$select set_org_mfa_policy(true, true)$$, 'aal2 session required');
select t.fails($$insert into org_mfa_policy (org_id, mfa_owner) values ((select id from t.v where k = 'orgK'), false)$$, 'permission denied');
select t.aal('aal2');
select set_org_mfa_policy(true, true);
select t.ok((select mfa_owner and mfa_finance from org_mfa_policy where org_id = (select id from t.v where k = 'orgK')), 'policy saved');
select t.ok(exists (select 1 from audit_log where action = 'security.mfa_policy'), 'policy change audited');

-- owner: aal2 allowed
select t.ok(current_org_id() = (select id from t.v where k = 'orgK') and has_perm('accounting.view'), 'owner at aal2 allowed');
select t.ok((select count(*) from accounts) > 0, 'owner at aal2 reads data');
-- owner: aal1 blocked
select t.aal('aal1');
select t.ok(current_org_id() is null, 'owner at aal1: no org');
select t.ok((select count(*) from accounts) = 0 and (select count(*) from org_modules) = 0, 'owner at aal1 reads no data');
select t.ok(cardinality(my_permissions()) = 0, 'owner at aal1 holds no permissions');
select t.fails($$select require_perm('accounting.view')$$, 'two-factor authentication required');
with u as (update accounts set name_en = 'x' returning 1) select t.ok((select count(*) from u) = 0, 'owner at aal1 changes nothing');
select t.ok((select required from my_mfa_requirements() where org_id = (select id from t.v where k = 'orgK')), 'UI learns 2FA is required');
select t.ok(exists (select 1 from my_organizations() where org_id = (select id from t.v where k = 'orgK')), 'company still listed for the switcher');
-- the claim can also arrive as the JSON claims object (newer PostgREST)
select t.aal(null);
select set_config('request.jwt.claims', '{"role":"authenticated","aal":"aal2"}', false);
select t.ok(current_org_id() = (select id from t.v where k = 'orgK'), 'aal2 read from request.jwt.claims');
select set_config('request.jwt.claims', '{"role":"authenticated","aal":"aal1"}', false);
select t.ok(current_org_id() is null, 'aal1 read from request.jwt.claims');
select set_config('request.jwt.claims', '', false);
select t.ok(current_org_id() is null, 'no aal claim counts as aal1');

-- accountant (financial permissions): blocked at aal1, allowed at aal2
select t.act('00000000-0000-0000-0000-0000000001e2', (select id from t.v where k = 'orgK'));
select t.aal('aal1');
select t.ok(current_org_id() is null and (select count(*) from journal_entries) = 0 and not has_perm('accounting.view'), 'accountant at aal1 blocked');
select t.aal('aal2');
select t.ok(current_org_id() is not null and has_perm('accounting.view') and (select count(*) from accounts) > 0, 'accountant at aal2 allowed');

-- project manager (no financial permission): unaffected
select t.act('00000000-0000-0000-0000-0000000001e3', (select id from t.v where k = 'orgK'));
select t.aal('aal1');
select t.ok(current_org_id() is not null and has_perm('projects.view'), 'non-financial member at aal1 allowed');
select t.ok(not (select required from my_mfa_requirements()), 'not required for the project manager');
select t.aal('aal2');
select t.fails($$select set_org_mfa_policy(false, false)$$, 'permission denied: settings.manage');
-- giving the role a financial permission brings them under the policy
reset role;
insert into role_permissions (org_id, role_key, perm_key) values ((select id from t.v where k = 'orgK'), 'project_manager', 'finance.view');
set role authenticated;
select t.aal('aal1');
select t.ok(current_org_id() is null, 'role gains a financial permission → 2FA required');
reset role;
delete from role_permissions where org_id = (select id from t.v where k = 'orgK') and role_key = 'project_manager' and perm_key = 'finance.view';
set role authenticated;

-- owner-only policy: the accountant works at aal1 again, the owner does not
select t.act('00000000-0000-0000-0000-0000000001e1', (select id from t.v where k = 'orgK'));
select t.aal('aal2');
select set_org_mfa_policy(true, false);
select t.act('00000000-0000-0000-0000-0000000001e2', (select id from t.v where k = 'orgK'));
select t.aal('aal1');
select t.ok(current_org_id() is not null, 'owner-only policy: accountant at aal1 allowed');
select t.act('00000000-0000-0000-0000-0000000001e1', (select id from t.v where k = 'orgK'));
select t.ok(current_org_id() is null, 'owner-only policy: owner at aal1 blocked');

-- a company that does not require it is unaffected
select t.act('00000000-0000-0000-0000-0000000001e4', (select id from t.v where k = 'orgN'));
select t.aal('aal1');
select t.ok(current_org_id() = (select id from t.v where k = 'orgN') and (select count(*) from accounts) > 0, 'company without the policy: aal1 works');
-- and the owner of K cannot use N's (absent) policy to reach K
select t.act('00000000-0000-0000-0000-0000000001e4', (select id from t.v where k = 'orgK'));
select t.ok(current_org_id() is null, 'non-member still gets nothing');
reset role;

-- service context (API keys) keeps working with no aal claim
set role service_role;
select set_config('request.jwt.claim.sub', '', false),
       set_config('request.jwt.claim.role', 'service_role', false),
       set_config('request.headers', json_build_object('x-org-id', (select id from t.v where k = 'orgK'))::text, false);
select t.aal(null);
select t.ok(current_org_id() = (select id from t.v where k = 'orgK') and has_perm('accounting.post'), 'service context unaffected');
select t.ok(mfa_required_for((select id from t.v where k = 'orgK'), '00000000-0000-0000-0000-0000000001e1'), 'API layer can ask whether a member needs 2FA');
select set_org_mfa_policy(false, false);
select t.ok(not mfa_required_for((select id from t.v where k = 'orgK'), '00000000-0000-0000-0000-0000000001e1'), 'operator can switch the policy off (recovery)');
reset role;

-- clients cannot call the internal helpers
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select t.fails($$select mfa_required_for(null, null)$$, 'permission denied');

-- ── invite-only onboarding ─────────────────────────────────────────────
reset role;
update platform_settings set signup_open = false;
set role anon;
select not platform_signup_open() as closed \gset
reset role;
select t.ok(:'closed', 'sign-in page (anon) sees sign-up closed');
set role authenticated;
select t.act('00000000-0000-0000-0000-0000000001e5', null);
select t.ok(not can_create_organization(), 'stranger may not create a company');
select t.fails($$select create_organization('شركة دخيلة')$$, 'invitation only');
select t.act('00000000-0000-0000-0000-0000000001e6', null);
select t.ok(can_create_organization(), 'user invited by the operator may');
select t.ok(create_organization('شركة مدعوة') is not null, 'invited user creates a company');
select t.act('00000000-0000-0000-0000-0000000001e3', null);
select t.ok(create_organization('شركة عضو') is not null, 'member of a company (invited) creates another');
reset role;
select t.ok((select count(*) from organizations where name_ar = 'شركة دخيلة') = 0, 'refused onboarding left nothing behind');
update platform_settings set signup_open = true;
set role authenticated;
select t.act('00000000-0000-0000-0000-0000000001e5', null);
select t.ok(create_organization('شركة مفتوحة') is not null, 'open sign-up: anyone signed in creates a company');
reset role;
\echo '  ✓ auth: 2FA enforced in the database per company (owner / financial), service context unaffected, invite-only onboarding'
