#!/bin/bash
# deploy/migrate.sh RUN, every branch, on Linux (round B7 — as
# dropped_connection.sh for switch.sh): its outside pieces stand-ins — the
# service's state, the settings file, the releases folder, the app's user.
# Each case prints "case NAME: exit N | what it said | what ran".
# Usage: migrate_cases.sh PROJECT
set -u
PROJ="$1"
M="$PROJ/deploy/migrate.sh"
R="$(mktemp -d)"
# (round B10: its folder gone however it ends)
trap 'rm -rf "$R"' EXIT
REL="$R/releases"
STATE="$R/state"
mkdir -p "$STATE"
printf 'SECRET_KEY_BASE="abc def"\nPHX_HOST=example.org\nPHX_SERVER=true\nRELEASE_COOKIE=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n# a comment\n' > "$R/env"

# the service's state: read from a file; a stop, noted
cat > "$R/systemctl.sh" <<SC
#!/bin/bash
case "\$1" in
  stop) echo "stopped \${*:2}" >> "$R/stops" ;;
  show) case "\${@: -1}" in
      hoodride-migrate) [ -e "$R/show_fails" ] && exit 1; cat "$R/unit_now" 2>/dev/null || echo inactive ;;
      hoodride-migrate-check) cat "$R/check_now" 2>/dev/null || echo inactive ;;
      *) cat "$R/state_now" ;;
    esac ;;
esac
SC
# (round B8) systemd-run, as systemd would run it: the arguments noted;
# WorkingDirectory made (StateDirectory= — systemd makes the data folder),
# the settings file read, Environment= set, UnsetEnvironment= unset; then
# the command
cat > "$R/systemd_run.sh" <<'SR'
#!/bin/bash
# (each unit's arguments noted: the changes', and the check's)
[ "$1" = --unit=hoodride-migrate ] && printf '%s\n' "$@" > "$FAKE_R/run_args"
[ "$1" = --unit=hoodride-migrate-check ] && printf '%s\n' "$@" > "$FAKE_R/check_args"
while [ $# -gt 0 ] && [ "$1" != "--" ]; do
  if [ "$1" = "-p" ]; then
    case "$2" in
      WorkingDirectory=*) wd="${2#WorkingDirectory=}"; mkdir -p "$wd"; cd "$wd" ;;
      EnvironmentFile=*)
        while IFS= read -r line; do
          [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=\"?([^\"]*)\"?$ ]] && export "${BASH_REMATCH[1]}=${BASH_REMATCH[2]}"
        done < "${2#EnvironmentFile=}" ;;
      Environment=*) export "${2#Environment=}" ;;
      UnsetEnvironment=*) unset "${2#UnsetEnvironment=}" ;;
    esac
    shift 2
  else
    shift
  fi
done
shift
exec "$@"
SR
chmod +x "$R"/*.sh

# a release: its bin/hoodride says what it was given, where, with what
release() {
  mkdir -p "$REL/$1/bin"
  cat > "$REL/$1/bin/hoodride" <<'RB'
#!/bin/bash
# (the check: before — changes to run unless up to date; after — all run,
# unless the test says some were left. Its expression exactly as the
# script must give it: a halt on "not all run" — round B10)
case "$2" in
  *migrated*)
    [ "$2" = 'if Hoodride.Release.migrated?(), do: IO.puts("MIGRATED"), else: System.halt(3)' ] || { echo "check: unexpected expression: $2"; exit 9; }
    # (a check stopped from outside — the VM ends cleanly, saying nothing)
    [ -e "$FAKE_R/check_silent" ] && exit 0
    # (round B12: a check that crashed; one that said MIGRATED but failed;
    # one with a log line beside its answer; the check after, silent)
    [ -e "$FAKE_R/check_crash" ] && { echo "** (RuntimeError) database locked"; exit 1; }
    [ -e "$FAKE_R/check_said_but_failed" ] && { echo MIGRATED; exit 1; }
    [ -e "$FAKE_R/post_silent" ] && [ -e "$FAKE_R/done" ] && exit 0
    [ -e "$FAKE_R/check_noisy" ] && { echo "10:00:00.000 [info] Migrations already up"; echo MIGRATED; exit 0; }
    [ -n "${FAKE_UPTODATE:-}" ] && { echo MIGRATED; exit 0; }
    [ -e "$FAKE_R/left" ] && exit 3
    [ -e "$FAKE_R/done" ] && { echo MIGRATED; exit 0; }
    exit 3 ;;
  *migrate*) touch "$FAKE_R/done" ;;
esac
echo "ran $(basename "$(dirname "$(dirname "$0")")") $1 $2 in=$(basename "$PWD") tmp=$(basename "$SQLITE_TMPDIR") db=$(basename "$DATABASE_PATH") key=[$SECRET_KEY_BASE] cookie=${#RELEASE_COOKIE} server=${PHX_SERVER:-unset}"
RB
  chmod +x "$REL/$1/bin/hoodride"
}

run() {
  local name="$1"
  shift
  local out code
  rm -f "$R/done"
  out="$(HOODRIDE_TEST=1 HOODRIDE_SYSTEMCTL="$R/systemctl.sh" HOODRIDE_ENV_FILE="$R/env" \
    HOODRIDE_RELEASES="$REL" HOODRIDE_STATE_DIR="$STATE" HOODRIDE_SYSTEMD_RUN="$R/systemd_run.sh" \
    FAKE_R="$R" PHX_SERVER=true bash "$M" "$@" 2>&1)"
  code=$?
  echo "case $name: exit $code | $(printf '%s' "$out" | tr '\n' '|')"
}

echo inactive > "$R/state_now"
run none_built
release 20261101-100000
release 20261219-100000
echo active > "$R/state_now"
run running
echo activating > "$R/state_now"
run restarting
echo failed > "$R/state_now"
run failed_state
echo inactive > "$R/state_now"
# (round E14) a build or download that stopped half way (FOLDER.part) sorts
# after its own name: never the one taken
release 20261219-100000.part
run newest
rm -rf "$REL/20261219-100000.part"
run named "$REL/20261101-100000"
mkdir -p "$R/elsewhere/bin"
cp "$REL/20261101-100000/bin/hoodride" "$R/elsewhere/bin/"
run outside "$R/elsewhere"
run climbing_out "$REL/../elsewhere"
mkdir -p "$REL/20261220-empty"
run no_program "$REL/20261220-empty"
# (round B8: the classic prefix slip — a sibling folder named like it; a
# link inside the releases folder pointing out of it)
mkdir -p "$REL-evil/x/bin"
cp "$REL/20261101-100000/bin/hoodride" "$REL-evil/x/bin/"
run sibling "$REL-evil/x"
ln -s "$R/elsewhere" "$REL/20261221-link"
run link_out "$REL/20261221-link"
rm -f "$REL/20261221-link"
# (round B8) a fresh install: the data folder not made yet — setup.sh never
# makes it (systemd does, StateDirectory=): the first deploy must still work
rm -rf "$REL/20261220-empty"
rm -rf "$STATE"
run fresh_install
# (what systemd-run was given — one per line)
echo "args: $(tr '\n' '|' < "$R/run_args")"
echo "check_args: $(tr '\n' '|' < "$R/check_args")"
# (the rollback's stop: the unit stopped; still running after — said so)
run stop --stop
echo "stops: $(tr '\n' ',' < "$R/stops" 2>/dev/null)"
echo deactivating > "$R/unit_now"
run stop_stuck --stop
rm -f "$R/unit_now"
# (round B9) systemctl itself failing: never taken as stopped
touch "$R/show_fails"
run stop_unknown --stop
rm -f "$R/show_fails"
# (round B10) the check after it still running: never taken as stopped —
# the copy would go back under it
echo deactivating > "$R/check_now"
run stop_check_stuck --stop
rm -f "$R/check_now"
# (round B9) a run stopped from outside: some left — said, a failure
touch "$R/left"
run stopped_outside
rm -f "$R/left"
# (round B9) short of disk: said, nothing run
printf '%01000d' 0 > "$STATE/hoodride.db"
HOODRIDE_FREE_BYTES=1500 run low_disk
# (round B11 — fail-safe: "nothing to change" only when the check SAYS so;
# a check ended from outside, silent: never taken as done)
touch "$R/check_silent"
HOODRIDE_FREE_BYTES=2500 run check_silent
rm -f "$R/check_silent"
# (round B12) more ways a check can't be trusted — and one it can
touch "$R/check_crash"
HOODRIDE_FREE_BYTES=2500 run check_crash
rm -f "$R/check_crash"
touch "$R/check_said_but_failed"
HOODRIDE_FREE_BYTES=2500 run check_said_but_failed
rm -f "$R/check_said_but_failed"
touch "$R/post_silent"
HOODRIDE_FREE_BYTES=2500 run post_silent
rm -f "$R/post_silent"
touch "$R/check_noisy"
HOODRIDE_FREE_BYTES=10 run check_noisy
rm -f "$R/check_noisy"
# (round B10) room enough: run
HOODRIDE_FREE_BYTES=2500 run enough_disk
# (round B10) nothing to change: no disk asked for, nothing run
FAKE_UPTODATE=1 HOODRIDE_FREE_BYTES=10 run nothing_to_do
rm -f "$STATE/hoodride.db"
rm -rf "$R"
