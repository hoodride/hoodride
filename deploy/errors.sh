#!/usr/bin/env bash
# What went wrong lately, from the live server's log — grouped, most
# frequent first (owner, 2026-11-10):
#   client error: …         the app's error reports (WHAT broke, never who)
#   repair: …               the sweeper fixed something that should never be
#   sweep step … failed     a clean-up step crashed (the rest still ran)
#   memory: …               new people turned away while memory was short, and
#                           let in again (Hoodride.Admission), with the readings
#   copies cleanup: …       the daily removal of old database copies is not on,
#                           or its last run failed (a state NOW, not "since")
#   sign-in: …              sign-ins that couldn't be read or deleted (the
#                           privacy page: expired ones gone within a day)
#   turnstile: …            Cloudflare's check down: "paused" as sign-ins
#                           start being refused, "answered again" as it ends
#                           (how long, and why, under the details); or many
#                           failed checks (scripts trying to sign in)
# Run from this machine:
#   deploy/errors.sh                  the last 24 hours
#   deploy/errors.sh "2 hours ago"    any journalctl --since
# Exit: 0 nothing went wrong · 1 something did (listed) · 2 the log couldn't
# be read (never "nothing went wrong" when it simply couldn't look).
# One SSH login (the server allows 6 per 30 s).
set -uo pipefail

SINCE="${1:-24 hours ago}"
# the SSH key: HOODRIDE_KEY=path, else ssh's own choice (~/.ssh/config)
HOST="${HOODRIDE_HOST:-hood@72.14.182.98}"
key=()
if [ -n "${HOODRIDE_KEY:-}" ]; then key=(-i "$HOODRIDE_KEY"); fi

# (quoted for the remote shell: a ' in it can't run anything there)
since_q=$(printf '%q' "$SINCE")
# shellcheck disable=SC2029 # expanded here on purpose, quoted for there
# read as a member of systemd-journal (deploy/sudo_rules.sh), no sudo. Not a
# member: journalctl would show NOTHING and this would say "nothing went
# wrong" — so that's a failure too
# (HOODRIDE_LOG_FILE: a log file read instead — the tests, never the server)
#
# Asked in the same login, after the log: the daily removal of old database
# copies (hoodride-copies-prune — the privacy page's 14 days) logs to its own
# unit, so a failing run or a timer switched off went unseen (owner,
# 2026-12-06). Reading a unit's state needs no sudo. (ErrorsShTest runs it)
# On = enabled AND running (one stopped by hand stays "enabled", with no runs,
# till a reboot); "failed" stays until a daily run goes well or a reboot (a
# deploy's own prune doesn't clear it). systemd's own complaints hidden: the line says it
CLEANUP_CHECK='{ systemctl is-enabled --quiet hoodride-copies-prune.timer && systemctl is-active --quiet hoodride-copies-prune.timer; } 2>/dev/null || echo "copies cleanup: the daily removal of old database copies is not on (on the server: sudo bash ~/hoodride/deploy/setup.sh)"
systemctl is-failed --quiet hoodride-copies-prune.service 2>/dev/null && echo "copies cleanup: its last run failed — shown until a daily run goes well or the server restarts (systemctl status hoodride-copies-prune)"'
if [ -n "${HOODRIDE_LOG_FILE:-}" ]; then
  log=$(cat "$HOODRIDE_LOG_FILE") || exit 2
elif ! log=$(ssh ${key[@]+"${key[@]}"} "$HOST" "id -nG | grep -qw systemd-journal && journalctl -u hoodride --since $since_q -o cat --no-pager && { $CLEANUP_CHECK; true; }"); then
  echo "FAIL: couldn't read the server's log (ssh refused, or not in systemd-journal: deploy/sudo_rules.sh) — nothing checked"
  exit 2
fi

lines=$(printf '%s\n' "$log" |
  grep -E 'client error:|repair: |sweep step .* failed|sign-in: |turnstile: |memory: (refusing|accepting) |^copies cleanup: |error log: ' |
  sed -E 's/^.*\[(warning|error)\] //; s/ build=[0-9a-f]+//')

# a line's facts ([how: …] — a load report's, loadcheck.js; Cloudflare's
# check's reason and how long it was out, round D3) differ line to line:
# grouped WITHOUT them (else ten alike were ten lines of 1), and the facts
# counted on their own below
found=$(printf '%s\n' "$lines" | sed -E 's/ \[how: [^]]*\]//' | grep -v '^$' |
  sort | uniq -c | sort -rn | head -50)
facts=$(printf '%s\n' "$lines" | grep -oE '\[how: [^]]*\]' | sed -E 's/^\[//; s/\]$//' |
  sort | uniq -c | sort -rn | head -20)

if [ -z "$found" ]; then
  echo "nothing went wrong since $SINCE"
  exit 0
fi

echo "since $SINCE (count, what):"
echo "$found"
if [ -n "$facts" ]; then
  echo "the details (count, details):"
  echo "$facts"
fi
exit 1
