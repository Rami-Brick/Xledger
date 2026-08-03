# Xledger — Problem & Risk Audit

**Date:** 2026-07-02 (updated same day after live database inspection)
**Scope:** Full codebase — `database/` SQL, `supabase/config.toml`, all `src/features/*/api.ts`, pages, providers, forms, configs, tests, docs, env/repo hygiene. **Plus live inspection of the production Supabase project `swskmgqwdwikwkwqzgaz`** (policies, grants, row counts).
**Stack:** React 19 + Vite 7 + TypeScript + Supabase (Postgres 17, RLS) + Tailwind 4. No backend of its own — the browser talks straight to Supabase, so **the database is the only real security boundary.**

This report catalogs problems by severity. Each finding has: where it is, what's wrong, a concrete scenario where it bites, and a fix direction. Findings marked **[verified]** were confirmed by reading the exact code/SQL; **[confirmed on production]** were verified live against the running database; **[verify in dashboard]** still depend on console state not checked.

---

## How to read this

The app is, on the whole, more carefully built than most internal tools — the RLS design uses server-side role checks (`SECURITY DEFINER` helpers), composite branch foreign keys, and hardened `search_path`; recurrence date math is correct; TypeScript is in `strict` mode. The problems are concentrated in a few high-impact places.

**The single most urgent item is H1 (privilege escalation), now CONFIRMED exploitable on the production database** — any of the current non-admin users (3 viewers, 2 mods) can promote themselves to admin with one client-side call. Fix that first. After that, fix the Critical/High correctness items before Tunisia's transaction count crosses 1,000 (it's at 530 today).

**Severity counts:** 2 Critical (one now confirmed-live-exploitable) · 8 High · 12 Medium · ~10 Low.

> **Live check results (production `swskmgqwdwikwkwqzgaz`, 2026-07-02):**
> - `profiles` UPDATE policy was `USING (id = auth.uid())` with **no `role` restriction**, and a **table-level `UPDATE` grant to `authenticated`** → self-escalation to admin was live and **verified exploitable from the deployed app** (a viewer promoted themselves to admin via the browser console). RLS *is* enabled with no `anon` policy, so it required a logged-in account (insider), not an anonymous attacker.
> - **✅ FIXED 2026-07-02** — `REVOKE UPDATE ON public.profiles FROM authenticated, anon` + a hardened policy that pins `role` to its current value. Re-tested by simulating a viewer session: the same `UPDATE ... SET role='admin'` now returns **`permission denied for table profiles`**, and reads still work. All 6 user roles unchanged (1 admin / 2 mods / 3 viewers). The **backup `xledger-schema.sql` still contains the vulnerable version and must be patched** (see `docs/profiles-rls-fix.sql`).
> - Transaction counts: **Tunisia 530, Libya 92** — both under the 1,000 cap, so C1's wrong-totals bug is **not yet triggered** but Tunisia is past halfway. Time bomb, not a present fire.

---

## CRITICAL

### C1. Every financial total is silently wrong past 1,000 transactions per branch [verified in code · ✅ RESOLVED 2026-07-02]
**Live status when found:** Tunisia ~600 main-view transactions, Libya ~107 — both under 1,000, so today's totals were still correct; fixed before Tunisia crossed the cap (it was at 623 and climbing by end of day). **All 5 slices shipped & verified.** Every financial *total* is now computed server-side (SQL aggregation, no row cap) and the History list is server-paginated. Verified per slice by (a) parity to the dinar vs the old logic on live data and (b) a >1,000-row cap test proving the new path returns the full value where the old one truncated.

**One residual (minor, tracked):** `CategoriesPage.fetchCategoryDetail` still calls the row-list `getTransactions` to show a category's individual transactions (sliced to 15 for most categories; all rows for Prêts/Investissements). For a single category exceeding 1,000 transactions the Prêts/Investissements *list display* could truncate — but all category *totals* on that page are already server-side and correct. Convert this to `getTransactionsPage` when either of those categories approaches 1,000 rows. Not a totals-correctness issue.

**✅ Slice 1 (Dashboard) DONE & verified — 2026-07-02.** Added `SECURITY INVOKER` aggregation RPCs `dashboard_stats`, `monthly_summary`, `category_breakdown_current_month` (migration `supabase/migrations/20260702_c1_dashboard_aggregation_rpcs.sql`) + a `(branch_id, category, date)` index. Rewired `src/features/dashboard/api.ts` to call them (signatures unchanged, so pages are untouched). Verified: (a) parity — RPCs match the current JS numbers to the dinar on live data; (b) cap test — seeded 1,200 rows summing to 120,000; the RPC returned **120,000** where the old client path returned **100,000** (short by 20k). Also closes the dashboard's UTC month-boundary bug (H6).

**✅ Slice 2 (Reports) DONE & verified — 2026-07-02.** Added 6 `SECURITY INVOKER` RPCs — `report_category_expense_totals`, `report_salary_totals`, `report_product_totals`, `report_daily_revenue`, `report_subcategory_breakdown`, `report_category_pie` (migration `supabase/migrations/20260702_c1_reports_aggregation_rpcs.sql`). New `src/features/reports/api.ts` holds typed wrappers; `src/pages/ReportsPage.tsx` rewired to use them, with the 6 independent report queries now run in `Promise.all` instead of a sequential waterfall. **CSV export** now pages through all rows in 1000-row chunks (`fetchAllTransactionsForExport`) and exports **raw numeric amounts** (dropped the round-and-comma-group that corrupted the file). Verified: parity — all 5 aggregate checks diff=0 on live data; cap test — 1,200 expense rows totalling 60,000 returned **60,000** vs the old capped **50,000**. Strict `tsc --noEmit` and `vite build` both clean.

**✅ Slice 3 (Categories & Salaries) DONE & verified — 2026-07-02.** Added `category_summary_current_month`, `category_period_totals`, `salary_status`, `salary_status_by_month` (migration `supabase/migrations/20260702_c1_categories_salaries_aggregation_rpcs.sql`), all `SECURITY INVOKER`. Rewired `CategoriesPage.tsx` (overview + per-category all-time/this-month/last-month totals), `SalariesPage.tsx` (per-employee paid), and `SalairesForm.tsx` (prefill "already paid this month"). The salary path reproduces the effective-month rule (`COALESCE(salary_month, date)`) exactly. Verified: parity — all checks match on live data including a cross-month case (June has 4 salaries paid in other months); cap test — 1,200 salary rows dated in July but attributed to June returned the full **24,000** for June (old capped path: 20,000), confirming both the cap fix *and* correct cross-month attribution. Also fixes the CategoriesPage this-month/last-month UTC boundary bug (H6). Strict `tsc` + `vite build` clean.

**✅ Slice 4 (Loan & Investment balances) DONE & verified — 2026-07-02.** Added `loan_balances` and `investment_balances` (migration `supabase/migrations/20260702_c1_loan_investment_balance_rpcs.sql`), `SECURITY INVOKER`. Rewired `loan-contacts/api.ts` and `investment-recipients/api.ts` (signatures unchanged; also removed the two `as any` casts flagged in M5). Sign conventions preserved exactly (loans: amount>0=lent; investments: amount<0=invested). Verified: parity — 6 checks match on live data incl. per-contact max-diff=0 (every individual contact/recipient balance matches, not just grand totals); cap test — 1,200 loan rows returned the full **90,000** vs the old capped **75,000**. Note: preserved the current behavior that these balances do *not* filter `is_internal` (changing that is a separate audit decision, not part of C1). Strict `tsc` + `vite build` clean.

**✅ Slice 5 (History pagination) DONE & verified — 2026-07-02 — C1 COMPLETE.** Added `transactions_summary` (header total+count) and `transactions_page` (paginated rows), both `SECURITY INVOKER` with an identical filter set so header and list always agree (migration `supabase/migrations/20260702_c1_history_pagination_rpcs.sql`). Added `getTransactionsPage` / `getTransactionsSummary` to `transactions/api.ts`. Rewired `HistoryPage.tsx` from "fetch-all + client filter + slice" to true server pagination: page 1 + summary load on filter change (with a debounced search and a stale-response guard), "Charger plus" fetches the next page server-side, and search/type/category/date/internal filters now run server-side (search still matches description, category, or entity name — parity preserved). Verified: parity — 7 checks match on live data incl. full paged-sum == summary-total; cap test — 1,300 rows returned header count 1,300 / total 13,000 and full pagination, vs the old single-query cap of 1,000. Strict `tsc` + `vite build` clean.

**C1 is fully resolved.** All five migrations are in `supabase/migrations/`. Next recommended, per the audit priority order: mirror these functions into the backup `xledger-schema.sql`, add the regression test (seed >1000 rows, assert totals — closes the coverage gap that hid this), then move to the remaining High items.

Original finding (still applies to the un-migrated slices):

Supabase/PostgREST caps any `.select()` at **1,000 rows** (`supabase/config.toml:18`, `max_rows = 1000`; same on hosted). The app computes all aggregates *client-side* by fetching raw transaction rows and summing in JS, with **no pagination** anywhere except the logs page.

Affected (all confirmed):
- `src/features/dashboard/api.ts:24-33` — `getDashboardStats` fetches all `amount`s with **no `.order()`** and reduces to the headline **Solde**. Past 1,000 rows it drops an *arbitrary, load-dependent* subset — the balance can literally change between two refreshes.
- `src/features/dashboard/api.ts:64-72` — `getMonthlySummary` orders `date ascending`, so past 1,000 rows the **most recent months vanish** from the dashboard chart.
- `src/pages/ReportsPage.tsx:273-305, 555-573` — monthly/category/salary/product totals and the **CSV export** all cap silently. The export toasts "N transactions exportées" with no hint rows are missing.
- `src/pages/HistoryPage.tsx:128-146` — full list fetched unbounded, then paginated *client-side* (`PAGE_SIZE=50`). The header total and "Charger plus" operate on an already-truncated set.
- Also: `src/pages/CategoriesPage.tsx:243-269`, `src/pages/SalariesPage.tsx:133-141`, `src/features/transactions/forms/SalairesForm.tsx:107-115` (feeds the auto-prefilled salary amount!), `src/features/loan-contacts/api.ts:46-55`, `src/features/investment-recipients/api.ts:59-67`.

**Scenario:** a branch reaches 1,200 transactions. The dashboard balance is off by the sum of 200 arbitrary rows; the two newest months disappear from charts; the salary form under-counts what was already paid and re-prefills a full salary. **No error is ever shown.**

**Fix:** move aggregation into Postgres (SQL views or RPC functions returning `sum()`), or paginate with `.range()` loops until exhausted. Server-side aggregation is the right long-term answer for a finance app.

---

### C2. Schema source of truth lives in a separate backup repo, not with the app — downgraded from Critical [updated]
**Update:** a full recreate script (`xledger-schema.sql`) exists in a backup git repo, so the original "the schema is lost if the project is lost" risk is **largely handled** — this is no longer existential. What remains is a *coupling/drift* problem: the schema isn't versioned alongside the app, isn't a CLI migration ledger, and the script reproduces the **vulnerable `profiles` policy from H1** — so any environment rebuilt from it is born insecure. Consolidate the script into `supabase/migrations/` and fix the `profiles` policy there. (Severity: was Critical, now **High** given the backup exists.)

Original finding, still accurate for the app repo itself:
`supabase/` has **no `migrations/` directory and no `seed.sql`**. The files in `database/` are hand-run SQL scripts, and the *core* tables — `transactions`, `employees`, `products`, `fixed_charges`, `subscriptions`, `subcategories`, `loan_contacts`, `profiles` — have **no `CREATE TABLE` anywhere in the repo**. The very first script (`database/2026-03-27_add_is_internal_to_transactions.sql:1`) alters a `transactions` table that exists nowhere in version control. The scripts admit it: `2026-05-10_extend_transactions_category_check.sql:3-4` and `2026-05-09_capture_is_admin.sql:3-4` exist only to "capture" objects "created in the Supabase console." The view `employee_salary_status` used by `src/features/transactions/api.ts:160-167` is defined nowhere.

**Why it's critical:** you cannot stand up staging, run `supabase start` locally, or recover from disaster from git. If the production Supabase project is lost or corrupted, **the schema is lost with it.** `supabase/config.toml` compounds this — `db.migrations.schema_paths = []` and `seed.sql` points at a nonexistent file, so `supabase db reset` would build an *empty* database.

**Fix (highest leverage in the whole report — unblocks staging parity, CI, and typed clients):**
1. `supabase db dump --schema public > supabase/migrations/0000_baseline.sql` against production.
2. Adopt the CLI migration ledger; convert the `database/*.sql` scripts to ordered migrations.
3. Then everything else (typed client, CI, real staging) becomes possible.

---

## HIGH

### H1. Any logged-in user can promote themselves to admin — CONFIRMED EXPLOITABLE ON PRODUCTION [confirmed on production] → **effectively CRITICAL**
This was flagged as an unverified risk in the first pass; live inspection of `swskmgqwdwikwkwqzgaz` on 2026-07-02 **confirms it is real and active.** Two facts combine:

1. **The `profiles` UPDATE policy places no restriction on the `role` column.** Live definition:
   ```
   auth_update_own_profile  UPDATE  USING (id = auth.uid())  WITH CHECK (id = auth.uid())
   ```
   It lets you update *your own* row, but says nothing about *which columns* — so changing `role` on your own row passes the check.
2. **`UPDATE` on the `role` column is granted to `authenticated`.** Verified via `information_schema.column_privileges`: `authenticated` (and `anon`) hold `UPDATE` on `role`, `id`, and `created_at`. So the RLS policy is the *only* gate, and per (1) it doesn't gate `role`.

RLS *is* enabled on `profiles` and there is **no policy for the `anon` role**, so an unauthenticated attacker cannot use the `anon` grant — the exploit requires a valid login. That keeps it to insiders: today that's **3 viewers and 2 mods**, any of whom can become admin.

Every downstream authorization check trusts `profiles.role` — `is_admin()`, `can_manage()`, `can_edit_transactions()`, and the client `RoleProvider`. So once a viewer sets `role='admin'`, they gain full insert/update/delete on every branch's transactions, employees, salaries, and fixed charges, plus read access to the audit logs and every user's email via `get_log_users()`.

**Exploit (one line from the browser console while logged in as any user — see the "How to test it yourself" section below):**
```js
await supabase.from('profiles').update({ role: 'admin' }).eq('id', (await supabase.auth.getUser()).data.user.id)
```

**Fix (reviewed, not yet applied):**
```sql
-- 1. Remove the ability for normal users to change sensitive columns.
REVOKE UPDATE (role, id, created_at) ON public.profiles FROM authenticated, anon;

-- 2. Belt-and-suspenders: the policy itself forbids changing your own role.
DROP POLICY IF EXISTS auth_update_own_profile ON public.profiles;
CREATE POLICY auth_update_own_profile
  ON public.profiles FOR UPDATE
  USING (id = auth.uid())
  WITH CHECK (
    id = auth.uid()
    AND role = (SELECT p.role FROM public.profiles p WHERE p.id = auth.uid())
  );
-- Role changes then happen only via the Supabase dashboard or a SECURITY DEFINER
-- admin function — never from a client session.
```
Also bake this into the version-controlled schema script so a rebuilt/staging database inherits the fix (the backup `xledger-schema.sql` currently reproduces the *vulnerable* policy verbatim).

### H2. `staging` and the test suite point at the same Supabase project the app uses [verified]
`.env.local` and `.env.test` both use project ref `rzlvpoaspwsmtxvykyqz` with the same anon key, and `.env.test`'s own comment says "Staging Supabase project — NEVER point this at production!" `playwright.config.ts:26-29` runs E2E (which create/mutate/delete data) against that same project. There is no genuinely separate staging database despite `docs/deployment-workflow.md` describing one.

**Scenario:** a Playwright run or a buggy test seeds/deletes rows in the live financial database; real ledger data is corrupted. **Fix:** stand up a real, separate staging Supabase project; repoint `.env.test` and Playwright at it.

### H3. Trivially-guessable test/admin accounts on that shared project [verified]
`.env.test` contains accounts where **password == email** (e.g. `TEST_MOD_PASSWORD=steamneedyup@gmail.com`). Because the test project *is* the app's project (H2), these are valid live logins at real role levels. (The files are correctly gitignored and not in history — this is a live-account weakness, not a repo leak.) **Fix:** strong unique passwords for all accounts; confirm no weak accounts exist on the production project.

### H4. Live NAVEX payment-portal credentials sit in plaintext on disk [verified]
`.env.local:3-4` holds real credentials (`NAVEX_USERNAME` / `NAVEX_PASSWORD=Navex26.JK`) for the external NAVEX shipper portal, which per `docs/navex_recette_api.md §8` has a **state-changing "Réception" action that marks payments received with no confirmation.** Gitignored and not in history (verified) — so not a repo leak, but any filesystem/backup/laptop access grants full control of the payments account. **Fix:** move to a secret manager (Supabase edge-function secrets, as the NAVEX plan intends) and **rotate `Navex26.JK` now** since it's been sitting in plaintext.

### H5. Mods can silently hide or move money [verified]
The mod UPDATE policy on `transactions` (`2026-03-28_allow_mod_update_transactions.sql:22-29`, rewritten in `2026-05-09_branches_phase4.sql:139-151`) is **column-blind** — it checks role + branch membership but not *which* columns change. `updateTransaction` accepts a `Partial<TransactionInsert>` including `is_internal`, `amount`, and `branch_id` (`src/features/transactions/api.ts:112-122`). `is_internal=true` rows are excluded from every dashboard/report/history total (`2026-03-27_add_is_internal_to_transactions.sql:4-5`; filter at `api.ts:18`).

**Scenario:** a mod flips `is_internal` to `true` on a real expense/revenue (or edits its `amount`, or moves it to another branch) — it vanishes from all finance totals while remaining a valid row. That's financial-statement tampering by a non-admin. **Fix:** column-level policy or a `SECURITY DEFINER` update function whitelisting editable columns; make `is_internal`/`branch_id`/`amount` admin-only.

### H6. Month-boundary date math is off by one day for both branches' timezones [verified]
Dates are written from **local** components but every month-range filter is built with `Date#toISOString()` (**UTC**). For Tunisia (UTC+1) and Libya (UTC+2), local midnight on the 1st is the previous day in UTC, so range starts land on the last day of the prior month.
- `src/features/dashboard/api.ts:35-37, 100-102` — "Recettes/Dépenses ce mois" and category breakdown permanently include the previous month's final day.
- `src/pages/CategoriesPage.tsx:118-123` **[verified]** — worse: "this month" starts on the prior month's last day while "last month" ends the day before that, so that final day is counted in *this* month and *excluded* from *last* month.
- `src/pages/ReportsPage.tsx:149-156` — "Cette année" starts Dec 31 of the prior year; the end bound resolves to *yesterday* between 00:00–00:59 local.

The monthly chart (which buckets by the raw date string) and the KPI strip therefore show **two different numbers for the same month.** **Fix:** build `YYYY-MM-DD` from local components everywhere (the pattern in `src/features/fixed-charges/recurrence.ts:10-19` is already correct).

### H7. Fixed-charge requests are generated only when an admin happens to open the app — end-of-month dues get lost forever [verified]
`src/features/fixed-charges/requests.ts:98-137` generates requests **client-side, only when an approver loads the approval UI** (no cron/edge function). Line 113 forces `generate_days_ahead: 0` (ignoring the DB's 45-day promise), and line 116 discards anything due before the current month.

**Scenario:** rent due on the 31st. No approver opens the app until the 1st. The 31st due date is now `< currentMonthStart` and is filtered out **forever** — never requested, never approved, never becomes an expense. Monthly totals are permanently understated by a full rent payment, with no trace. **Fix:** generate from the last generated due date (or `schedule_start`), not "current month only"; ideally move generation to `pg_cron`/an edge function.

### H8. No CI, no code-splitting — quality is unenforced and the bundle is one 1.2 MB file [verified]
- **No `.github/` — nothing runs lint, typecheck, tests, or build on push.** `package.json`'s `build` is just `vite build` (no `tsc --noEmit`), so type errors can ship. Tests that nobody runs decay.
- **Zero `React.lazy`** — `src/App.tsx:9-24` eagerly imports all 17 pages into one ~1.2 MB JS bundle (recharts, used on 3 pages, and all of Radix are in the login screen's critical path). **Fix:** add a CI workflow (lint + `tsc --noEmit` + vitest + build); route-level `lazy()` + a `manualChunks` split for recharts (roughly halves initial load).

---

## MEDIUM

### M1. Composite FK `ON DELETE SET NULL` will make some deletes fail outright [verified]
`database/2026-05-09_branches_phase3.sql:167-171` — the FK on `(fixed_charge_request_id, branch_id)` uses `ON DELETE SET NULL` with no column list, which nulls **both** columns, including `transactions.branch_id` — which line 50 just made `NOT NULL`. Deleting a `fixed_charge_request` that has an approved transaction (including via the `ON DELETE CASCADE` from deleting a `fixed_charge`, line 195-199) raises a not-null violation and aborts. The intended "unlink the transaction, keep it" never happens. **Fix (Postgres 17 supports it):** `ON DELETE SET NULL (fixed_charge_request_id)`.

### M2. No caching / refetch-everything / race conditions on branch switch [verified]
No react-query/SWR; 45 `useEffect` fetches across 36 files. Navigating between pages refetches everything; every mutation refetches the full list (`HistoryPage.tsx:234`, `ProductsPage.tsx:74/85/97`). Only `BranchProvider` guards against stale responses — **no page does**, so switching the active branch while a slow request is in flight can render another branch's numbers (`DashboardPage.tsx:123-145`, `SalariesPage.tsx:183-219` can even show one employee's payments under another's card). **Fix:** adopt TanStack Query (kills caching, waterfalls, races, and the copy-pasted loading/error boilerplate in one move); add request cancellation in the interim.

### M3. Approve/skip fixed charge is a non-atomic two-step write [verified]
`src/features/fixed-charges/requests.ts:183-239` inserts the transaction, then updates the request status in a *separate* call. If the second fails: the request still shows pending, and "Ignorer cette période" (`skipFixedChargeRequest`, 241-256, which never checks for a linked transaction) can mark it `skipped` **while the expense stays in the ledger** — approvals screen and ledger disagree. Re-approving with a different amount also leaves `approved_amount` out of sync with the actual transaction. **Fix:** single RPC/transaction; skip should refuse when a linked transaction exists.

### M4. One zero-amount fixed charge blocks request generation for the whole branch [verified]
`FixedChargeFormDialog.tsx:186-196` allows `default_amount = 0`; `requests.ts:111-136` then upserts all charges in one statement with `suggested_amount: 0`, violating `CHECK (suggested_amount > 0)` — the **entire batch fails**, no requests generated for any charge, shown only as a generic toast. **Fix:** `min="1"` + validate > 0 on save; filter non-positive amounts before upsert.

### M5. No typed Supabase client — hand-written interfaces drift silently [verified]
`src/lib/supabase.ts:6` calls `createClient` with **no `Database` generic**; every feature hand-writes interfaces and force-casts (`data as X`), with `as any` escape hatches at `loan-contacts/api.ts:60` and `investment-recipients/api.ts:73`. Any column rename/nullability change in Studio compiles fine and fails at runtime. **Fix:** `supabase gen types typescript` + `createClient<Database>` (unblocked once C2 gives a schema source).

### M6. Adding a transaction category means editing 4+ hand-synced places [verified]
A category lives in the DB `CHECK` constraint (`2026-05-10_extend_transactions_category_check.sql` — a drop/recreate that must discover the console-created constraint name at runtime), the `CATEGORIES` array (`transactions/api.ts:3-15`), `categoryConfig` and `categoryCircleColor` (`categories.ts`), *plus* an RLS policy hardcodes `category = 'Charges fixes'` (`branches_phase4.sql`). No lookup table, no compile/deploy check that DB and frontend agree — mismatches fail only at runtime. **Fix:** a `categories` reference table (FK from `transactions.category`) or a Postgres enum + single generated source.

### M7. Token refresh flips the whole app into a loading state every hour [verified]
`AuthProvider.tsx:36-42` fires on `TOKEN_REFRESHED` (~hourly) with a new `user` object reference; `RoleProvider` and `BranchProvider` both key their effects on `[user, ...]`, so both refetch and `BranchProvider` sets `loading=true` — a full-app loading flash mid-session, hourly. **Fix:** key effects on `user?.id`, not the object.

### M8. Errors are swallowed; some totals silently render as 0 on failure [verified]
58 bare `catch {}` across 24 files (error discarded, generic French toast). `CategoriesPage.tsx:218-296` has *no* try/catch (unhandled rejection from a click handler) and its three `Promise.all` results never check `.error`, so on RLS/network failure totals **render as 0 as if real** (`243-269`). `DashboardPage.tsx:147-155` shows a toast then a blank page with no retry. No error-reporting service anywhere — production crashes are invisible to the team. **Fix:** check `.error` on every query, surface real messages, add per-route ErrorBoundaries + an error reporter (e.g. Sentry).

### M9. PWA is half-configured — the app looks online while every write fails [verified]
`vite.config.ts:49-73` enables `VitePWA({ registerType: 'autoUpdate' })` with a manifest but **no workbox config and no registration/update hook** in `src/`. The shell precaches and opens offline, but every Supabase call fails with a generic toast — dangerous for finance (a user may believe a transaction saved). No "new version available" prompt, so a long-lived tab runs a stale bundle. Also `vite.config.ts:56` has committed mojibake: `'SystÃ¨me de suivi financier'` (ships to install prompts). **Fix:** deliberate workbox/offline strategy or drop the PWA; fix the encoding.

### M10. Unindexed FK child columns and hot filter columns [verified]
`transactions` has no index on `employee_id`, `product_id`, `subcategory_id`, `subscription_id`, `loan_contact_id`, so every delete on those parents forces a full transaction scan (RESTRICT check), and `SalariesPage` filters `employee_id` unindexed. No `(branch_id, category, date)` index for the app's hottest filters; `logs` has no `created_at`/`user_id` index behind its paginated `OR` query. Painless now, table-scans at scale. **Fix:** add the missing indexes.

### M11. `logs` grows unbounded with double-JSON payloads and no retention [verified]
`2026-03-28_add_audit_logs.sql` — triggers on 10+ tables store the full row twice as jsonb (`old_data` + `new_data`) on every update, with no retention/partitioning/archival. Combined with M10 the logs page degrades linearly and storage grows forever on fixed Supabase disk. **Fix:** monthly partitioning or a `pg_cron` retention job + a `(branch_id, created_at DESC)` index.

### M12. Amount integrity is enforced only in the browser [verified]
There is **no `CHECK` on `transactions.amount`** (base table predates version control; RLS checks nothing about amount). The approval card's amount `Input` (`FixedChargeRequestCard.tsx:101-123`) sits in a plain `div`, so HTML validation never runs — `Number(amountInput)` accepts `100.555`, `1e5`, etc. Since all display rounds to whole dinars (`format.ts:6-8`), a stored `-100.55` shows as `101` while sums drift from displayed figures. **Fix:** DB `CHECK (amount <> 0)` (and a scale constraint if decimals aren't allowed); real form validation on the approval card.

---

## LOW (worth knowing)

- **`is_internal` semantics are inconsistent** — salary status *excludes* internal payments (so paying a salary as "internal" leaves "Restant: full salary" and re-prefills it → one click double-pays), while loan/investment balances *include* them despite the "not counted in totals" label (`SalariesPage.tsx:133-138`, `loan-contacts/api.ts:46-55`). Pick one semantic per feature. [verified]
- **CSV export rounds and comma-groups amounts** (`ReportsPage.tsx:187-196`) — decimals silently rounded, `1,500` breaks spreadsheet parsing. Export raw values. [verified]
- **God components:** `ReportsPage.tsx` (1,292 lines, 6 sequential fetches re-run on every date-input keystroke), `CategoriesPage.tsx` (1,190 lines, 23 `useState`). [verified]
- **Copy-pasted forms & money logic:** the 8 files in `transactions/forms/` are one component 8×; the amount **sign-flip rule** (the core money-correctness logic) is duplicated in `AddTransactionPage.tsx:95-102` and `EditTransactionDialog.tsx:73-81` — and **untested** (highest-value untested logic in the repo). [verified]
- **`vitest.config.ts:16` excludes `src/features/**/api.ts` from coverage** — hides that all aggregation math is untested. [verified]
- **Editing an approval transaction desyncs `approved_amount`** from the ledger (`EditTransactionDialog` doesn't update the request). [verified]
- **`get_log_users()` exposes every user's email + role to any mod** (`2026-03-28_fix_get_log_users.sql`) — gate on `is_admin()` if mods don't need it. [verified]
- **Reopen-on-delete logic is duplicated** in a DB trigger and the client (`transactions/api.ts:124-157`) — two owners of one invariant. [verified]
- **`index.html:2` is `lang="en"` on a French app**; French strings are riddled with inconsistent accents (`'Transaction supprimee'` vs `'Produit modifié'`); numbers use `en-US` grouping while dates use `fr-TN`. [verified]
- **Committed noise:** `debug-employees.png` (59 KB) and `supabase/.temp/cli-latest` are tracked; `Math.round` display assumes whole dinars though TND/LYD have 3 decimals. [verified]
- **`ProtectedRoute` saves `state.from` but login always redirects to `/`** — dead deep-link-after-login feature; in-flight form input is lost on session expiry. [verified]

---

## Recommended order of attack

1. **H1 → lock `profiles` RLS + revoke column grant — TODAY.** Confirmed live-exploitable; a viewer can self-promote to admin right now. Two SQL statements (above). Do this before anything else, and fix it in the backup schema script too.
2. **C1 → server-side aggregation** — not yet triggered (Tunisia 530/1000), but ship before that count crosses 1,000. The single most important *correctness* fix.
3. **H4 / H3 → rotate the NAVEX password and the weak test-account passwords**; **H2 → separate staging from production.**
4. **C2 → consolidate the backup schema into `supabase/migrations/`** (with H1 fixed) — unblocks staging parity, CI, and typed clients. Downgraded now that a backup exists.
5. **H6 → fix UTC month-boundary math**; **H7/M4 → fix request generation window + zero-amount guard**; **H5 → stop mods editing `is_internal`/`amount`/`branch_id`.**
6. **H8 → add CI + code-split the bundle**; **M1 → fix the `ON DELETE SET NULL` column list.**
7. **M2 → adopt TanStack Query** — collapses a whole class of caching/race/boilerplate findings; **M5 → generate DB types.**

Items H1, C1, C2, H5, H6, H7, M1, M3, M4, M8, M12 directly affect **correctness of money or access** — and H1 is the only one exploitable on production *today*. Prioritize it, then the rest of that set, then maintainability/scale.
