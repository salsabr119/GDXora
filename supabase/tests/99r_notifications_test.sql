-- Outbound notifications: reminder schedule (as-of dates), catch-up, idempotency, opt-out, no e-mail,
-- digest per company (service view, context restored), expiry thresholds, approval e-mails,
-- manual reminder, test message, sender claim / retry / skip, outbox permission and tenant isolation
\set QUIET on
set client_min_messages = warning;
insert into auth.users (id, email, raw_user_meta_data, invited_at) values
  ('00000000-0000-0000-0000-0000000005e1', 'notif-owner@n.test',   '{"full_name":"Owner"}', now()),
  ('00000000-0000-0000-0000-0000000005e2', 'notif-finance@n.test', '{"full_name":"Finance"}', null),
  ('00000000-0000-0000-0000-0000000005e3', 'notif-hr@n.test',      '{"full_name":"HR"}', null),
  ('00000000-0000-0000-0000-0000000005e4', 'notif-pm@n.test',      '{"full_name":"PM"}', null),
  ('00000000-0000-0000-0000-0000000005e5', 'notif-owner2@n.test',  '{"full_name":"Owner 2"}', now());

-- run the job as the cron does (service role); returns the counts
create or replace function t.gen(p_as_of date, p_org text default null) returns jsonb language plpgsql as $$
begin
  return generate_notifications(p_as_of, true, (select id from t.v where k = p_org));
end $$;
-- the same, plus the request context as it is right after the job (same transaction)
create or replace function t.gen_ctx(p_as_of date) returns jsonb language plpgsql as $$
begin
  return t.gen(p_as_of) || jsonb_build_object('h', current_setting('request.headers', true), 'r', current_setting('request.jwt.claim.role', true));
end $$;
create or replace function t.n(p_kind text, p_related uuid default null) returns int language sql as $$
  select count(*)::int from notification_outbox where kind = p_kind and (p_related is null or related_id = p_related)
$$;
create or replace function t.inv(p_cust uuid, p_issue date, p_due date, p_price numeric, p_tag text) returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into invoices (invoice_kind, customer_id, issue_date, due_date) values ('simplified', p_cust, p_issue, p_due) returning id into v;
  insert into invoice_lines (invoice_id, description, quantity, unit_price, tax_code_id)
  values (v, 'خدمات ' || p_tag, 1, p_price, (select id from tax_codes where code = 'VAT15'));
  perform issue_invoice(v);
  perform zatca_attach(v, 'HASH-' || p_tag, 'QR-' || p_tag, '<Invoice/>');
  return v;
end $$;
grant execute on function t.inv(uuid, date, date, numeric, text) to authenticated;
grant execute on all functions in schema t to authenticated, service_role;

set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.aal', 'aal1', false);

-- ── two companies ───────────────────────────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000005e1', null);
insert into t.v select 'ntf_orgN', create_organization('شركة إشعار التجريبية', 'Notify Demo Co', '310000000000003');
select t.act('00000000-0000-0000-0000-0000000005e1', (select id from t.v where k = 'ntf_orgN'));
update organizations set bank_name = 'بنك تجريبي', iban = 'SA0000000000000000000001', email = 'billing@notify.test' where id = current_org_id();
select add_member('notif-finance@n.test', 'finance_manager', 'المدير المالي');
select add_member('notif-hr@n.test', 'hr', 'الموارد البشرية');
select add_member('notif-pm@n.test', 'project_manager', 'مدير المشروع');

select t.act('00000000-0000-0000-0000-0000000005e5', null);
insert into t.v select 'ntf_orgN2', create_organization('شركة إشعار الثانية', 'Notify Two Co');

-- ── customers and invoices (company N) ──────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000005e1', (select id from t.v where k = 'ntf_orgN'));
insert into customers (name_ar, email) values ('عميل <b>مهم</b>', 'Payer@Customer.test') returning id as c_ok \gset
insert into customers (name_ar) values ('عميل بلا بريد') returning id as c_none \gset
insert into customers (name_ar, email, no_reminders) values ('عميل أوقف التذكيرات', 'stop@customer.test', true) returning id as c_stop \gset


insert into t.v (k, id) select 'ntf_iA', t.inv(:'c_ok',   local_today() - 5, local_today() + 10, 1000, 'NA');   -- reminded
insert into t.v (k, id) select 'ntf_iB', t.inv(:'c_none', local_today() - 5, local_today() + 10, 1000, 'NB');   -- no e-mail
insert into t.v (k, id) select 'ntf_iC', t.inv(:'c_stop', local_today() - 5, local_today() + 10, 1000, 'NC');   -- opted out
insert into t.v (k, id) select 'ntf_iD', t.inv(:'c_ok',   local_today() - 5, local_today() + 10, 1000, 'ND');   -- paid
insert into payments (direction, purpose, account_id, amount, invoice_id)
values ('receipt', 'invoice', (select id from accounts where system_key = 'bank'), 1150, (select id from t.v where k = 'ntf_iD')) returning id as pd \gset
select post_payment(:'pd');

-- ── settings: permission and validation ─────────────────────────────────
select t.act('00000000-0000-0000-0000-0000000005e2', (select id from t.v where k = 'ntf_orgN'));
select t.fails($$select save_notification_settings('{"enabled": true}')$$, 'permission denied: settings.manage');
select t.fails($$insert into notification_settings (org_id, enabled) values (current_org_id(), true)$$, 'permission denied');
select t.act('00000000-0000-0000-0000-0000000005e1', (select id from t.v where k = 'ntf_orgN'));
select t.fails($$select save_notification_settings('{"enabled": true, "digest_recipients": ["not-an-address"]}')$$, 'invalid e-mail address');
select t.fails($$select save_notification_settings('{"enabled": true, "reply_to": "a@b.test\r\nBcc: x@y.test"}')$$, 'invalid e-mail address');
select t.fails($$select save_notification_settings('{"enabled": true, "ar_days_after": [0]}')$$, 'between 1 and 365');
select t.fails($$select save_notification_settings('{"enabled": true, "sender_name": "x\r\nBcc: y"}')$$, 'invalid sender name');
reset role;
set role service_role;
select set_config('request.jwt.claim.role', 'service_role', false);
select t.ok(t.gen(local_today()) ->> 'ar_reminder' = '0' and t.n('ar_reminder') = 0, 'no settings row → nothing is generated');
reset role;
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select save_notification_settings('{"enabled": true, "ar_enabled": true, "digest_enabled": false, "expiry_enabled": false,
                                    "bcc_address": "copy@notify.test", "sender_name": "قسم التحصيل"}');
select t.ok((select enabled and ar_days_before = '{3}' and ar_days_after = '{1,7,15,30}' and expiry_days = '{30,14,7,0}' and language = 'both'
               from notification_settings), 'defaults: 3 days before, 1/7/15/30 after; expiry 30/14/7/0; both languages');
reset role;

-- ── (a) the schedule, day by day: exactly the expected reminders on the right days ──
set role service_role;
select set_config('request.jwt.claim.role', 'service_role', false), set_config('request.jwt.claim.sub', '', false),
       set_config('request.headers', '{}', false);
select t.ok(current_org_id() is null, 'the cron has no company context of its own');
do $$ declare d date; begin
  for d in select generate_series(local_today(), local_today() + 45, interval '1 day')::date loop
    perform t.gen(d, 'ntf_orgN');
  end loop;
end $$;
select t.ok((select array_agg((data ->> 'stage')::int order by (data ->> 'stage')::int) = '{-3,1,7,15,30}'
               from notification_outbox where related_id = (select id from t.v where k = 'ntf_iA')),
            'invoice due in 10 days: reminders 3 days before and 1, 7, 15, 30 days after');
select t.ok((select bool_and((data ->> 'as_of')::date = local_today() + 10 + (data ->> 'stage')::int
                             and (data ->> 'days_overdue')::int = (data ->> 'stage')::int)
               from notification_outbox where related_id = (select id from t.v where k = 'ntf_iA')),
            'each reminder was generated on its own day (as-of = due date + stage)');
select t.ok((select bool_and(to_address = 'payer@customer.test' and to_name = 'عميل <b>مهم</b>' and status = 'queued' and bcc = 'copy@notify.test'
                             and sender_name = 'قسم التحصيل' and reply_to = 'billing@notify.test' and data -> 'org' ->> 'iban' = 'SA0000000000000000000001'
                             and (data -> 'invoice' ->> 'balance')::numeric = 1150 and data ->> 'lang' = 'both' and dedupe_key like 'ar:%')
               from notification_outbox where related_id = (select id from t.v where k = 'ntf_iA')),
            'reminder: customer address (lower-cased), BCC, sender, reply-to, IBAN, balance');
select t.ok(t.n('ar_reminder', (select id from t.v where k = 'ntf_iB')) = 0, 'customer without e-mail → no reminder');
select t.ok(t.n('ar_reminder', (select id from t.v where k = 'ntf_iC')) = 0, 'customer who opted out → no reminder');
select t.ok(t.n('ar_reminder', (select id from t.v where k = 'ntf_iD')) = 0, 'paid invoice → no reminder');
-- idempotent: the same days again (hourly runs, re-runs) add nothing
do $$ declare d date; begin
  for d in select generate_series(local_today(), local_today() + 45, interval '1 day')::date loop
    perform t.gen(d, 'ntf_orgN');
  end loop;
end $$;
select t.ok(t.n('ar_reminder') = 5, 'running every day again adds nothing (dedupe key)');
reset role;

-- ── catch-up: a missed run is sent up to two days late, then dropped ────
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select t.act('00000000-0000-0000-0000-0000000005e1', (select id from t.v where k = 'ntf_orgN'));
insert into t.v (k, id) select 'ntf_iE', t.inv(:'c_ok', local_today() - 5, local_today() + 10, 500, 'NE');
reset role;
set role service_role;
select set_config('request.jwt.claim.role', 'service_role', false);
select t.gen(local_today() + 19, 'ntf_orgN');      -- iE: 9 days after due, the 7-day reminder was missed
select t.ok((select array_agg((data ->> 'stage')::int) = '{7}' from notification_outbox where related_id = (select id from t.v where k = 'ntf_iE')),
            'missed by two days → the 7-day reminder is still sent');
select t.gen(local_today() + 20, 'ntf_orgN');
select t.ok(t.n('ar_reminder', (select id from t.v where k = 'ntf_iE')) = 1, 'next day: nothing more');
reset role;
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select t.act('00000000-0000-0000-0000-0000000005e1', (select id from t.v where k = 'ntf_orgN'));
insert into t.v (k, id) select 'ntf_iF', t.inv(:'c_ok', local_today() - 5, local_today() + 10, 500, 'NF');
reset role;
set role service_role;
select set_config('request.jwt.claim.role', 'service_role', false);
select t.gen(local_today() + 22, 'ntf_orgN');      -- iF: first run 12 days after due — too late for the 7-day stage
select t.ok(t.n('ar_reminder', (select id from t.v where k = 'ntf_iF')) = 0, 'missed by more than two days → dropped');
select t.gen(local_today() + 9, 'ntf_orgN');       -- back in time for iF: only the latest stage of the window
select t.ok((select array_agg((data ->> 'stage')::int) = '{-3}' from notification_outbox where related_id = (select id from t.v where k = 'ntf_iF')),
            'one run never sends two stages of the same invoice');
reset role;

-- ── (b) daily digest per company, in the service view ───────────────────
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select t.act('00000000-0000-0000-0000-0000000005e1', (select id from t.v where k = 'ntf_orgN'));
insert into t.v (k, id) select 'ntf_iG', t.inv(:'c_none', local_today() - 40, local_today() - 10, 2000, 'NG');   -- really overdue today
select save_notification_settings('{"enabled": true, "digest_enabled": true, "expiry_enabled": false,
                                    "digest_recipients": ["Boss@notify.test", "cfo@notify.test", "boss@notify.test"]}');
select t.ok((select digest_recipients = '{boss@notify.test,cfo@notify.test}' from notification_settings), 'recipients lower-cased, duplicates dropped');
select t.act('00000000-0000-0000-0000-0000000005e5', (select id from t.v where k = 'ntf_orgN2'));
select (save_employees('[{"first_name_ar": "سعيد", "last_name_ar": "الموظف", "first_name_en": "Saeed", "last_name_en": "Employee", "nationality": "IN", "hire_date": "2022-01-01", "basic_salary": 4000}]'))[1] as e2 \gset
update employees set passport_expiry = local_today() + 10 where id = :'e2';
select save_notification_settings('{"enabled": true, "ar_enabled": false, "digest_enabled": true, "expiry_enabled": false,
                                    "digest_recipients": ["gm@two.test"], "language": "ar"}');
reset role;
set role service_role;
select set_config('request.jwt.claim.role', 'service_role', false);
select set_config('request.headers', '{"x-org-id": "11111111-1111-1111-1111-111111111111"}', false);
select t.gen_ctx(local_today()) as gc \gset
select t.ok((:'gc'::jsonb ->> 'h') = '{"x-org-id": "11111111-1111-1111-1111-111111111111"}'
            and (:'gc'::jsonb ->> 'r') = 'service_role', 'the request context is restored after the digest');
select (:'gc'::jsonb ->> 'digest')::int as dg \gset
select set_config('request.headers', '{}', false);
select t.ok(:dg = 3 and t.n('digest') = 3, 'three digests: two for company N, one for company N2');
select t.ok((select bool_and(x ->> 'kind' <> 'documents_expiring') and bool_or(x ->> 'kind' = 'ar_overdue')
               from notification_outbox o, jsonb_array_elements(o.data -> 'items') x
              where o.kind = 'digest' and o.org_id = (select id from t.v where k = 'ntf_orgN')),
            'company N digest: its overdue invoice, not the other company''s documents');
select t.ok((select bool_and(x ->> 'kind' <> 'ar_overdue') and bool_or(x ->> 'kind' = 'documents_expiring')
               from notification_outbox o, jsonb_array_elements(o.data -> 'items') x
              where o.kind = 'digest' and o.org_id = (select id from t.v where k = 'ntf_orgN2')),
            'company N2 digest: its expiring passport only');
select t.ok((select count(*) = 1 and bool_and(to_address = 'gm@two.test' and data ->> 'lang' = 'ar')
               from notification_outbox where kind = 'digest' and org_id = (select id from t.v where k = 'ntf_orgN2')), 'digest language follows the settings');
select t.gen(local_today());
select t.ok(t.n('digest') = 3, 'digest: once a day per recipient');
reset role;

-- ── (c) expiry alerts at 30 / 14 / 7 / 0 days ───────────────────────────
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select t.act('00000000-0000-0000-0000-0000000005e5', (select id from t.v where k = 'ntf_orgN2'));
select (save_employees('[{"first_name_ar": "خالد", "last_name_ar": "العامل", "nationality": "EG", "hire_date": "2021-01-01", "basic_salary": 3000}]'))[1] as e1 \gset
update employees set id_expiry = local_today() + 40 where id = :'e1';
insert into t.v (k, id) values ('ntf_e1', :'e1'), ('ntf_e2', :'e2');
insert into temp_workers (worker_name, iqama_no, profession, provider_name, permit_no, start_date, end_date)
values ('عامل أجير', '2123456789', 'نجار', 'مؤسسة الإعارة', 'AJ-N-1', local_today() - 100, local_today() + 20) returning id as w1 \gset
insert into t.v (k, id) values ('ntf_w1', :'w1');
select save_notification_settings('{"enabled": true, "ar_enabled": false, "digest_enabled": false, "expiry_enabled": true,
                                    "hr_recipients": ["hr1@two.test", "hr2@two.test"]}');
reset role;
set role service_role;
select set_config('request.jwt.claim.role', 'service_role', false);
do $$ declare d date; begin
  for d in select generate_series(local_today(), local_today() + 42, interval '1 day')::date loop
    perform t.gen(d, 'ntf_orgN2');
  end loop;
end $$;
select t.ok((select array_agg(distinct (data ->> 'threshold')::int order by (data ->> 'threshold')::int) = '{0,7,14,30}'
                    and count(*) = 8 and bool_and((data ->> 'as_of')::date = local_today() + 40 - (data ->> 'threshold')::int)
                    and bool_and(data ->> 'doc' = 'id')
               from notification_outbox where kind = 'doc_expiry' and related_id = (select id from t.v where k = 'ntf_e1')),
            'iqama expiring in 40 days: alerts at 30, 14, 7 and 0 days, to both HR recipients, each on its day');
select t.ok((select array_agg(distinct (data ->> 'threshold')::int order by (data ->> 'threshold')::int) = '{0,7}' and count(*) = 4
               from notification_outbox where kind = 'doc_expiry' and related_id = (select id from t.v where k = 'ntf_e2')),
            'passport expiring in 10 days: the 7-day and 0-day alerts');
select t.ok((select array_agg(distinct (data ->> 'threshold')::int order by (data ->> 'threshold')::int) = '{0,7,14}' and count(*) = 6
                    and bool_and(data ->> 'doc' = 'ajeer' and related_type = 'temp_worker')
               from notification_outbox where kind = 'doc_expiry' and related_id = (select id from t.v where k = 'ntf_w1')),
            'Ajeer contract ending in 20 days: 14, 7 and 0 days');
select t.ok(not exists (select 1 from notification_outbox where kind = 'doc_expiry' and org_id = (select id from t.v where k = 'ntf_orgN')),
            'company N (expiry off) gets no expiry alerts');
reset role;

-- ── (d) approval requests ───────────────────────────────────────────────
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select t.act('00000000-0000-0000-0000-0000000005e1', (select id from t.v where k = 'ntf_orgN'));
select set_approval_workflow('progress_billing', true);
insert into customers (name_ar) values ('عميل المشروع') returning id as pcust \gset
insert into projects (name_ar, customer_id) values ('مشروع الإشعارات', :'pcust') returning id as prj \gset
insert into project_boq_items (project_id, item_no, description, unit, quantity, unit_price) values (:'prj', '1', 'أعمال خرسانة', 'م3', 100, 500);
select t.act('00000000-0000-0000-0000-0000000005e4', (select id from t.v where k = 'ntf_orgN'));
select prepare_progress_billing(:'prj') as pb \gset
update progress_billing_lines set cumulative_qty = 10 where billing_id = :'pb';
select submit_for_approval('progress_billing', :'pb', 'مستخلص الشهر') as rq \gset
reset role;
select t.ok((select count(*) = 1 and bool_and(to_address = 'notif-finance@n.test' and to_name = 'المدير المالي'
                                              and data ->> 'doc_label' like 'مستخلص رقم%' and (data ->> 'amount')::numeric = 5000
                                              and data ->> 'link' = '/approvals' and data ->> 'submitted_name' = 'مدير المشروع')
               from notification_outbox where kind = 'approval_request'),
            'submitting a billing e-mails the finance approver at once (not the submitter, not the owner)');
set role service_role;
select set_config('request.jwt.claim.role', 'service_role', false);
select t.gen(local_today() + 1, 'ntf_orgN');
select t.ok(t.n('approval_request') = 1, 'the job does not repeat it');
reset role;
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select t.act('00000000-0000-0000-0000-0000000005e2', (select id from t.v where k = 'ntf_orgN'));
select decide_approval(:'rq', true);
reset role;
select t.ok((select count(*) = 1 from notification_outbox where kind = 'approval_request'), 'nothing more once decided');
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
reset role;

-- ── manual reminder, test message ───────────────────────────────────────
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select t.act('00000000-0000-0000-0000-0000000005e2', (select id from t.v where k = 'ntf_orgN'));
select queue_invoice_reminder((select id from t.v where k = 'ntf_iA')) as man \gset
reset role;
select t.ok((select kind = 'ar_reminder' and (data ->> 'manual')::boolean and status = 'queued' and scheduled_for <= now()
               from notification_outbox where id = :man), '«إرسال تذكير الآن» queues a reminder at once (sales.manage)');
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select t.fails(format('select queue_invoice_reminder(%L)', (select id from t.v where k = 'ntf_iA')), 'already sent today');
select t.fails(format('select queue_invoice_reminder(%L)', (select id from t.v where k = 'ntf_iB')), 'no e-mail address');
select t.fails(format('select queue_invoice_reminder(%L)', (select id from t.v where k = 'ntf_iC')), 'opted out');
select t.fails(format('select queue_invoice_reminder(%L)', (select id from t.v where k = 'ntf_iD')), 'no open balance');
select t.fails($$select queue_test_notification()$$, 'permission denied: settings.manage');
select t.ok(not exists (select 1 from notification_outbox), 'finance (no settings.manage) cannot read the outbox');
select t.act('00000000-0000-0000-0000-0000000005e3', (select id from t.v where k = 'ntf_orgN'));
select t.fails(format('select queue_invoice_reminder(%L)', (select id from t.v where k = 'ntf_iA')), 'permission denied: sales.manage');
select t.act('00000000-0000-0000-0000-0000000005e1', (select id from t.v where k = 'ntf_orgN'));
select queue_test_notification() as tst \gset
select t.ok((select kind = 'test' and to_address = 'notif-owner@n.test' from notification_outbox where id = :tst), 'test message goes to the signed-in user');

-- ── outbox permission and tenant isolation ──────────────────────────────
select t.ok((select count(*) > 0 and bool_and(org_id = (select id from t.v where k = 'ntf_orgN')) from notification_outbox), 'owner sees only company N messages');
select t.fails($$insert into notification_outbox (org_id, kind, to_address, dedupe_key) values (current_org_id(), 'test', 'x@y.test', 'x')$$, 'permission denied');
select t.fails(format('update notification_outbox set status = %L where id = %s', 'sent', :tst), 'permission denied');
select t.fails($$select generate_notifications()$$, 'permission denied');
select t.fails($$select * from claim_notifications(10)$$, 'permission denied');
select t.fails(format('select mark_notification(%s, %L)', :tst, 'sent'), 'permission denied');
select t.act('00000000-0000-0000-0000-0000000005e5', (select id from t.v where k = 'ntf_orgN2'));
select t.ok(not exists (select 1 from notification_outbox where org_id = (select id from t.v where k = 'ntf_orgN')), 'company N2 owner cannot see company N messages');
select t.fails(format('select resend_notification(%s)', :tst), 'only a failed or skipped message');
select t.act('00000000-0000-0000-0000-0000000005e5', (select id from t.v where k = 'ntf_orgN'));
select t.ok(not exists (select 1 from notification_outbox), 'forged company header → nothing');
reset role;

-- ── the sender: claim, skip paid, retry with backoff, give up after 5, resend ──
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select t.act('00000000-0000-0000-0000-0000000005e1', (select id from t.v where k = 'ntf_orgN'));
insert into payments (direction, purpose, account_id, amount, invoice_id)
values ('receipt', 'invoice', (select id from accounts where system_key = 'bank'), 575, (select id from t.v where k = 'ntf_iE')) returning id as pe \gset
select post_payment(:'pe');
reset role;
update notification_outbox set scheduled_for = now() - interval '1 minute' where status = 'queued';
set role service_role;
select set_config('request.jwt.claim.role', 'service_role', false);
create temp table claimed as select * from claim_notifications(200);
select t.ok((select count(*) > 0 and bool_and(attempts = 1) from claimed), 'claimed messages carry their attempt');
select t.ok(not exists (select 1 from claimed where related_id = (select id from t.v where k = 'ntf_iE'))
            and (select bool_and(status = 'skipped' and last_error like 'invoice settled%') from notification_outbox where related_id = (select id from t.v where k = 'ntf_iE')),
            'reminder of an invoice paid since it was queued → skipped, not sent');
select t.ok((select count(*) = 0 from claim_notifications(200)), 'claimed messages are leased (not claimed twice)');
select mark_notification(:man, 'sent', null, 'subject', 'text', '<p>html</p>', 'resend', 'msg-1');
select t.ok((select status = 'sent' and sent_at is not null and subject = 'subject' and provider_message_id = 'msg-1' from notification_outbox where id = :man), 'sent');
select mark_notification(:tst, 'retry', 'HTTP 503');
select t.ok((select status = 'queued' and scheduled_for > now() + interval '4 minutes' and last_error = 'HTTP 503' from notification_outbox where id = :tst),
            'transient error → back in the queue with a backoff');
reset role;
update notification_outbox set attempts = 5 where id = :tst;
set role service_role;
select set_config('request.jwt.claim.role', 'service_role', false);
select mark_notification(:tst, 'retry', 'HTTP 503');
select t.ok((select status = 'failed' from notification_outbox where id = :tst), 'after 5 attempts → failed');
select mark_notification(id, 'skipped', 'no provider configured') from claimed where kind = 'digest';
select t.ok((select bool_and(status = 'skipped' and last_error = 'no provider configured') from notification_outbox where kind = 'digest'), 'no provider → skipped');
reset role;
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select t.act('00000000-0000-0000-0000-0000000005e1', (select id from t.v where k = 'ntf_orgN'));
select resend_notification(:tst);
select t.ok((select status = 'queued' and attempts = 0 and last_error is null from notification_outbox where id = :tst), 'resend → queued again');
select t.fails(format('select resend_notification(%s)', :man), 'only a failed or skipped message');
reset role;
select set_config('request.jwt.claim.role', '', false);
\echo '  ✓ notifications: reminder schedule by day, catch-up, idempotent, opt-out / no e-mail, digest per company, expiry 30/14/7/0, approvals, sender states, permissions, isolation'
