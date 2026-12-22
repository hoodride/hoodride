#!/bin/bash
# deploy/tunnel_restart.sh RUN, every branch, on Linux (round B12 — never
# only its text read): a stand-in systemctl — running or not, its start
# time (a plain number, or something unreadable), a restart that works or
# fails. Each case prints "case NAME: exit N | what it said | what restarted".
# Usage: tunnel_cases.sh PROJECT
set -u
PROJ="$1"
T="$PROJ/deploy/tunnel_restart.sh"
R="$(mktemp -d)"
trap 'rm -rf "$R"' EXIT
UNIT="$R/cloudflared.service"
echo "[Service]" > "$UNIT"
# (dated in the past: one later than now is its own case — cleanup batch)
touch -d @1500000000 "$UNIT"

# (round B13: answers only what real systemctl would be asked — its exact
# arguments; anything else is a slip in the script, said)
cat > "$R/systemctl.sh" <<SC
#!/bin/bash
case "\$*" in
  "show -p ActiveState --value cloudflared")
    [ -e "$R/bus_down" ] && { echo "Failed to connect to bus" >&2; exit 1; }
    cat "$R/state" ;;
  "is-enabled --quiet cloudflared") [ -e "$R/enabled" ] ;;
  "show --timestamp=unix -p ActiveEnterTimestamp --value cloudflared") cat "$R/started" ;;
  "try-restart cloudflared") echo restarted >> "$R/log"; [ -e "$R/restart_fails" ] && exit 1; exit 0 ;;
  *) echo "unexpected: systemctl \$*" >> "$R/log"; exit 9 ;;
esac
SC
chmod +x "$R/systemctl.sh"

run() {
  local name="$1" out code
  rm -f "$R/log"
  out="$(HOODRIDE_SYSTEMCTL="$R/systemctl.sh" HOODRIDE_UNIT_FILE="$UNIT" bash "$T" ${MODE:-} 2>&1)"
  code=$?
  echo "case $name: exit $code | $(printf '%s' "$out" | tr '\n' '|') | $(cat "$R/log" 2>/dev/null | tr '\n' ',')"
}

echo inactive > "$R/state"; echo "@1000000000" > "$R/started"; run not_running
# (round B13: enabled but not running — said, loudly)
touch "$R/enabled"; echo failed > "$R/state"; run enabled_not_running
rm -f "$R/enabled"
# (round B13: systemctl itself failing — never taken as "not running")
touch "$R/bus_down"; run bus_down
rm -f "$R/bus_down"
# (round B14) starting after a crash — quiet, untouched; reloading — running
touch "$R/enabled"; echo activating > "$R/state"; run starting
rm -f "$R/enabled"
echo reloading > "$R/state"; echo "@1000000000" > "$R/started"; run reloading_older
# (round B15) caught stopping, enabled: said, nothing restarted
touch "$R/enabled"; echo deactivating > "$R/state"; run stopping
rm -f "$R/enabled"
echo active > "$R/state"
echo "@1000000000" > "$R/started"; run older
echo "@1500000000" > "$R/started"; run same_second
echo "@1600000000" > "$R/started"; run newer
echo "Sun 2026-12-20 10:00:00 AEDT" > "$R/started"; run unreadable
: > "$R/started"; run empty
echo "@1000000000" > "$R/started"; touch "$R/restart_fails"; run restart_fails
rm -f "$R/restart_fails"

# (next batch) --changed: setup.sh changed the unit this run — restarted if
# running, whatever the times say; not running: left as it is
MODE=--changed
echo active > "$R/state"
echo "@1500000000" > "$R/started"; run changed_same_second
echo "@1600000000" > "$R/started"; run changed_newer
echo inactive > "$R/state"; run changed_not_running
touch "$R/enabled"; echo activating > "$R/state"; run changed_starting
rm -f "$R/enabled"
# (round N4) systemctl failing: never taken for "not running" — said, a failure
touch "$R/bus_down"; run changed_bus_down
rm -f "$R/bus_down"

# (next batch) --check: deploy.sh asking — nothing ever restarted; a stop
# (exit 1) only when a restart is due. (Its unit dated in the past here —
# a date later than now is its own case below)
MODE=--check
touch -d @1500000000 "$UNIT"
echo active > "$R/state"
echo "@1000000000" > "$R/started"; run check_older
echo "@1500000000" > "$R/started"; run check_same_second
echo "@1600000000" > "$R/started"; run check_newer
echo "Sun 2026-12-20 10:00:00 AEDT" > "$R/started"; run check_unreadable
echo inactive > "$R/state"; run check_not_running
touch "$R/bus_down"; run check_bus_down
rm -f "$R/bus_down"
# (review round N2 — GNU make's "clock skew detected": a warning, never a
# stop) the unit dated later than now — the clock set back after it was
# written: said, the deploy goes on, nothing restarted
MODE=--check
echo active > "$R/state"
touch -d "@$(( $(date +%s) + 100000 ))" "$UNIT"
echo "@1000000000" > "$R/started"; run check_future
# (cleanup batch — make's clock skew: warn, fix the clock; acting on such a
# date "triggers unnecessary builds") a setup.sh rerun, the unit dated later
# than now: said, NOT restarted (every run would be: no start is ever
# later); one that changed it this run (--changed): restarted all the same
MODE=
echo "@1000000000" > "$R/started"; run future
MODE=--changed; run changed_future
touch -d @1500000000 "$UNIT"
MODE=--bogus; run bad_mode
