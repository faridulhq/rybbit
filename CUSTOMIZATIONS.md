# Customizations (divergence map from upstream Rybbit)

Every upstream file we have modified **in place**, and why. This is the merge-conflict map used
during upstream updates — see `/FORK_MAINTENANCE.md`. Update this whenever you edit an upstream file.
New modules under `server/src/custom/` and `client/src/custom/` do NOT need to be listed here
(they never conflict).

## Custom features (whole features we built — upstream has none of these)

### Heatmaps (our feature — commit `329cc83d` "Add heatmaps feature M0–M4" + follow-ups)
Upstream Rybbit has **no** heatmaps. Do NOT move this into `custom/` — its own code already lives
in dedicated directories upstream never uses (so they can't conflict), and moving it would be a
huge risky diff for zero merge-safety gain. What DOES matter for merges are the shared upstream
files it hooks into — **protect these during any upstream merge**:

Self-contained (conflict-proof, leave as-is): `server/src/api/heatmap/**`, `server/src/types/heatmap.ts`,
`server/src/services/tracker/heatmapQueue.ts`, `server/src/analytics-script/heatmapTracking.ts`,
`server/src/analytics-script/heatmapSnapshot.ts`, `server/src/db/clickhouse/schema/heatmaps.ts`,
`client/src/app/[site]/heatmaps/**`,
`client/src/lib/heatmap/**`, `client/src/api/analytics/hooks/heatmap/**`, `client/src/api/analytics/endpoints/heatmap.ts`.
These files are conflict-proof but not break-proof: v2.9.1 made `buildApiParams`'s `timeZone` option
required (previously optional/read from the store internally), which broke `useHeatmap.ts`'s 6
`buildApiParams(time, { filters })` calls at compile time. Fixed by adding `useTimezone()` and
passing `{ timeZone, filters }`, matching the pattern `useAnalyticsQuery.ts` already used.

Shared upstream files heatmap edits IN PLACE (the real conflict surface):
| File | Heatmap hook |
|---|---|
| `server/src/api/routes.ts` | heatmap GET routes (after goals, via `publicAnalyticsRead`) + the two public record POSTs (`publicRoute`), all `// CUSTOM`. **v2.10.0 moved route registration out of `server/src/index.ts` into this new file and made every route declare `config.access`** — the server refuses to boot an undeclared route. `server/src/api/__snapshots__/routes.test.ts.snap` pins the whole route table and carries our 13 extra rows (8 heatmap, 2 record, 3 Mailbo); after a merge regenerate with `cd server && npx vitest run src/api/routes.test.ts -u` and confirm the diff is ONLY our rows |
| `server/src/db/postgres/schema.ts` | heatmap tables/columns |
| `server/src/db/clickhouse/clickhouse.ts` | ONE line: `await initializeHeatmapTables(); // CUSTOM`. v2.8.0 split this file into `schema/{core,cloud,liteDashboard}.ts`; our DDL moved to its own `schema/heatmaps.ts` so only the dispatcher call remains. v2.10.0 requires every `DateTime` column to declare `'UTC'` (`clickhouse.test.ts` enforces it and upstream's `ensureUtcTimeColumns` heals old tables at startup): `schema/heatmaps.ts` declares `DateTime('UTC')` and calls `ensureUtcTimeColumns` for both of our tables itself (own file, no upstream edit). `captured_at`'s `DEFAULT now()` is restated in that call so the `MODIFY COLUMN` cannot drop it — without it rows would get 1970 and the 90-day TTL would delete them |
| `server/src/lib/siteConfig.ts` | per-site heatmap enable flag. v2.9.1 removed `getConfig()`'s own inline `SiteConfigData` builder in favor of delegating to the shared `loadSiteConfig()` (used by every read path) — our two heatmap fields must be defaulted there, not in `getConfig()` |
| `server/src/lib/cors.ts` | CORS for heatmap capture endpoints |
| `server/src/analytics-script/{index,config,types}.ts` | injects heatmap tracking into the tracking script |
| `server/src/api/sites/{getSite,getTrackingConfig,updateSiteConfig}.ts` | heatmap site-config toggles. v2.9.1 dropped `getTrackingConfig.ts`'s redundant `\|\| false` / `?? 100` re-defaulting for every field (including ours) since `siteConfig.ts` now defaults once at the source — keep our two fields undefaulted here too, matching the sibling fields |
| `server/src/services/sites/siteConfigurationLifecycle.ts` | v2.8.0 moved the site-update body here — `enableHeatmaps`/`heatmapSampleRate` must be in BOTH `UpdateSiteConfigurationInput` and `DIRECT_UPDATE_FIELDS`, or the toggles silently no-op |
| `server/src/lib/auth-utils.test.ts` | pglite fixture hand-writes the `sites` CREATE TABLE; needs our two heatmap columns or 27 tests fail |
| `client/src/app/[site]/components/Sidebar/Sidebar.tsx` | Heatmaps nav item |
| `client/src/components/SiteSettings/TrackingTab.tsx` | heatmap enable toggle UI |
| `client/src/lib/filterGroups.ts`, `client/src/app/[site]/components/SubHeader/Export/exportCsv.ts` | smaller touches |

Deploy default image tag is `heatmap`; health check verifies `heatmap_events` / `heatmap_snapshots` tables exist.

Drizzle migration: our heatmap columns live in `server/drizzle/0025_add_heatmaps.sql` (idempotent
`IF NOT EXISTS`). It has been renumbered four times by upstream collisions: `0009` → `0010` (v2.7.0)
→ `0014` (v2.8.0, which shipped its own 0010–0013) → `0020` (v2.9.1, which shipped its own 0014–0019)
→ `0025` (v2.10.0, which shipped its own 0020–0024). The renumber recipe, each time:

1. Take upstream's colliding snapshot/journal (`git checkout --theirs meta/00NN_snapshot.json`,
   `git show vX.Y.Z:server/drizzle/meta/_journal.json > .../_journal.json`).
2. `git rm` our old `.sql`, then `cd server && pnpm run db:generate` (offline — diffs `schema.ts`
   against the newest snapshot; it should emit ONLY our two `sites` columns).
3. Rename the generated file to `00NN_add_heatmaps.sql`, re-add `IF NOT EXISTS` to both statements,
   and `sed` the generated tag in `meta/_journal.json` to `00NN_add_heatmaps`.
4. **Fix the journal `when` values (v2.10.0 lesson).** drizzle's migrator applies a migration only if
   its `when` is greater than the newest `created_at` already in the DB, so prod's high-water mark is
   our previous heatmap migration's `when`. Any upstream migration stamped earlier than that is
   **silently skipped** (v2.10.0's `0020_unclaimed_sites` was: it adds `sites.claim_expires_at`, which
   `schema.ts` selects, so prod would have failed on every `sites` query). So: (a) bump any new
   upstream entry whose `when` ≤ prod's max to just above it, keeping the journal monotonic; (b) stamp
   our own entry at the last upstream entry's `when` + 1 — NOT "now" — or prod's high-water mark jumps
   ahead and the next release's migrations get skipped the same way. v2.10.0 values: `0020_unclaimed_sites`
   `1789579660698` (prod's `0020_add_heatmaps` was `…697`), `0025_add_heatmaps` `1791523545364`
   (`0024` + 1). Check with a throwaway script that applies the migrator's `<` rule to the journal.

Safe on the prod DB either way — every statement of ours is idempotent. (v2.10.0's `0020_unclaimed_sites`
is NOT idempotent — plain `ADD COLUMN` — which is correct: prod lacks the column and it must run once.)

### Mailbo integration (our feature — `server/src/custom/mailbo/`, `client/src/custom/mailbo/`)
Rybbit → Mailbo intent sync. Self-contained module (conflict-proof). Spec in
`server/src/custom/mailbo/SPEC.md`. Custom tables via `schema.sql` (applied manually — no auto-migration).
Shared upstream files it hooks into (protect on merge):
| File | Hook |
|---|---|
| `server/src/api/routes.ts` | registers `mailboRoutes` (`// CUSTOM`; moved here from `index.ts` in v2.10.0). `custom/mailbo/routes.ts` declares `config.access = "public"` on its 3 routes (`selfAuthed`) — that is upstream's class for handlers that authenticate the caller, and ours check `getUserHasAdminAccessToSite` themselves |
| `server/src/services/tracker/ingestEvent.ts` | calls `onMailboEvent(...)` after the `pageviewQueue.add` enqueue, before the bot-observation mirror (`// CUSTOM`). v2.9.1 split the old monolithic `trackEvent.ts` (396 lines) into a thin HTTP handler plus `ingestEvent.ts`/`trackingRequest.ts`/`trackingPayload.ts` — the hook moved with the enqueue logic. **Import `onMailboEvent` from `./onEvent.js` directly, not the `mailbo/index.js` barrel** — the barrel also re-exports `routes.ts`, which pulls in `auth-utils.ts` → `auth.ts` → `oauth.ts`, breaking `ingestEvent.test.ts`'s narrow test env (`TypeError: Invalid URL` in `createOAuthPlugins`) |
| `client/src/components/SiteSettings/SiteSettings.tsx` | adds the "Mailbo" settings tab (`// CUSTOM`) |

## In-place edits to upstream files

| File | What we changed | Commit / note |
|---|---|---|
| `client/src/lib/featureOverrides.ts` (our file) + `client/src/app/[site]/components/Sidebar/Sidebar.tsx` + `client/src/components/SiteSettings/SiteSettings.tsx` + `client/src/app/[site]/main/page.tsx` | Unlock features upstream gates behind `IS_CLOUD` (Pages, Performance, Bots, Search Console) on self-host. Upstream files swap `{IS_CLOUD && …}` for `{featureEnabled.x && …}`. v2.9.1 added a new `IS_CLOUD` gate for the Integrations/GSC tab in `SiteSettings.tsx` (tab-list `hidden:` flag + content render) that wasn't wired to `featureEnabled.searchConsole` yet — fixed during the v2.9.1 merge. **On merge: upstream may add new `IS_CLOUD` gates — re-check** with `git diff vOLD..vNEW -- client/src \| grep '^+.*IS_CLOUD'`. | — |
| `client/src/app/[site]/components/Sidebar/Sidebar.tsx` | v2.8.0 reinstated the **Query + Dashboards** nav behind `!IS_CLOUD`, i.e. visible on self-host — reversing the hide we retired at v2.7.0. Now gated on `featureEnabled.queryAndDashboards`, which defaults to **hidden**; set `NEXT_PUBLIC_SHOW_QUERY_DASHBOARDS="true"` to take upstream's behavior. v2.9.1 changed upstream's own raw condition to `(IS_CLOUD \|\| DEPLOYMENT)` (a new self-hosted "deployment tier" env var) — irrelevant to us since we don't read upstream's raw condition at all, we gate on our own override. Also: v2.9.1 replaced the `DEMO_HOSTNAME` const check with a `useAppEnv()` hook or the demo/prod banner logic; we dropped the now-unused `DEMO_HOSTNAME` import and adopted `useAppEnv`. **v2.10.0 rewrote the file** (section headers, Query always shown, Dashboards `!privateKey`): we took theirs and re-applied our edits — `Flame` import, `featureEnabled` gates on Pages/Performance/Bots, the Heatmaps item, and Query/Dashboards behind `featureEnabled.queryAndDashboards`; the new "Explore" section header is shown only when something sits under it. | v2.8.0 merge, updated v2.9.1, v2.10.0 |
| `server/src/analytics-script/index.ts` | `document.currentScript` fallback — FlyingPress/delay-JS plugins re-inject the tag and break it, so we locate our script by `data-site-id` / `src*="/script.js"`. | — |
| `server/src/analytics-script/config.ts` | Accept `data-src` as well as `src` (delay-JS plugins move the real URL there), plus the heatmap config passthrough. | — |
| `server/src/analytics-script/types.ts` | `enableHeatmaps`/`heatmapSampleRate` on `ScriptConfig`, declared **optional** — required fields break every upstream test that builds a `ScriptConfig` literal. | v2.8.0 merge |
| `server/src/api/heatmap/recordHeatmap.ts` (our file) | v2.8.0 deleted `siteConfig.isIPExcluded`/`isCountryExcluded`; now calls `decideSiteExclusion(...)` like `trackEvent` does (also gains path/hostname/UA/ASN exclusions). | v2.8.0 merge |
| `server/src/api/analytics/goals/getGoalSessions.ts` | Enrich converted sessions with user traits (select `identified_user_id`, call `enrichWithTraits`) so names/emails resolve on the Goals card. `enrichWithTraits` stays imported from `../utils/utils.js`; v2.9.1 moved `getTimeStatement` out to its own `../utils/timeWindow.js` — import both separately. The same `getTimeStatement` relocation also hit our heatmap endpoints (`server/src/api/heatmap/{getAttentionMap,getClickHeatmap,getClickInsights,getHeatmapPages,getRankedElements,getScrollMap}.ts`), which had no merge conflict (pure-ours files) but broke at compile time until fixed. | `f98b8394`, updated v2.9.1 |
| `server/src/api/analytics/goals/getGoalSessions.ts` | Prior: default `page` param to 1. | upstream PR #940 (already merged) |
| `client/src/lib/heatmap/renderHeatmap.ts` | Heatmap rendering tweaks (overlay opacity, click rendering). | Heatmaps rebuild work |
| `server/src/api/heatmap/getClickHeatmap.ts` | Click heatmap query changes. | Heatmaps rebuild work |
| `server/src/services/tracker/utils.ts` | `clearSelfReferrer` now strips `www.` and treats subdomain relationships both ways as internal (e.g. `app.decorai.io` ↔ `decorai.io`), so cross-subdomain self-referrals don't pollute the Referrers list. | `// CUSTOM` |
| ~~Sidebar nav component~~ | ~~Hide **Query** and **Dashboards** nav items.~~ Upstream v2.7.0 comments the block out itself — our edit is no longer needed; we carry upstream's version. | `0736bbf0`, retired in v2.7.0 merge |
| Heatmaps UI (Click tab) | Active-pill styling, transparent caret split-button, adjustable overlay opacity slider. | `77e22bc0`, `e9b54bc9`, `5f063935` |
| `client/src/lib/mapStyles.ts` (our file) + `client/src/app/[site]/globe/{globeStore.ts,page.tsx,components/MapStyleSelector.tsx,3d/hooks/useMapbox.ts,3d/components/MapboxMap.tsx}` + `client/src/components/SpinningGlobe.tsx` + `client/src/app/[site]/user/[userId]/components/UserLocationMap.tsx` | `MAPBOX_TOKEN` on this fork is provisioned as a **MapTiler** API key (free tier), not a real Mapbox account token — upstream's Globe (3D Mapbox GL + 2D OpenLayers), the login page's decorative spinning globe, and the user-detail-page location map (map + its `geocodeUserLocation` fetch) all hardcode `mapbox://styles/mapbox/*` URIs and `api.mapbox.com` endpoints, which reject a MapTiler key outright. `mapStyles.ts` builds `https://api.maptiler.com/maps/{id}/style.json?key=…` URLs instead (MapTiler styles are Mapbox-GL-JS-compatible); `UserLocationMap.tsx`'s geocoding call points at `api.maptiler.com/geocoding/…` (`key=` param, not `access_token=`) instead of Mapbox's geocoder. Style **labels** in `MapStyleSelector.tsx` stay a literal `switch` (not a data-driven list) because next-intl's `useExtracted()` extraction needs a statically analyzable `t("...")` call — a dynamic `t(variable)` compiles fine but fails the production build with "Cannot extract message from dynamic expression". **On any upstream Globe/Mapbox change: re-grep `mapbox://` and `api.mapbox.com` under `client/src` and re-route through `mapStyles.ts`.** Globe itself isn't cloud-gated on self-host (`DisabledOverlay` only blocks when `IS_CLOUD`), so this alone unlocks it for free. | Added when the user asked "can you add 3D globe support free" — the 3D globe already existed and was already unlocked for self-host, but the `.env` MapTiler-key swap someone started was never wired into the client code |

| `client/package.json` + `pnpm-lock.yaml` | `"rrweb-snapshot": "2.0.0-alpha.20"` declared in the client. `HeatmapBackdrop.tsx` imports it directly, but it was only a transitive dependency of `rrweb-player`; npm hoisted it, pnpm does not (Docker build failed with `Can't resolve 'rrweb-snapshot'`). The lockfile gains only the client importer entry (3 lines) — `pnpm install --lockfile-only` also bumped `postcss 8.5.20 → 8.5.23` under `rrweb-snapshot`, which was reverted to upstream's value. On a merge conflict in either file: take theirs, re-add the line, `pnpm install --lockfile-only`, revert drift. | v2.10.0 deploy |
| `client/src/components/command-palette/usePaletteCommands.tsx` | New in v2.10.0. Its Pages/Bots/Performance entries were `IS_CLOUD`-gated; routed through `featureEnabled` like the sidebar, and the Query/Dashboards entries follow `featureEnabled.queryAndDashboards` so the palette doesn't expose what the sidebar hides. | v2.10.0 merge |
| `client/src/components/command-palette/CommandPalette.test.tsx` | Mocks `@/lib/featureOverrides` to upstream's stock gating, because the test pins stock behavior (Pages hidden, Query shown) that our overrides invert on purpose. | v2.10.0 merge |
| `server/src/services/sites/unclaimedSites.test.ts` | pglite fixture hand-writes the `sites` CREATE TABLE; needs our two heatmap columns (13 tests fail without). Same class as `auth-utils.test.ts`. | v2.10.0 merge |
| `client/src/components/SiteSettings/SiteSettings.tsx` | v2.10.0 replaced the `disabled` prop with permission checks (`canConfigure`, `can("gsc:write")`, `can("imports:write")`); our Mailbo tab uses `!canConfigure`, the Integrations gate stays `featureEnabled.searchConsole`. | v2.10.0 merge |
| `server/src/analytics-script/index.ts` | v2.10.0 dropped `tracker.cleanup()` from the `beforeunload` handler (replay flushes itself on page hide); we kept only our two heatmap cleanups. | v2.10.0 merge |

> Tagging feature was upstream PR #941 (merged), not a local customization.

## Notes

### Building and testing locally (v2.10.0+: pnpm workspace)
v2.10.0 moved to a root **pnpm workspace** (`client`, `server`, `shared`; per-package `package-lock.json` files are gone). Install and build from the repo root:
`pnpm install --frozen-lockfile`, `pnpm --filter @rybbit/shared build`, `pnpm run build:server`, `pnpm run build:client`, `pnpm test`.
The old `@rybbit/shared` symlink workaround (v2.8.0+) is no longer needed — the client builds as-is. Do **not** add
`turbopack.root`/`outputFileTracingRoot` to `next.config.ts` (it re-homes `output: "standalone"` and breaks the container).
The Dockerfiles run `pnpm install --frozen-lockfile` against upstream's lockfile, so any dependency the fork adds to a
`package.json` must also be in `pnpm-lock.yaml` (`pnpm install --lockfile-only`, then revert unrelated drift). pnpm is
strict: **every package our code imports must be declared in that package's own `package.json`** — a transitive dependency
that npm happened to hoist does not resolve. After the npm→pnpm switch the old `client/node_modules` survived `pnpm install`
and hid exactly this, so only a **clean-room build** (fresh worktree, `pnpm --filter 'client...' install --frozen-lockfile`,
`pnpm run build:client`) counts as proof.

**On Node ≥ 25, run tests with `NODE_OPTIONS=--no-experimental-webstorage`.** Node's built-in `localStorage` shadows jsdom's,
which fails ~40 server tests (`analytics-script/*`) and ~180 client tests with `Cannot read properties of undefined (reading 'setItem'/'clear')`.
The Docker images use Node 24, which is unaffected. Fresh-worktree installs also need `PUPPETEER_SKIP_DOWNLOAD=true`.

### Message catalogs
A local `client` build runs next-intl extraction and **rewrites all 12 `client/messages/*.json`** in a
non-alphabetical (extraction-order) sequence. Don't commit that churn —
`git checkout -- client/messages/` after building. Our divergence there should stay exactly 36 added
keys (heatmap + Mailbo strings) per locale, appended at the end.

**v2.9.1 changed upstream's own key order from alphabetical to extraction order** (matches what a
local build now produces). The old 3-way merge recipe ("start from theirs, add our-only keys,
re-sort with default `.sort()`") assumed alphabetical order and, applied here, reordered the whole
file relative to upstream (1786/1822 lines flagged changed instead of the expected ~36). **Do not
re-sort** — take theirs' key order as-is and append our-only keys at the end unsorted. Re-verify
purely-additive-vs-upstream after any future merge in case upstream's ordering convention changes
again.

- Keep this table current. When resolving a merge conflict, this is the list of things to protect.
- For anything here, prefer refactoring the custom logic into a `custom/` helper so the in-place
  edit shrinks to a one-line call over time.
