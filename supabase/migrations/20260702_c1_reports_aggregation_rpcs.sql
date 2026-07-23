-- =============================================================================
-- C1 fix, Slice 2: Reports page aggregation RPCs
-- Applied to production swskmgqwdwikwkwqzgaz on 2026-07-02 and verified
-- (parity: all 5 checks diff=0 on live data; >1000-row cap test passed).
-- See docs/c1-fix-plan-1000-row-cap.md.
--
-- All SECURITY INVOKER (RLS/branch isolation preserved). Date ranges are passed
-- as plain `date` and compared to the plain `date` column (no UTC drift, H6).
-- Each mirrors the exact filters of the corresponding ReportsPage query.
-- =============================================================================

-- A6: per-category expenses in a date range. amount<0, excludes Prêts, main view.
create or replace function public.report_category_expense_totals(
  p_branch_id uuid, p_start date, p_end date)
returns table (category text, total numeric, count bigint)
language sql stable security invoker set search_path = public as $$
  select category, coalesce(sum(abs(amount)),0), count(*)
  from public.transactions
  where branch_id = p_branch_id and coalesce(is_internal,false)=false
    and amount < 0 and category <> 'Prêts'
    and date >= p_start and date <= p_end
  group by category order by 2 desc;
$$;

-- A7: per-employee salary totals in a date range. Salaires, employee_id not null.
create or replace function public.report_salary_totals(
  p_branch_id uuid, p_start date, p_end date)
returns table (name text, total_paid numeric, count bigint)
language sql stable security invoker set search_path = public as $$
  select coalesce(e.name, 'Inconnu'), coalesce(sum(abs(t.amount)),0), count(*)
  from public.transactions t
  left join public.employees e on e.id = t.employee_id
  where t.branch_id = p_branch_id and coalesce(t.is_internal,false)=false
    and t.category = 'Salaires' and t.employee_id is not null
    and t.date >= p_start and t.date <= p_end
  group by coalesce(e.name, 'Inconnu') order by 2 desc;
$$;

-- A8: per-product revenue in a date range. Fournisseurs, product_id not null.
create or replace function public.report_product_totals(
  p_branch_id uuid, p_start date, p_end date)
returns table (name text, total numeric, count bigint)
language sql stable security invoker set search_path = public as $$
  select coalesce(p.name, 'Inconnu'), coalesce(sum(abs(t.amount)),0), count(*)
  from public.transactions t
  left join public.products p on p.id = t.product_id
  where t.branch_id = p_branch_id and coalesce(t.is_internal,false)=false
    and t.category = 'Fournisseurs' and t.product_id is not null
    and t.date >= p_start and t.date <= p_end
  group by coalesce(p.name, 'Inconnu') order by 2 desc;
$$;

-- A9: daily revenue series. amount>0, excludes Prêts, main view, in range.
create or replace function public.report_daily_revenue(
  p_branch_id uuid, p_start date, p_end date)
returns table (date date, amount numeric)
language sql stable security invoker set search_path = public as $$
  select date, coalesce(sum(amount),0)
  from public.transactions
  where branch_id = p_branch_id and coalesce(is_internal,false)=false
    and amount > 0 and category <> 'Prêts'
    and date >= p_start and date <= p_end
  group by date order by date asc;
$$;

-- A10: subcategory breakdown, nested by category. Transport/Packaging,
-- subcategory_id not null, amount<0, in range. Returns flat rows; client nests.
create or replace function public.report_subcategory_breakdown(
  p_branch_id uuid, p_start date, p_end date)
returns table (category text, name text, total numeric, count bigint)
language sql stable security invoker set search_path = public as $$
  select t.category, coalesce(s.name, 'Inconnu'),
         coalesce(sum(abs(t.amount)),0), count(*)
  from public.transactions t
  left join public.subcategories s on s.id = t.subcategory_id
  where t.branch_id = p_branch_id and coalesce(t.is_internal,false)=false
    and t.category in ('Transport','Packaging')
    and t.subcategory_id is not null and t.amount < 0
    and t.date >= p_start and t.date <= p_end
  group by t.category, coalesce(s.name, 'Inconnu')
  order by t.category, 3 desc;
$$;

-- A11: pie breakdown for a single month range. amount<0, excludes Prêts, main view.
create or replace function public.report_category_pie(
  p_branch_id uuid, p_start date, p_end date)
returns table (category text, total numeric)
language sql stable security invoker set search_path = public as $$
  select category, coalesce(sum(abs(amount)),0)
  from public.transactions
  where branch_id = p_branch_id and coalesce(is_internal,false)=false
    and amount < 0 and category <> 'Prêts'
    and date >= p_start and date <= p_end
  group by category order by 2 desc;
$$;

grant execute on function public.report_category_expense_totals(uuid,date,date) to authenticated;
grant execute on function public.report_salary_totals(uuid,date,date)           to authenticated;
grant execute on function public.report_product_totals(uuid,date,date)          to authenticated;
grant execute on function public.report_daily_revenue(uuid,date,date)           to authenticated;
grant execute on function public.report_subcategory_breakdown(uuid,date,date)   to authenticated;
grant execute on function public.report_category_pie(uuid,date,date)            to authenticated;
