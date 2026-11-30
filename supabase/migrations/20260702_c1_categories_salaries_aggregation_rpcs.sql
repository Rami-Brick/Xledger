-- =============================================================================
-- C1 fix, Slice 3: Categories page + Salaries aggregation RPCs
-- Applied to production swskmgqwdwikwkwqzgaz on 2026-07-02 and verified
-- (parity incl. cross-month salary attribution: all checks match; >1000-row cap
-- test passed with effective-month attribution correct). See docs/c1-fix-plan-*.
--
-- All SECURITY INVOKER (RLS/branch isolation preserved). Month boundaries use
-- date_trunc on the plain date column (fixes the CategoriesPage this-month /
-- last-month UTC off-by-one, audit H6).
-- =============================================================================

-- A12: current-month totals per category (main view). ABS(amount). Client seeds
-- the full category list and merges (this only returns categories with rows).
create or replace function public.category_summary_current_month(p_branch_id uuid)
returns table (category text, count bigint, total numeric)
language sql stable security invoker set search_path = public as $$
  select category, count(*), coalesce(sum(abs(amount)),0)
  from public.transactions
  where branch_id = p_branch_id and coalesce(is_internal,false)=false
    and date >= date_trunc('month', current_date)
    and date <  date_trunc('month', current_date) + interval '1 month'
  group by category;
$$;

comment on function public.category_summary_current_month(uuid) is
  'Current-month count+total (ABS) per category, main view. SECURITY INVOKER.';

-- A13: all-time / this-month / last-month totals for a single category (main view).
create or replace function public.category_period_totals(p_branch_id uuid, p_category text)
returns table (all_time numeric, this_month numeric, last_month numeric)
language sql stable security invoker set search_path = public as $$
  select
    coalesce(sum(abs(amount)), 0),
    coalesce(sum(abs(amount)) filter (
      where date >= date_trunc('month', current_date)
        and date <  date_trunc('month', current_date) + interval '1 month'), 0),
    coalesce(sum(abs(amount)) filter (
      where date >= date_trunc('month', current_date) - interval '1 month'
        and date <  date_trunc('month', current_date)), 0)
  from public.transactions
  where branch_id = p_branch_id
    and category = p_category
    and coalesce(is_internal, false) = false;
$$;

comment on function public.category_period_totals(uuid, text) is
  'All-time / current-month / previous-month ABS totals for one category, main view. SECURITY INVOKER.';

-- A16/A17: per-employee salary paid for a salary-month (or all-time when p_month
-- is null), main view. Attribution matches getEffectiveSalaryMonth: effective
-- month = COALESCE(salary_month, date) truncated to month.
create or replace function public.salary_status(p_branch_id uuid, p_month date default null)
returns table (employee_id uuid, paid_in_period numeric, payment_count bigint)
language sql stable security invoker set search_path = public as $$
  select t.employee_id,
         coalesce(sum(abs(t.amount)), 0),
         count(*)
  from public.transactions t
  where t.branch_id = p_branch_id
    and t.category = 'Salaires'
    and coalesce(t.is_internal, false) = false
    and t.employee_id is not null
    and (
      p_month is null
      or date_trunc('month', coalesce(t.salary_month, t.date))::date
         = date_trunc('month', p_month)::date
    )
  group by t.employee_id;
$$;

comment on function public.salary_status(uuid, date) is
  'Per-employee salary paid for a salary-month (COALESCE(salary_month,date) attribution) or all-time when p_month is null. Main view. SECURITY INVOKER.';

-- Salary paid per employee grouped by effective salary-month, main view. Lets the
-- salary form load all months once and look up any selected month client-side
-- (result set is employees x months — never near the 1000-row cap).
create or replace function public.salary_status_by_month(p_branch_id uuid)
returns table (effective_month date, employee_id uuid, paid numeric)
language sql stable security invoker set search_path = public as $$
  select
    date_trunc('month', coalesce(t.salary_month, t.date))::date as effective_month,
    t.employee_id,
    coalesce(sum(abs(t.amount)), 0) as paid
  from public.transactions t
  where t.branch_id = p_branch_id
    and t.category = 'Salaires'
    and coalesce(t.is_internal, false) = false
    and t.employee_id is not null
  group by 1, 2;
$$;

comment on function public.salary_status_by_month(uuid) is
  'Salary paid per employee per effective salary-month (COALESCE(salary_month,date)), main view. SECURITY INVOKER.';

grant execute on function public.category_summary_current_month(uuid) to authenticated;
grant execute on function public.category_period_totals(uuid, text)  to authenticated;
grant execute on function public.salary_status(uuid, date)           to authenticated;
grant execute on function public.salary_status_by_month(uuid)        to authenticated;
