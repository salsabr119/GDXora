-- 0056 — finance fixes from the QA retest of 2026-12-26
--
-- 1. Three-way match, live on the bill screen: bill_match_check() also returns the order lines the
--    bill's lines come from (ordered / received / billed before / order price), so the screen can
--    recompute the match on every keystroke with the same rule as _bill_po_variances (0044) — without
--    needing purchasing.view to read purchase_order_lines. The server stays authoritative: post_bill
--    still runs _bill_po_match unchanged.
--    Redefined: bill_match_check(uuid) — source 0044_purchasing.sql (its only definition), + 'po_lines'.
--
-- 2. Cash or bank: accounts.cash_kind ('cash' | 'bank') on cash/bank accounts (is_cash), so a voucher
--    picks the account from the payment method (bank transfer / cheque / card / SADAD → bank, cash →
--    cash) and warns on a mismatch. Filled from system_key ('cash' / 'bank') or the account name when
--    not given; editable in the chart of accounts.
--
-- Nothing here touches default_role_permissions, attention_items or the approval engine.

-- ── 1. bill_match_check + the order lines ───────────────────────────────
-- 0044 bill_match_check — + 'po_lines': one per order line the bill's lines reference
create or replace function bill_match_check(p_bill uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare b bills%rowtype; ov bill_match_overrides%rowtype;
begin
  if not (has_perm('finance.view') or has_perm('purchasing.view')) then raise exception 'permission denied: finance.view' using errcode = '42501'; end if;
  select * into b from bills where id = p_bill and org_id = current_org_id();
  if not found or not branch_allowed(b.branch_id) then raise exception 'bill not found'; end if;
  select * into ov from bill_match_overrides where bill_id = p_bill;
  return jsonb_build_object(
    'linked', (select count(*) from bill_lines where bill_id = p_bill and po_line_id is not null),
    'orders', coalesce((select jsonb_agg(distinct jsonb_build_object('id', o.id, 'number', o.number))
                          from bill_lines l join purchase_order_lines ol on ol.id = l.po_line_id join purchase_orders o on o.id = ol.order_id
                         where l.bill_id = p_bill), '[]'::jsonb),
    'price_tolerance_pct', _purchase_tolerance(b.org_id, 'price'),
    'variances', case when b.status = 'draft' then coalesce((
       select jsonb_agg(to_jsonb(v) || jsonb_build_object('approved',
                _bill_variance_covered(ov.variances, v.po_line_id, v.kind, v.bill_qty + v.billed_before - v.received_qty, v.bill_price)))
         from _bill_po_variances(p_bill) v), '[]'::jsonb) else '[]'::jsonb end,
    'override', case when ov.bill_id is not null then jsonb_build_object('reason', ov.reason, 'approved_name', ov.approved_name,
                                                                         'approved_at', ov.approved_at, 'variances', ov.variances) end,
    'po_lines', coalesce((
       select jsonb_agg(jsonb_build_object('po_line_id', ol.id, 'order_id', o.id, 'order_number', o.number, 'line_no', ol.line_no,
                                           'description', ol.description, 'ordered_qty', ol.quantity, 'received_qty', ol.received_qty,
                                           'billed_qty', ol.billed_qty, 'unit_price', ol.unit_price) order by o.number, ol.line_no)
         from purchase_order_lines ol join purchase_orders o on o.id = ol.order_id
        where ol.org_id = b.org_id
          and ol.id in (select l.po_line_id from bill_lines l where l.bill_id = p_bill and l.po_line_id is not null)), '[]'::jsonb));
end $$;

-- ── 2. cash or bank ─────────────────────────────────────────────────────
alter table accounts add column cash_kind text
  constraint accounts_cash_kind check (cash_kind in ('cash', 'bank'));

-- the kind of a cash/bank account when none is given: the seeded keys, then the name
create or replace function _account_cash_kind(p_system_key text, p_name_ar text, p_name_en text)
returns text language sql immutable as $$
  select case
    when p_system_key = 'cash' then 'cash'
    when p_system_key = 'bank' then 'bank'
    when coalesce(p_name_ar, '') ~ '(بنك|البنك|مصرف|المصرف|حساب جار)' or coalesce(p_name_en, '') ~* '(bank|current account)' then 'bank'
    when coalesce(p_name_ar, '') ~ '(صندوق|نقد|نقدية|عهد|خزين|خزنة)' or coalesce(p_name_en, '') ~* '(cash|petty|till|safe)' then 'cash'
  end
$$;

create or replace function accounts_cash_kind_fill()
returns trigger language plpgsql as $$
begin
  if not new.is_cash then new.cash_kind := null;
  elsif new.cash_kind is null then new.cash_kind := _account_cash_kind(new.system_key, new.name_ar, new.name_en);
  end if;
  return new;
end $$;
create trigger accounts_cash_kind before insert or update of is_cash, cash_kind, system_key, name_ar, name_en on accounts
  for each row execute function accounts_cash_kind_fill();

update accounts set cash_kind = _account_cash_kind(system_key, name_ar, name_en) where is_cash and cash_kind is null;

revoke execute on function accounts_cash_kind_fill() from public, anon, authenticated;
