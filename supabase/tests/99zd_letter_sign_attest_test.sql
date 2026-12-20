-- Letters (0051): signature and stamp images (upload rules, RLS, branch override and scope, audit), the letter
-- snapshot (replace / remove / switch off never change an issued letter), normal vs chamber-attested letters
-- (statuses, the attested copy, permissions, e-mail, attention items), the employee seeing only their own,
-- cross-company isolation, and the public verification never returning the images.
-- All images and files here are generated placeholders (a 1×1 PNG, a JPEG header, a minimal PDF header).
\set QUIET on
set client_min_messages = warning;

\set png  'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=='
\set png2 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
\set jpg  'data:image/jpeg;base64,/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAP////////////////////////////////////////////////////////////////////////////////////8='
\set pdf  'data:application/pdf;base64,JVBERi0xLjQKJcOkw7zDtsOfCjEgMCBvYmoKPDwvVHlwZS9DYXRhbG9nPj4KZW5kb2JqCnRyYWlsZXIKPDwvUm9vdCAxIDAgUj4+CiUlRU9GCg=='

reset role;
insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000051a1', 'ltr-owner@ltr.test',  '{"full_name":"مالك الخطابات"}'),
  ('00000000-0000-0000-0000-0000000051a2', 'ltr-hr@ltr.test',     '{"full_name":"موارد الخطابات"}'),
  ('00000000-0000-0000-0000-0000000051a3', 'ltr-hrb@ltr.test',    '{"full_name":"موارد الفرع"}'),
  ('00000000-0000-0000-0000-0000000051a6', 'ltr-owner2@ltr.test', '{"full_name":"مالك آخر"}');
update auth.users set invited_at = now() where id in ('00000000-0000-0000-0000-0000000051a1', '00000000-0000-0000-0000-0000000051a6');

create or replace function t.ltr_as(p text) returns void language sql as $$
  select t.act(('00000000-0000-0000-0000-0000000051a' || p)::uuid, (select id from t.v where k = 'ltr_org'))
$$;
grant execute on all functions in schema t to authenticated, service_role, anon;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── 1. company, HR, branch HR, two employees with portal accounts ───────
select t.act('00000000-0000-0000-0000-0000000051a1', null);
insert into t.v select 'ltr_org', create_organization('شركة الخطابات التجريبية', 'Letters Demo Co', '309990000177303');
select id as org from t.v where k = 'ltr_org' \gset
select t.ltr_as('1');
select add_member('ltr-hr@ltr.test', 'hr', 'موارد الخطابات');
select id as hq from branches where is_default \gset
insert into branches (code, name_ar, name_en, doc_prefix) values ('LTB', 'فرع الخطابات', 'Letters branch', 'LTB') returning id as bb \gset
insert into roles (org_id, key, name_ar, name_en) values (:'org', 'ltr_branch_hr', 'موارد فرع', 'Branch HR');
insert into role_permissions (org_id, role_key, perm_key) select :'org', 'ltr_branch_hr', key from permissions where key like 'hr.%';
select add_member('ltr-hrb@ltr.test', 'ltr_branch_hr', 'موارد الفرع');
select set_member_branches('00000000-0000-0000-0000-0000000051a3', array[:'bb']::uuid[]);
select save_notification_settings('{"enabled": true}');
select save_employees(jsonb_build_array(
  jsonb_build_object('code', 'LTR-E1', 'first_name_ar', 'خالد', 'last_name_ar', 'التجريبي', 'hire_date', '2022-01-01',
                     'email', 'ltr-e1@ltr.test', 'job_title', 'مهندس', 'national_id', '1999999941', 'basic_salary', 9000),
  jsonb_build_object('code', 'LTR-E2', 'first_name_ar', 'نورة', 'last_name_ar', 'الفرع', 'hire_date', '2023-01-01',
                     'email', 'ltr-e2@ltr.test', 'job_title', 'محاسبة', 'national_id', '1999999942', 'basic_salary', 7000, 'branch_id', :'bb')));
select id as e1 from employees where code = 'LTR-E1' \gset
select id as e2 from employees where code = 'LTR-E2' \gset
reset role;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000051a4', 'ltr-e1@ltr.test'),
                                          ('00000000-0000-0000-0000-0000000051a5', 'ltr-e2@ltr.test');
set role service_role;
select set_config('request.jwt.claim.role', 'service_role', false), t.act(null, :'org');
select portal_activate_account(:'e1', '00000000-0000-0000-0000-0000000051a2');
select portal_activate_account(:'e2', '00000000-0000-0000-0000-0000000051a2');
reset role; set role authenticated; select set_config('request.jwt.claim.role', 'authenticated', false);

-- ── 2. signature and stamp: upload rules, RLS, branch override, audit ───
reset role;
select t.ok((select s.show_seal and s.attest_enabled and s.attest_remind_days = 7 from _ess_settings(:'org'::uuid) s), 'defaults: images shown, attested option on, 7 days');
set role authenticated;
select t.ltr_as('4');
select t.fails(format('select ess_seal_upload(%L, %L)', 'signature', :'png'), 'permission denied: hr.manage');
select t.ok((select count(*) = 0 from ess_letter_seals), 'an employee reads no signature / stamp rows');

select t.ltr_as('2');
select ess_seal_upload('signature', :'png', null, 1, 1) as sig1 \gset
select ess_seal_upload('stamp', :'jpg') as stp1 \gset
select t.fails(format('select ess_seal_upload(%L, %L)', 'stamp', 'data:image/png;base64,AAAAAAAAAAAAAAAAAAAAAAAA'), 'PNG or JPEG');
select t.fails(format('select ess_seal_upload(%L, %L)', 'stamp', 'data:image/gif;base64,R0lGODlhAQABAAAAACw='), 'PNG or JPEG');
select t.fails(format('select ess_seal_upload(%L, %L)', 'stamp', 'data:image/png;base64,' || repeat('A', 700001)), 'too large');
select t.fails(format('select ess_seal_upload(%L, %L)', 'logo', :'png'), 'signature or a stamp');
select t.fails(format($$insert into ess_letter_seals (org_id, kind, image_data) values (%L, 'stamp', %L)$$, :'org', :'png'), 'permission denied');
select t.ok((select count(*) = 2 and bool_and(branch_id is null and retired_at is null) from ess_letter_seals), 'HR reads the current company images');
select t.ltr_as('3');
select t.fails(format('select ess_seal_upload(%L, %L)', 'signature', :'png'), 'need access to all branches');
select t.fails(format('select ess_seal_upload(%L, %L, %L)', 'stamp', :'png', :'hq'), 'branch not found');
select ess_seal_upload('stamp', :'png2', :'bb') as stpb \gset
select t.ok((select count(*) = 3 from ess_letter_seals), 'branch HR reads the company images and their branch''s own');
select t.ltr_as('1');
select t.ok((select count(*) = 3 from audit_log where action = 'ess.seal.upload')
        and not exists (select 1 from audit_log where action = 'ess.seal.upload' and details::text like '%base64%'),
            'uploads audited, without the image bytes');

-- ── 3. the letter snapshot ──────────────────────────────────────────────
select t.ltr_as('2');
select save_ess_settings('{"signer_name": "مدير الموارد", "signer_title": "مدير الموارد البشرية"}');
select t.ltr_as('4');
select my_request_create('letter', 'employment', '{"lang": "ar"}') as rq1 \gset
select t.ok((select payload ->> 'attestation' = 'normal' from (select (jsonb_array_elements(my_requests())) -> 'payload' as payload) x limit 1),
            'a letter request is «normal» by default');
select t.ltr_as('2');
select t.ok(decide_approval((select request_id from my_approvals() where doc_id = :'rq1'), true) = 'approved', 'HR approves the normal letter');
select id as l1, token as tok1 from ess_letters where request_id = :'rq1' \gset
select t.ok((select signature_id = :'sig1' and stamp_id = :'stp1' and attestation = 'none' and attest_status is null
               from ess_letters where id = :'l1'), 'the letter records the signature and stamp versions in use');
select t.ltr_as('4');
select t.ok((select d ->> 'signature_image' = :'png' and d ->> 'stamp_image' = :'jpg' and d ->> 'signer_name' = 'مدير الموارد'
               from (select letter_document(:'l1') as d) x), 'the employee''s letter carries the signature and stamp');

select t.ltr_as('2');
select ess_seal_upload('signature', :'png2') as sig2 \gset
select ess_seal_remove('stamp');
select t.ok((select retired_at is not null from ess_letter_seals where id = :'sig1')
        and (select retired_at is not null from ess_letter_seals where id = :'stp1'), 'replaced / removed images used by a letter are retired, not deleted');
select t.ok((select d ->> 'signature_image' = :'png' and d ->> 'stamp_image' = :'jpg' from (select letter_document(:'l1') as d) x),
            'an issued letter keeps the images it was issued with');
select ess_seal_upload('stamp', :'png') as stp2 \gset
select ess_seal_remove('stamp');
select t.ok(not exists (select 1 from ess_letter_seals where id = :'stp2'), 'an image no letter used is deleted on removal');
select t.fails($$select ess_seal_remove('stamp')$$, 'no current stamp');
select ess_seal_upload('stamp', :'jpg') as stp3 \gset
reset role;
select t.fails(format($$update ess_letter_seals set image_data = %L where id = %L$$, :'png2', :'sig1'), 'cannot be changed');
select t.fails(format($$update ess_letter_seals set retired_at = null where id = %L$$, :'sig1'), 'stays retired');
set role authenticated;

-- the branch employee: the branch's stamp wins, the company signature is used
select t.ltr_as('5');
select my_request_create('letter', 'employment', '{}') as rq2 \gset
select t.ltr_as('2');
select t.ok(decide_approval((select request_id from my_approvals() where doc_id = :'rq2'), true) = 'approved', 'HR approves the branch letter');
select id as l2 from ess_letters where request_id = :'rq2' \gset
select t.ok((select signature_id = :'sig2' and stamp_id = :'stpb' from ess_letters where id = :'l2'), 'branch override: the branch stamp, the company signature');

-- switched off: future letters carry no images, issued ones unchanged
select save_ess_settings('{"show_seal": false}');
select hr_issue_letter(:'e1', 'employment') as l3 \gset
select t.ok((select signature_id is null and stamp_id is null from ess_letters where id = :'l3'), 'switched off: no signature or stamp');
select t.ok((select signature_id = :'sig1' and stamp_id = :'stp1' from ess_letters where id = :'l1'), 'switched off: the issued letter unchanged');
select save_ess_settings('{"show_seal": true}');
select t.ltr_as('1');
select t.ok(exists (select 1 from audit_log where action = 'ess.settings' and details ->> 'show_seal' = 'false'), 'the switch is audited');
select t.ok((select count(*) = 2 from audit_log where action = 'ess.seal.remove')
        and exists (select 1 from audit_log where action = 'ess.seal.remove' and (details ->> 'kept_for_issued_letters')::boolean), 'removals audited');

-- ── 4. normal vs chamber attested ───────────────────────────────────────
select t.ltr_as('2');
select save_ess_settings('{"attest_instructions": "رسوم التصديق على الموظف", "attest_expected_days": 5}');
select t.ltr_as('4');
select t.ok((select (o ->> 'attest_enabled')::boolean and o ->> 'attest_instructions' = 'رسوم التصديق على الموظف' and (o ->> 'attest_expected_days')::int = 5
               from (select my_letter_options() as o) x), 'the form shows the attested option and its instructions');
select t.fails($$select my_request_create('letter', 'salary', '{"attestation": "notary"}')$$, 'normal or chamber');
select my_request_create('letter', 'salary', '{"lang": "ar", "include_salary": false, "attestation": "chamber"}') as rq4 \gset
select t.ltr_as('2');
select t.ok(decide_approval((select request_id from my_approvals() where doc_id = :'rq4'), true) = 'approved', 'HR approves the attested letter');
select id as l4 from ess_letters where request_id = :'rq4' \gset
select t.ok((select attestation = 'chamber' and attest_status = 'awaiting' and attest_expected_on = local_today() + 5 and signature_id = :'sig2'
               from ess_letters where id = :'l4'), 'issued → «صدر — بانتظار التصديق», expected date from the settings');
select t.ok((select count(*) = 1 from ess_letter_attest_events where letter_id = :'l4' and status = 'awaiting'), 'history starts');
select t.ok(exists (select 1 from attention_items() where kind = 'ess_letters_attest_waiting'), 'attention: an attested letter not yet sent');

select t.ltr_as('4');
select t.fails(format('select set_letter_attestation(%L, %L)', :'l4', 'sent'), 'permission denied: hr.manage');
select t.ltr_as('3');
select t.fails(format('select set_letter_attestation(%L, %L)', :'l4', 'sent'), 'letter not found');
select t.ltr_as('2');
select t.fails(format('select set_letter_attestation(%L, %L)', :'l4', 'attested'), 'upload the attested copy');
select t.fails(format('select set_letter_attestation(%L, %L)', :'l4', 'done'), 'awaiting, sent or attested');
select t.fails(format('select set_letter_attestation(%L, %L, null, %L)', :'l4', 'sent', jsonb_build_object('data', :'pdf')), 'uploaded with');
select set_letter_attestation(:'l4', 'sent', 'أُرسل عبر الخدمة الإلكترونية');
select t.ok((select attest_status = 'sent' and attest_note = 'أُرسل عبر الخدمة الإلكترونية' from ess_letters where id = :'l4'), 'HR marks it sent');
select t.fails(format('select set_letter_attestation(%L, %L)', :'l4', 'sent'), 'already at this attestation step');
select t.fails(format('select set_letter_attestation(%L, %L)', :'l4', 'awaiting'), 'already at this attestation step');
select t.ok(not exists (select 1 from attention_items() where kind = 'ess_letters_attest_late'), 'sent today: not late yet');
reset role;
update ess_letters set attest_status_at = now() - interval '10 days' where id = :'l4';
select t.ok(exists (select 1 from notification_outbox where org_id = :'org' and kind = 'ess_letter_attest' and to_address = 'ltr-e1@ltr.test'
                       and data ->> 'status' = 'sent'), 'the employee is e-mailed the step');
set role authenticated;
select t.ltr_as('2');
select t.ok(exists (select 1 from attention_items() where kind = 'ess_letters_attest_late' and link like '%attest=sent%'), 'attention: sent more than 7 days ago');
select t.fails(format('select set_letter_attestation(%L, %L, null, %L)', :'l4', 'attested',
                      jsonb_build_object('name', 'x.pdf', 'data', 'data:application/pdf;base64,AAAAAAAAAAAA')), 'PDF, PNG or JPEG');
select t.fails(format('select set_letter_attestation(%L, %L, null, %L)', :'l4', 'attested',
                      jsonb_build_object('name', 'x.doc', 'data', 'data:application/msword;base64,AAAA')), 'PDF, PNG or JPEG');
select set_letter_attestation(:'l4', 'attested', 'تم التصديق', jsonb_build_object('name', 'attested-letter.pdf', 'data', :'pdf'));
select t.ok((select attest_status = 'attested' from ess_letters where id = :'l4')
        and (select count(*) = 3 from ess_letter_attest_events where letter_id = :'l4'), 'attested with the copy; three history rows');
select t.fails('select count(*) from ess_letter_files', 'permission denied');
select t.ok((letter_attested_file(:'l4') ->> 'file_name') = 'attested-letter.pdf', 'HR fetches the attested copy');
select set_letter_attestation(:'l4', 'attested', 'نسخة أوضح', jsonb_build_object('name', 'attested-v2.pdf', 'data', :'pdf'));
select t.fails(format('select set_letter_attestation(%L, %L)', :'l4', 'attested'), 'already at this attestation step');
select t.ok(not exists (select 1 from attention_items() where kind like 'ess_letters_attest%'), 'attested: off the attention list');
select t.ltr_as('1');
select t.ok((select count(*) = 3 from audit_log where action = 'ess.letter.attest' and entity_id = :'l4')
        and not exists (select 1 from audit_log where action = 'ess.letter.attest' and details::text like '%base64%'),
            'each step audited, without the file bytes');

-- the employee: status, history, download; only their own
select t.ltr_as('4');
select t.ok((select attestation = 'chamber' and attest_status = 'attested' and has_attested_file from my_letters() where id = :'l4'),
            'my letters: attested, the copy is ready');
select t.ok((select d -> 'attest_file' ->> 'file_name' = 'attested-v2.pdf' and jsonb_array_length(d -> 'attest_history') = 4
               from (select letter_document(:'l4') as d) x), 'the letter shows the history and the copy name');
select t.ok((letter_attested_file(:'l4') ->> 'data') = :'pdf', 'the employee downloads the attested copy');
select t.ok((select count(*) = 3 from my_letters()), 'my letters: my three only');
select t.ok((select count(*) = 0 from ess_letter_attest_events) and (select count(*) = 0 from ess_letters), 'no direct table reads for the employee');
select t.fails('select count(*) from ess_letter_files', 'permission denied');
select t.ltr_as('5');
select t.fails(format('select letter_attested_file(%L)', :'l4'), 'letter not found');
select t.fails(format('select letter_document(%L)', :'l4'), 'letter not found');
select t.ok((select count(*) = 1 from my_letters()), 'the other employee sees only their letter');
select t.ltr_as('3');
select t.fails(format('select letter_attested_file(%L)', :'l4'), 'letter not found');
select t.ok((select count(*) = 0 from ess_letter_attest_events), 'branch HR: no history of another branch');

-- HR starts tracking a letter issued as normal; type and revoked rules; the option switched off
select t.ltr_as('2');
select set_letter_attestation(:'l1', 'awaiting');
select t.ok((select attestation = 'chamber' and attest_status = 'awaiting' from ess_letters where id = :'l1'), 'a normal letter can be sent for attestation later');
select t.fails(format('select set_letter_attestation(%L, %L)', :'l3', 'sent'), 'start the attestation first');
select revoke_letter(:'l3', 'تجربة');
select t.fails(format('select set_letter_attestation(%L, %L)', :'l3', 'awaiting'), 'revoked');
select save_ess_settings('{"attest_enabled": false}');
select t.ltr_as('4');
select t.ok(not (my_letter_options() ->> 'attest_enabled')::boolean, 'the option is off');
select t.fails($$select my_request_create('letter', 'employment', '{"attestation": "chamber"}')$$, 'not offered');
select t.ltr_as('2');
select save_ess_settings('{"attest_enabled": true}');

-- ── 5. public verification: never the images ────────────────────────────
reset role;
grant usage on schema t to anon;
set role anon;
select set_config('request.jwt.claim.role', 'anon', false); select t.act(null, null);
select t.ok((select (v ->> 'found')::boolean and v ->> 'employee_name_ar' = 'خالد التجريبي' and not (v ? 'signature_image') and not (v ? 'stamp_image')
                    and v::text not like '%data:%' and v::text not like '%signature%' and v::text not like '%stamp%'
               from (select verify_letter(:'tok1') as v) x), 'verification: no signature or stamp');
select t.fails('select count(*) from ess_letter_seals', 'permission denied');
select t.fails(format('select letter_attested_file(%L)', :'l4'), 'permission denied');
reset role; set role authenticated; select set_config('request.jwt.claim.role', 'authenticated', false);

-- ── 6. tenants ──────────────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000051a6', null);
insert into t.v select 'ltr_org2', create_organization('شركة خطابات أخرى', 'Other Letters Co', '309990000188303');
select t.act('00000000-0000-0000-0000-0000000051a6', (select id from t.v where k = 'ltr_org2'));
select t.ok((select count(*) = 0 from ess_letter_seals), 'another company reads none of the images');
select t.fails(format('select letter_document(%L)', :'l1'), 'letter not found');
select t.fails(format('select letter_attested_file(%L)', :'l4'), 'letter not found');
select t.fails(format('select set_letter_attestation(%L, %L)', :'l1', 'sent'), 'letter not found');
select t.fails($$select ess_seal_remove('signature')$$, 'no current signature');
select ess_seal_upload('signature', :'png');
select t.ltr_as('2');
select t.ok((select count(*) = 1 from ess_letter_seals where kind = 'signature' and retired_at is null and id = :'sig2'),
            'the first company still sees only its own signature');
reset role;

\echo '  ✓ letters: signature / stamp (PNG/JPEG checked, RLS, branch override and scope, audited), snapshot (replace, remove, switch off), normal vs chamber attested (statuses, copy, permissions, e-mail, attention), own letters only, tenants, verification without images'
