# NAVEX-Assisted Recettes Entry — Implementation Plan

> **Status:** Planning only. Nothing has been built. This document is the agreed design,
> ready to implement in a later session.
>
> **Companion doc:** [`navex_recette_api.md`](./navex_recette_api.md) — the reverse-engineered
> NAVEX portal API reference this feature is built on. Section references below (§2, §6, §8, …)
> point into that document.

---

## 1. Goal

Make logging a NAVEX recette fast and mistake-free. Today the user manually types the
delivery company name, picks a date, and types the amount for every payment. Instead:

1. In the **add Recettes entry** flow, the user picks a **delivery company** (NAVEX first).
2. For NAVEX, the app fetches its **pending** payments — the ones still showing the
   "Réception" button (i.e. not yet acknowledged as received).
3. Each is shown with its **date** and **Mon Compte amount** (the user's share).
4. The user **clicks one** → the entry form auto-fills (date + amount + description "NAVEX").
5. The user **saves**. The app writes the Xledger entry, then marks that payment as
   received on NAVEX so it won't appear again.

This is an **assisted entry picker**, not a bulk importer and not a background sync.
One payment at a time, always user-initiated.

---

## 2. Decisions (all confirmed with the user)

| Topic | Decision |
|---|---|
| Which amount becomes the entry | **Mon Compte** (the shipper's share / what you receive). |
| Trigger | **Pick-from-list inside the add-entry flow.** Manual, user in control, one at a time. |
| Granularity | **One NAVEX day-row → one Recettes entry** (matches how the user logs today). |
| Multiple providers | **Yes** — NAVEX is the first of several. Design provider-agnostic; NAVEX is one adapter. |
| Amount rounding | **Floor to the nearest 10 dinars.** `164,000 → 160`, `1153,500 → 1150`, `99,000 → 90`. Not normal rounding — always drop *down* to the lower multiple of 10. |
| Money storage | **Whole dinars** (unchanged from current app behavior — no decimals/millimes stored). |
| Review step | No separate bulk-review screen. The "list → pick one → confirm by saving" *is* the review. |
| Save order | **Xledger first, then NAVEX Réception.** Entry integrity wins; partial failure must be visible and recoverable. |
| Mark-as-received | **Yes** — saving a picked payment also fires Réception on NAVEX so it disappears from the pending list. |
| Fallback | If NAVEX can't be reached, the form stays usable for **manual entry exactly as today**. The picker never blocks. |
| Server location | **Supabase Edge Function** (Deno). Cleanest fit; no new infra; NAVEX password lives only as a function secret. |
| Duplicate tracking | **Minimal** — rely on NAVEX's pending flag as the source of truth. **No new DB column.** (See §4.) |
| Scan window | **Last 7 days** (implemented as "fetch the month(s) covering the last 7 days, then filter rows by date". See §6.) |

---

## 3. Why this needs a server-side component (the core constraint)

The Xledger frontend is 100% client-side (React + Vite talking directly to Supabase).
It **cannot** call the NAVEX portal directly, for two independent reasons:

1. **CORS.** Browsers forbid JavaScript served from one site (Xledger) from reading
   responses from another site (`app.navex.tn`) unless that site opts in. NAVEX is a
   private portal and never does. The browser itself blocks the response — there is no
   client-side flag to bypass this. (A `curl`/script on a machine has no browser and no
   CORS, which is why scripts work and browser code doesn't.)
2. **Credential exposure.** Fetching requires logging into NAVEX with a username/password.
   Anything the browser runs, a user can read. The NAVEX password must never live in
   client-side code.

Therefore the login + scrape + receive logic lives in a **Supabase Edge Function**
(server-side Deno). The browser calls *our* function; the function talks to NAVEX. The
NAVEX password is a Supabase secret, never shipped to the client.

`supabase/config.toml` already has `[edge_runtime] enabled = true` (Deno 2), and the
Supabase CLI is initialized (the `supabase/` directory exists), so the groundwork is in place.
No `supabase/functions/` directory exists yet — this feature creates the first one.

---

## 4. Database

**No schema change.** Per the "keep it minimal" decision, we do **not** add a
`navex_recette_id` column to `transactions`. Duplicate prevention relies entirely on
NAVEX's own state: a payment that still shows the **Réception** button is "not yet logged";
once we mark it received, it disappears from the pending list and therefore can't be
picked again.

> **Trade-off accepted:** if a Réception call fails after the Xledger entry is saved (see §8),
> that payment will reappear in the picker and *could* be logged twice. This is surfaced to
> the user with a clear warning at save time, so it is visible and recoverable (delete one of
> the two entries). This was chosen over adding a tracking column for simplicity.
>
> If duplicate-safety ever becomes a problem in practice, the fallback is to add a nullable
> `transactions.navex_recette_id bigint` with a partial unique index on
> `(branch_id, navex_recette_id)`. Noted here so it's easy to revisit; **not** part of the
> initial build.

---

## 5. Edge Function — `supabase/functions/navex-recettes/`

One function, two actions, so a single module owns all NAVEX communication.

### Files

| File | Responsibility |
|---|---|
| `index.ts` | HTTP entry point. Verifies the caller's Supabase JWT, routes on `action`, returns JSON. CORS headers for the browser → function call. |
| `navex.ts` | The NAVEX client: login (session/cookie), fetch a month, mark-received, verify. **The fragile, NAVEX-coupled part — isolated here per api-doc §12.** |
| `parse.ts` | Pure functions: HTML table parsing, amount parsing (→ millimes), `floorToNearest10`, date handling. No network. Unit-testable in isolation. |

### Secrets (set via `supabase secrets set`, never committed)

- `NAVEX_USERNAME`
- `NAVEX_PASSWORD`

### Request / response contract

```
POST /functions/v1/navex-recettes
Authorization: Bearer <Supabase user JWT>   // attached automatically by supabase-js
Content-Type: application/json
```

**Action `list`** — return pending payments from the last 7 days:
```jsonc
// request
{ "action": "list" }

// response
{
  "payments": [
    {
      "recette_id": 1624784,
      "date": "2026-05-21",
      "mon_compte_millimes": 141000,   // exact, for reference/display
      "mon_compte_floored": 140,        // dinars, floored to nearest 10 → goes into the entry
      "reception_pending": true
    }
    // ...
  ],
  "warning": null    // or a string if login looked OK but parsing found nothing (see §10 of api doc)
}
```

**Action `receive`** — mark one payment received and verify:
```jsonc
// request
{ "action": "receive", "recette_id": 1624784 }

// response
{ "received": true }                                  // verified gone from pending
{ "received": false, "reason": "verification_failed" } // fired but still shows pending
```

### Behavior details (mapped to the api doc)

- **Login** (api §2): `GET /expediteur/` to seed `PHPSESSID`, then `POST /expediteur/` with
  `username` + `password` (URL-encoded body). Deno's `fetch` has no cookie jar, so the
  function extracts the `Set-Cookie: PHPSESSID=...` value and re-sends it on every
  subsequent request manually. Verify login by asserting the response HTML contains
  `deconnect.php` (api §2.3).
- **List** (api §3 + §6): NAVEX's `recette.php` only accepts `mois` + `annee` — there is
  **no "last N days" parameter**. So:
  1. Determine which month(s) cover the last 7 days. Normally just the **current month**;
     also fetch the **previous month** when today is within the first 7 days of a new month
     (so the window doesn't fall off the start of the month).
  2. `POST recette.php` with `mois`/`annee` for each needed month.
  3. Parse rows, keep only `reception_pending === true`, then **filter to `date >= today − 7 days`**.
  This yields exactly "pending payments from the last 7 days" while only ever fetching 1–2 months.
- **Parse** (api §4–§6): locate `<table id="bootstrap-data-table-export">`; iterate
  `<tbody> > <tr>`; **ignore `<tfoot>`** (it duplicates the header — not a totals row);
  skip rows with `< 7` `<td>`. Extract `recette_id` from `detail_recette.php?id=<N>` and
  `reception_pending` from the presence of `recette.php?idrcep=<N>`. Use **`deno-dom`** for
  HTML parsing (standard for Supabase Edge Functions).
- **Amounts** (api §6.3): parse `"3 535,000 DT"` → strip ` DT`, normalize ` `→space,
  remove spaces (thousands sep), `,`→`.` → millimes (integer). Empty / `&nbsp;` → `null`.
- **Floor rule** (the entry amount): from millimes to whole dinars floored to nearest 10:
  ```ts
  // 1153500 millimes → 1150 ; 164000 → 160 ; 99000 → 90
  export function floorToNearest10(millimes: number): number {
    const dinars = Math.floor(millimes / 1000)  // drop millimes: 1153
    return Math.floor(dinars / 10) * 10          // floor to 10s: 1150
  }
  ```
- **Receive** (api §8): `GET recette.php?idrcep=<id>`. Then **verify** (api §8.3): re-`POST`
  that payment's own `mois`/`annee` and confirm its `recette.php?idrcep=` link is gone.
  Return `received: true` only on confirmed disappearance. Process one id at a time.
- **Sanity guard** (api §10/§12): if login succeeded (page has `deconnect.php`) but zero rows
  were parsed, return a non-null `warning` rather than an empty list that looks like
  "no payments" — so the UI can distinguish "NAVEX unreadable" from "genuinely nothing pending."
- **Politeness** (api §10): reuse one authenticated session per invocation; small delay
  between the 1–2 month fetches.

---

## 6. "Last 7 days" — exact semantics

The user asked to scan **the last 7 days**, not by month. Because the NAVEX endpoint is
month-keyed (api §3.1), this is implemented as:

> Fetch the month (and, near a month boundary, the previous month) that contains the last
> 7 calendar days, parse all rows, then keep only rows whose `date` is within
> `[today − 7 days, today]` **and** `reception_pending === true`.

Result: the picker shows recent, still-unreceived payments only — short list, fast fetch.
The 7-day window is a single constant in `navex.ts` so it can be tuned later.

---

## 7. Frontend — data layer (`src/features/navex/`)

New feature folder mirroring the existing `src/features/*/api.ts` pattern. Uses the shared
client from [`src/lib/supabase.ts`](../src/lib/supabase.ts); `supabase.functions.invoke`
attaches the logged-in user's JWT automatically (that is the function's authorization).

**`src/features/navex/api.ts`**
```ts
import { supabase } from '@/lib/supabase'

export interface NavexPayment {
  recette_id: number
  date: string                 // YYYY-MM-DD
  mon_compte_floored: number   // dinars, floored to nearest 10 — the entry amount
  mon_compte_millimes: number  // exact, for optional display
  reception_pending: boolean
}

export async function listNavexPending(): Promise<NavexPayment[]> {
  const { data, error } = await supabase.functions.invoke('navex-recettes', {
    body: { action: 'list' },
  })
  if (error) throw error
  return data.payments as NavexPayment[]
}

export async function markNavexReceived(recetteId: number): Promise<boolean> {
  const { data, error } = await supabase.functions.invoke('navex-recettes', {
    body: { action: 'receive', recette_id: recetteId },
  })
  if (error) throw error
  return data.received as boolean
}
```

---

## 8. Frontend — the picker UI

### Provider registry (provider-agnostic per the "several companies" decision)

**`src/features/navex/providers.ts`**
```ts
export interface DeliveryProvider {
  id: string          // 'navex'
  label: string       // 'NAVEX'
  branchSlug: string  // 'tunisia' — provider only offered when this branch is active
}

export const DELIVERY_PROVIDERS: DeliveryProvider[] = [
  { id: 'navex', label: 'NAVEX', branchSlug: 'tunisia' },
]
```
Adding a future company = one entry here + its own Edge Function adapter. The UI does not change.

### Picker component

**`src/features/navex/NavexRecettePicker.tsx`** — rendered inside the Recettes form area:

- Shows a "Société de livraison" selector listing only providers whose `branchSlug` matches
  the active branch (`useBranch().activeBranch.slug`). NAVEX appears only on the **Tunisia**
  branch. If no provider matches the active branch, the picker renders nothing and the normal
  manual form is shown.
- On selecting NAVEX → calls `listNavexPending()`, shows a loading state, then a scrollable
  list of pending payments. Each row shows the **date** and `formatAmount(mon_compte_floored)`
  via the existing [`useCurrency()`](../src/features/branches/useCurrency.ts) hook (renders
  e.g. `140 TND`).
- Clicking a row lifts `{ date, amount: mon_compte_floored, recette_id }` to the parent.
- **Fallback (required):** on fetch error, show an inline notice
  (`NAVEX indisponible — saisie manuelle`) and leave the manual form fully usable. Never blocks.

### Wiring into the existing add page

Hook point: the `case 'Recettes'` branch in
[`src/pages/AddTransactionPage.tsx`](../src/pages/AddTransactionPage.tsx) (~line 212).

The integration reuses what already exists:
- `SimpleForm` already accepts `initialData` (`src/features/transactions/forms/SimpleForm.tsx`),
  so a picked payment pre-fills it with no change to the form internals.
- The page already owns `date` via `setDate` (`AddTransactionPage.tsx` ~line 59).

Steps:
1. Render `<NavexRecettePicker>` above `<SimpleForm>` in the Recettes case only.
2. On pick: call `setDate(payment.date)` and pass
   `initialData={{ amount: payment.mon_compte_floored, description: 'NAVEX' }}` to `SimpleForm`;
   stash the picked `recette_id` in page state.
3. Override the Recettes submit so that after the existing save succeeds, it fires the NAVEX
   mark-received (see save flow below).

### Save flow ("Xledger first, then NAVEX")

Extends the existing `handleSubmit` in `AddTransactionPage.tsx` (~line 75). The existing
`createTransaction` call (`src/features/transactions/api.ts:62`) is unchanged.

```
1. createTransaction({ ...Recettes entry... })          // (A) existing path
     - on failure: existing error toast → STOP. Nothing is fired on NAVEX.
2. if this entry came from a NAVEX pick:
     received = await markNavexReceived(recette_id)      // (B)
       - received === true  → success toast:
            "Recette enregistrée et reçue sur NAVEX"
       - received === false → WARNING toast:
            "Enregistrée ici, mais non marquée reçue sur NAVEX —
             elle réapparaîtra dans la liste"
   else (manual entry):
     existing success toast, unchanged
```

- The **entry is sacred**: only saved if the DB write truly succeeds.
- The **NAVEX mark is best-effort with verification** and always honestly reported.
- **Manual (non-NAVEX) Recettes entries are completely unaffected.**

---

## 9. Testing

- **Unit (Vitest — already configured in the repo):**
  - `parse.ts`: amount parser against api §6 examples (incl. non-breaking spaces,
    `&nbsp;`/empty → `null`); `floorToNearest10` against the confirmed examples
    (`164000→160`, `1153500→1150`, `99000→90`); table parsing against saved HTML fixtures
    (normal row, empty `<tbody>`, `<tfoot>` ignored, `<7` cells skipped).
  - "last 7 days" date-window selection logic (incl. the first-of-month boundary case).
- **Edge Function:** `deno test` for the pure parser; manual `supabase functions serve`
  against a saved NAVEX HTML sample to exercise the client without hammering the portal.
- **Manual E2E (dev, real credentials):** list → pick → save → confirm the entry appears in
  Xledger and the payment disappears from the NAVEX pending list. Verify the fallback path by
  simulating a fetch failure.

---

## 10. Setup / deploy steps (one-time — defer until ready to build)

1. Install the Supabase CLI (the repo has `supabase/config.toml` but no functions yet).
2. `supabase link --project-ref <ref>` — connect to the hosted project.
3. `supabase secrets set NAVEX_USERNAME=... NAVEX_PASSWORD=...`
4. `supabase functions deploy navex-recettes`
5. (No SQL migration needed — see §4, no schema change.)

**Optional, recommended:** add the official **Supabase MCP server** to Claude Code so the
assistant can inspect the project, manage secrets, and deploy directly (less manual back-and-forth).

Build on a **feature branch** off `master` (the repo is currently on `libya-branch`).

---

## 11. Explicitly out of scope (for this build)

- No scheduler / automatic background sync — the picker is always user-initiated.
- No bulk import — one payment at a time.
- No `detail_recette.php` per-parcel parsing — only the day-level Mon Compte amount is needed.
- No NAVEX credentials anywhere client-side — only as Edge Function secrets.
- No `navex_recette_id` DB column (see §4 for the revisit path if ever needed).

---

## 12. Risks & notes

- **Scraper fragility (api §12):** the parser is coupled to NAVEX's HTML. If NAVEX
  redesigns `recette.php`, the parser breaks. Mitigations: isolate parsing in `parse.ts`,
  keep the sanity guard (logged-in but zero rows ⇒ warning, not silent empty), and unit-test
  against fixtures so a markup change is caught quickly.
- **Réception is a money-state write (api §8):** kept on a separate, explicit, user-initiated
  path; gated on the payment being pending; verified after firing; never run in a loop or on a
  schedule.
- **Cold starts:** an Edge Function idle for a while takes ~1–2s on first call. Irrelevant for
  an occasional button press.
- **Edge Functions availability:** included on all Supabase plans (incl. free tier); a button
  pressed a few times a day is far within free limits.
