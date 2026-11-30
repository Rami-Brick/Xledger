-- =============================================================================
-- C1 fix, Slice 5: History pagination — summary + paginated rows.
-- Applied to production swskmgqwdwikwkwqzgaz on 2026-07-02 and verified
-- (parity: 7 checks match incl. page-sum == summary-total; cap test: 1300 rows
-- returned full count 1300 / total 13000 vs old single-query cap 1000).
--
-- Both SECURITY INVOKER (RLS preserved). They share an identical filter set so
-- the header (summary) and the list (page) always agree.
--
-- Filters (all optional):
--   p_category / p_start / p_end / p_include_internal (false => main-view filter)
--   p_type   : 'expense' (amount<0) | 'revenue' (amount>0) | else all
--   p_search : case-insensitive match on description, category, OR the joined
--              entity name (employee/product/etc.) — matches the old client search.
-- =============================================================================

create or replace function public.transactions_summary(
  p_branch_id uuid,
  p_category text default null,
  p_start date default null,
  p_end date default null,
  p_include_internal boolean default false,
  p_type text default null,
  p_search text default null
)
returns table (total numeric, count bigint)
language sql stable security invoker set search_path = public as $$
  select coalesce(sum(t.amount), 0), count(*)
  from public.transactions t
  left join public.employees e             on e.id  = t.employee_id
  left join public.fixed_charges fc        on fc.id = t.fixed_charge_id
  left join public.products p              on p.id  = t.product_id
  left join public.subcategories s         on s.id  = t.subcategory_id
  left join public.subscriptions sub       on sub.id = t.subscription_id
  left join public.loan_contacts lc        on lc.id = t.loan_contact_id
  left join public.investment_recipients ir on ir.id = t.investment_recipient_id
  where t.branch_id = p_branch_id
    and (p_include_internal or coalesce(t.is_internal, false) = false)
    and (p_category is null or t.category = p_category)
    and (p_start is null or t.date >= p_start)
    and (p_end   is null or t.date <= p_end)
    and (
      p_type is null
      or (p_type = 'expense' and t.amount < 0)
      or (p_type = 'revenue' and t.amount > 0)
      or (p_type not in ('expense','revenue'))
    )
    and (
      p_search is null or p_search = ''
      or t.description ilike '%'||p_search||'%'
      or t.category    ilike '%'||p_search||'%'
      or e.name ilike '%'||p_search||'%' or fc.name ilike '%'||p_search||'%'
      or p.name ilike '%'||p_search||'%' or s.name  ilike '%'||p_search||'%'
      or sub.name ilike '%'||p_search||'%' or lc.name ilike '%'||p_search||'%'
      or ir.name ilike '%'||p_search||'%'
    );
$$;

comment on function public.transactions_summary(uuid,text,date,date,boolean,text,text) is
  'History header total+count honoring category/date/internal/type/search filters (search matches description, category, or joined entity name). SECURITY INVOKER.';

grant execute on function public.transactions_summary(uuid,text,date,date,boolean,text,text) to authenticated;

create or replace function public.transactions_page(
  p_branch_id uuid,
  p_category text default null,
  p_start date default null,
  p_end date default null,
  p_include_internal boolean default false,
  p_type text default null,
  p_search text default null,
  p_limit int default 50,
  p_offset int default 0
)
returns setof jsonb
language sql stable security invoker set search_path = public as $$
  select to_jsonb(t) || jsonb_build_object(
           'entity_name',
           coalesce(e.name, fc.name, p.name, s.name, sub.name, lc.name, ir.name)
         )
  from public.transactions t
  left join public.employees e             on e.id  = t.employee_id
  left join public.fixed_charges fc        on fc.id = t.fixed_charge_id
  left join public.products p              on p.id  = t.product_id
  left join public.subcategories s         on s.id  = t.subcategory_id
  left join public.subscriptions sub       on sub.id = t.subscription_id
  left join public.loan_contacts lc        on lc.id = t.loan_contact_id
  left join public.investment_recipients ir on ir.id = t.investment_recipient_id
  where t.branch_id = p_branch_id
    and (p_include_internal or coalesce(t.is_internal, false) = false)
    and (p_category is null or t.category = p_category)
    and (p_start is null or t.date >= p_start)
    and (p_end   is null or t.date <= p_end)
    and (
      p_type is null
      or (p_type = 'expense' and t.amount < 0)
      or (p_type = 'revenue' and t.amount > 0)
      or (p_type not in ('expense','revenue'))
    )
    and (
      p_search is null or p_search = ''
      or t.description ilike '%'||p_search||'%'
      or t.category    ilike '%'||p_search||'%'
      or e.name ilike '%'||p_search||'%' or fc.name ilike '%'||p_search||'%'
      or p.name ilike '%'||p_search||'%' or s.name  ilike '%'||p_search||'%'
      or sub.name ilike '%'||p_search||'%' or lc.name ilike '%'||p_search||'%'
      or ir.name ilike '%'||p_search||'%'
    )
  order by t.date desc, t.created_at desc
  limit greatest(p_limit, 0) offset greatest(p_offset, 0);
$$;

comment on function public.transactions_page(uuid,text,date,date,boolean,text,text,int,int) is
  'Paginated History rows (row JSON + resolved entity_name) with the same filters as transactions_summary. SECURITY INVOKER.';

grant execute on function public.transactions_page(uuid,text,date,date,boolean,text,text,int,int) to authenticated;
