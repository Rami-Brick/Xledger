-- =============================================================================
-- C1 fix, Slice 1: dashboard aggregation RPCs
-- Applied to production swskmgqwdwikwkwqzgaz on 2026-07-02 and verified
-- (parity vs live data + >1000-row cap test). See docs/c1-fix-plan-1000-row-cap.md.
--
-- Moves dashboard total math into the database so it is correct at any row count.
-- PostgREST caps raw-row selects at 1000; SQL aggregation has no such cap, so the
-- previous fetch-all-rows-and-sum-in-JS approach silently under-counted past 1000.
--
-- SECURITY INVOKER: functions run with the caller's rights, so RLS / branch
-- isolation (is_branch_member) still applies — a user can only aggregate rows in
-- branches they belong to. Also fixes the UTC month-boundary bug (audit H6) by
-- bucketing on the plain `date` column (no ::timestamptz cast).
--
-- NOTE: This is the first file under supabase/migrations/. Prior schema lives in
-- the hand-run scripts in database/ and the backup xledger-schema.sql. Consolidating
-- those into this directory is tracked as audit finding C2.
-- =============================================================================

-- A1 + A2: total balance + this-month revenue/expenses, main view, in one call.
create or replace function public.dashboard_stats(p_branch_id uuid)
returns table (
  total_balance      numeric,
  revenue_this_month numeric,
  expenses_this_month numeric
)
language sql
stable
security invoker
set search_path = public
as $$
  select
    coalesce(sum(amount), 0),
    coalesce(sum(amount)      filter (where amount > 0 and date >= date_trunc('month', current_date)), 0),
    coalesce(sum(abs(amount)) filter (where amount < 0 and date >= date_trunc('month', current_date)), 0)
  from public.transactions
  where branch_id = p_branch_id
    and coalesce(is_internal, false) = false;
$$;

comment on function public.dashboard_stats(uuid) is
  'Dashboard headline totals (all-time balance + current-month revenue/expenses), main view only. SECURITY INVOKER so RLS applies.';

-- A3: per-month revenue/expense/net, main view, all months ascending.
-- Client keeps the last 12 for the dashboard chart; reports uses the full set.
create or replace function public.monthly_summary(p_branch_id uuid)
returns table (
  month          date,
  total_revenue  numeric,
  total_expenses numeric,
  net            numeric
)
language sql
stable
security invoker
set search_path = public
as $$
  select
    date_trunc('month', date)::date            as month,
    coalesce(sum(amount) filter (where amount >= 0), 0) as total_revenue,
    coalesce(sum(abs(amount)) filter (where amount < 0), 0) as total_expenses,
    coalesce(sum(amount), 0)                    as net
  from public.transactions
  where branch_id = p_branch_id
    and coalesce(is_internal, false) = false
  group by date_trunc('month', date)
  order by month asc;
$$;

comment on function public.monthly_summary(uuid) is
  'Per-month revenue/expense/net, main view. Buckets on the plain date column (fixes UTC boundary bug). SECURITY INVOKER.';

-- A4: current-month expenses grouped by category, main view.
create or replace function public.category_breakdown_current_month(p_branch_id uuid)
returns table (
  category          text,
  transaction_count bigint,
  total_amount      numeric
)
language sql
stable
security invoker
set search_path = public
as $$
  select
    category,
    count(*)                    as transaction_count,
    coalesce(sum(abs(amount)),0) as total_amount
  from public.transactions
  where branch_id = p_branch_id
    and coalesce(is_internal, false) = false
    and amount < 0
    and date >= date_trunc('month', current_date)
  group by category
  order by total_amount desc;
$$;

comment on function public.category_breakdown_current_month(uuid) is
  'Current-month expense totals per category, main view. SECURITY INVOKER.';

grant execute on function public.dashboard_stats(uuid)                  to authenticated;
grant execute on function public.monthly_summary(uuid)                  to authenticated;
grant execute on function public.category_breakdown_current_month(uuid) to authenticated;

-- Supporting index for category/date-scoped aggregations at scale (audit M10).
create index if not exists transactions_branch_category_date_idx
  on public.transactions (branch_id, category, date);
