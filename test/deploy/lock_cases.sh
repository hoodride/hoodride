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
trap 'rm -rf "${R:?}"' EXIT
# (round P5: the lock is an if-block now — its message says when it's the
# updater's switch — read up to its own fi)
LOCK="$(sed -n '/^# (the deploy lock)/,/^fi$/p' "$PROJ/deploy/deploy.sh")"
[ -n "$LOCK" ] || { echo "no lock lines in deploy.sh"; exit 1; }

# (round P6) as deploy.sh runs them: FROM set (empty — a deploy by hand),
# and systemctl a stand-in (no updater running — never this machine's)
mkdir -p "$R/sc"
printf '#!/bin/sh\necho inactive\n' > "$R/sc/systemctl"; chmod +x "$R/sc/systemctl"
run() {
  local name="$1" out code
  out="$(APP="$R" PATH="$R/sc:$PATH" bash -c "set -euo pipefail; FROM=''; $LOCK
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
