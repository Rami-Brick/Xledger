# C1 Fix — Detailed Implementation Plan: The 1,000-Row Aggregation Cap

**Audit ref:** C1 in `docs/xledger-audit-2026-07-02.md`
**Author:** engineering
**Status today:** Not yet triggered — Tunisia **530 / 1000**, Libya **92 / 1000**. Runway exists; fix before Tunisia crosses ~1,000.
**Estimated effort:** ~3 developer-days, shippable in independent slices.
**Risk:** Low. No transaction data is created, altered, or deleted. Only *how numbers are computed* changes. Every step is verifiable against today's (still-correct) numbers before it ships.

---

## 1. Problem statement (plain terms + concrete example)

Supabase/PostgREST returns **at most 1,000 rows** per `.select()` (a fixed platform default, `max_rows = 1000`). The app fetches raw transaction rows into the browser and sums them in JavaScript. Once a branch exceeds 1,000 transactions, the fetch silently drops rows and every derived total is wrong — **with no error shown**.

**Example.** Tunisia has 1,200 transactions; true balance = 50,000 TND.
1. Browser: "give me all transactions." → DB returns only the first 1,000.
2. Browser sums those 1,000 → shows e.g. 43,000 TND.
3. 200 rows silently omitted. No error. The wrong number looks real.

Worst offender: `getDashboardStats` has **no `.order()`**, so *which* 1,000 rows survive is arbitrary and can change between refreshes — the balance is not even stably wrong.

**Why "raise the limit" is not a fix:** bumping to 10,000 just defers the same bug. The only correct approaches:
- **(A) Aggregate in the database** — return the computed total (a few rows), never the raw rows. Databases have no 1,000-row cap on their own internal math.
- **(B) Paginate** — when you genuinely need every row (a list, an export), fetch in pages of ≤1,000 until exhausted.

Every affected call site is either an (A) or a (B).

---

## 2. Complete inventory of affected call sites

### Bucket A — Aggregations → move the math into SQL (17 sites)

| # | Location | Computes | Notes / rules to preserve |
|---|----------|----------|---------------------------|
| A1 | `dashboard/api.ts:24-33` | all-time total balance | main-view filter; **no order today** |
| A2 | `dashboard/api.ts:39-54` | this-month revenue & expenses | split by sign; current month |
| A3 | `dashboard/api.ts:64-97` | per-month revenue/expense/net (last 12) | main-view; `slice(-12)` |
| A4 | `dashboard/api.ts:99-129` | this-month expenses per category | `amount < 0`, main-view |
| A5 | `ReportsPage.tsx:273-305` | per-month revenue/expense/net (all) | duplicate of A3 logic |
| A6 | `ReportsPage.tsx:307-331` | per-category expenses in range | `amount<0`, **excludes `Prêts`**, main-view |
| A7 | `ReportsPage.tsx:333-358` | per-employee salary totals in range | `Salaires`, `employee_id not null`, `ABS(amount)` |
| A8 | `ReportsPage.tsx:360-385` | per-product revenue in range | `Fournisseurs`, `product_id not null`, `ABS(amount)` |
| A9 | `ReportsPage.tsx:387-415` | daily revenue series | `amount>0`, excludes `Prêts`, sum per day |
| A10 | `ReportsPage.tsx:417-458` | subcategory breakdown (nested by category) | `SUBCATEGORY_CATEGORIES`, `subcategory_id not null`, `amount<0` |
| A11 | `ReportsPage.tsx:482-...` (`fetchPieBreakdown`) | per-category totals for one month | check exact filters at impl time |
| A12 | `CategoriesPage.tsx:179-...` | per-category totals in range (overview) | verify sign/main-view at impl |
| A13 | `CategoriesPage.tsx:243-269` | 3 scalar sums (all-time / this-month / last-month) per category | one call per category today |
| A14 | `loan-contacts/api.ts:46-80` `getLoanBalances` | per-contact lent/repaid/remaining | `Prêts`; `amount>0`=received, `<0`=repaid |
| A15 | `investment-recipients/api.ts:59-88` `getInvestmentBalances` | per-recipient invested/returned/net | `Investissements`; `amount<0`=invested, `>0`=returned |
| A16 | `SalariesPage.tsx:133-169` `fetchStatuses` | per-employee paid-in-period + remaining | **effective-month logic, see §4.2** |
| A17 | `SalairesForm.tsx:107-115, 187-...` | paid-so-far for a salary month (prefill) | same effective-month rule as A16 |

### Bucket B — Genuine row lists → paginate (2 sites, + 1 hybrid header)

| # | Location | Why rows are needed | Fix |
|---|----------|--------------------|-----|
| B1 | `HistoryPage.tsx` via `getTransactions` (`transactions/api.ts:83-110`) | renders the transaction table | true server pagination via `.range()`; move `search`/`typeFilter` server-side |
| B1-hdr | `HistoryPage.tsx` header sum/count | derived from the capped list today | separate aggregate RPC (Bucket A style) |
| B2 | `ReportsPage.tsx:555-573` `handleExportCSV` | one CSV line per transaction | loop `.range()` in ≤1000 chunks until exhausted; export **raw** amounts |

### Explicitly NOT affected (leave alone — already correct)
- Single-row reads/inserts/updates/deletes: `createTransaction`, `updateTransaction`, `deleteTransaction`, the `fixed_charge_request_id` lookups in `requests.ts:174`, `requests.ts:265` (single/filtered by request).
- `getRecentTransactions` (`dashboard/api.ts:131-152`) — already `.limit(8)`.
- `getEmployeeSalaryStatus` (`transactions/api.ts:160-167`) — reads the DB view, not raw rows (but see §4.2 note: the view itself has a month/branch issue to reconcile).
- Any `.select()` on non-transaction tables (`employees`, `products`, etc.) — these are small lookup lists, nowhere near 1,000, and are not summed. Out of scope for C1.

---

## 3. Design decisions (read before implementing)

1. **`SECURITY INVOKER`, never `DEFINER`.** The aggregation functions must run with the *caller's* privileges so **RLS still applies** — a user can only ever aggregate rows in branches they belong to (`is_branch_member`). A `DEFINER` function would silently bypass branch isolation. Given we just closed a privilege-escalation hole, this is non-negotiable. Add `SET search_path = public` to each (hardening, matches existing functions).

2. **Fix the timezone bug (audit H6) in the same stroke.** `transactions.date` is a `date` column (no time zone). Today's JS builds month boundaries with `toISOString()` (UTC), which shifts the boundary a day for UTC+1/+2 (Tunisia/Libya). In SQL we bucket with `date_trunc('month', date)` on the plain `date` — **never cast to `timestamptz`**. The client passes date-range bounds as plain `YYYY-MM-DD` built from local components. This closes H6 for every aggregation path for free. Call this out to the implementer so it isn't reintroduced.

3. **Preserve every existing rule exactly**, or numbers change:
   - Main-view filter: JS `is_internal.is.null,is_internal.eq.false` → SQL `coalesce(is_internal, false) = false`.
   - Sign conventions per feature (loans, investments — table above).
   - Category exclusions (`Prêts` excluded from A6/A9), `not null` guards on entity ids (A7/A8/A10).
   - `ABS(amount)` where the JS uses `Math.abs`.
   - The salary "effective month" rule (§4.2) — the trickiest; it is **not** a plain `date` filter.

4. **Keep exported client signatures stable.** `getDashboardStats`, `getLoanBalances`, `getInvestmentBalances`, `getMonthlySummary` keep their names and return shapes — only their bodies change (fetch+reduce → one `rpc()`). Pages consuming them don't change. Extract the inline ReportsPage/CategoriesPage/SalariesPage queries into named functions in the relevant `api.ts`, calling the RPCs (this also removes the duplicated month-bucketing between `dashboard/api.ts` and `ReportsPage`).

5. **One migration file, version-controlled.** Create `supabase/migrations/<timestamp>_c1_aggregation_rpcs.sql` (the app repo currently has no `migrations/` dir — create it; this is also the first step toward audit C2). Mirror the same functions into the backup `xledger-schema.sql` so rebuilt/staging environments inherit them.

---

## 4. The SQL layer (Phase 1)

All functions: `language sql stable security invoker set search_path = public`, and `grant execute ... to authenticated`. Names illustrative.

### 4.1 Straightforward aggregates

```sql
-- A1+A2: dashboard headline in ONE call.
create or replace function public.dashboard_stats(p_branch_id uuid)
returns table (total_balance numeric, revenue_this_month numeric, expenses_this_month numeric)
language sql stable security invoker set search_path = public as $$
  select
    coalesce(sum(amount), 0),
    coalesce(sum(amount)      filter (where amount > 0 and date >= date_trunc('month', current_date)), 0),
    coalesce(sum(abs(amount)) filter (where amount < 0 and date >= date_trunc('month', current_date)), 0)
  from public.transactions
  where branch_id = p_branch_id and coalesce(is_internal, false) = false;
$$;

-- A3/A5: per-month revenue/expense/net.
create or replace function public.monthly_summary(p_branch_id uuid)
returns table (month date, total_revenue numeric, total_expenses numeric, net numeric)
language sql stable security invoker set search_path = public as $$
  select date_trunc('month', date)::date as month,
         coalesce(sum(amount) filter (where amount >= 0), 0),
         coalesce(sum(abs(amount)) filter (where amount < 0), 0),
         coalesce(sum(amount), 0)
  from public.transactions
  where branch_id = p_branch_id and coalesce(is_internal, false) = false
  group by 1 order by 1;
$$;   -- client keeps last 12 for the dashboard; reports uses all

-- A6: per-category expenses in a date range (excludes Prêts).
create or replace function public.category_expense_totals(p_branch_id uuid, p_start date, p_end date)
returns table (category text, total numeric, count bigint)
language sql stable security invoker set search_path = public as $$
  select category, coalesce(sum(abs(amount)),0), count(*)
  from public.transactions
  where branch_id = p_branch_id and coalesce(is_internal,false)=false
    and amount < 0 and category <> 'Prêts'
    and date >= p_start and date <= p_end
  group by category order by 2 desc;
$$;
```

Same pattern for: **A4** current-month category (`amount<0`, current month), **A7** per-employee salary (`join employees`, `Salaires`, `abs`), **A8** per-product (`Fournisseurs`), **A9** daily revenue (`group by date`, `amount>0`, excl. `Prêts`), **A10** subcategory nested breakdown (`group by category, subcategory`), **A11** pie-per-month, **A12/A13** categories-page totals (all-time / this-month / last-month can be one function returning three columns via `filter`), **A14** loan balances, **A15** investment balances.

### 4.2 The one tricky function — salary "effective month" (A16/A17)

Salary attribution is **not** `date BETWEEN`. Per `salaryMonth.ts`, the effective month is `COALESCE(salary_month, date)` truncated to month. Reproduce exactly:

```sql
-- A16: per-employee paid in a given salary-month (or all-time when p_month is null).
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
      or date_trunc('month', coalesce(t.salary_month, t.date))::date = date_trunc('month', p_month)::date
    )
  group by t.employee_id;
$$;
```
The page keeps joining this to the `employees` list (which it already fetches) to compute `remaining = base_salary − paid_in_period`. That employee fetch stays client-side — it's a small list, not a 1,000-row risk.

> **Reconcile the existing `employee_salary_status` view** (`getEmployeeSalaryStatus`): the backup schema's view is hardcoded to the *current calendar month* and doesn't parameterize branch/month cleanly. Either (a) replace its callers with `salary_status()` above, or (b) leave the view but stop relying on it for period math. Pick one during implementation; don't leave two sources of truth.

### 4.3 History header aggregate (B1-hdr)

```sql
-- Total + count for the History header, honoring the same filters as the list.
create or replace function public.transactions_summary(
  p_branch_id uuid, p_category text default null,
  p_start date default null, p_end date default null,
  p_include_internal boolean default false)
returns table (total numeric, count bigint) ...
```

### 4.4 Indexes (Phase 4, ship in the same migration)

```sql
create index if not exists transactions_branch_category_date_idx
  on public.transactions (branch_id, category, date);
```
Existing `(branch_id, date desc)` already supports History pagination. Add the salary-month path only if `explain` shows a need after seeding test data.

---

## 5. The client layer

### Phase 2 — swap aggregations to `rpc()` (Bucket A)
For each A-site: replace `.from('transactions').select(...)` + JS reduce with `supabase.rpc('<fn>', {...})`, check `.error`, return the same shape. Example:

```ts
// dashboard/api.ts — getDashboardStats after
export async function getDashboardStats(branchId: string): Promise<DashboardStats> {
  const { data, error } = await supabase.rpc('dashboard_stats', { p_branch_id: branchId })
  if (error) throw error
  const r = data[0]
  return {
    totalBalance: Number(r.total_balance),
    revenueThisMonth: Number(r.revenue_this_month),
    expensesThisMonth: Number(r.expenses_this_month),
    netThisMonth: Number(r.revenue_this_month) - Number(r.expenses_this_month),
  }
}
```
Move ReportsPage/CategoriesPage/SalariesPage inline queries into their feature `api.ts` as named functions calling the RPCs. Fix the **error-swallowing** in `CategoriesPage` while there (audit M8): these RPCs must surface errors, not render `0`.

### Phase 3 — pagination for lists (Bucket B)
- **B1 History:** `getTransactions` gains `{ page, pageSize }`, applies `.range(from, to)`, and moves `search` (→ `ilike`) and `typeFilter` (→ `amount > 0` / `< 0`) into the query so they filter the *server* set, not a capped client slice. "Charger plus" advances the page server-side. Header total/count comes from `transactions_summary` (§4.3), not the visible rows.
- **B2 CSV export:** add `fetchAllTransactions(filters)` that loops `.range(offset, offset+999)` until a page returns `< 1000` rows, concatenating. Export **raw numeric amounts** (drop `formatWholeDinars` in the CSV — it rounds and comma-groups, corrupting the file; audit finding). Optionally show progress for large exports.

### Phase 0 — safety net (do first, ~30 min, throwaway)
Add `assertNotCapped(data, label)` that logs/reports when a `.select()` returns exactly 1000 rows. Sprinkle on the current unbounded sites so any pre-fix truncation becomes visible during rollout. Remove per site as it's migrated.

---

## 6. Testing (Phase 5) — closes the gap that hid this bug

1. **Remove the coverage blind spot:** `vitest.config.ts:16` excludes `src/features/**/api.ts`. Delete that exclusion so aggregation logic is measured.
2. **Unit tests** for each rpc-calling function with mocked responses (shape + numeric coercion).
3. **The regression test that would have caught C1:** seed a scratch branch with **>1,000** transactions of known sum `S`; assert `dashboard_stats` (and a couple others) return `S`. This is the permanent guard.
4. **Timezone test (H6):** a transaction dated on the 1st (local) must land in the correct month bucket.
5. **Salary effective-month test:** a January salary paid in February with `salary_month = Jan` attributes to January, not February.

---

## 7. Execution order & shippable slices

1. **Slice 1 — Dashboard (highest value, smallest blast radius).** Ship `dashboard_stats` + `monthly_summary` + `category` funcs (A1–A4), migrate `dashboard/api.ts`, verify. The most-viewed screen is protected first.
2. **Slice 2 — Reports** (A5–A11) + the `(branch_id, category, date)` index.
3. **Slice 3 — Categories & Salaries** (A12–A17), including the effective-month function and the `employee_salary_status` reconciliation.
4. **Slice 4 — Loan & investment balances** (A14–A15).
5. **Slice 5 — History pagination + CSV loop** (B1/B2) — largest client change, done after aggregates are trusted.
6. **Slice 6 — Tests** (§6), then mirror functions into the backup `xledger-schema.sql`, then mark C1 resolved in the audit doc.

Each slice is independently deployable; the rest of the app keeps working throughout.

---

## 8. Verification — definition of done

- **Parity check (per function, before shipping each slice):** call the new `rpc()` from the Supabase SQL editor against **today's real production data** and compare to the current JS-computed number on screen. They must match **to the dinar** (valid because both branches are still < 1000, so the old path is still correct today). Any mismatch = a rule wasn't ported correctly; fix before ship.
- **Cap test:** seed a scratch branch with 1,200 rows summing to `S`; every screen (dashboard, reports monthly/category/salary/product/daily/subcategory, categories overview, salaries paid, loan/investment balances, CSV row count) reflects all 1,200 and totals `S`.
- **Stability:** dashboard total identical across three consecutive refreshes (arbitrary-truncation symptom gone).
- **Grep-clean:** no `.from('transactions').select(...)` remains that feeds a total; survivors are only single-row ops and the paginated History list.
- **RLS intact:** a user in branch A gets an empty/zero aggregate for branch B (functions are `SECURITY INVOKER`).

---

## 9. Risk register

| Risk | Likelihood | Mitigation |
|------|-----------|------------|
| A ported SQL rule differs subtly from JS → wrong total | Medium | §8 parity check against real data before each ship; per-rule table in §2 |
| Reintroducing the UTC boundary in SQL | Low | §3.2: bucket on plain `date`, never `::timestamptz`; H6 test |
| `SECURITY DEFINER` used by mistake → RLS bypass | Low | §3.1 mandate; review checklist item; RLS test in §8 |
| History pagination changes result set (search/type moved server-side) | Medium | test filter parity; keep old client filter behind a flag during slice 5 if needed |
| Migration drift (no migrations dir today) | Low | create `supabase/migrations/`; mirror into backup schema (also advances C2) |
| Rounding differences (numeric vs float) | Low | DB is `numeric`; keep `Number()` coercion only at the display edge |

---

## 10. What this plan deliberately does NOT do
- Does **not** adopt TanStack Query (audit M2) — complementary but separate; these RPCs slot under it cleanly later.
- Does **not** fix the non-aggregation H6 date sites (e.g. the report default-range buttons) — a separate small fix.
- Does **not** touch roles, RLS policies, or the H1 fix already applied.
- Does **not** change the category taxonomy or any schema beyond adding functions + one index.
