-- Which company does a record belong to? — for a direct link opened while another company is active.
-- Answers only when the caller is an active member of that (active) company, so a link to a record of a
-- company the caller does not belong to — or to no record at all — looks exactly the same: no row.
-- Only the record types that have their own page are accepted.

create or replace function record_org(p_table text, p_id uuid)
returns table (org_id uuid, name_ar text, name_en text)
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid;
begin
  if p_table is null or p_table not in (
       'invoices', 'quotations', 'projects', 'progress_billings', 'bills', 'payments',
       'payroll_runs', 'journal_entries', 'employees', 'customers', 'vendors') then
    raise exception 'unknown record type: %', p_table using errcode = '22023';
  end if;
  if auth.uid() is null or p_id is null then return; end if;
  execute format('select org_id from public.%I where id = $1', p_table) into v_org using p_id;
  return query
    select o.id, o.name_ar, o.name_en
      from organizations o join org_members m on m.org_id = o.id
     where o.id = v_org and o.status = 'active'
       and m.user_id = auth.uid() and m.active;
end $$;

revoke execute on function record_org(text, uuid) from public, anon;
grant execute on function record_org(text, uuid) to authenticated;
