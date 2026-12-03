#!/usr/bin/env bash
# Steps 7d + 8 of UPGRADE_PLAYBOOK.md with ONE sudo prompt, after ./pre-deploy.sh has run:
#   live-DB migration check  ->  ./deploy.sh  ->  ./verify-deploy.sh
#
#   ./ship.sh deployed/v2.9.1        (the deployed tag you are upgrading FROM)
#
# The migration check reads the real high-water mark from the production database, not the
# journal's idea of it: drizzle silently skips any new migration stamped at or below it.
set -euo pipefail
cd "$(dirname "$0")"

OLD_TAG="${1:?usage: $0 deployed/vX.Y.Z   (the release currently live)}"
HOST="faridul"
STACK_DIR="/home/faridul/rybbit"

read -rsp "sudo password for $HOST: " SUDO_PW || exit 1; echo
export SUDO_PW
remote() { ssh "$HOST" "$1" <<<"$SUDO_PW"; }
remote "sudo -S -p '' true" || { echo "sudo password was not accepted" >&2; exit 1; }

echo "▶ 0. Live-DB migration check"
MARK=$(remote "cd $STACK_DIR && sudo -S -p '' docker compose exec -T postgres psql -U frog -d analytics -t -A -c 'select coalesce(max(created_at),0) from drizzle.__drizzle_migrations;'" | tr -d ' \r\n')
[[ "$MARK" =~ ^[0-9]+$ ]] || { echo "could not read the live high-water mark (got: '$MARK')" >&2; exit 1; }
./check-migration-order.sh "$OLD_TAG" --mark "$MARK"

./deploy.sh
./verify-deploy.sh
