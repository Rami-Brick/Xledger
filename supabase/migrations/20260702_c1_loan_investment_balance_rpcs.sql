-- =============================================================================
-- C1 fix, Slice 4: Loan & Investment balance RPCs
-- Applied to production swskmgqwdwikwkwqzgaz on 2026-07-02 and verified
-- (parity: 6 checks match incl. per-contact max-diff=0; cap test: 1200 loan
-- rows returned full 90000 vs old capped 75000). See docs/c1-fix-plan-*.
--
-- SECURITY INVOKER (RLS/branch isolation preserved).
--
-- IMPORTANT — behavior preserved exactly, including the current (audit-flagged)
-- choice that these balances DO NOT filter is_internal. This slice only removes
-- the 1000-row cap; whether internal entries should be excluded is a separate
-- decision (see audit "is_internal semantics are inconsistent"). Not changed here.
--
-- Sign conventions mirror the JS reduce exactly:
--   Loans (Prêts):        amount>0 => lent (received);  else => repaid (ABS).
--   Investments:          amount<0 => invested (ABS);   else => returned.
-- =============================================================================

-- A14: per-contact loan balance. category Prêts, loan_contact_id not null.
create or replace function public.loan_balances(p_branch_id uuid)
returns table (
  loan_contact_id uuid,
  name text,
  total_lent numeric,
  total_repaid numeric,
  remaining numeric
)
language sql stable security invoker set search_path = public as $$
  select
    t.loan_contact_id,
    coalesce(lc.name, 'Inconnu') as name,
    coalesce(sum(t.amount) filter (where t.amount > 0), 0) as total_lent,
    coalesce(sum(abs(t.amount)) filter (where t.amount <= 0), 0) as total_repaid,
    coalesce(sum(t.amount) filter (where t.amount > 0), 0)
      - coalesce(sum(abs(t.amount)) filter (where t.amount <= 0), 0) as remaining
  from public.transactions t
  left join public.loan_contacts lc on lc.id = t.loan_contact_id
  where t.branch_id = p_branch_id
    and t.category = 'Prêts'
    and t.loan_contact_id is not null
  group by t.loan_contact_id, coalesce(lc.name, 'Inconnu');
$$;

comment on function public.loan_balances(uuid) is
  'Per-contact loan balance (lent/repaid/remaining) for Prêts. Sign: amount>0=lent, else repaid(ABS). Does NOT filter is_internal (matches prior behavior). SECURITY INVOKER.';

-- A15: per-recipient investment balance. category Investissements, recipient not null.
create or replace function public.investment_balances(p_branch_id uuid)
returns table (
  investment_recipient_id uuid,
  name text,
  total_invested numeric,
  total_returned numeric,
  net_invested numeric
)
language sql stable security invoker set search_path = public as $$
  select
    t.investment_recipient_id,
    coalesce(ir.name, 'Inconnu') as name,
    coalesce(sum(abs(t.amount)) filter (where t.amount < 0), 0) as total_invested,
    coalesce(sum(t.amount) filter (where t.amount >= 0), 0) as total_returned,
    coalesce(sum(abs(t.amount)) filter (where t.amount < 0), 0)
      - coalesce(sum(t.amount) filter (where t.amount >= 0), 0) as net_invested
  from public.transactions t
  left join public.investment_recipients ir on ir.id = t.investment_recipient_id
  where t.branch_id = p_branch_id
    and t.category = 'Investissements'
    and t.investment_recipient_id is not null
  group by t.investment_recipient_id, coalesce(ir.name, 'Inconnu');
$$;

comment on function public.investment_balances(uuid) is
  'Per-recipient investment balance (invested/returned/net) for Investissements. Sign: amount<0=invested(ABS), else returned. Does NOT filter is_internal (matches prior behavior). SECURITY INVOKER.';

grant execute on function public.loan_balances(uuid)       to authenticated;
grant execute on function public.investment_balances(uuid) to authenticated;
