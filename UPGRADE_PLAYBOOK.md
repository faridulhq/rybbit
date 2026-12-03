# Upstream Upgrade Playbook (follow this EXACTLY — it is how we never lose a customization)

`FORK_MAINTENANCE.md` = the rules. `CUSTOMIZATIONS.md` = the map. **This file = the procedure.**
The `update-rybbit` skill (`~/.claude/skills/update-rybbit/`) is the short version Claude loads; this
file stays the source of truth.

Read all three before an upgrade. The one thing that must never happen is a customization
silently disappearing into a conflict resolution. Step 5 is the mechanical guarantee against that
— do not skip it, and do not replace it with "I read the diffs carefully."

Helper scripts (repo root), each automates a step that has gone wrong before:

| Script | Step | What it does |
|---|---|---|
| `merge-messages.py $OLD $NEW` | 2 | rebuilds the 12 message catalogs: upstream's file + our keys appended |
| `check-migration-order.sh deployed/$OLD` | 2, 7 | fails if drizzle would silently skip a new migration on prod |
| `verify-fork-intact.sh $OLD my-main` | 5 | proves no line we added was lost |
| `pre-deploy.sh $PRE` | 7b+7c | tags the outgoing images as the rollback, backs up Postgres |
| `ship.sh deployed/$OLD` | 7d+8 | one password: live-DB migration check → `deploy.sh` → `verify-deploy.sh` |
| `deploy.sh` | 7d | builds our source on the server (under a `-next` tag, moved to `:heatmap` only if both builds pass) and rolls backend + client |
| `verify-deploy.sh` | 8 | 27 production checks, including "the live version is the one you just built" |

`pre-deploy.sh` and `ship.sh` (and the two scripts it runs) ask for the server's sudo password. Claude cannot
type it and must not ask for it: **the user runs them** (in Claude Code, prefix the command with `!`).

---

## 0. Preflight

```bash
cd "/Volumes/Data/Dropbox/Works/Rybbit"
git status --short                 # tracked files must be clean (untracked files are fine)
git fetch upstream --tags
git tag -l 'v*' --sort=-v:refname | head -5
git tag -l 'deployed/*' --sort=-v:refname | head -1      # the release live right now = OLD
export OLD=v2.9.1 NEW=v2.10.0      # <-- set these; every later step uses them
export PRE=pre-v2100               # rollback image tag: "pre-v" + NEW with the dots removed
```

If the tree is dirty, show the diff and **ask before committing it** — never stash it, never commit
it unseen.

Record the pre-merge tip — it is the reference for the loss sweep and the rollback:

```bash
git log --oneline -1 my-main
```

Scope the release before touching anything:

```bash
git rev-list --count $OLD..$NEW
git diff --stat $OLD..$NEW | tail -3
git diff --name-status $OLD..$NEW -- server/drizzle/          # new migrations?
git diff --name-status $OLD..$NEW -- server/src/db/clickhouse/ # schema refactor?
git diff $OLD..$NEW -- docker-compose.yml .env.example client/Dockerfile server/Dockerfile   # deploy-relevant
git diff $OLD..$NEW -- package.json client/package.json server/package.json pnpm-lock.yaml   # tooling / deps
# Which of OUR files does this release touch? (the conflict surface)
git diff --stat $OLD..$NEW -- $(git diff --name-only $OLD my-main | grep -v client/messages)
# Read-only preview of the conflicts (touches nothing):
git merge-tree --write-tree --name-only --no-messages my-main $NEW | sed -n '2,$p' | sort -u
```

---

## 1. Merge on a throwaway branch

```bash
git checkout my-main && git pull origin my-main
git checkout -b update/$NEW
git merge $NEW                      # the RELEASE TAG. never upstream/master.
git diff --name-only --diff-filter=U # the conflict list
```

---

## 2. Resolve — rules that have paid off

- **When upstream rewrites or moves a file we edited, take theirs and re-apply our edits — do not
  hunk-merge.** `git diff $OLD my-main -- <file>` is the exact list of what we added. Then
  `git checkout --theirs <file>`, re-apply, and `git add`. If a hunk's "theirs" side is empty the code
  moved: find it with `grep -rn '<distinctive string>' server/src client/src` (v2.10.0 moved every route
  registration from `server/src/index.ts` to the new `server/src/api/routes.ts`; v2.10.0's Sidebar was
  rewritten the same way).
- **Prefer relocation over re-insertion.** When upstream splits a file we edited, move our block
  into its *own new module* and leave a one-line `// CUSTOM` call. This is how
  `clickhouse.ts` went from ~90 conflicted lines to 1 (v2.8.0 → `schema/heatmaps.ts`).
- **Tag every hook `// CUSTOM`** so the next merge can grep for them.
- **Before resolving a big file, diff base-vs-ours** to learn what our customization actually was:
  `git show :1:<file> > /tmp/base; git show :2:<file> > /tmp/ours; diff /tmp/base /tmp/ours`
  (`:1:`=merge base, `:2:`=ours/my-main, `:3:`=theirs/upstream).
- **Adopt upstream's new API and rules rather than restoring the old ones.** v2.8.0 deleted
  `siteConfig.isIPExcluded`; `recordHeatmap` moved to `decideSiteExclusion()`. v2.10.0 made every route
  declare `config.access` (our heatmap GETs use `publicAnalyticsRead`, the record POSTs `publicRoute`,
  Mailbo's self-authenticating routes `access: "public"`) and required every ClickHouse `DateTime` to
  be `DateTime('UTC')` (our `schema/heatmaps.ts` declares it and calls upstream's `ensureUtcTimeColumns`).
  **Any new upstream rule applies to our code too — find out by running the tests (step 6).**
- **Keep behavior as-deployed** unless asked. When upstream flips a default that reverses one of
  our decisions, route it through `client/src/lib/featureOverrides.ts` with an env escape hatch
  rather than silently accepting the new behavior. New `IS_CLOUD` gates on features we unlock
  (Pages, Performance, Bots, Search Console) and the Query/Dashboards nav get the same treatment —
  including on new surfaces such as v2.10.0's command palette.
- **Make our added interface fields OPTIONAL** (`foo?: T`). Required fields break every upstream
  test that builds an object literal of that type, forever.

### Translation catalogs (`client/messages/*.json`)
12 flat key→string files; conflicts are adjacent-insertion noise. Never hand-merge, and **never
re-sort** — since v2.9.1 upstream's catalogs are in extraction order, so a sort rewrites the whole file.

```bash
./merge-messages.py $OLD $NEW            # theirs' order + our keys appended (ours = my-main)
git add client/messages
for l in cs de en es fr it ja ko pl pt uk zh; do
  diff <(git show $NEW:client/messages/$l.json) client/messages/$l.json | grep -c '^<'   # EXACTLY 1 each
done
```
The single "removed" line is upstream's last key gaining a trailing comma when ours are appended — that
is what "purely additive" looks like in a line diff. More than 1 means something was lost. Expect 36
added keys per locale (37 in `en`: `whseIp`, our MapTiler Globe message).

### Drizzle migrations — renumber when upstream collides
Upstream has collided with our heatmap migration four times (`0009`→`0010`→`0014`→`0020`→`0025`). Recipe:

```bash
git checkout --theirs server/drizzle/meta/00NN_snapshot.json          # upstream's colliding snapshot
git show $NEW:server/drizzle/meta/_journal.json > server/drizzle/meta/_journal.json
git rm -f server/drizzle/00NN_add_heatmaps.sql
pnpm install --frozen-lockfile && cd server && pnpm run db:generate   # OFFLINE - diffs schema.ts vs newest snapshot
```
`db:generate` must emit **only** our two `sites` columns — that is also proof `schema.ts` merged
correctly. Then rename to `00MM_add_heatmaps.sql`, re-add `IF NOT EXISTS` to both statements (the file
must be IDENTICAL to the previous one — diff it), and
`sed -i '' 's/"00MM_<generated_name>"/"00MM_add_heatmaps"/' server/drizzle/meta/_journal.json`.

**Then fix the journal timestamps — drizzle skips old-looking migrations silently.** It applies a
migration only if its `when` is greater than the newest `created_at` in the DB, and prod's newest is our
previous heatmap migration. A new upstream migration stamped at or below that is skipped with no error
(v2.10.0's `0020_unclaimed_sites` was; it adds `sites.claim_expires_at`, which `schema.ts` selects, so
every `sites` query on prod would have failed). Run:

```bash
./check-migration-order.sh deployed/$OLD
```

For each `SKIPPED` line, edit that entry's `"when"` in `server/drizzle/meta/_journal.json` to just
above the printed high-water mark (keep the journal strictly increasing). Stamp **our** heatmap entry at
the last upstream entry's `when` + 1 — not "now" — or prod's mark jumps ahead and the next release gets
skipped. The script checks both and exits non-zero until the journal is right. Re-run it at the end of
the upgrade too.

### Built artifacts — never hand-merge
`server/public/script.js` / `script-full.js` are build output. Take theirs, then regenerate in
step 4: `git checkout --theirs server/public/script*.js`.

---

## 3. No markers left

```bash
grep -rln '<<<<<<< ' client/src server/src server/drizzle client/messages shared ; echo "^ must be empty"
git diff --name-only --diff-filter=U ; echo "^ must be empty"
```

---

## 4. Build (pnpm workspace since v2.10.0 — run from the repo root)

> **A local build is not proof. Do the clean-room build below.** After the npm→pnpm switch, the old
> `client/node_modules` (458 real npm directories) survived `pnpm install`, so imports of packages we never
> declared (our `HeatmapBackdrop.tsx` imports `rrweb-snapshot`, which was only a transitive dependency of
> `rrweb-player`) still resolved locally and the build "passed" — then the Docker build, which starts clean and
> installs with `--filter client...`, failed at deploy time. pnpm's layout is strict: **every package we import
> must be declared in that package's own `package.json`.**

```bash
pnpm install --frozen-lockfile        # same command the Dockerfiles run; PUPPETEER_SKIP_DOWNLOAD=true in a fresh clone
pnpm --filter @rybbit/shared build
pnpm run build:server                 # tsc + regenerates server/public/script*.js with our customizations
(cd client && pnpm exec tsc --noEmit)  # ignore .next/types/* errors
pnpm run build:client
git checkout -- client/messages/      # the build rewrites the catalogs; this restores the STAGED resolution
```

- `--frozen-lockfile` must pass: the Dockerfiles use it against upstream's `pnpm-lock.yaml`. The fork's one
  declared dependency is `rrweb-snapshot` in `client/package.json` (+ its importer entry in the lockfile).
  Check: `git diff $NEW -- package.json client/package.json server/package.json shared/package.json pnpm-lock.yaml`
  shows only that (3 lockfile lines, 1 package.json line). If a merge conflicts there: take theirs, re-add the
  line, run `pnpm install --lockfile-only`, and **revert any unrelated drift** it makes (v2.10.0: it bumped
  `postcss 8.5.20 → 8.5.23` under `rrweb-snapshot`; both exist in the lock, so restore upstream's value).
  Adding any other dependency the same way is allowed, but it is a conflict point — list it in `CUSTOMIZATIONS.md`.
- Do **NOT** add `turbopack.root` / `outputFileTracingRoot` to `next.config.ts`: it re-homes
  `output: "standalone"` to `.next/standalone/client/server.js` and the container won't boot.
- (Before v2.10.0 the client needed `@rybbit/shared` copied over npm's `file:` symlink. pnpm made that
  unnecessary; if a build ever fails with `Can't resolve '@rybbit/shared'`, that is the old fix.)
- **Clean-room build (mandatory before 7a).** Mirrors what Docker does: a fresh checkout, a client-only
  frozen install, then the client build. Use the scratchpad, not `/tmp`:
  ```bash
  git worktree add --detach <scratch>/clean-room HEAD       # HEAD must be the committed merge
  cd <scratch>/clean-room && PUPPETEER_SKIP_DOWNLOAD=true pnpm --filter 'client...' install --frozen-lockfile \
    && pnpm run build:client                                # must print "Compiled successfully" and "Done"
  git worktree remove --force <scratch>/clean-room
  ```
  (Do the same with `--filter rybbit-backend...` / `pnpm run build:server` if server dependencies changed.
  Or run `rm -rf node_modules */node_modules` in the main checkout first.) A `Module not found` here is almost
  always an undeclared dependency.
- The client build also extracts message keys. Compare against what is staged before discarding: keys
  the build drops are upstream strings our source no longer uses (e.g. `c7/Nan`, replaced by our MapTiler
  wording) and a key it adds only to non-`en` locales is `whseIp` — both pre-existing, not regressions.

---

## 5. ⚠️ THE LOSS SWEEP — the step that makes this reliable

```bash
./verify-fork-intact.sh $OLD my-main      # run from the update/$NEW branch, BEFORE step 7a
```

It replays every line our fork added on top of `$OLD` and asserts each still exists.

> **Timing matters.** The second argument must be the **pre-merge** ref. Run this while still on
> `update/$NEW`, before merging into `my-main`. Once `my-main` contains the merge, `$OLD..my-main`
> also includes all of upstream's new work, the signal is swamped, and the check stops being
> meaningful. If you already merged, pass the pre-merge commit explicitly instead of `my-main`.

- `OK` — byte-for-byte intact.
- `CHECK` — **must be individually explained.** A CHECK is fine only if it is a deliberate
  relocation or adaptation, and you have *shown* the code in its new home. Find it with
  `grep -rn '<distinctive string>' server/src client/src`, then diff old vs new to confirm
  equivalent logic (for SQL/DDL, diff the extracted block and expect IDENTICAL). `0/N` on a whole
  file means it was rewritten and our lines moved — check every line mechanically, as import paths
  that changed with the move will show as "not found" until you account for them.
- A renamed file shows as `MISSING` (the renumbered heatmap migration always does) — confirm the new name
  exists and the content is identical.
- Never sign off with an unexplained CHECK. Never assume; print the evidence.

Record each explained CHECK in the merge commit message.

---

## 6. Tests, with a baseline

```bash
export NODE_OPTIONS=--no-experimental-webstorage   # Node >= 25 only (see below)
(cd shared && pnpm run test:run)
(cd server && npx vitest run)
(cd client && pnpm exec vitest run)
```

**Node ≥ 25 ships a built-in `localStorage` that shadows jsdom's.** Without the flag ~40 server tests
(`analytics-script/*`) and ~180 client tests fail with `Cannot read properties of undefined (reading
'setItem'/'clear')`. That is the environment, not the code — and those server tests cover our customized
`analytics-script/config.ts` and `index.ts`, so they must actually run. The Docker images use Node 24.

Upstream sometimes ships broken tests. **Do not attribute a failure to our merge without proving
it** — build a pristine worktree of the new tag (in the scratchpad, not `/tmp`) and compare:

```bash
git worktree add --detach <scratch>/base-$NEW $NEW
cd <scratch>/base-$NEW && PUPPETEER_SKIP_DOWNLOAD=true pnpm install --frozen-lockfile
pnpm --filter @rybbit/shared build && cd server && npx vitest run <suspect.test.ts>
# same failure there  -> pre-existing upstream breakage, leave it, note it
# passes there        -> WE broke it, fix it
git worktree remove --force <scratch>/base-$NEW
```

Do **not** symlink `node_modules` into the worktree — Turbopack rejects a `node_modules` symlink
that points outside the project root and you'll get a bogus result.

Known ours-to-fix (each has bitten at least one upgrade):
- **Hand-written `sites` fixtures.** Any pglite test that writes `CREATE TABLE sites` needs our two
  heatmap columns, or inserts fail with `column "enableHeatmaps" does not exist`. Find them all:
  `grep -rln 'CREATE TABLE.*sites' server/src` (`auth-utils.test.ts`, `unclaimedSites.test.ts`, …).
- **Route-table snapshot** (`server/src/api/__snapshots__/routes.test.ts.snap`, v2.10.0+): lists every
  route and its access. Regenerate with `npx vitest run src/api/routes.test.ts -u`, then
  `git diff $NEW -- server/src/api/__snapshots__/` must show **only our rows** (13 at v2.10.0: 8 heatmap GETs,
  2 heatmap record POSTs, 3 Mailbo). Any change to an upstream row is a real access change — stop.
- **Tests that pin stock gating** (e.g. `CommandPalette.test.tsx`, which expects Pages hidden and Query
  shown) break because our `featureOverrides` invert it on purpose. Mock `@/lib/featureOverrides` to the
  stock values in that test; do not change the override.
- **A new upstream rule our tables break** (v2.10.0: a test fails any `DateTime` without `'UTC'`). Fix
  our DDL to match — don't relax the test.

---

## 7. Ship — in this exact order

> **The deploy DOES apply Postgres migrations.** `server/docker-entrypoint.sh` runs
> `drizzle-kit migrate` on every backend start. There is no separate manual migration step to gate,
> so "reviewed + backed up" has to happen *before* `deploy.sh`. Review them in step 0
> (`git diff --name-status $OLD..$NEW -- server/drizzle/`), read each new `.sql`, run
> `./check-migration-order.sh deployed/$OLD`, and back up in 7b/7c. Upstream migrations are normally
> idempotent (`IF NOT EXISTS` / `DO $$ … WHEN duplicate_object`); a plain `ADD COLUMN` is fine **only**
> if prod really lacks the column and the journal timestamp lets it run once (v2.10.0's `0020`). Anything
> else non-idempotent is a stop-and-think moment.
>
> **The backend also runs ClickHouse init on every start**, including `ensureUtcTimeColumns` (v2.10.0+),
> which issues metadata-only `ALTER … MODIFY COLUMN … DateTime('UTC')` on upstream's tables and ours.
> It is non-fatal if it fails, but it is a production change: read the release's `schema/*.ts` diff and
> confirm the 7c backup exists before deploying.

**7a — merge and push** (do this *after* step 5's sweep, which must run while `my-main` is still
the pre-merge ref):

```bash
git checkout my-main && git merge --no-ff update/$NEW && git push origin my-main
```

**7b + 7c — rollback images and Postgres backup, before building over anything.** `deploy.sh` reuses
the `heatmap` tag, so the previous release becomes dangling the moment you build; a stray
`docker image prune` destroys it. One script tags them by name and dumps Postgres (it refuses to
overwrite an existing `:$PRE` tag and checks the dump isn't empty). **The user runs it:**

```bash
! ./pre-deploy.sh $PRE        # e.g. ./pre-deploy.sh pre-v2100
```

**7d + 8 — deploy and verify, one password.** Builds OUR source on the server (never `update.sh`). It first
reads the **live database's** real migration high-water mark and re-runs `check-migration-order.sh` against it
(a journal can be right and prod still differ), then `deploy.sh`, then `verify-deploy.sh`. **The user runs it:**

```bash
! ./ship.sh deployed/$OLD        # e.g. ./ship.sh deployed/v2.9.1
```

(Separately: `! ./deploy.sh` then `! ./verify-deploy.sh`.) `deploy.sh` builds under `:heatmap-next` and moves
`:heatmap` only after **both** images build, so a failed build leaves the live tag and containers untouched. If a
deploy fails mid-way, check what is actually running — `curl -s $URL/api/version` — before reading any green check.

**7e — verify** (see step 8) **then** set the anchor:

```bash
git tag -a deployed/$NEW -m "known-good, deployed" && git push origin deployed/$NEW
```

**7f — reclaim build cache** (safe; a deploy leaves several GB). **Never `docker image prune`**
(kills the `pre-v*` rollbacks) and **never prune volumes** (that is Postgres + ClickHouse data):

```bash
ssh -t faridul 'sudo docker builder prune -af && df -h / | tail -1'
```

Finally, update `CUSTOMIZATIONS.md` with any new conflict point, and bump the anchor + image tag
references in `FORK_MAINTENANCE.md` (`deployed/$NEW`, `:$PRE`).

### What a deploy does NOT do
`deploy.sh` rsyncs to `rybbit-hm-build/`, builds there, and only rewrites the live stack's
`docker-compose.override.yml`. It **never replaces `STACK_DIR/docker-compose.yml`**, so upstream's
image bumps for **clickhouse / caddy / postgres / redis are not applied** (v2.8.0 proposed ClickHouse
25.4.2 → 26.3.17.4 and Redis 7 → 8.6.4; v2.10.0 proposed ClickHouse → 26.3.62.3 and Caddy 2.10.0 →
2.11.9). That is deliberate — a ClickHouse upgrade over 1M+ rows is its own operation with its own
backup, not a side effect of shipping code. New `.env` variables upstream adds are not applied either:
read the `.env.example` diff from step 0 and edit the live `.env` yourself if one is required.

---

## 8. Post-deploy verification — run the script, don't eyeball it

```bash
! ./verify-deploy.sh        # already run by ship.sh
```

27 checks (the first new one: the live `/api/version` equals this checkout's version — a green run against the
OLD build is a false pass; it happened at v2.10.0 when the deploy stopped at the client build): public endpoints, container health, migration errors + applied count, **our** heatmap
columns, **our** ClickHouse tables and row counts, **every** custom route (a `404` means a route
was lost in the merge — `403`/`401` is correct when unauthenticated), the three tracking-script
customizations in the served bundle, live ingestion, and rollback images. Exits non-zero on
failure and prints the rollback command.

Also confirm the new migrations actually ran (the count in check 3 should rise by the number of new
migrations; note the count before deploying — at v2.10.0 it was 25, so 31 after the 6 new ones) — a skipped
migration produces no error.

**A green health check is not verification.** `deploy.sh`'s own check only proves the client
returns 200 — it cannot tell you a heatmap route vanished or the tracking script lost our
delay-JS fallbacks. Step 8's last two groups are the ones that matter: *are our customizations
actually in the shipped artifact*, and *is real traffic flowing through the new build*.

Still browser-only (do these by hand once): login, a dashboard rendering real data, **Heatmaps**
Click tab pills + overlay opacity, **Goals** converted sessions showing name/email, **Mailbo**
settings tab, and the Globe (MapTiler tiles load).

### Rollback
```bash
ssh -t faridul 'cd /home/faridul/rybbit && sed -i "s/:heatmap/:$PRE/" docker-compose.override.yml \
  && sudo docker compose up -d --no-deps backend client'
```
(type the real tag, e.g. `:pre-v2100`; the remote shell does not know `$PRE`.)
Postgres restore (only if a migration actually broke something):
`zcat <backup>.sql.gz | sudo docker compose exec -T postgres psql -U frog -d analytics`

---

## Post-merge checklist

Merge:
- [ ] no conflict markers; no unmerged paths
- [ ] `pnpm install --frozen-lockfile` passes; the only fork change to `package.json`/lockfile is `rrweb-snapshot`
- [ ] **clean-room build** (fresh worktree, `--filter 'client...'` frozen install, `build:client`) passes — a local build can pass on stale npm leftovers
- [ ] `shared` → `server` → `client` all build; `tsc` clean both sides
- [ ] `./verify-fork-intact.sh $OLD my-main` **on the `update/` branch** — every CHECK explained in writing
- [ ] messages purely additive (exactly 1 "removed" line per locale); build churn discarded
- [ ] drizzle: our migration renumbered (SQL identical), `IF NOT EXISTS` kept, journal tag fixed
- [ ] `./check-migration-order.sh deployed/$OLD` → OK (no skipped migration; our entry = last upstream + 1)
- [ ] every new migration `.sql` read; any non-idempotent one is deliberate
- [ ] tests: failures reproduced on a pristine worktree or fixed; `sites` fixtures, route snapshot (only our rows), stock-gating tests handled
- [ ] new upstream `IS_CLOUD` gates reviewed:
      `git diff $OLD..$NEW -- client/src | grep '^+.*IS_CLOUD'`
- [ ] new/changed Mapbox call sites reviewed — `MAPBOX_TOKEN` is a **MapTiler** key on this fork,
      not a real Mapbox token (see `CUSTOMIZATIONS.md`); any `mapbox://` style URI or direct
      `api.mapbox.com` call (style, geocoding, or otherwise) upstream adds or touches must be
      routed through `client/src/lib/mapStyles.ts` instead, or it silently breaks:
      `git diff $OLD..$NEW -- client/src | grep -E '^\+.*(mapbox://|api\.mapbox\.com)'`
- [ ] new ClickHouse tables/columns of ours follow upstream's conventions (`DateTime('UTC')`)
- [ ] `docker-compose.yml` / `.env.example` / Dockerfile diffs read; any required new env var added to the live `.env`
- [ ] `CUSTOMIZATIONS.md` updated

Ship (order matters):
- [ ] 7a merge `--no-ff` into `my-main` + push
- [ ] 7b+7c `./pre-deploy.sh $PRE` (user) — images tagged **and** `pg_dump` written, **before** deploy
- [ ] 7d+8 `./ship.sh deployed/$OLD` (user) → live-DB migration check OK, deploy completes, verify all green
- [ ] `/api/version` is the new version; migration count rose by the number of new migrations
- [ ] 7e tag + push `deployed/$NEW`; bump the anchor and image tags in `FORK_MAINTENANCE.md`
- [ ] 7f `docker builder prune -af` only — never `image prune`, never volumes
- [ ] browser pass: login, dashboard, Heatmaps Click tab, Goals traits, Mailbo tab, Globe

---

## What past upgrades taught us (so the next one is faster)

- **v2.8.0** — upstream split `clickhouse.ts`; we relocated our DDL to `schema/heatmaps.ts`. `@rybbit/shared`
  started exporting values and the client needed it materialized.
- **v2.9.1** — catalogs switched from alphabetical to extraction order (re-sorting rewrote whole files);
  `trackEvent.ts` was split and our Mailbo hook moved to `ingestEvent.ts`; `getTimeStatement` moved and broke
  our heatmap endpoints at compile time with no merge conflict.
- **v2.10.0** — moved to pnpm; all route registration moved to `api/routes.ts` behind a mandatory
  `config.access`; a new permission model; every ClickHouse `DateTime` pinned to UTC; a new command palette
  with its own `IS_CLOUD` gates; and a migration that drizzle would have **silently skipped** on prod.
  None of these produced a merge conflict except the first two — the tests and `check-migration-order.sh`
  found the rest. Treat "no conflict" as meaning nothing. **Deploy-time surprise:** the Docker client build failed
  on `rrweb-snapshot` (an undeclared transitive import that only resolved locally because of stale npm
  `node_modules`), after `deploy.sh` had already retagged the new backend over the live `:heatmap` tag. Fixes:
  declare the dependency, clean-room build before shipping, `-next` tags in `deploy.sh`, and a live-version check
  in `verify-deploy.sh`.
