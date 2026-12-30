#!/bin/bash
# (round D1) run with sh (dash: no BASH_SOURCE) — handed to bash first
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Switch the live app to a built release — or, if it fails, put everything
# back as it was: the database AND the code (owner, 2026-11-11). Run by
# deploy.sh as your own user (it uses sudo for each step):
#
#   deploy/switch.sh /opt/hoodride/releases/YYYYMMDD-HHMMSS
#
# Exit 0: the new release is live and answers. Exit 1: it isn't — the
# previous release is back on the database as it was, or (if the database
# couldn't be put back) the app is left STOPPED: down beats wrong (the old
# version on a half-restored or empty database looks healthy, no accounts).
#
# Why (reproduced 2026-11-11): database changes run when a version starts.
# A new version that changed the database and then failed was switched back
# from, its changes kept: the old version failed every sign-in — and passed
# the check. Now the database is copied (app stopped: exact) before the new
# version starts, and put back if it fails.
#
# From the switch on, ANY way out short of "healthy" — the start failing,
# the check failing, a dropped connection or Ctrl-C — rolls back, and the
# rollback itself can't be cut off. Before the switch, the running version
# simply starts again. What it says is also kept in $LOG
# (/var/tmp/hoodride-deploy.log): a dropped connection's deploy is read there.
#
# The release phase (round B7 — Heroku's release phase, Fly's
# release_command, Northflank: back up, then migrate, then start only if it
# succeeded): the new release's database changes run ON THEIR OWN, after the
# copy and before it starts — no start-up time limit on them (a VACUUM of a
# large database), and failing, the copy is put back and the old release
# started, the new one never.
#
# (Every outside command can be replaced, for the tests:
#  HOODRIDE_APP, HOODRIDE_SYSTEMCTL, HOODRIDE_DBCOPY, HOODRIDE_MIGRATE,
#  HOODRIDE_HEALTHY, HOODRIDE_CURRENT_FILE.)
set -euo pipefail

NEW="${1:?usage: switch.sh RELEASE_DIR}"
APP="${HOODRIDE_APP:-/opt/hoodride}"
# (cleanup batch — BashFAQ/028, bug-bash: absolute, CDPATH cleared)
HERE="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null && pwd)"
SYSTEMCTL=(sudo /usr/bin/systemctl)
# (root-owned copies the server's sudo rules name exactly — sudo_rules.sh;
# never a file in your own folder: editable, it would run anything as root)
DBCOPY=(sudo /usr/local/sbin/hoodride-db-copy)
MIGRATE=(sudo /usr/local/sbin/hoodride-migrate)
# (the tests' stand-ins: one program each, no arguments of their own)
if [ -n "${HOODRIDE_SYSTEMCTL:-}" ]; then SYSTEMCTL=("$HOODRIDE_SYSTEMCTL"); fi
if [ -n "${HOODRIDE_DBCOPY:-}" ]; then DBCOPY=("$HOODRIDE_DBCOPY"); fi
if [ -n "${HOODRIDE_MIGRATE:-}" ]; then MIGRATE=("$HOODRIDE_MIGRATE"); fi
TAG="$(basename "$NEW")"
LOG="${HOODRIDE_DEPLOY_LOG:-/var/tmp/hoodride-deploy.log}"
# a log it can't write (another user's file, a read-only disk) must never
# block anything — least of all putting the database back: none then
# (the 80-item check, B9 — bash applies redirections left to right: the
# failed open's own error came before a 2>/dev/null after it) quiet: braced
{ : >> "$LOG"; } 2>/dev/null || LOG=/dev/null

# output gone (a dropped ssh connection) must never kill this half-way:
# writing to it then just fails. Everything said also goes to $LOG
trap '' PIPE
say() {
  echo "$*" >> "$LOG" 2>/dev/null || true
  echo "$*" 2>/dev/null || true
}
# (wizard part 2) the updater's steps and result, as "::step NAME" and
# "::result WORD" lines (update.sh reads only those words) — only when it
# asks (HOODRIDE_STEPS): a deploy by hand says what it always said
mark() {
  [ -z "${HOODRIDE_STEPS:-}" ] || echo "::$*" 2>/dev/null || true
}

# "current": the symlink to the live release. (Tests on a machine without
# symlinks set HOODRIDE_CURRENT_FILE=1: a plain file holding the path.)
point_at() {
  if [ -n "${HOODRIDE_CURRENT_FILE:-}" ]; then printf '%s' "$1" > "$APP/current"; else ln -sfn "$1" "$APP/current"; fi
}
current() {
  # (round P5 — GNU readlink: -f names a path even when nothing is there;
  # -e only one that exists) a first deploy has no "current": none, never
  # "current" itself — the rollback once pointed current at itself
  if [ -n "${HOODRIDE_CURRENT_FILE:-}" ]; then cat "$APP/current" 2>/dev/null || true; else readlink -e "$APP/current" 2>/dev/null || true; fi
}
PREV="$(current)"

# as cloudflared: the same user, group and socket the tunnel uses
healthy() {
  if [ -n "${HOODRIDE_HEALTHY:-}" ]; then
    # (round P1 — bug-bash: a bare return inside a trap's handler returns the
    # status from BEFORE the trap: the rollback's check read a pass as a fail)
    bash -c "$HOODRIDE_HEALTHY"
    return $?
  fi
  for _ in $(seq 1 30); do
    # /api/health: the database can be WRITTEN (HoodrideWeb.Health) — /api/me
    # read nothing with no session: a read-only database passed
    code="$(sudo -u cloudflared /usr/local/sbin/hoodride-socket-get --status /api/health || true)"
    [ "$code" = 200 ] && return 0
    # (a rollback to a release from BEFORE /api/health — its 404 isn't a
    # failure: that release is checked the old way, /api/me)
    if [ "${1:-}" = previous ] && [ "$code" = 404 ]; then
      code="$(sudo -u cloudflared /usr/local/sbin/hoodride-socket-get --status /api/me || true)"
      [ "$code" = 200 ] && return 0
    fi
    sleep 1
  done
  return 1
}

# the new version failed (or the deploy was cut off after the switch): its
# database changes undone FIRST — the old version can't read a newer
# version's database (it refuses to start on one: Hoodride.SchemaCheck)
rollback() {
  trap - EXIT
  # nothing stops it half-way now: not a hang-up, Ctrl-C, or output gone
  # (a dropped ssh connection sends the first and does the last)
  trap '' HUP INT TERM
  set +e
  say "the new release isn't live — see: journalctl -u hoodride -n 50 (its database changes: $LOG)"
  # not stopped: nothing put back — renaming files under a running app's
  # open database would corrupt it. Left as it is (the new release)
  if ! "${SYSTEMCTL[@]}" stop hoodride; then
    # (round P5 — facts: which release is in place; round P6: "in place",
    # never "running" — a start that failed never ran; round P7: read from
    # "current" itself — a flag set a command later missed an interrupt
    # between the two)
    now="$(current)"
    if [ -n "$now" ] && { [ "$now" = "$NEW" ] || [ "$now" = "$(readlink -e "$NEW" 2>/dev/null || true)" ]; }; then
      in_place="the new release is in place"
    else
      in_place="the release before is still in place"
    fi
    say "couldn't stop the app — the database NOT put back ($in_place). The copy: /var/lib/hoodride-copies/$TAG"
    # (round P4 — AWS ECS: each way a rollback ends, its own state) never
    # switched back: the new release still runs
    mark result not_stopped
    exit 1
  fi
  # (round B8) the release phase's database changes stopped too, waited
  # for — a unit of their own (systemd-run), never ended by a dropped
  # connection: the copy is never put back under changes still being written
  if ! "${MIGRATE[@]}" --stop >> "$LOG" 2>&1; then
    say "couldn't stop the database changes — the database NOT put back; the app is left STOPPED. The copy: /var/lib/hoodride-copies/$TAG"
    mark result left_stopped
    exit 1
  fi
  # (the 80-item check, B8) switched back FIRST: the app starts at boot —
  # a reboot after the copy went back, still pointing at the new version,
  # started it on the copy (its changes run again). Now any boot from here
  # starts only the version before
  if [ -n "$PREV" ] && [ -d "$PREV" ]; then point_at "$PREV"; fi
  "${DBCOPY[@]}" restore "$TAG" >> "$LOG" 2>&1
  case $? in
    0) ;;
    # (the 80-item check, B2 — reproduced: only the flush after the put-back
    # failing was said as "couldn't put the database back") db_copy.sh's 3
    3)
      say "the database put back, but its last step on disk failed (which one: $LOG) — the app is left STOPPED. The copy: /var/lib/hoodride-copies/$TAG"
      mark result left_stopped
      exit 1 ;;
    *)
      say "couldn't put the database back — the app is left STOPPED. The copy: /var/lib/hoodride-copies/$TAG"
      mark result left_stopped
      exit 1 ;;
  esac
  if [ -n "$PREV" ] && [ -d "$PREV" ]; then
    "${SYSTEMCTL[@]}" start hoodride
    if healthy previous; then
      say "switched back: $PREV"
      mark result switched_back
      exit 1
    fi
    say "the previous release doesn't answer either"
    mark result down
    exit 1
  fi
  # (no release before to switch back to: the database put back, the app
  # left stopped)
  say "no release before to switch back to — the app is left STOPPED"
  mark result left_stopped
  exit 1
}

# (round P7) database changes left running by an update killed part way —
# a unit of their own (systemd-run), never ended with it — stopped and
# waited for FIRST: the copy is never taken under changes being written.
# Not stopped: nothing touched, the app as it was
if ! "${MIGRATE[@]}" --stop >> "$LOG" 2>&1; then
  say "couldn't stop database changes left running from before — nothing switched (journalctl -u hoodride-migrate)"
  # (round P8: its own word — the app may already be stopped, left so by
  # the run that was cut off: never "the version before still runs")
  mark result changes_running
  exit 1
fi

# cut off before the switch: the running version (still "current") starts
# again. Set before the stop: no moment stopped without it (starting a
# running app does nothing)
# (said if it doesn't: review of 2026.12.6 — "the running version starts
# again" was said before trying, its start refused on a half put-back
# database)
start_again() {
  "${SYSTEMCTL[@]}" start hoodride || say "the app didn't start — see: journalctl -u hoodride -n 50"
}
trap start_again EXIT
# (its copy's name said BEFORE it's made — written down first, as a
# write-ahead log's: an updater killed in between still knows which it is)
mark copying "$TAG"
mark step copy
"${SYSTEMCTL[@]}" stop hoodride
if ! "${DBCOPY[@]}" snapshot "$TAG"; then
  say "couldn't copy the database — nothing switched; starting the app again"
  mark result unchanged
  exit 1
fi

# from here, anything but "healthy" rolls back
trap rollback EXIT
# the release phase: its database changes, no time limit, the app stopped
mark step changes
say "database changes: $NEW"
# (round B9 — Heroku's release-phase output: what it said kept in the
# deploy's log too, read after a dropped connection; on screen as it goes.
# A screen gone never fails the step: only the step's own answer counts)
set +e
"${MIGRATE[@]}" "$NEW" 2>&1 | while IFS= read -r line || [ -n "$line" ]; do say "  $line"; done
migrated="${PIPESTATUS[0]}"
set -e
if [ "$migrated" != 0 ]; then
  say "the new release's database changes failed — never started (what they said: above, and in $LOG)"
  rollback
fi
# (round P6) the switch itself counted as the start: a link that can't be
# changed (a disk gone read-only) is "didn't start" — never blamed on the
# database changes, which passed
mark step start
point_at "$NEW"
# (its start failing: out at once — the rollback above runs)
"${SYSTEMCTL[@]}" start hoodride
mark step health
if healthy; then
  trap - EXIT
  # (the 80-item check, A27 — reproduced: "current" pointed elsewhere by
  # hand while this started — the runbook's step 4 beside an update — and
  # it said "live" while the other release ran) the release in place
  # checked: another — said so; nothing undone under the admin's hands,
  # the copy kept as the way back
  now="$(current)"
  if [ "$now" != "$NEW" ] && [ "$now" != "$(readlink -e "$NEW" 2>/dev/null || true)" ]; then
    # (facts — review of 2026.12.6: what the next start runs, never "not
    # live" of a version that may be the one answering)
    say "the release in place was changed meanwhile: ${now:-none} — not $NEW: that's what the app's next start runs. Nothing switched back. What was started: $NEW — its database changes, if it has any, were run before it started; the copy from before them: /var/lib/hoodride-copies/$TAG"
    mark result changed_meanwhile
    # (its own code — test-gap review, 2026-12-29: the app runs from $NEW,
    # started and answering; deploy.sh keeps that folder, never removing it
    # as a release that didn't go live)
    exit 4
  fi
  # (round P8) its copy may now be rotated out like any other (a failed
  # settle only keeps it until age removes it)
  "${DBCOPY[@]}" settle "$TAG" >> "$LOG" 2>&1 || true
  say "live: $NEW"
  mark result live
  exit 0
fi
rollback
