#!/usr/bin/env python3
"""Rebuild client/messages/*.json after a merge: upstream's file, plus our own keys appended.

    ./merge-messages.py v2.9.1 v2.10.0            # OLD NEW  (ours = my-main)
    ./merge-messages.py v2.9.1 v2.10.0 my-main

Keep upstream's key order and append only the keys that are in ours but in neither the old nor the
new release. Never re-sort: upstream's catalogs are in extraction order, so a sort rewrites the whole
file. Run from the repo root. Then check the result is purely additive (see UPGRADE_PLAYBOOK.md).
"""
import json
import subprocess
import sys

LOCALES = "cs de en es fr it ja ko pl pt uk zh".split()


def show(ref: str, path: str) -> dict:
    return json.loads(subprocess.check_output(["git", "show", f"{ref}:{path}"]))


def main() -> None:
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    old, new = sys.argv[1], sys.argv[2]
    ours = sys.argv[3] if len(sys.argv) > 3 else "my-main"
    for loc in LOCALES:
        path = f"client/messages/{loc}.json"
        base, mine, theirs = show(old, path), show(ours, path), show(new, path)
        merged = dict(theirs)
        added = [k for k in mine if k not in base and k not in theirs]
        for k in added:
            merged[k] = mine[k]
        with open(path, "w") as f:
            f.write(json.dumps(merged, indent=2, ensure_ascii=False) + "\n")
        print(f"{loc}: {len(added)} of our keys appended")


main()
