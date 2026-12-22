#!/bin/bash
# deploy/units_check.sh RUN, every branch, on Linux (next batch — never only
# its text read): a stand-in systemctl answering NeedDaemonReload per unit
# (yes, no, nothing, a failure) and the tunnel's state and start time; a
# stand-in units folder. Each case prints "case NAME: exit N | what it said".
# Usage: units_cases.sh PROJECT
set -u
PROJ="$1"
R="$(mktemp -d)"
trap 'rm -rf "$R"' EXIT
mkdir -p "$R/units"
cp "$PROJ/deploy/hoodride.service" "$R/units/hoodride.service"
echo "[Service]" > "$R/units/cloudflared.service"
touch -d @1500000000 "$R/units/cloudflared.service"

cat > "$R/systemctl.sh" <<SC
#!/bin/bash
case "\$*" in
  "show -p NeedDaemonReload --value hoodride") [ -e "$R/fail_hoodride" ] && exit 1; cat "$R/reload_hoodride" ;;
  "show -p NeedDaemonReload --value cloudflared") cat "$R/reload_cloudflared" ;;
  "show -p ActiveState --value cloudflared") echo active ;;
  "is-enabled --quiet cloudflared") exit 0 ;;
  "show --timestamp=unix -p ActiveEnterTimestamp --value cloudflared") cat "$R/started" ;;
  *) echo "unexpected: systemctl \$*" >&2; exit 9 ;;
esac
SC
chmod +x "$R/systemctl.sh"

run() {
  local name="$1" out code
  out="$(HOODRIDE_SYSTEMCTL="$R/systemctl.sh" HOODRIDE_UNITS_DIR="$R/units" bash "$PROJ/deploy/units_check.sh" 2>&1)"
  code=$?
  echo "case $name: exit $code | $(printf '%s' "$out" | tr '\n' '|')"
}

echo no > "$R/reload_hoodride"; echo no > "$R/reload_cloudflared"; echo "@3000000000" > "$R/started"
run all_current
echo yes > "$R/reload_hoodride"; run hoodride_unread
echo no > "$R/reload_hoodride"; echo yes > "$R/reload_cloudflared"; run cloudflared_unread
: > "$R/reload_cloudflared"; run cloudflared_unanswered
echo no > "$R/reload_cloudflared"; touch "$R/fail_hoodride"; run systemctl_fails
rm -f "$R/fail_hoodride"
echo "@1000000000" > "$R/started"; run tunnel_older
echo "@3000000000" > "$R/started"
echo "# a hand edit" >> "$R/units/hoodride.service"; run app_unit_differs
rm -f "$R/units/hoodride.service"; run app_unit_missing
cp "$PROJ/deploy/hoodride.service" "$R/units/hoodride.service"
# (review round N1) the tunnel's unit file not there at all: a stop, said —
# never taken as fine
rm -f "$R/units/cloudflared.service"; run tunnel_unit_missing
