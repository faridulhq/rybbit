#!/usr/bin/env bash
# Would drizzle silently skip any new migration on prod?
#
#   ./check-migration-order.sh deployed/v2.9.1
#   ./check-migration-order.sh deployed/v2.9.1 --mark <max created_at read from the live DB>   (ship.sh does this)
#
# drizzle applies a migration only if its journal "when" is greater than the newest created_at already
# in the database. Prod's newest is the max "when" in the journal of the last deployed release, so a
# new migration stamped at or below it is skipped with no error (v2.10.0's 0020_unclaimed_sites was).
# Run on the update/ branch after the journal is resolved. Exit 1 = fix the journal before deploying.
set -euo pipefail
cd "$(dirname "$0")"
REF="${1:?usage: $0 <deployed-tag, e.g. deployed/v2.9.1> [--mark N]}"
MARK=""; [ "${2:-}" = "--mark" ] && MARK="${3:?--mark needs a number}"

python3 - "$REF" "$MARK" <<'PY'
import json, subprocess, sys

ref = sys.argv[1]
old = json.loads(subprocess.check_output(["git", "show", f"{ref}:server/drizzle/meta/_journal.json"]))["entries"]
new = json.load(open("server/drizzle/meta/_journal.json"))["entries"]
mark = max(e["when"] for e in old)
if sys.argv[2]:
    live = int(sys.argv[2])
    print(f"live DB high-water mark: {live}" + ("" if live == mark else f"  (journal of {ref} says {mark} - using the live value)"))
    mark = live
applied = {e["tag"] for e in old}
fresh = [e for e in new if e["tag"] not in applied]
bad = 0

print(f"prod high-water mark ({ref}): {mark}")
for e in fresh:
    ok = e["when"] > mark
    bad += not ok
    print(f"  {e['idx']:>3} {e['tag']:<34} {e['when']}  {'runs' if ok else 'SKIPPED - bump when above the mark'}")
if not fresh:
    print("  no new migrations")

whens = [e["when"] for e in new]
if any(a >= b for a, b in zip(whens, whens[1:])):
    bad += 1
    print("journal 'when' values are not strictly increasing")

# Our own entry must sit just after upstream's last one, not at "now": otherwise prod's mark jumps
# ahead and the NEXT release's migrations are skipped.
ours = [e for e in new if e["tag"].endswith("_add_heatmaps")]
others = [e for e in new if not e["tag"].endswith("_add_heatmaps")]
if ours and others and ours[0]["when"] != max(e["when"] for e in others) + 1:
    bad += 1
    print(f"{ours[0]['tag']} when should be {max(e['when'] for e in others) + 1} (last upstream entry + 1)")

print("OK - every new migration will run" if not bad else f"FAIL - {bad} problem(s)")
sys.exit(1 if bad else 0)
PY
