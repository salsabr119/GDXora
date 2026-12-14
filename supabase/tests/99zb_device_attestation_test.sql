-- Device attestation columns (0049): written by the API (service role) only, readable by device managers,
-- status values constrained. Uses the company and the bound device created in 99y_attendance_test.sql.
\set QUIET on
set client_min_messages = warning;

reset role;
select id as org from t.v where k = 'att_org' \gset
-- the device bound (and approved) at the end of 99y
select id as dva from attendance_devices where org_id = :'org' and user_id = '00000000-0000-0000-0000-000000000ca4' and status = 'active' \gset
select t.att_svc(:'org');
set role service_role;
select t.ok((select attestation_status is null and attestation is null from attendance_devices where id = :'dva'),
            'ATTEST_MODE=off: nothing is recorded (columns stay NULL)');
-- the API (service role) stores the result
update attendance_devices set attestation_status = 'unverified',
       attestation = '{"mode": "log", "platform": "android", "reasons": ["Play Integrity not configured"]}' where id = :'dva';
select t.ok((select attestation_status = 'unverified' and attestation ->> 'mode' = 'log' from attendance_devices where id = :'dva'),
            'the attendance service records the attestation result');
select t.fails(format($$update attendance_devices set attestation_status = 'trusted' where id = %L$$, :'dva'), 'violates check constraint');
reset role;
select set_config('request.jwt.claim.role', 'authenticated', false);
set role authenticated;
select t.att_as('1');
select t.ok((select attestation_status = 'unverified' from attendance_devices where id = :'dva'), 'the device manager reads the result');
select t.fails(format($$update attendance_devices set attestation_status = 'verified' where id = %L$$, :'dva'), 'permission denied');
select t.att_as('4');
select t.ok(not exists (select 1 from attendance_devices where id = :'dva'), 'an employee without attendance.devices does not read device rows');
reset role;
\echo '  ✓ device attestation: service-role only, constrained, readable by device managers'
