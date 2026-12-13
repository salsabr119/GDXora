-- The platform ships invite-only (0032). The flow tests that follow sign up
-- their own companies, so open self sign-up for them here, after checking the
-- default and that clients cannot flip the switch. 99k_auth_hardening_test
-- covers the invite-only behaviour.
\set QUIET on
set client_min_messages = warning;

do $$ begin
  if platform_signup_open() then raise exception 'ASSERTION FAILED: self sign-up must default to OFF (invite-only)'; end if;
end $$;

set role anon;
do $$ begin
  begin
    update platform_settings set signup_open = true;
    raise exception 'ASSERTION FAILED: anon changed platform_settings';
  exception when insufficient_privilege then null;
  end;
end $$;
set role authenticated;
do $$ begin
  begin
    update platform_settings set signup_open = true;
    raise exception 'ASSERTION FAILED: a signed-in user changed platform_settings';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

update platform_settings set signup_open = true, updated_at = now();
\echo '  ✓ platform: sign-up invite-only by default, switch writable by the operator only (opened for the flow tests)'
