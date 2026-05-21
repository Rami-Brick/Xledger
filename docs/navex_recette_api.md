# NAVEX Expéditeur Portal — Recettes (Payments) Integration Reference

> **Purpose:** This document describes how to programmatically authenticate against the
> NAVEX shipper portal (`app.navex.tn/expediteur`) and retrieve a shipper's payment
> records ("recettes"). The portal exposes **no official API**; this behavior was
> reverse-engineered from the browser's own network traffic. Everything here is
> replicating requests the website already makes for an authenticated user.
>
> **Intended consumer:** an implementer (human or Claude Code) building a service that
> fetches recettes into another application.

---

## Table of Contents

1. [Overview](#1-overview)
2. [Authentication](#2-authentication)
3. [The recette endpoint](#3-the-recette-endpoint)
4. [Response format & HTML structure](#4-response-format--html-structure)
5. [Data model](#5-data-model)
6. [Money & date formats (critical)](#6-money--date-formats-critical)
7. [Per-payment detail endpoint](#7-per-payment-detail-endpoint)
8. [Réception — mark a payment as received (state-changing)](#8-réception--mark-a-payment-as-received-state-changing)
9. [End-to-end algorithm](#9-end-to-end-algorithm)
10. [Error handling & edge cases](#10-error-handling--edge-cases)
11. [Reference request examples](#11-reference-request-examples)
12. [Implementation notes & recommendations](#12-implementation-notes--recommendations)

---

## 1. Overview

| Property | Value |
|---|---|
| Base URL | `https://app.navex.tn/expediteur` |
| Auth model | Server-side PHP session, identified by a `PHPSESSID` cookie |
| Auth tokens | None (no Bearer token, no API key, no CSRF token) |
| Transport | Plain HTML form posts (`application/x-www-form-urlencoded`) |
| Response type | **HTML** (the data must be scraped from a table; there is no JSON) |
| Tech stack (observed) | PHP backend, Bootstrap 4 + jQuery DataTables frontend |

The integration is two steps:

1. **Log in** → obtain an authenticated `PHPSESSID` cookie.
2. **POST to `recette.php`** with a target month + year → receive an HTML page whose
   table contains that month's payments. Parse the table.

Because the response is HTML rather than a structured API, the parser is coupled to the
page's markup and may break if NAVEX changes their template (see §12).

> **Note:** the portal sidebar contains an "API" page at `/expediteur/mes-apis.php`.
> It was not investigated here. If it provides an official key-based API, prefer it over
> the HTML scraping described in this document — it would be far more stable.

---

## 2. Authentication

### 2.1 Flow

Authentication is a standard PHP session login against the `/expediteur/` root
(which resolves to the directory index, effectively `index.php`).

**Step 1 — GET the login page** (issues an initial session cookie):

```
GET https://app.navex.tn/expediteur/
```

The server responds with the login page and a `Set-Cookie: PHPSESSID=...` header.
Keep this cookie; it must be sent on the subsequent POST.

**Step 2 — POST credentials** to the same URL:

```
POST https://app.navex.tn/expediteur/
Content-Type: application/x-www-form-urlencoded

username=<USERNAME>&password=<PASSWORD>
```

- Form fields are exactly `username` and `password`.
- The password must be URL-encoded in the body (e.g. `@` → `%40`).
- There is **no CSRF token or hidden field** to carry over from step 1.
- On success the server keeps you on `/expediteur/` (or redirects to
  `dashboard.php`) and the session associated with `PHPSESSID` becomes authenticated.
- On failure you remain on the login page.

After step 2, the same `PHPSESSID` cookie now represents an authenticated session and
is used for all further requests.

### 2.2 Session characteristics

- **Cookie name:** `PHPSESSID`, scoped to host `app.navex.tn`.
- **Lifetime:** server-controlled PHP session. Treat it as expiring; re-login on
  detecting an unauthenticated response (see §10).
- A client must persist cookies across requests (use a session/cookie jar).

### 2.3 Detecting a successful / live session

There is no status flag in the body, so detect login state by content:

- **Authenticated** pages (e.g. `dashboard.php`, `recette.php`) contain the logout
  link `deconnect.php` and the text `Deconnexion`, plus the sidebar menu.
- **Unauthenticated** responses return the login form instead (no sidebar, no
  `deconnect.php`).

Recommended check: after login, GET `dashboard.php` and assert that `deconnect.php`
appears in the HTML.

---

## 3. The recette endpoint

### 3.1 Request

```
POST https://app.navex.tn/expediteur/recette.php
Content-Type: application/x-www-form-urlencoded
Cookie: PHPSESSID=<authenticated session>

mois=<1-12>&annee=<YYYY>
```

| Field | Type | Notes |
|---|---|---|
| `mois` | integer | Month, **not** zero-padded. `1`–`12`. |
| `annee` | integer | 4-digit year. Portal dropdown offered `2023`–`2029`; the valid range is server-defined and may change. |

- Method: **POST**. (A plain `GET recette.php` returns the page with the filter form
  and typically the current month preselected; the POST is how a specific month/year
  is requested.)
- Requires the authenticated `PHPSESSID` cookie. Without it, the response is the
  login page.
- No other body fields are required. No pagination parameters exist — a month's full
  set of rows is returned at once.

### 3.2 Minimal required headers

In practice only these matter:

- `Content-Type: application/x-www-form-urlencoded`
- `Cookie: PHPSESSID=...`

A realistic `User-Agent` is advisable. The `sec-*`, `accept-language`, `pragma`, and
`cache-control` headers seen in the browser capture are **not** required.

---

## 4. Response format & HTML structure

The response is a complete HTML document (`Content-Type: text/html`). The payment data
lives in a single table:

```html
<table id="bootstrap-data-table-export" class="table table-striped table-bordered">
  <thead>
    <tr>
      <th>Date</th>
      <th>Total</th>
      <th>Mon Compte</th>
      <th>Compte NAVEX</th>
      <th>Retenue</th>
      <th>Extra</th>
      <th>Mode de paiement</th>
      <th>Action</th>
    </tr>
  </thead>
  <tfoot> ... (repeats the header) ... </tfoot>
  <tbody>
    <tr>
      <td>2026-05-21</td>
      <td>164,000 DT</td>
      <td>141,000 DT</td>
      <td>17,000 DT</td>
      <td>&nbsp;</td>           <!-- Retenue (often empty) -->
      <td>&nbsp;</td>           <!-- Extra (often empty) -->
      <td>Espece</td>
      <td>
        <a target="_blank" href="detail_recette.php?id=1624784" class="btn btn-sm btn-primary">Détail</a>
        <a href="recette.php?idrcep=1624784" class="btn btn-sm btn-success">Réception</a>
      </td>
    </tr>
    ...
  </tbody>
</table>
```

### Parsing anchors

- **Locate the table by its `id`:** `bootstrap-data-table-export`. This is the single
  reliable selector.
- **Iterate `<tbody> > <tr>`** for payment rows. Ignore `<thead>` and `<tfoot>`
  (the `<tfoot>` duplicates the column titles — it is NOT a totals row).
- Each data row has **8 `<td>` cells** in fixed column order (see §5).
- The table is enhanced client-side by jQuery DataTables (sorting/Excel/PDF export
  buttons). **None of that matters server-side** — the full data is present in the
  raw HTML you receive; you do not need to execute JavaScript.

> **Important:** the `<tfoot>` contains a second copy of the header labels
> (`Date`, `Total`, …). A naive "last row = totals" assumption is wrong. Parse only
> `<tbody>` rows.

---

## 5. Data model

Column order in each `<tbody>` row:

| # | Column header | Field name (suggested) | Type | Notes |
|---|---|---|---|---|
| 0 | Date | `date` | date (`YYYY-MM-DD`) | Payment date. |
| 1 | Total | `total` | money | Gross amount collected for that day. |
| 2 | Mon Compte | `mon_compte` | money | The shipper's share (what you receive). |
| 3 | Compte NAVEX | `compte_navex` | money | NAVEX's share (fees/commission). |
| 4 | Retenue | `retenue` | money \| null | Withholding. Frequently empty. |
| 5 | Extra | `extra` | money \| null | Extra charges/credits. Frequently empty. |
| 6 | Mode de paiement | `mode_paiement` | string | e.g. `"Espece"` (cash). Other values possible. |
| 7 | Action | — | — | Contains links; extract IDs from here (below). |

From the **Action** cell, extract:

| Field | Source | Notes |
|---|---|---|
| `recette_id` | `href="detail_recette.php?id=<N>"` | Stable numeric ID of the payment record. Present on every row. Use as the primary key. |
| `reception_pending` | presence of `href="recette.php?idrcep=<N>"` | The "Réception" button appears only on rows not yet acknowledged as received. Treat its presence as a boolean flag. The fetcher does not follow this link; marking-as-received is a separate explicit action (see §8). |

### Suggested normalized record (JSON)

```json
{
  "recette_id": 1624784,
  "date": "2026-05-21",
  "total_millimes": 164000,
  "mon_compte_millimes": 141000,
  "compte_navex_millimes": 17000,
  "retenue_millimes": null,
  "extra_millimes": null,
  "mode_paiement": "Espece",
  "reception_pending": true
}
```

(See §6 and §12 for why amounts are recommended to be stored as integer **millimes**.)

---

## 6. Money & date formats (critical)

### 6.1 Dates

Format: **`YYYY-MM-DD`** (ISO-8601 date, e.g. `2026-05-21`). No time component.
Parse directly.

### 6.2 Amounts — Tunisian Dinar (TND)

Amounts are rendered in Tunisian locale formatting with the suffix `DT`:

```
"164,000 DT"      ->  164.000 TND
"99,000 DT"       ->  99.000 TND
"84,500 DT"       ->  84.500 TND
"3 535,000 DT"    ->  3535.000 TND
"6 012,998 DT"    ->  6012.998 TND
""  /  "&nbsp;"   ->  null (empty cell)
```

Rules:

- **Comma `,` is the decimal separator.**
- **Space is the thousands separator.** It may be a normal space or a non-breaking
  space (`\u00A0` / `&nbsp;`) — handle both.
- There are always **3 decimal places**: the Tunisian Dinar subdivides into
  **1000 millimes**, so `,998` means 998 millimes.
- Trailing ` DT` literal suffix.
- Empty cells contain only whitespace / `&nbsp;` and should map to `null`
  (distinct from `0`).

### 6.3 Parsing algorithm

```
function parse_amount(raw):
    t = raw.replace('\u00A0', ' ').strip()
    t = t.remove_suffix('DT').strip()
    if t == '': return null
    t = t.remove_all(' ')          # strip thousands separators
    t = t.replace(',', '.')        # decimal comma -> dot
    return parse_decimal(t)        # e.g. 6012.998
```

To get integer **millimes** (recommended, avoids floating-point error):

```
millimes = round(parse_decimal(t) * 1000)
# or: strip separators, split on ',', millimes = int(intpart) * 1000 + int(decpart)
```

---

## 7. Per-payment detail endpoint

Each row links to a detail page:

```
GET https://app.navex.tn/expediteur/detail_recette.php?id=<recette_id>
```

- Returns the breakdown of individual parcels/COD amounts that make up that day's
  payment (HTML, same auth/session as everything else).
- The exact table structure of this page was **not captured** for this document. If
  per-parcel reconciliation is required, capture one such page's HTML and document its
  table the same way §4 documents the summary table.
- This is a **safe, read-only GET**.

---

## 8. Réception — mark a payment as received (state-changing)

This is the **"Réception"** action — the green button in the Action column. It
acknowledges that the shipper has received the payment. It is a **write / state-changing
operation**, so it is documented separately from the read-only data fetch and must be
treated with more care.

### 8.1 Request

```
GET https://app.navex.tn/expediteur/recette.php?idrcep=<recette_id>
```

| Field | Type | Notes |
|---|---|---|
| `idrcep` | integer | The `recette_id` of the payment to mark received (same ID used by `detail_recette.php?id=`). |

- Method: **GET** (the action is a plain link; clicking it just navigates to this URL).
- Requires the authenticated `PHPSESSID` cookie.
- **No confirmation step and no request body.** Hitting the URL performs the action
  immediately — there is no "are you sure?" round-trip on the server side.

### 8.2 Observed behavior

- The response is the **recette page HTML** (the list reloads) with a **success
  message** ("vous avez reçu" / "you have received") shown to the user.
- After the action, the **Réception button disappears from that row** — the row then
  shows only the "Détail" button. The `recette.php?idrcep=...` link is no longer
  present for that `recette_id`.
- The action is effectively **idempotent in effect**: once received, the button is
  gone, so it cannot be re-triggered from the UI. (Behavior of re-requesting the URL
  manually for an already-received ID is unspecified; do not rely on it — gate on the
  `reception_pending` flag instead.)

### 8.3 How to verify success programmatically

Do **not** rely on scraping the success-message text (its markup is unconfirmed and may
be a transient/JS popup). Instead use the durable signal the UI itself uses:

1. Perform `GET recette.php?idrcep=<id>`.
2. Re-fetch the payment's month via `POST recette.php` (`mois`,`annee`) — see §3.
3. Find the row for `<id>` and confirm `reception_pending` is now **false**
   (the `recette.php?idrcep=` link is absent). That is the authoritative confirmation.

> Note: the `idrcep` GET response reloads `recette.php` in its *default* view (typically
> the current month). If the marked payment belongs to a different month, it may not be
> visible in that response — which is why verification should explicitly re-POST the
> payment's own `mois`/`annee` rather than parsing the immediate response.

### 8.4 Safety requirements for implementers

> **This is real money-handling state. Build it defensively:**
>
> - **Never** call `idrcep` from the data-fetch / polling loop. The fetcher (§9) stays
>   strictly read-only. Reception is a separate, explicit code path.
> - Trigger it only from a **deliberate, user-initiated** action in your app — not
>   automatically, not on a schedule.
> - Process **one `recette_id` at a time** and verify (§8.3) before moving on.
> - Gate every call on `reception_pending == true` for that ID (don't fire on rows that
>   are already received).
> - Confirm with NAVEX whether marking-as-received is reversible before doing it in
>   bulk; design for the assumption that it is **not** reversible.
> - Log every reception action (id, timestamp, before/after state) for auditability.

### 8.5 Other sidebar endpoints

Other navigation links (`commande.php`, `pickup1.php`, `manifeste.php`,
`importer.php`, etc.) are unrelated to recettes and out of scope; several are
write/create actions and should not be invoked by a payments integration unless
explicitly designed for.

---

## 9. End-to-end algorithm

```
INPUT: username, password, list of (month, year) targets

1. session = new HTTP client with a persistent cookie jar
2. GET  {BASE}/                      # obtain initial PHPSESSID
3. POST {BASE}/                      # body: username=...&password=...
   - verify login: GET {BASE}/dashboard.php must contain "deconnect.php"
   - else -> abort: invalid credentials
4. results = []
   for each (mois, annee) in targets:
       a. POST {BASE}/recette.php    # body: mois=<m>&annee=<y>
       b. if response is the login page (no table) -> session expired:
              re-run step 2-3 once, then retry; if still failing -> abort
       c. locate <table id="bootstrap-data-table-export">
       d. for each <tbody><tr> with >=7 <td>:
              - parse columns per §5
              - parse amounts per §6, dates per §6.1
              - extract recette_id and reception_pending from the Action cell
              - append normalized record to results
5. de-duplicate by recette_id (a payment is uniquely identified by it)
6. OUTPUT results
```

---

## 10. Error handling & edge cases

| Situation | How it manifests | Handling |
|---|---|---|
| **Session expired / not logged in** | `recette.php` returns the login form; the table `#bootstrap-data-table-export` is absent. | Detect "table not found", re-authenticate once, retry. If still absent, fail loudly. |
| **Wrong credentials** | After POST login, `dashboard.php` lacks `deconnect.php`. | Abort with a clear "login failed" error. |
| **Month with no payments** | Table exists but `<tbody>` has no rows. | Return an empty list for that month — not an error. |
| **Empty Retenue / Extra cells** | `<td>` contains only whitespace / `&nbsp;`. | Map to `null`, not `0`. |
| **Non-breaking spaces in amounts** | `"3\u00A0535,000 DT"`. | Normalize `\u00A0` → space before stripping. |
| **Markup changes by NAVEX** | Selector no longer matches; zero rows parsed from a non-empty account. | Treat "0 rows but page looks logged in" as suspicious; log/alert rather than silently writing empty data. |
| **Row with fewer cells than expected** | Malformed/edge row. | Skip rows with `< 7` `<td>` cells. |
| **HTTP errors / timeouts** | 5xx, network failure. | Retry with backoff; surface after N attempts. |

### Politeness / rate limiting

This is a small business portal, not a high-capacity API. Be considerate:

- Reuse a single authenticated session for all months in a run (one login per run).
- Add a short delay between month requests if pulling many.
- Avoid tight polling loops; poll at a sensible cadence (e.g. a few times per day).

---

## 11. Reference request examples

These mirror exactly what the browser sent; reproduce the same shape from any HTTP
client. Replace placeholders; never hard-code the password in source — read it from a
secret/env var.

### 11.1 Login (two steps)

```bash
# Step 1: get the login page + initial session cookie
curl -s -c cookies.txt "https://app.navex.tn/expediteur/" -o /dev/null

# Step 2: authenticate (password must be URL-encoded; @ -> %40)
curl -s -b cookies.txt -c cookies.txt \
  -H "Content-Type: application/x-www-form-urlencoded" \
  --data "username=<USERNAME>&password=<URL_ENCODED_PASSWORD>" \
  "https://app.navex.tn/expediteur/" -o /dev/null
```

### 11.2 Fetch one month of recettes

```bash
curl -s -b cookies.txt \
  -H "Content-Type: application/x-www-form-urlencoded" \
  --data "mois=5&annee=2026" \
  "https://app.navex.tn/expediteur/recette.php"
# -> returns the HTML page; parse table#bootstrap-data-table-export
```

### 11.4 Mark a payment as received (write action — see §8)

```bash
curl -s -b cookies.txt \
  "https://app.navex.tn/expediteur/recette.php?idrcep=1619859"
# performs the action immediately (no confirmation). Then verify by re-fetching
# the payment's month (11.2) and confirming its Réception link is gone.
```

### 11.3 Original browser captures (for reference)

**Login page load (GET):**
```
GET https://app.navex.tn/expediteur/
credentials: include
```

**Login submit (POST):**
```
POST https://app.navex.tn/expediteur/
content-type: application/x-www-form-urlencoded
body: username=<USERNAME>&password=<URL_ENCODED_PASSWORD>
credentials: include
```

**Recette fetch (POST):**
```
POST https://app.navex.tn/expediteur/recette.php
content-type: application/x-www-form-urlencoded
referrer: https://app.navex.tn/expediteur/recette.php
body: mois=5&annee=2026
credentials: include
```

---

## 12. Implementation notes & recommendations

- **Store money as integer millimes** (`int`), not floats. `6 012,998 DT` → `6012998`
  millimes. This avoids binary floating-point rounding errors on sums. Convert to a
  display string (`"6 012,998 DT"`) only at the presentation layer. If a decimal type
  is preferred, use a fixed-precision `Decimal`, never `float`.

- **Primary key = `recette_id`** (from `detail_recette.php?id=`). Use it to
  de-duplicate and to upsert idempotently when re-fetching overlapping months.

- **Idempotent syncing:** when re-running for a month, upsert by `recette_id` so
  repeated runs don't create duplicates. Amounts for an existing record can change if
  NAVEX adjusts a day (rare but possible), so update-on-conflict is safer than
  insert-only.

- **Treat the parser as fragile** and isolate it behind a single function/module. Add
  a sanity check: a logged-in response that yields zero rows for a month you expect to
  have data should raise an alert, not silently persist emptiness.

- **Keep the fetcher read-only; isolate the one write action.** The data-fetch path
  must only issue requests for *reading* (`/`, `dashboard.php`, `recette.php` with
  `mois`/`annee`, `detail_recette.php?id=`). The single state-changing call,
  `recette.php?idrcep=` (§8), must live in a separate, explicitly user-initiated code
  path — never in the polling/fetch loop, and gated on `reception_pending`.

- **Secrets:** read credentials from environment variables or a secret manager. Do not
  commit them. Rotate the portal password if it has ever been exposed.

- **Locale:** the portal UI is French; column headers and values (`Espece`, etc.) are
  French. Normalize/translate at your application layer if needed.

- **Prefer an official API if one exists:** check `/expediteur/mes-apis.php`. A
  token-based API would remove the HTML-scraping fragility entirely and should be the
  preferred integration path if available.

---

*Document scope: authentication, recette listing, and the réception (mark-as-received)
action — reverse-engineered from observed browser traffic and the returned HTML of
`recette.php`. The `detail_recette.php` internal structure and the `mes-apis.php` API
page are noted but not fully specified.*
