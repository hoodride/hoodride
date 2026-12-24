#!/bin/bash
# A release's database changes, run on their own — no time limit. The
# release phase (round B7 — Heroku's release phase, Fly's release_command):
# deploy/switch.sh runs it for the new release after the database copy and
# before that release starts — a VACUUM of a large database never under a
# start-up check; failing, switch.sh puts the copy back. Ecto records what
# ran (schema_migrations).
#
# Run as a unit of its own (round B8 — systemd-run, systemd's way to run a
# one-off task as a service would): the app's user, its data folder (made by
# systemd if it isn't there yet — a fresh install's first deploy), its
# settings file read by systemd itself, its protections — exactly as
# deploy/hoodride.service runs the app; and never tied to the ssh session:
# switch.sh's rollback stops it (`--stop`, waited for) before it puts the
# copy back. Installed root-owned as /usr/local/sbin/hoodride-migrate
# (deploy/sudo_rules.sh) — sudo never runs a file your account can edit;
# password-free for deploy.sh, a release under /opt/hoodride/releases only.
#
#   sudo /usr/local/sbin/hoodride-migrate [/opt/hoodride/releases/X]
#   (no release named: the newest)
#   sudo /usr/local/sbin/hoodride-migrate --stop
#
# (Its outside pieces can be replaced, for the tests — as switch.sh's:
#  HOODRIDE_TEST=1 (not root), HOODRIDE_SYSTEMCTL, HOODRIDE_SYSTEMD_RUN,
#  HOODRIDE_ENV_FILE, HOODRIDE_RELEASES, HOODRIDE_STATE_DIR. sudo's env_reset
#  drops them all: through sudo, never set.)
set -euo pipefail
TEST="${HOODRIDE_TEST:-}"
SYSTEMCTL="${HOODRIDE_SYSTEMCTL:-systemctl}"
SYSTEMD_RUN="${HOODRIDE_SYSTEMD_RUN:-systemd-run}"
ENV_FILE="${HOODRIDE_ENV_FILE:-/etc/hoodride/env}"
RELEASES="${HOODRIDE_RELEASES:-/opt/hoodride/releases}"
STATE_DIR="${HOODRIDE_STATE_DIR:-/var/lib/hoodride}"
UNIT=hoodride-migrate
[ "$(id -u)" = 0 ] || [ -n "$TEST" ] || { echo "run with sudo: sudo $0"; exit 1; }

# (the rollback's: the database changes stopped and waited for — systemctl
# stop returns once it has ended; never running: nothing to do)
# (round B9 — fail-safe defaults: only an explicit "inactive" or "failed"
# counts as stopped; systemd says "inactive" for a unit that isn't there, so
# no answer at all means systemctl itself failed — taken as still running)
# (round B10) both units — the changes and the check after them: either
# still running, the copy would go back under it (systemctl stop takes
# several units, and waits for each)
if [ "${1:-}" = "--stop" ]; then
  "$SYSTEMCTL" stop "$UNIT" "$UNIT-check" 2>/dev/null || true
  for u in "$UNIT" "$UNIT-check"; do
    if ! left="$("$SYSTEMCTL" show -p ActiveState --value "$u")"; then
      echo "couldn't tell whether the database changes stopped"
      exit 1
    fi
    case "$left" in
      inactive|failed) ;;
      *)
        echo "the database changes are still $left"
        exit 1
        ;;
    esac
  done
  exit 0
fi

# (round B6: only when stopped — "inactive" or "failed"; an app restarting
# after a crash says "activating", never stopped: systemctl(1), Puppet
# PUP-4993)
state="$("$SYSTEMCTL" show -p ActiveState --value hoodride)"
case "$state" in
  inactive|failed) ;;
  *)
    echo "the app is $state — stop it first: sudo systemctl stop hoodride"
    exit 1
    ;;
esac
# the release named, or the newest built — and only one of ours: a path
# from elsewhere would run as the app's user whatever it holds
# (no release at all: said so, never a silent exit — BashFAQ 004)
shopt -s nullglob
rels=()
# (round E14) only a deploy's own folders (YYYYMMDD-HHMMSS): never a
# FOLDER.part a stopped build or download left, which sorts after its name
for d in "$RELEASES"/*/; do
  [[ "$(basename "$d")" =~ ^[0-9]{8}-[0-9]{6}$ ]] && rels+=("$d")
done
shopt -u nullglob
if [ -n "${1:-}" ]; then
  rel="$(readlink -f -- "$1")"
elif [ "${#rels[@]}" -gt 0 ]; then
  rel="$(printf '%s\n' "${rels[@]}" | sed 's:/$::' | sort | tail -n 1)"
else
  echo "no release in $RELEASES — run deploy/deploy.sh first"
  exit 1
fi
case "$rel/" in
  "$RELEASES"/*/) ;;
  *)
    echo "not a release of ours: $rel"
    exit 1
    ;;
esac
[ -x "$rel/bin/hoodride" ] || { echo "no release at $rel"; exit 1; }

# as deploy/hoodride.service runs the app (DeployRollbackTest keeps them the
# same): its user, folders, settings and protections — and no web server
# (UnsetEnvironment), VACUUM's temporary copy beside the database on its
# disk (SQLITE_TMPDIR — sqlite.org/tempfiles.html)
props=(
  -p Type=exec
  -p User=hoodride
  -p Group=hoodride
  -p "EnvironmentFile=$ENV_FILE"
  -p "Environment=DATABASE_PATH=$STATE_DIR/hoodride.db"
  -p "Environment=SQLITE_TMPDIR=$STATE_DIR"
  -p UnsetEnvironment=PHX_SERVER
  -p StateDirectory=hoodride
  -p StateDirectoryMode=0700
  -p "WorkingDirectory=$STATE_DIR"
  -p RuntimeDirectoryMode=0750
  -p UMask=0007
  -p TimeoutStopSec=30
  -p LimitNOFILE=1048576
  -p NoNewPrivileges=true
  -p ProtectSystem=strict
  -p ProtectHome=true
  -p PrivateTmp=true
  -p PrivateDevices=true
  -p ProtectKernelTunables=true
  -p ProtectKernelModules=true
  -p ProtectControlGroups=true
  -p RestrictSUIDSGID=true
  -p CapabilityBoundingSet=
  -p AmbientCapabilities=
  -p ProtectClock=true
  -p ProtectKernelLogs=true
  -p ProtectHostname=true
  -p ProtectProc=invisible
  -p LockPersonality=true
  -p RestrictRealtime=true
  -p RestrictNamespaces=true
  -p RemoveIPC=true
  -p "RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK"
  -p SystemCallArchitectures=native
  -p SystemCallFilter=@system-service
  -p SystemCallErrorNumber=EPERM
)
# each run a unit of its own, with its own runtime folder (systemd removes
# it when that unit stops — round B10: never one unit's under another's)
run_unit() {
  local name="$1"
  shift
  "$SYSTEMD_RUN" --unit="$name" --wait --pipe --collect --quiet "${props[@]}" \
    -p "RuntimeDirectory=$name" -p "Environment=RELEASE_TMP=/run/$name" \
    -- "$rel/bin/hoodride" eval "$@"
}
# (round B11 — fail-safe defaults: an answer only when the check SAYS it —
# "MIGRATED" and exit 0, or exit 3 for changes to run; a check stopped from
# outside ends cleanly saying nothing — no answer, never "done")
check='if Hoodride.Release.migrated?(), do: IO.puts("MIGRATED"), else: System.halt(3)'
ask() {
  local said code
  set +e
  said="$(run_unit "$UNIT-check" "$check")"
  code=$?
  set -e
  # (what else it said — an error, say — shown, never taken for the answer)
  printf '%s\n' "$said" | grep -v -e '^MIGRATED$' -e '^$' >&2 || true
  # (matched in bash itself — never a pipe a long answer could break)
  if [ "$code" = 0 ] && [[ $'\n'"$said"$'\n' == *$'\nMIGRATED\n'* ]]; then
    echo done
  elif [ "$code" = 3 ]; then
    echo pending
  else
    echo unknown
  fi
}

# (round B10) anything to change? Nothing: nothing run, no room asked for —
# most deploys
case "$(ask)" in
  done)
    echo "no database changes to run"
    exit 0
    ;;
  pending) ;;
  *)
    echo "couldn't check the database changes"
    exit 1
    ;;
esac

# (round B9) room for them first: VACUUM writes a full temporary copy and
# a log as large as the database beside it — about twice its size free,
# after the deploy's own copy (SELF_HOSTING.md). Short: said, nothing run —
# the deploy puts its copy back
db="$STATE_DIR/hoodride.db"
if [ -f "$db" ]; then
  size="$(stat -c %s "$db")"
  free="${HOODRIDE_FREE_BYTES:-$(df -PB1 "$STATE_DIR" | awk 'NR == 2 { print $4 }')}"
  if [ "$free" -lt $((size * 2)) ]; then
    echo "not enough free disk for the database changes: about $((size * 2 / 1048576 + 1)) MB needed, $((free / 1048576)) MB free"
    exit 1
  fi
fi
echo "running $rel's database changes (no time limit)…"
run_unit "$UNIT" 'Hoodride.Release.migrate()'
# (round B9) all of them run? A run stopped from outside — a reboot, a
# stop — ends "successfully" (the VM stops cleanly on SIGTERM) with some
# still to run: checked, never trusted from its exit alone
if [ "$(ask)" != done ]; then
  echo "some of the database changes didn't run (stopped from outside?)"
  exit 1
fi
echo "done"
