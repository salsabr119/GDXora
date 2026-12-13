-- record_org: a direct link to another of the caller's companies names that company; nothing leaks across tenants
\set QUIET on
set client_min_messages = warning;
begin;
-- org B was suspended by an earlier test; reopen it here (rolled back at the end)
update organizations set status = 'active' where id = (select id from t.v where k = 'orgB');
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);

-- bob (org B) adds a project and makes alice a member of org B too
select t.act('00000000-0000-0000-0000-00000000000b', (select id from t.v where k = 'orgB'));
insert into projects (name_ar) values ('مشروع في شركة باء') returning id as prj \gset
select add_member('alice@a.test', 'sales', 'Alice');

-- alice, working in org A, opens the org B project: told it belongs to org B
select t.act('00000000-0000-0000-0000-00000000000a', (select id from t.v where k = 'orgA'));
select t.ok((select count(*) from projects where id = :'prj') = 0, 'the record is not visible from org A');
select t.ok((select org_id from record_org('projects', :'prj')) = (select id from t.v where k = 'orgB'), 'member: record_org names the record''s company');
select t.ok((select name_ar from record_org('projects', :'prj')) = 'شركة باء', 'member: company name returned');
select t.ok((select count(*) from record_org('projects', gen_random_uuid())) = 0, 'missing record: nothing');

-- carol (org A only) gets nothing for the same record — indistinguishable from a missing one
select t.act('00000000-0000-0000-0000-00000000000c', (select id from t.v where k = 'orgA'));
select t.ok((select count(*) from record_org('projects', :'prj')) = 0, 'non-member: nothing');

-- a suspended company is not offered (it is not in the company switcher either)
reset role;
update organizations set status = 'suspended' where id = (select id from t.v where k = 'orgB');
set role authenticated;
select t.act('00000000-0000-0000-0000-00000000000a', (select id from t.v where k = 'orgA'));
select t.ok((select count(*) from record_org('projects', :'prj')) = 0, 'suspended company: nothing');

-- a deactivated membership no longer counts
reset role;
update organizations set status = 'active' where id = (select id from t.v where k = 'orgB');
update org_members set active = false
 where org_id = (select id from t.v where k = 'orgB') and user_id = '00000000-0000-0000-0000-00000000000a';
set role authenticated;
select t.act('00000000-0000-0000-0000-00000000000a', (select id from t.v where k = 'orgA'));
select t.ok((select count(*) from record_org('projects', :'prj')) = 0, 'inactive member: nothing');

-- only the allow-listed record types
select t.fails($$select * from record_org('org_members', gen_random_uuid())$$, 'unknown record type');
select t.fails($$select * from record_org('organizations', gen_random_uuid())$$, 'unknown record type');
select t.fails($$select * from record_org('projects; drop table projects', gen_random_uuid())$$, 'unknown record type');
select t.fails($$select * from record_org(null, gen_random_uuid())$$, 'unknown record type');

-- anonymous callers cannot call it at all
reset role;
select t.ok(not has_function_privilege('anon', 'record_org(text, uuid)', 'execute'), 'anon cannot execute record_org');
select t.ok(has_function_privilege('authenticated', 'record_org(text, uuid)', 'execute'), 'signed-in users can');
rollback;
\echo '  ✓ record_org: names the company only to its active members; unknown tables rejected'
