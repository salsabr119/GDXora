-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0049 — Device attestation result on the bound punch device
-- ════════════════════════════════════════════════════════════════════════
-- The mobile app may send a platform attestation (Play Integrity on Android,
-- App Attest on iOS) when it binds its key (POST /api/v1/mobile/attendance/
-- device). The API verifies it according to ATTEST_MODE (off | log | enforce,
-- api/v1/_attest.js; default off = nothing is stored, behaviour unchanged) and
-- records the result here so the devices screen can show it:
--   attestation_status  missing | unverified | verified | failed  (NULL = not checked, mode off)
--   attestation         { mode, platform, reasons[], checked_at }
-- Written only by the API (service role): authenticated users already have no
-- insert / update / delete on attendance_devices (0046); they read it through
-- the existing attendance.devices policies. No function changes.
-- ════════════════════════════════════════════════════════════════════════

alter table attendance_devices
  add column attestation_status text check (attestation_status in ('missing', 'unverified', 'verified', 'failed')),
  add column attestation jsonb;

comment on column attendance_devices.attestation_status is 'platform attestation at binding (api/v1/_attest.js); NULL = not checked (ATTEST_MODE=off)';
comment on column attendance_devices.attestation is '{ mode, platform, reasons[], checked_at } of the attestation check';
