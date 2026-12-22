#!/bin/bash
# The tunnel restarted when its running copy is older than its settings —
# run by setup.sh after systemd re-read the units (rounds B9–B14). A running
# tunnel takes a unit's new settings (ProtectProc=invisible) only when
# restarted; it is restarted when it STARTED before its unit file last
# changed — right on a rerun after a run cut off between the two, never on
# a run that changed nothing. Its start time read as a plain number
# (systemctl --timestamp=unix, systemd 251+) — never a local time with a
# zone name `date` may not know (round B12); unreadable: restarted all the
# same (fail-safe). systemctl unable to answer: a failure, said (round B13 —
# never taken for "not running"). Not running: left as it is — said when
# it's enabled yet stopped (or caught stopping); starting: left quietly —
# for this unit (Type=simple: active the moment it's started) that is only
# a crash's restart waiting its RestartSec, no old process left, and it
# starts with the new settings. (A unit that starts slowly — Type=notify,
# ExecStartPre — would need its SubState read: auto-restart.) Meanwhile
# the site is unreachable: cloudflared stops taking requests and lets the
# open ones finish (its 30 s grace period), then reconnects.
#
# --changed (setup.sh, when it put a new unit in place THIS run — next
# batch): restarted if running, whatever the times say (a start in the same
# second as the change, or a clock set back, never skips it).
# Without it, the unit dated later than now (a clock set back): said, not
# restarted — every rerun would restart it (cleanup batch).
# --check (deploy.sh, through units_check.sh — next batch): nothing
# restarted; exit 1, saying so, when a restart is due — the running tunnel
# older than its settings. Its start time unreadable: said, not a stop —
# setup.sh restarts on that, and a check that could never pass would stop
# every deploy for good.
#
# (Its outside pieces can be replaced, for the tests: HOODRIDE_SYSTEMCTL,
#  HOODRIDE_UNIT_FILE.)
set -euo pipefail
SYSTEMCTL="${HOODRIDE_SYSTEMCTL:-systemctl}"
UNIT_FILE="${HOODRIDE_UNIT_FILE:-/etc/systemd/system/cloudflared.service}"
MODE="${1:-}"
case "$MODE" in "" | --changed | --check) ;; *) echo "usage: tunnel_restart.sh [--changed | --check]"; exit 2 ;; esac

# (round B13 — fail-safe defaults, as migrate.sh: only an answer counts;
# systemctl itself failing is never "not running")
if ! state="$("$SYSTEMCTL" show -p ActiveState --value cloudflared)"; then
  echo "   couldn't tell whether the tunnel is running — see: systemctl status cloudflared"
  exit 1
fi
case "$state" in
  active | reloading) ;;
  activating)
    # (round B14: starting — a crash's restart a few seconds away — it reads
    # the new settings as it starts: nothing to do, nothing to say)
    exit 0
    ;;
  deactivating)
    # (caught stopping — someone's stop, or a crash: it starts again, if at
    # all, with the new settings; said when it's meant to run)
    if "$SYSTEMCTL" is-enabled --quiet cloudflared; then
      echo "   the tunnel is stopping — see: systemctl status cloudflared"
    fi
    exit 0
    ;;
  *)
    # (enabled, yet not running — a restart that failed before, say: said)
    if "$SYSTEMCTL" is-enabled --quiet cloudflared; then
      echo "   the tunnel isn't running ($state) — see: systemctl status cloudflared"
    fi
    exit 0
    ;;
esac
if [ "$MODE" = --changed ]; then
  why="its settings changed"
else
  started="$("$SYSTEMCTL" show --timestamp=unix -p ActiveEnterTimestamp --value cloudflared 2>/dev/null || true)"
  started="${started#@}"
  changed="$(stat -c %Y "$UNIT_FILE")"
  # (review round N2 — as GNU make's "clock skew detected": a warning,
  # never a stop) the settings dated later than now — the clock set back
  # after they were written: no start can ever be later; said, the deploy
  # goes on. (Cleanup batch) setup.sh's rerun likewise: said, never
  # restarted — every run would be, ~30 s offline each time (acting on such
  # a date "triggers unnecessary builds"; the standard fix is the clock).
  # One that changed it this run (--changed) restarted it above
  if [ "$changed" -gt "$(date +%s)" ]; then
    if [ "$MODE" = --check ]; then
      echo "   the tunnel's settings file is dated later than now — not checked"
    else
      echo "   the tunnel's settings file is dated later than now — not restarted; check the server's clock (timedatectl), then if its settings changed: sudo systemctl restart cloudflared"
    fi
    exit 0
  fi
  case "$started" in
    "" | *[!0-9]*)
      if [ "$MODE" = --check ]; then
        echo "   couldn't read when the tunnel started — setup.sh restarts it when its settings change"
        exit 0
      fi
      why="its start time unreadable"
      ;;
    *)
      [ "$started" -lt "$changed" ] || exit 0
      why="its settings changed"
      ;;
  esac
fi
if [ "$MODE" = --check ]; then
  echo "   the running tunnel started before its settings changed — not restarted yet"
  exit 1
fi
echo "   restarting the tunnel ($why): the site is unreachable for ~30 s or a little more"
"$SYSTEMCTL" try-restart cloudflared || {
  echo "   couldn't restart the tunnel — see: systemctl status cloudflared"
  exit 1
}
