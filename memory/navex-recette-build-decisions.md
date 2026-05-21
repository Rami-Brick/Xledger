---
name: navex-recette-build-decisions
description: Build-time decisions for the NAVEX-assisted recettes picker feature (deploy path, réception risk, build scope)
metadata:
  type: project
---

The NAVEX-assisted recettes entry feature is fully designed (planning only, nothing built yet as of 2026-05-21). Design lives in two repo docs: `docs/navex_recette_feature_plan.md` (the agreed implementation plan) and `docs/navex_recette_api.md` (reverse-engineered NAVEX portal API). Read those for the full design — not duplicated here.

When the build session starts, these three execution decisions were confirmed by the user (2026-05-21) and are NOT in the plan docs:

1. **Deploy path = Supabase MCP tools.** Use the connected Supabase MCP server (`deploy_edge_function`, etc.) from the session to deploy the `navex-recettes` edge function. `.mcp.json` already configures the Supabase MCP server (`https://mcp.supabase.com/mcp`). Still need to ask the user for the project ref and have them set `NAVEX_USERNAME`/`NAVEX_PASSWORD` secrets — credentials must NOT pass through chat.

2. **Réception = auto-fire on save (as planned).** After a successful Xledger save, automatically fire NAVEX réception (`recette.php?idrcep=`) + verify, with honest toasts. User is comfortable with this even though reversibility of the réception write is not formally confirmed. Keep it on the separate, gated, verified path the plan/api-doc §8 describes — never in a loop or fetch path.

3. **Build scope = pure logic first.** First increment: build `parse.ts` (amount parsing → millimes, `floorToNearest10`, table parsing, 7-day window selection) + Vitest/deno tests against HTML fixtures. No network, no NAVEX, no deploy, no UI until the fragile core is validated.

**Why:** these set the *how* for a feature whose *what* is already documented; capturing them prevents re-litigating in the build session.
**How to apply:** when the user says "build the NAVEX feature" (or similar), start with item 3 (parse.ts + tests), follow the plan doc for everything else, and apply items 1–2 at deploy/wiring time. Build on a feature branch off `master` (repo was on `libya-branch`).
