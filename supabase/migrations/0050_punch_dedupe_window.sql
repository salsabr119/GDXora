-- ════════════════════════════════════════════════════════════════════════
-- GDXora · 0050 — Punch duplicate window ignores punches far in the future
-- ════════════════════════════════════════════════════════════════════════
-- attendance_punch (0046) refused a punch as a duplicate when ANY punch of the
-- employee was later than "now − punch_dedupe_minutes" — including one entered
-- by hand for later the same day (e.g. a 16:00 check-out), which blocked every
-- mobile punch until then. The window is now now ± punch_dedupe_minutes.
-- The function is copied from its latest definition (0046); only that check changed.
-- create or replace keeps the existing grants (service_role only).
-- ════════════════════════════════════════════════════════════════════════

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
  -- only punches close to now count as duplicates: a punch entered ahead of time (e.g. a manual 16:00
  -- check-out) must not block every punch before it
  if s.punch_dedupe_minutes > 0 and exists (select 1 from attendance_punches where employee_id = v_emp.id and review_status <> 'rejected'
                                                and punched_at between v_now - make_interval(mins => s.punch_dedupe_minutes)
                                                                   and v_now + make_interval(mins => s.punch_dedupe_minutes)) then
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
