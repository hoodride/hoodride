#!/bin/bash
# (round D1) run with sh (dash: no BASH_SOURCE) — handed to bash first
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Before a deploy builds or downloads anything (deploy.sh): the services'
# settings systemd RUNS are this version's, else stop and say to run
# setup.sh (which puts them in place, has systemd read them, and restarts
# the tunnel to apply its own):
#   - the app's unit installed is this version's deploy/hoodride.service;
#   - systemd has read both units' files as they are now — its
#     NeedDaemonReload "no" (org.freedesktop.systemd1(5)'s unit property;
#     anything else,
#     unreadable included, counts as not read: fail-safe);
#   - the running tunnel started after its settings last changed
#     (tunnel_restart.sh --check). The app needs no such check: every deploy
#     restarts it (switch.sh).
#
# (Its outside pieces can be replaced, for the tests: HOODRIDE_SYSTEMCTL,
#  HOODRIDE_UNITS_DIR.)
set -euo pipefail
# (cleanup batch — BashFAQ/028, bug-bash: absolute, CDPATH cleared)
HERE="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null && pwd)"
SYSTEMCTL="${HOODRIDE_SYSTEMCTL:-systemctl}"
UNITS="${HOODRIDE_UNITS_DIR:-/etc/systemd/system}"

stop() {
  echo "deploy: $1 — run first:"
  echo "  sudo bash $(dirname "$HERE")/deploy/setup.sh"
  exit 1
}

cmp -s "$HERE/hoodride.service" "$UNITS/hoodride.service" ||
  stop "the app's service settings aren't this version's"

for unit in hoodride cloudflared; do
  read_yet="$("$SYSTEMCTL" show -p NeedDaemonReload --value "$unit" 2>/dev/null)" || read_yet=""
  [ "$read_yet" = no ] || stop "systemd hasn't read $unit's settings as they are now"
done

HOODRIDE_SYSTEMCTL="$SYSTEMCTL" HOODRIDE_UNIT_FILE="$UNITS/cloudflared.service" \
  bash "$HERE/tunnel_restart.sh" --check ||
  stop "the tunnel isn't confirmed running with these settings (above)"
