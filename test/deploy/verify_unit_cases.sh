#!/bin/bash
# hoodride-verify.service's own Type= RUN on real systemd (root): the check
# stopped by systemd before its TERM trap is set ends clean, never "failed"
# (the 80-item check, A22 — reproduced: a Type=oneshot check stopped at that
# moment ended Result=signal, the unit failed and the system "degraded";
# systemd.service SuccessExitStatus=: SIGTERM is a clean exit for every type
# but oneshot — Red Hat bug 1940078). The unit's Type= taken from the file;
# its program a stand-in with no trap at all (the moment before it's set).
# Each case prints "case NAME: what happened".
# Usage: verify_unit_cases.sh PROJECT
set -u
PROJ="$1"
[ "$(id -u)" = 0 ] || { echo "case verify_unit: not root — not run"; exit 0; }
[ -d /run/systemd/system ] || { echo "case verify_unit: no systemd — not run"; exit 0; }
U="hr-verify-case-$$"
trap 'systemctl stop "$U" 2>/dev/null; systemctl reset-failed "$U" 2>/dev/null' EXIT
props=()
while IFS= read -r line; do
  case "$line" in
    Type=* | SuccessExitStatus=* | TimeoutStartSec=*) props+=(-p "$line") ;;
  esac
done < "$PROJ/deploy/hoodride-verify.service"
systemd-run --quiet --no-block --unit="$U" "${props[@]}" /bin/sleep 60
for _ in $(seq 50); do
  [ "$(systemctl show -p MainPID --value "$U")" != 0 ] && break
  sleep 0.1
done
timeout 20 systemctl stop "$U"
echo "case stopped_before_trap: $(systemctl show -p Result --value "$U") $(systemctl show -p ActiveState --value "$U")"
