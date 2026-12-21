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
touch -d @2000000000 "$UNIT"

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
  out="$(HOODRIDE_SYSTEMCTL="$R/systemctl.sh" HOODRIDE_UNIT_FILE="$UNIT" bash "$T" 2>&1)"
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
echo "@2000000000" > "$R/started"; run same_second
echo "@3000000000" > "$R/started"; run newer
echo "Sun 2026-12-20 10:00:00 AEDT" > "$R/started"; run unreadable
: > "$R/started"; run empty
echo "@1000000000" > "$R/started"; touch "$R/restart_fails"; run restart_fails
