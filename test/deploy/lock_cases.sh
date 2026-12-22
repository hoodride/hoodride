#!/bin/bash
# deploy.sh's lock RUN on Linux (next batch): its own lines, read out of
# deploy.sh, with APP a folder of the test's. A deploy already running (the
# lock held by another process): the second stops, saying so; none
# running: it goes on; the first one ended: the next goes on.
# Each case prints "case NAME: exit N | what it said".
# Usage: lock_cases.sh PROJECT
set -u
PROJ="$1"
R="$(mktemp -d)"
trap 'rm -rf "$R"' EXIT
LOCK="$(sed -n '/^# (the deploy lock)/,/^flock -n 9/p' "$PROJ/deploy/deploy.sh")"
[ -n "$LOCK" ] || { echo "no lock lines in deploy.sh"; exit 1; }

run() {
  local name="$1" out code
  out="$(APP="$R" bash -c "set -euo pipefail; $LOCK
echo went-on" 2>&1)"
  code=$?
  echo "case $name: exit $code | $(printf '%s' "$out" | tr '\n' '|')"
}

run free
# a first deploy holding it (as deploy.sh's own fd, open while it runs)
( exec 9>"$R/.deploy.lock"; flock 9; touch "$R/held"; exec sleep 5 ) &
holder=$!
for _ in $(seq 50); do [ -e "$R/held" ] && break; sleep 0.1; done
# (said plainly when the holder never took it — a slow start, never a
# confusing result: round N5)
[ -e "$R/held" ] || echo "case held: holder never took the lock"
run held
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
run released
