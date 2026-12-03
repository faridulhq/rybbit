#!/usr/bin/env bash
# Steps 7b + 7c of UPGRADE_PLAYBOOK.md, before ./deploy.sh:
#   7b  tag the OUTGOING images as the rollback (deploy.sh rebuilds the same :heatmap tag over them)
#   7c  back up Postgres (the backend runs db:migrate on every start)
#
#   ./pre-deploy.sh pre-v2100      (pre-v + the version being installed, dots removed: v2.10.0 -> pre-v2100)
#
# Refuses to run if the rollback tag already exists, so an earlier rollback is never overwritten.
set -euo pipefail

PRE="${1:?usage: $0 pre-vXYZ   (e.g. pre-v2100 for v2.10.0)}"
HOST="faridul"
STACK_DIR="/home/faridul/rybbit"
BACKUPS="/home/faridul/backups"
TAG="heatmap"
IMAGES=(ghcr.io/rybbit-io/rybbit-backend ghcr.io/rybbit-io/rybbit-client)

PW="${SUDO_PW:-}"; [ -n "$PW" ] || { read -rsp "sudo password for $HOST: " PW || exit 1; echo; }
remote() { ssh "$HOST" "$1" <<<"$PW"; }
remote "sudo -S -p '' true" || { echo "sudo password was not accepted" >&2; exit 1; }

echo "▶ 7b. Tag the outgoing :$TAG images as :$PRE"
for img in "${IMAGES[@]}"; do
  if remote "sudo -S -p '' docker image inspect $img:$PRE" >/dev/null 2>&1; then
    echo "✗ $img:$PRE already exists - pick a different tag or remove it on purpose" >&2; exit 1
  fi
  remote "sudo -S -p '' docker image inspect $img:$TAG" >/dev/null 2>&1 \
    || { echo "✗ $img:$TAG not found - nothing to preserve" >&2; exit 1; }
done
for img in "${IMAGES[@]}"; do
  remote "sudo -S -p '' docker tag $img:$TAG $img:$PRE"
done
remote "sudo -S -p '' docker images --format '{{.Repository}}:{{.Tag}} {{.ID}}'" | grep -E "rybbit-(backend|client):($TAG|$PRE)" | sed 's/^/  /'

echo "▶ 7c. Back up Postgres"
FILE="$BACKUPS/analytics-$PRE-$(date +%Y%m%d-%H%M%S).sql.gz"
remote "set -o pipefail; mkdir -p $BACKUPS && cd $STACK_DIR && sudo -S -p '' docker compose exec -T postgres pg_dump -U frog -d analytics --clean --if-exists | gzip > $FILE && gzip -t $FILE && [ \$(stat -c%s $FILE) -gt 10000 ] && ls -l $FILE" \
  || { echo "✗ backup failed or looks empty: $FILE" >&2; exit 1; }

echo "✔ Rollback images :$PRE tagged and backup written. Next: ./deploy.sh"
