#!/bin/bash
# deploy/update.sh (the updater — wizard part 2) RUN on Linux, every way an
# update can go: stand-ins for GitHub's answer (a file), the download
# (hoodride-fetch), the new release's setup.sh and deploy.sh (their
# "::step" / "::result" lines as the real ones print them), systemctl, and
# "as the admin" (runs the command as is). Each case prints
#   case NAME: exit N | state=… step=… from=… to=… | request=gone|left | what it said
# Usage: update_cases.sh PROJECT
set -u
PROJ="$1"
U="$PROJ/deploy/update.sh"
R="$(mktemp -d)"
# (round P10) any run of its own still going (a follow case's background
# --run, a cut-off case) stopped first — only those started from this run's
# own folder: never left behind, never another run's
# (round P16) …and the case running when this script is stopped (the outer
# watchdog's TERM): its own process group (setsid, below) KILLed whole — the
# updater it runs never has this run's folder on its command line
CUR=
trap '[ -z "$CUR" ] || kill -KILL -- "-$CUR" 2>/dev/null; pkill -KILL -f -- "${R:?}/" 2>/dev/null; chmod -R u+rwX "$R" 2>/dev/null; rm -rf "${R:?}"' EXIT
# (the standard bash cleanup: a stop signal turned into an exit, so the
# EXIT cleanup above runs whatever the script was doing when it came)
trap 'exit 143' TERM; trap 'exit 130' INT; trap 'exit 129' HUP

# the stand-ins: FETCH (FETCH_FAILS=download|verify), the release it
# "unpacks" (its deploy/setup.sh: SETUP_FAILS; its deploy/deploy.sh prints
# DEPLOY_SAYS, one line per "|")
mkdir -p "$R/bin"
cat > "$R/bin/fetch" <<'SH'
#!/bin/bash
echo "$*" >> "$LOGS/fetch.args"
stat -c %a "$(dirname "$2")" "$(dirname "$(dirname "$2")")" | tr '\n' ' ' > "$LOGS/fetch.modes"
[ "${FETCH_FAILS:-}" = download ] && { echo "fetch: couldn't download"; exit 1; }
[ -n "${HOODRIDE_STEPS:-}" ] && echo "::step verify"
[ "${FETCH_FAILS:-}" = verify ] && { echo "fetch: isn't signed with the project's key"; exit 1; }
mkdir -p "$2/deploy"
cat > "$2/deploy/setup.sh" <<'IN'
echo "setup ran as root for ${SUDO_USER:-nobody} fd8=$([ -e /proc/self/fd/8 ] && echo open || echo closed)" >> "$LOGS/setup.log"
[ -z "${SETUP_FAILS:-}" ] || { echo "setup: failed"; exit 1; }
echo "setup: done"
IN
cat > "$2/deploy/deploy.sh" <<'IN'
echo "$*" | sed "s|$WORKROOT|W|g" >> "$LOGS/deploy.args"
# (a switch that takes a while: DEPLOY_SLEEP seconds first)
[ -z "${DEPLOY_SLEEP:-}" ] || sleep "$DEPLOY_SLEEP"
echo "steps=${HOODRIDE_STEPS:-}" >> "$LOGS/deploy.args"
IFS='|' read -r -a lines <<<"${DEPLOY_SAYS:-}"
for l in "${lines[@]}"; do if [ "$l" = ::wait ]; then sleep 60; else echo "$l"; fi; done
IN
echo "fetch: Hood Ride $1, signed with the project's key"
SH
chmod +x "$R/bin/fetch"
printf '#!/bin/sh\necho "as admin: $1 $2" >> "$LOGS/as.log"\n[ -e /proc/self/fd/8 ] && echo "as admin: HAS THE RUN LOCK" >> "$LOGS/as.log"\nexec "$@"\n' > "$R/bin/as"
chmod +x "$R/bin/as"

# this boot (the kernel's boot_id, as update.sh reads it)
echo "aaaa-1111" > "$R/boot_id"
export HOODRIDE_BOOT_ID="$R/boot_id"

# GitHub's answer for the newest release (as its API sends it)
latest() { printf '{\n  "url": "x",\n  "tag_name": "%s",\n  "name": "x"\n}\n' "$1" > "$R/latest.json"; }

# a fresh server state: running VERSION, installed from a release (RELEASE)
fresh() {
  chmod -R u+rwX "$R/app" "$R/state" "$R/logs" 2>/dev/null
  rm -rf "${R:?}/app" "${R:?}/state" "${R:?}/logs" "${R:?}/req"
  mkdir -p "$R/app/releases/20261225-000000/releases" "$R/state" "$R/logs"
  ln -s "$R/app/releases/20261225-000000" "$R/app/current"
  echo "15.0 ${1:-2026.12.0}" > "$R/app/current/releases/start_erl.data"
  echo "${2-${1:-2026.12.0}}" > "$R/app/current/RELEASE"
  : > "$R/req"
  # (round P19) the database copies the cases name — each finished and unsettled, as
  # db_copy.sh snapshot leaves one (restore and settle remove the mark)
  rm -rf "${R:?}/copies"
  for n in 000001 000002 000003 000004 000005 000006 000007 000008 000009 000010 000011 120000; do
    mkdir -p "$R/copies/20261225-$n"; : > "$R/copies/20261225-$n/unsettled"; : > "$R/copies/20261225-$n/complete"
  done
}

status() { { tr '\n' ' ' < "$R/state/status"; } 2>/dev/null | sed -E 's/id=[^ ]* //; s/at=[^ ]* ?//; s/boot=[^ ]* ?//; s/copy= //; s/copy=$//; s/orig= //; s/orig=$//'; }

# (round P14) each run time-limited: one that never ends (an updater broken
# so it waits forever) FAILS its case — exit 124 or 137 — never hangs the
# whole run; --run ignores TERM, hence -k (KILL 5 s later)
# (round P13) a helper still waiting for a line that never came (follow()
# broken) stopped, never waited on — the case then FAILS, never hangs
stop_helpers() { local j; for j in $(jobs -p); do kill "$j" 2>/dev/null; done; wait 2>/dev/null; }
# (round P15) a background run waited for at most CASE_SECS — one that
# never ends is said (a line the expected map lacks) and KILLed, never waited
# on for good
wait_runner() {
  local name="$1" _
  for _ in $(seq $(( ${CASE_SECS:-90} * 10 ))); do kill -0 "$runner" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$runner" 2>/dev/null; then
    echo "case ${name}_never_ended: yes"
    kill -KILL -- "-$runner" 2>/dev/null
  fi
  wait "$runner"; local code=$?
  CUR=
  return "$code"
}
# (round P15 — the standard test watchdog: coreutils' timeout-group test,
# the kernel selftest harness, nextest — a process GROUP of its own, KILLed
# whole when its time is up: a child left running — TERM ignored, as --run
# ignores it — never holds the case, nor outlives it)
limited() {
  local pid _
  setsid "$@" & pid=$!; CUR=$pid
  for _ in $(seq $(( ${CASE_SECS:-90} * 10 ))); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  kill -0 "$pid" 2>/dev/null && kill -KILL -- "-$pid" 2>/dev/null
  wait "$pid"; local code=$?
  CUR=
  return "$code"
}
run() {
  local name="$1" out code; shift
  # (round P3) its output also kept in run.out as it goes — a case can
  # wait for a line before it changes anything (no sleeps to race)
  rm -f "${R:?}/run.out"
  limited env HOODRIDE_TEST=1 HOODRIDE_APP="$R/app" HOODRIDE_STATE="$R/state" HOODRIDE_REQUEST="$R/req" \
    HOODRIDE_LATEST="${LATEST:-file://$R/latest.json}" HOODRIDE_FETCH="${FETCH:-$R/bin/fetch}" \
    HOODRIDE_AS="${AS-$R/bin/as}" HOODRIDE_SYSTEMCTL="${SYSTEMCTL_:-false}" HOODRIDE_WAIT=15 \
    HOODRIDE_COPIES="$R/copies" PATH="${RUNPATH:-$PATH}" \
    LOGS="$R/logs" WORKROOT="$R/state/work" bash "$U" "$@" > "$R/run.out" 2>&1
  code=$?
  out="$(cat "$R/run.out" 2>/dev/null)"
  local line
  line="case $name: exit $code | $(status)| request=$([ -e "$R/req" ] || [ -L "$R/req" ] && echo left || echo gone) | $(printf '%s' "$out" | sed "s|$R|R|g" | tr '\n' '|')"
  # (a name made from the clock, as said: MASK — written TAG)
  [ -z "${MASK:-}" ] || line="${line//"$MASK"/TAG}"
  echo "$line"
}

ALL_OK='::step copy|copying...|::step changes|::step start|::step health|live: X|::result live'

# ---- already the newest: nothing downloaded
fresh 2026.12.0; latest v2026.12.0
run newest --run
echo "case newest_fetched: $(cat "$R/logs/fetch.args" 2>/dev/null | wc -l)"
fresh 2026.12.5; latest v2026.12.1
run older_on_github --run
# numbers, never text: 2026.12.10 is newer than 2026.12.9
fresh 2026.12.9; latest v2026.12.10; DEPLOY_SAYS="$ALL_OK" run ten_after_nine --run

# ---- a whole update: every step, in order; the release's own scripts, the
# switch as the admin from root's checked copy; root's copy removed after
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS="$ALL_OK" run good --run
echo "case good_fetch: $(sed "s|$R|R|g" "$R/logs/fetch.args")"
# (round P6) root's folders — the work folder, the state folder — never the
# admin's to write: root runs the release's setup.sh from there
echo "case good_root_modes: $(cat "$R/logs/fetch.modes")"
echo "case good_setup: $(sed "s|for $(id -un) |for ADMIN |" "$R/logs/setup.log")"
echo "case good_deploy: $(tr '\n' ' ' < "$R/logs/deploy.args")"
echo "case good_as: $(sed "s|$R|R|g" "$R/logs/as.log" | tr '\n' '|')"
echo "case good_work_left: $([ -e "$R/state/work" ] && echo yes || echo no)"
echo "case good_status_mode: $(stat -c %a "$R/state/status") $(find "$R/state" -name '.status.*' | wc -l)"

# ---- the new version failed: switched back once — or neither answers
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|::step changes|::step start|::step health|switched back: X|::result switched_back' run switched_back --run
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|::step changes|::step start|::step health|::result down' run down --run
# (the 80-item check, A27) "current" pointed elsewhere while the new version
# started: not live, said so — its copy kept carried, named to put back
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|database copied: /c/20261225-000005 (2 file(s))|::step changes|::step start|::step health|::result changed_meanwhile' run changed_meanwhile --run
# its database changes failed: switched back from the changes step
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|::step changes|the new release'"'"'s database changes failed|::result switched_back' run changes_failed --run
# the copy couldn't be made: nothing switched
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS="::step copy|couldn't copy the database|::result unchanged" run unchanged --run
# deploy.sh stopped before switching (a check of its own): nothing switched
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS="deploy: the tunnel's settings aren't this version's" run deploy_stopped --run

# ---- only its own words taken from deploy.sh's lines
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|::step evil|::step copy; rm -rf /|::result hacked|::step health|::result live' run spoofed --run

# ---- the download and the settings
fresh 2026.12.0; latest v2026.12.1
FETCH_FAILS=download run fetch_download --run
fresh 2026.12.0; latest v2026.12.1
FETCH_FAILS=verify run fetch_verify --run
echo "case fetch_verify_setup: $([ -e "$R/logs/setup.log" ] && echo RAN || echo no)"
fresh 2026.12.0; latest v2026.12.1
SETUP_FAILS=1 run setup_failed --run
echo "case setup_failed_deploy: $([ -e "$R/logs/deploy.args" ] && echo RAN || echo no)"

# ---- GitHub
fresh 2026.12.0
LATEST="file://$R/nothing-there.json" run github_unreachable --run
fresh 2026.12.0; echo '<html>rate limited</html>' > "$R/latest.json"
run github_junk --run
fresh 2026.12.0; latest "v2026.12.1; rm -rf /"
run github_odd_version --run
fresh 2026.12.0; latest "2026.12.1"
run github_no_v --run
# a version far too long (its count 40 digits): refused — the status file stays small
fresh 2026.12.0; latest "v2026.12.1234567890123456789012345678901234567890"
run github_long_version --run
# (round P2 — curl --max-filesize) GitHub's answer at most 1 MB: a bigger one refused
fresh 2026.12.0; { printf '{"tag_name": "v2026.12.1", "x": "'; head -c 2000000 /dev/zero | tr '\0' a; printf '"}'; } > "$R/latest.json"
run github_too_big --run

# HTTPS only outside the tests: a plain http address refused by curl
fresh 2026.12.0
LATEST="http://127.0.0.1:9/latest" run github_http --run

# ---- not installed from a release: the updater leaves it alone
fresh 2026.12.0 ""
run built_here --run
fresh 2026.12.0 2026.11.0
run release_mismatch --run
fresh 2026.12.0; rm "${R:?}/app/current/RELEASE"
run no_release_file --run
# the running version's files are the admin's: a link there is read AS THE
# ADMIN (round P2: only what they could read themselves — runuser_lines
# shows the reads go through runuser) — never by root
fresh 2026.12.0; latest v2026.12.0; echo "15.0 2026.12.0" > "$R/elsewhere"
rm "${R:?}/app/current/releases/start_erl.data"; ln -s "${R:?}/elsewhere" "${R:?}/app/current/releases/start_erl.data"
run start_data_link --run
echo "case start_data_link_as: $(grep -c '^as admin: timeout 5' "$R/logs/as.log")"
fresh 2026.12.0; latest v2026.12.0; echo "2026.12.0" > "$R/elsewhere"
rm "${R:?}/app/current/RELEASE"; ln -s "${R:?}/elsewhere" "${R:?}/app/current/RELEASE"
run release_link --run

# ---- the request file: removed first, a link removed as a link
fresh 2026.12.0; latest v2026.12.0
rm "${R:?}/req"; echo keep > "${R:?}/target"; ln -s "${R:?}/target" "${R:?}/req"
run request_link --run
echo "case request_link_target: $(cat "$R/target" 2>/dev/null || echo GONE)"

# ---- no admin to switch as (the releases folder: root's, or no one's)
fresh 2026.12.0; latest v2026.12.1
run_no_admin() {
  # (a stand-in stat that says root owns it)
  mkdir -p "$R/rootstat"; printf '#!/bin/sh\necho root\n' > "$R/rootstat/stat"; chmod +x "$R/rootstat/stat"
  PATH="$R/rootstat:$PATH" run no_admin --run
}
run_no_admin
# (round P6) …or a user id with no account (stat says UNKNOWN)
fresh 2026.12.0; latest v2026.12.1
mkdir -p "$R/unkstat"; printf '#!/bin/sh\necho UNKNOWN\n' > "$R/unkstat/stat"; chmod +x "$R/unkstat/stat"
# (round P7: an id that WOULD answer for "UNKNOWN" — a user of that name —
# so the explicit check is what refuses it)
printf '#!/bin/sh\n[ "$1" = -u ] && [ "$2" = UNKNOWN ] && { echo 4242; exit 0; }\nexec /usr/bin/id "$@"\n' > "$R/unkstat/id"; chmod +x "$R/unkstat/id"
PATH="$R/unkstat:$PATH" run no_admin_unknown --run

# ---- something unexpected: never left saying "running"
fresh 2026.12.0; latest v2026.12.1
mkdir -p "$R/state/work/stuck/inner"; chmod 0555 "$R/state/work/stuck"
run unexpected --run
chmod -R u+rwX "$R/state/work" 2>/dev/null

# ---- sudo hoodride-update: starts the service, prints its steps as they go
fresh 2026.12.0; latest v2026.12.1
cat > "$R/bin/systemctl" <<SH
#!/bin/bash
echo "\$*" >> "$R/logs/systemctl.args"
[ "\$*" = "start --no-block hoodride-update.service" ] || exit 1
bash "$U" --run > /dev/null 2>&1 &
SH
chmod +x "$R/bin/systemctl"
SYSTEMCTL_="$R/bin/systemctl" DEPLOY_SAYS="$ALL_OK" run follow_good
echo "case follow_systemctl: $(cat "$R/logs/systemctl.args")"
fresh 2026.12.0; latest v2026.12.0
SYSTEMCTL_="$R/bin/systemctl" run follow_newest
fresh 2026.12.0; latest v2026.12.1
SYSTEMCTL_="$R/bin/systemctl" DEPLOY_SAYS='::step copy|::step health|::result switched_back' run follow_switched_back
# the service never starts: said, after the wait
fresh 2026.12.0
SYSTEMCTL_=true run follow_never_started
fresh 2026.12.0
printf 'id=1-2\nstate=failed\nstep=download\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\ncopy=\norig=20261225-000001 2026.12.0\n' > "$R/state/status"
SYSTEMCTL_=true run follow_never_started_orig
fresh 2026.12.0
# anything else on the command line
run usage --now

# ---- (round P1) the admin's folder: never a link (CERT POS01-C — root
# would act wherever it points)
fresh 2026.12.0; latest v2026.12.1
mv "$R/app/releases" "$R/realreleases"; ln -s "$R/realreleases" "$R/app/releases"
run releases_link --run
fresh 2026.12.0; latest v2026.12.1
mv "$R/app" "$R/realapp"; ln -s "$R/realapp" "$R/app"
run app_link --run
rm -f "${R:?}/app"; rm -rf "${R:?}/realapp" "${R:?}/realreleases"

# ---- (round P1) the running version read AS THE ADMIN, a few bytes, a
# version only: a FIFO in its place (it blocks a plain open) given up on;
# something that isn't a version: no version
fresh 2026.12.0; latest v2026.12.1
rm "${R:?}/app/current/releases/start_erl.data"; mkfifo "${R:?}/app/current/releases/start_erl.data"
start=$(date +%s); run start_data_fifo --run; echo "case start_data_fifo_secs: $(( $(date +%s) - start < 15 ))"
fresh 2026.12.0; latest v2026.12.1
echo "15.0 1.2.3.4.5" > "$R/app/current/releases/start_erl.data"; echo "1.2.3.4.5" > "$R/app/current/RELEASE"
run start_data_junk --run

# ---- (round P1) the request a FOLDER (a broken app): removed whole — never
# left to start the updater again and again
fresh 2026.12.0; latest v2026.12.0
rm -f "${R:?}/req"; mkdir -p "${R:?}/req/inside"
run request_dir --run

# ---- (round P11 — systemd.service: a non-essential step's failure never
# blocks the run) a request that can't be removed (an app taken over keeps
# it alive): the update goes on all the same — said; never "failed" at check
fresh 2026.12.0; latest v2026.12.0
rm -f "${R:?}/req"; mkdir -p "$R/req/locked"; : > "$R/req/locked/x"; chmod 0500 "$R/req/locked"
run request_stuck --run
chmod -R u+rwX "$R/req"; rm -rf "${R:?}/req"

# ---- (round P1 — flock -n) a deploy by hand running (its lock held): no
# settings put in place, nothing switched
fresh 2026.12.0; latest v2026.12.1
rm -f "${R:?}/locked"
( exec 9>"$R/app/.deploy.lock"; flock 9; : > "$R/locked"; while [ ! -e "$R/unlock" ]; do sleep 0.1; done ) & holder=$!
until [ -e "$R/locked" ]; do sleep 0.1; done
DEPLOY_SAYS="$ALL_OK" run deploy_locked --run
echo "case deploy_locked_setup: $([ -e "$R/logs/setup.log" ] && echo RAN || echo no)"
: > "${R:?}/unlock"; wait "$holder" 2>/dev/null; rm -f "${R:?}/unlock" "${R:?}/locked"

# ---- (round P1 — systemd.kill, KillMode=mixed) stopped part way through the
# switch: the stop signal ignored, the run goes to its end
fresh 2026.12.0; latest v2026.12.1
setsid env HOODRIDE_TEST=1 HOODRIDE_APP="$R/app" HOODRIDE_STATE="$R/state" HOODRIDE_REQUEST="$R/req" \
    HOODRIDE_LATEST="file://$R/latest.json" HOODRIDE_FETCH="$R/bin/fetch" HOODRIDE_AS="$R/bin/as" \
    LOGS="$R/logs" WORKROOT="$R/state/work" DEPLOY_SLEEP=3 DEPLOY_SAYS="$ALL_OK" \
    bash "$U" --run > "$R/term.out" 2>&1 & runner=$!; CUR=$runner
# (round P14: limited — never reached: said, and the run stopped)
for _ in $(seq 600); do grep -q "update: installing" "$R/term.out" 2>/dev/null && break; sleep 0.1; done
grep -q "update: installing" "$R/term.out" 2>/dev/null || { echo "case never_reached_install: yes"; kill -KILL -- "-$runner" 2>/dev/null; }
kill -TERM "$runner"; wait_runner term; code=$?
echo "case term_ignored: exit $code | $(status)| $(tail -1 "$R/term.out")"
# (round P11) …and a hangup (a `sudo hoodride-update --run` typed by hand,
# its terminal closed): ignored the same
fresh 2026.12.0; latest v2026.12.1
setsid env HOODRIDE_TEST=1 HOODRIDE_APP="$R/app" HOODRIDE_STATE="$R/state" HOODRIDE_REQUEST="$R/req" \
    HOODRIDE_LATEST="file://$R/latest.json" HOODRIDE_FETCH="$R/bin/fetch" HOODRIDE_AS="$R/bin/as" \
    LOGS="$R/logs" WORKROOT="$R/state/work" DEPLOY_SLEEP=3 DEPLOY_SAYS="$ALL_OK" \
    bash "$U" --run > "$R/term.out" 2>&1 & runner=$!; CUR=$runner
# (round P14: limited — never reached: said, and the run stopped)
for _ in $(seq 600); do grep -q "update: installing" "$R/term.out" 2>/dev/null && break; sleep 0.1; done
grep -q "update: installing" "$R/term.out" 2>/dev/null || { echo "case never_reached_install: yes"; kill -KILL -- "-$runner" 2>/dev/null; }
kill -HUP "$runner"; wait_runner hup; code=$?
echo "case hup_ignored: exit $code | $(status)| $(tail -1 "$R/term.out")"
# (round P12) …and a Ctrl-C: ignored the same (a background job starts with
# INT ignored — env --default-signal puts it back, as a terminal would)
fresh 2026.12.0; latest v2026.12.1
setsid env --default-signal=INT HOODRIDE_TEST=1 HOODRIDE_APP="$R/app" HOODRIDE_STATE="$R/state" HOODRIDE_REQUEST="$R/req" \
    HOODRIDE_LATEST="file://$R/latest.json" HOODRIDE_FETCH="$R/bin/fetch" HOODRIDE_AS="$R/bin/as" \
    LOGS="$R/logs" WORKROOT="$R/state/work" DEPLOY_SLEEP=3 DEPLOY_SAYS="$ALL_OK" \
    bash "$U" --run > "$R/term.out" 2>&1 & runner=$!; CUR=$runner
# (round P14: limited — never reached: said, and the run stopped)
for _ in $(seq 600); do grep -q "update: installing" "$R/term.out" 2>/dev/null && break; sleep 0.1; done
grep -q "update: installing" "$R/term.out" 2>/dev/null || { echo "case never_reached_install: yes"; kill -KILL -- "-$runner" 2>/dev/null; }
kill -INT "$runner"; wait_runner int; code=$?
echo "case int_ignored: exit $code | $(status)| $(tail -1 "$R/term.out")"

# ---- (round P1) --stopped (ExecStopPost): a run cut off, still "running",
# marked interrupted; any other ending left as it is
fresh 2026.12.0
printf 'id=1-2\nstate=running\nstep=copy\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' > "$R/state/status"
run stopped_running --stopped
# (round P6) still the app's to read (mktemp makes 0600): the panel shows it
echo "case stopped_running_mode: $(stat -c %a "$R/state/status") $(find "$R/state" -name '.status.*' | wc -l)"
printf 'id=1-2\nstate=done\nstep=health\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' > "$R/state/status"
run stopped_done --stopped
# every run's status names this boot
fresh 2026.12.0; latest v2026.12.0
run boot_named --run
echo "case boot_line: $(grep '^boot=' "$R/state/status")"

# ---- (round P16 — SELF_HOSTING "If an update was stopped part way" reads
# it) a run that never ended: where it got to, from what, its database copy
# — said first by the next run; any other ending, or a status of junk: nothing
for prev in 'interrupted changes 20261225-120000' 'interrupted health 20261225-120000' \
    'running download -' 'interrupted copy -' 'done health 20261225-120000' \
    'failed changes 20261225-120000' 'interrupted bogus 20261225-120000' 'interrupted changes ../../x' \
    'interrupted changes 20261225-120000x'; do
  read -r st sp cp <<<"$prev"
  fresh 2026.12.0; latest v2026.12.0
  { printf 'id=1-2\nstate=%s\nstep=%s\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' "$st" "$sp"
    [ "$cp" = - ] || echo "copy=$cp"; } > "$R/state/status"
  run "said_stopped_${st}_${sp}_${cp//[^0-9a-z]/}" --run
done
# junk versions: never echoed
fresh 2026.12.0; latest v2026.12.0
printf 'id=1-2\nstate=interrupted\nstep=start\nfrom=$(id)\nto=9.9\nat=1\nboot=aaaa-1111\ncopy=20261225-120000\n' > "$R/state/status"
run said_stopped_junk_versions --run
# the run's copy kept in its status, as db_copy.sh names it — once copied;
# a name that isn't a copy's never kept
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|database copied: /var/lib/hoodride-copies/20261225-000001 (2 file(s))|::step changes|::step start|::step health|::result live' run copy_kept --run
echo "case copy_kept_line: $(grep '^copy=' "$R/state/status")"
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|database copied: /x/../../etc (2 file(s))|::step changes|::step start|::step health|::result live' run copy_junk --run
echo "case copy_junk_line: $(grep -c '^copy=.' "$R/state/status")"
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|database copied: /var/lib/hoodride-copies/20261225-000001x (2 file(s))|::step changes|::step start|::step health|::result live' run copy_more --run
echo "case copy_more_line: $(grep -c '^copy=.' "$R/state/status")"
# …and cut off after the copy: the next run names it
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|database copied: /var/lib/hoodride-copies/20261225-000002 (2 file(s))|::step changes' run copy_then_cut --run
sed -i 's/^state=.*/state=interrupted/' "$R/state/status"; latest v2026.12.0
run copy_then_cut_next --run

# (round P17) KILLed right after the copy: its name already kept — the next
# run names it
fresh 2026.12.0; latest v2026.12.1
setsid env HOODRIDE_TEST=1 HOODRIDE_APP="$R/app" HOODRIDE_STATE="$R/state" HOODRIDE_REQUEST="$R/req" \
    HOODRIDE_LATEST="file://$R/latest.json" HOODRIDE_FETCH="$R/bin/fetch" HOODRIDE_AS="$R/bin/as" \
    HOODRIDE_COPIES="$R/copies" LOGS="$R/logs" WORKROOT="$R/state/work" \
    DEPLOY_SAYS='::step copy|database copied: /var/lib/hoodride-copies/20261225-000003 (2 file(s))|::wait' \
    bash "$U" --run > "$R/term.out" 2>&1 & runner=$!; CUR=$runner
for _ in $(seq 600); do grep -q "database copied" "$R/term.out" 2>/dev/null && break; sleep 0.1; done
grep -q "database copied" "$R/term.out" 2>/dev/null || echo "case never_reached_copy: yes"
kill -KILL -- "-$runner" 2>/dev/null; wait "$runner" 2>/dev/null; CUR=
run copy_then_kill_stopped --stopped
latest v2026.12.0
run copy_then_kill_next --run
# …and by a power cut there (no --stopped: still "running", an earlier boot)
fresh 2026.12.0; latest v2026.12.0
printf 'id=1-2\nstate=running\nstep=copy\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=bbbb-2222\ncopy=20261225-000004\norig=\n' > "$R/state/status"
run copy_then_power_cut --run

# (round P17 — dpkg's way) what to put back, carried until a run goes live:
# changes begun, not put back — kept; a later run that changes it again
# never takes its place (its copy is of the changed database); live: gone;
# put back by the run that changed it: gone
o() { printf 'id=1-2\nstate=%s\nstep=%s\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\ncopy=%s\norig=%s\n' "$@" > "$R/state/status"; }
# two stops in a row: the first in its changes, the next while downloading
fresh 2026.12.0; latest v2026.12.0
o interrupted download "" "20261225-000001 2026.12.0"
run orig_two_stops --run
# carried through a run that fails before its changes
fresh 2026.12.0; latest v2026.12.1
o failed download "" "20261225-000001 2026.12.0"
FETCH_FAILS=download run orig_carried_failed --run
# a later run's changes switched back, the version before not answering
# either ("down"): still the first copy (switched back and answering: the
# 80-item check's switched_back_settles, below)
fresh 2026.12.0; latest v2026.12.1
o interrupted changes 20261225-000001 ""
DEPLOY_SAYS='::step copy|database copied: /c/20261225-000005 (2 file(s))|::step changes|::step start|::step health|::result down' run orig_first_kept --run
echo "case orig_first_kept_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone)"
# this run's own changes put back: nothing to put back
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|database copied: /c/20261225-000006 (2 file(s))|::step changes|::step start|::step health|::result switched_back' run orig_own_put_back --run
# …left stopped, never put back: its own copy kept
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|database copied: /c/20261225-000007 (2 file(s))|::step changes|::step start|::step health|::result left_stopped' run orig_own_left --run
# live: gone
fresh 2026.12.0; latest v2026.12.1
o interrupted changes 20261225-000001 ""
DEPLOY_SAYS='::step copy|database copied: /c/20261225-000008 (2 file(s))|::step changes|::step start|::step health|::result live' run orig_live_gone --run
# (round P27) …and settled: the app answered after it (restore refuses it)
echo "case orig_live_gone_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone)"
# junk never carried
for junk in '20261225-000001 9.9' '../x 2026.12.0' '20261225-000001x 2026.12.0' '20261225-000001 2026.12.0 x'; do
  fresh 2026.12.0; latest v2026.12.0
  o failed download "" "$junk"
  run "orig_junk_${junk//[^0-9a-z]/}" --run
done
# (round P18 — the A/B update standard: the way back kept only until the
# running app checks good) the app answering at a run's start: nothing kept
# from before; this run's own copy is then the one, if it changes the
# database and doesn't put it back
printf '#!/bin/sh\n[ -e /proc/self/fd/8 ] && echo "health: HAS THE RUN LOCK" >> "$LOGS/as.log"\nprintf 200\n' > "$R/bin/health200"; printf '#!/bin/sh\nprintf 000\n' > "$R/bin/health000"
chmod +x "$R/bin/health200" "$R/bin/health000"
fresh 2026.12.0; latest v2026.12.0
o interrupted health 20261225-000001 ""
HOODRIDE_HEALTH="$R/bin/health200" run orig_blessed --run
# (round P27) the copy dropped is settled too — the app answered after it
echo "case orig_blessed_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone)"
echo "case orig_blessed_lock: $(grep -c 'HAS THE RUN LOCK' "$R/logs/as.log" 2>/dev/null)"
# (the 80-item check, C11 — reproduced: the app up but not answering, a run
# carrying a copy asked it 30 times while its status — and the panel — said
# "finding the newest version") the step said while it asks: its own
printf '#!/bin/sh\nsed -n "s/^step=//p" "%s/state/status" >> "$LOGS/asked_at"\nprintf 000\n' "$R" > "$R/bin/healthstep"; chmod +x "$R/bin/healthstep"
printf '#!/bin/sh\necho active\n' > "$R/bin/sc_up"; chmod +x "$R/bin/sc_up"
mkdir -p "$R/nosleep"; printf '#!/bin/sh\necho "$1" >> "$LOGS/sleeps"\n' > "$R/nosleep/sleep"; chmod +x "$R/nosleep/sleep"
fresh 2026.12.0; latest v2026.12.0
o interrupted health 20261225-000001 ""
RUNPATH="$R/nosleep:$PATH" SYSTEMCTL_="$R/bin/sc_up" HOODRIDE_HEALTH="$R/bin/healthstep" run orig_asked_step --run
echo "case orig_asked_step_at: $(sort -u "$R/logs/asked_at" | tr '\n' ' ')asks=$(wc -l < "$R/logs/asked_at")"
fresh 2026.12.0; latest v2026.12.0
o newest check "" "20261225-000001 2026.12.0"
HOODRIDE_HEALTH="$R/bin/health000" run orig_not_answering --run
# (round P18) the app still starting: asked until it answers (a second a
# try, 30 at most) — answering on its 3rd: nothing kept; never answering:
# kept, after 30; not starting (stopped): asked once
printf '#!/bin/sh\nn=$(cat "$LOGS/health.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/health.n"\n[ "$n" -ge 3 ] && printf 200 || printf 000\n' > "$R/bin/health3rd"
printf '#!/bin/sh\nn=$(cat "$LOGS/health.n" 2>/dev/null || echo 0); echo $((n+1)) > "$LOGS/health.n"\nprintf 000\n' > "$R/bin/healthcount"
printf '#!/bin/sh\n[ "$*" = "show -p ActiveState --value hoodride" ] && echo activating\nexit 0\n' > "$R/bin/sc_activating"
printf '#!/bin/sh\n[ "$*" = "show -p ActiveState --value hoodride" ] && echo inactive\nexit 0\n' > "$R/bin/sc_inactive"
chmod +x "$R/bin/health3rd" "$R/bin/healthcount" "$R/bin/sc_activating" "$R/bin/sc_inactive"
fresh 2026.12.0; latest v2026.12.0
o newest check "" "20261225-000001 2026.12.0"
SYSTEMCTL_="$R/bin/sc_activating" HOODRIDE_HEALTH="$R/bin/health3rd" run orig_starting_answers --run
echo "case orig_starting_answers_tries: $(cat "$R/logs/health.n")"
fresh 2026.12.0; latest v2026.12.0
o newest check "" "20261225-000001 2026.12.0"
SYSTEMCTL_="$R/bin/sc_activating" HOODRIDE_HEALTH="$R/bin/healthcount" run orig_starting_never --run
echo "case orig_starting_never_tries: $(cat "$R/logs/health.n")"
fresh 2026.12.0; latest v2026.12.0
o newest check "" "20261225-000001 2026.12.0"
SYSTEMCTL_="$R/bin/sc_inactive" HOODRIDE_HEALTH="$R/bin/healthcount" run orig_stopped_once --run
echo "case orig_stopped_once_tries: $(cat "$R/logs/health.n")"
# (round P19 — systemd.service: Type=simple is "started" once forked, before
# the app answers) "active" right after a reboot or restart: asked until it
# answers too, a second apart
printf '#!/bin/sh\n[ "$*" = "show -p ActiveState --value hoodride" ] && echo active\nexit 0\n' > "$R/bin/sc_active"
printf '#!/bin/sh\ndate +%%s%%N >> "$LOGS/health.t"\n[ "$(wc -l < "$LOGS/health.t")" -ge 3 ] && printf 200 || printf 000\n' > "$R/bin/healthtimed"
chmod +x "$R/bin/sc_active" "$R/bin/healthtimed"
fresh 2026.12.0; latest v2026.12.0
o newest check "" "20261225-000001 2026.12.0"
SYSTEMCTL_="$R/bin/sc_active" HOODRIDE_HEALTH="$R/bin/healthtimed" run orig_booting_answers --run
echo "case orig_booting_answers_tries: $(wc -l < "$R/logs/health.t")"
echo "case orig_booting_answers_spaced: $(awk 'NR==1{a=$1} END{print ($1-a >= 1500000000) ? "yes" : "no"}' "$R/logs/health.t")"
# (round P19) asked only once this run's status is written (sudo
# hoodride-update waits 30 s for it — a wait before it read as "it didn't
# start"); the copy dropped written at once
printf '#!/bin/sh\nsed -n "s/^state=//p" "%s/state/status" >> "$LOGS/health.saw"\nprintf 200\n' "$R" > "$R/bin/healthsaw"
printf '#!/bin/sh\nsed -n "s/^orig=//p" "%s/state/status" | sed "s/^$/(none)/" >> "$LOGS/as.saw"\nexec "$@"\n' "$R" > "$R/bin/as_saw"
chmod +x "$R/bin/healthsaw" "$R/bin/as_saw"
fresh 2026.12.0; latest v2026.12.0
o newest check "" "20261225-000001 2026.12.0"
AS="$R/bin/as_saw" HOODRIDE_HEALTH="$R/bin/healthsaw" run orig_asked_after_status --run
echo "case orig_asked_after_status_saw: $(tr '\n' ' ' < "$R/logs/health.saw")"
echo "case orig_asked_after_status_written: $(head -1 "$R/logs/as.saw")"
# (round P19 — a copy's own mark says if it's still the way back: restore
# settles the copy it puts back, prune removes settled ones) put back, or
# gone: nothing to put back — never named again
fresh 2026.12.0; latest v2026.12.0
o newest check "" "20261225-000001 2026.12.0"
rm -f "$R/copies/20261225-000001/unsettled"
HOODRIDE_HEALTH="$R/bin/health000" run orig_settled_dropped --run
fresh 2026.12.0; latest v2026.12.0
o newest check "" "20261225-000001 2026.12.0"
rm -rf "${R:?}/copies/20261225-000001"
HOODRIDE_HEALTH="$R/bin/health000" run orig_gone_dropped --run
fresh 2026.12.0; latest v2026.12.0
printf 'id=1-2\nstate=interrupted\nstep=changes\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\ncopy=20261225-000002\norig=\n' > "$R/state/status"
rm -f "$R/copies/20261225-000002/unsettled"
HOODRIDE_HEALTH="$R/bin/health000" run orig_cut_settled --run
fresh 2026.12.0
printf 'id=1-2\nstate=failed\nstep=download\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\ncopy=\norig=20261225-000001 2026.12.0\n' > "$R/state/status"
rm -f "$R/copies/20261225-000001/unsettled"
SYSTEMCTL_=true run follow_never_started_settled

# ---- (round P20 — the A/B update standard: the system checked as it comes
# up, then marked good — Android's update_verifier, systemd's boot
# assessment) --started, after EACH start of the app (hoodride-verify.
# service): the app answering, a copy kept from a stopped update is settled —
# never named again; not answering: kept. The recovery, event by event:
#   kept from           a stopped update's orig, or its own copy (cut off at
#                       copy|changes|start|health): orig_*, orig_cut_*
#   app starts, answers settled, status emptied: started_settles,
#                       started_cut_copy (and an update after it, app down:
#                       nothing named — started_then_down)
#   app starts, doesn't kept: started_not_answering
#   nothing kept        nothing asked: started_nothing
#   an update running   waited for, then judged: started_waits
#   a slow start        asked while it runs, past 30 tries: started_slow
#   put back / settled  never named: orig_settled_dropped, orig_gone_dropped
#   an update starts    app answers: dropped (orig_blessed); doesn't: kept
#   an update ends      live: gone; own copy put back: gone; else kept
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
HOODRIDE_HEALTH="$R/bin/health200" run started_settles --started
echo "case started_settles_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone)"
echo "case started_settles_mode: $(stat -c %a "$R/state/status") $(find "$R/state" -name '.status.*' | wc -l)"
# (round P27) the app asked without the run lock's descriptor (root's 0600
# lock never handed to the health ask's user)
echo "case started_settles_lock: $(cat "$R/logs/as.log" 2>/dev/null | grep -c 'HAS THE RUN LOCK')"
latest v2026.12.0
HOODRIDE_HEALTH="$R/bin/health000" run started_then_down --run
fresh 2026.12.0
printf 'id=1-2\nstate=running\nstep=changes\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=bbbb-2222\ncopy=20261225-000002\norig=\n' > "$R/state/status"
HOODRIDE_HEALTH="$R/bin/health200" run started_cut_copy --started
echo "case started_cut_copy_mark: $([ -e "$R/copies/20261225-000002/unsettled" ] && echo kept || echo gone)"
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
printf '#!/bin/sh\nkill -TERM "$(ps -o ppid= -p "$PPID" | tr -d " ")"\nprintf 000\n' > "$R/bin/healthstop1st"; chmod +x "$R/bin/healthstop1st"
HOODRIDE_HEALTH="$R/bin/healthstop1st" run started_not_answering --started
echo "case started_not_answering_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone)"
fresh 2026.12.0
o done health 20261225-000003 ""
HOODRIDE_HEALTH="$R/bin/healthcount" run started_nothing --started
echo "case started_nothing_asked: $(cat "$R/logs/health.n" 2>/dev/null || echo 0)"
fresh 2026.12.0
rm -f "$R/state/status"
run started_no_status --started
# an update running (its lock held): waited for, then judged
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
: > "$R/state/.run.lock"
( flock 9; touch "$R/logs/held"; sleep 3 ) 9<"$R/state/.run.lock" &
for _ in $(seq 100); do [ -e "$R/logs/held" ] && break; sleep 0.1; done
t0=$(date +%s%N)
HOODRIDE_HEALTH="$R/bin/health200" run started_waits --started
echo "case started_waits_waited: $(( ($(date +%s%N) - t0) >= 2000000000 ? 1 : 0 ))"
wait
# …and the run waited for named another copy as it ended: that one judged
# (settled), the copy named before kept
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
: > "$R/state/.run.lock"
rm -f "$R/logs/held"
( flock 9; touch "$R/logs/held"; sleep 2
  printf 'id=9-9\nstate=interrupted\nstep=changes\nfrom=2026.12.0\nto=2026.12.1\nat=2\nboot=bbbb-2222\ncopy=20261225-000002\norig=20261225-000002 2026.12.0\n' > "$R/state/.status.held"
  mv -f "$R/state/.status.held" "$R/state/status" ) 9<"$R/state/.run.lock" &
for _ in $(seq 100); do [ -e "$R/logs/held" ] && break; sleep 0.1; done
HOODRIDE_HEALTH="$R/bin/health200" run started_waits_newer --started
wait
echo "case started_waits_newer_marks: 000001=$([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone) 000002=$([ -e "$R/copies/20261225-000002/unsettled" ] && echo kept || echo gone)"
# a slow start (its database changes at start): asked past the 30 tries
printf '#!/bin/sh\nn=$(cat "$LOGS/health.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/health.n"\n[ "$n" -ge 32 ] && printf 200 || printf 000\n' > "$R/bin/health32nd"
chmod +x "$R/bin/health32nd"
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
SYSTEMCTL_="$R/bin/sc_active" HOODRIDE_HEALTH="$R/bin/health32nd" run started_slow --started
echo "case started_slow_tries: $(cat "$R/logs/health.n")"
# (round P21 — CWE-367: never a lock held across a slow wait) while
# --started asks the app (slowly here), the lock is free: a killed run's
# --stopped marks it interrupted, an update asked runs at once — and a
# status that changed meanwhile (another run) is left alone
printf '#!/bin/sh\ntouch "$LOGS/asked"\nsleep 4\nprintf 200\n' > "$R/bin/healthslow"
chmod +x "$R/bin/healthslow"
bg_started() {
  rm -f "${R:?}/logs/asked"
  setsid env HOODRIDE_TEST=1 HOODRIDE_APP="$R/app" HOODRIDE_STATE="$R/state" HOODRIDE_COPIES="$R/copies" \
    HOODRIDE_SYSTEMCTL="$R/bin/sc_active" HOODRIDE_HEALTH="$R/bin/healthslow" LOGS="$R/logs" \
    bash "$U" --started > "$R/started.out" 2>&1 & runner=$!; CUR=$runner
  for _ in $(seq 150); do [ -e "$R/logs/asked" ] && break; sleep 0.1; done
  [ -e "$R/logs/asked" ] || echo "case never_asked: yes"
}
fresh 2026.12.0
printf 'id=1-2\nstate=running\nstep=health\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\ncopy=20261225-000002\norig=\n' > "$R/state/status"
bg_started
run started_then_stopped --stopped
wait_runner started_then_stopped
echo "case started_then_stopped_verify: $(sed "s|$R|R|g" "$R/started.out" | tr '\n' '|')"
fresh 2026.12.0; latest v2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
bg_started
HOODRIDE_HEALTH="$R/bin/health200" run started_then_run --run
wait_runner started_then_run
echo "case started_then_run_verify: $(sed "s|$R|R|g" "$R/started.out" | tr '\n' '|')"
# (round P21 — retry on conflict) …an update that ran meanwhile and ended
# keeping the earlier copy ("down": the version before didn't answer it):
# judged again — the app answering, settled
fresh 2026.12.0; latest v2026.12.1
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
bg_started
HOODRIDE_HEALTH="$R/bin/health000" DEPLOY_SAYS='::step copy|database copied: /c/20261225-000005 (2 file(s))|::step changes|::step start|::step health|::result down' run started_during_switched_back --run
wait_runner started_during_switched_back
echo "case started_during_switched_back_verify: $(sed "s|$R|R|g" "$R/started.out" | tr '\n' '|')"
echo "case started_during_switched_back_after: $(grep '^orig=' "$R/state/status") mark=$([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone)"
# (round P22) a run that takes the lock while the app is asked, and names
# another copy: the check waits for it before its last look (never writes
# over a run's status), then judges that copy — the earlier one kept
printf '#!/bin/bash\nif [ ! -e "$LOGS/held" ]; then\n  ( exec 9<"%s/state/.run.lock"; flock 9; touch "$LOGS/held"; sleep 2\n    printf "id=9-9\\nstate=interrupted\\nstep=changes\\nfrom=2026.12.0\\nto=2026.12.1\\nat=2\\nboot=bbbb-2222\\ncopy=20261225-000002\\norig=20261225-000002 2026.12.0\\n" > "%s/state/.status.held"\n    mv -f "%s/state/.status.held" "%s/state/status"; touch "$LOGS/held_done" ) > /dev/null 2>&1 &\n  for _ in $(seq 100); do [ -e "$LOGS/held" ] && break; sleep 0.1; done\nfi\nprintf 200\n' "$R" "$R" "$R" "$R" > "$R/bin/healthholds"
chmod +x "$R/bin/healthholds"
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
: > "$R/state/.run.lock"
HOODRIDE_HEALTH="$R/bin/healthholds" run started_run_while_asked --started
for _ in $(seq 100); do [ -e "$R/logs/held_done" ] && break; sleep 0.1; done
echo "case started_run_while_asked_marks: 000001=$([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone) 000002=$([ -e "$R/copies/20261225-000002/unsettled" ] && echo kept || echo gone)"
# (round P22) the copy put back or settled by hand while the app is asked
# (the status itself unchanged): said so — never "the status changed"
printf '#!/bin/sh\nrm -f "%s/copies/20261225-000001/unsettled"\nprintf 200\n' "$R" > "$R/bin/healthsettles"
chmod +x "$R/bin/healthsettles"
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
HOODRIDE_HEALTH="$R/bin/healthsettles" run started_settled_by_hand --started
# …and judged again after it: the run's own copy, named next, settled
fresh 2026.12.0
o interrupted health 20261225-000002 "20261225-000001 2026.12.0"
HOODRIDE_HEALTH="$R/bin/healthsettles" run started_settled_by_hand_own --started
echo "case started_settled_by_hand_own_marks: 000001=$([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone) 000002=$([ -e "$R/copies/20261225-000002/unsettled" ] && echo kept || echo gone)"
# (round P22 — level-triggered: judged until nothing is left to judge) a run
# that carried one copy and made its own before it was cut off: both settled
fresh 2026.12.0
o interrupted health 20261225-000002 "20261225-000001 2026.12.0"
HOODRIDE_HEALTH="$R/bin/health200" run started_orig_and_own --started
echo "case started_orig_and_own_marks: 000001=$([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone) 000002=$([ -e "$R/copies/20261225-000002/unsettled" ] && echo kept || echo gone)"
# (round P23 — a readiness probe: asked as long as the app is up) a start
# longer than 5 minutes (its database changes rerun): still asked, settled
# once it answers (sleep a stand-in here: 302 asks at once)
mkdir -p "$R/nosleep"; printf '#!/bin/sh\necho "$1" >> "$LOGS/sleeps"\n' > "$R/nosleep/sleep"; chmod +x "$R/nosleep/sleep"
printf '#!/bin/sh\nn=$(cat "$LOGS/health.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/health.n"\n[ "$n" -ge 302 ] && printf 200 || printf 000\n' > "$R/bin/health302nd"
chmod +x "$R/bin/health302nd"
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
RUNPATH="$R/nosleep:$PATH" SYSTEMCTL_="$R/bin/sc_active" HOODRIDE_HEALTH="$R/bin/health302nd" run started_slow_past_300 --started
echo "case started_slow_past_300_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone) asks=$(cat "$R/logs/health.n") every1s=$(grep -cx 1 "$R/logs/sleeps") every10s=$(grep -cx 10 "$R/logs/sleeps")"
# (round P25 — PartOf=hoodride.service: systemd stops the check with the
# app, and each start of the app starts a fresh one) stopped while asking
# (SIGTERM, as systemd stops it — here on the 3rd ask, to the check itself:
# the ask runs in a $(...) subshell, its parent): kept, said
printf '#!/bin/sh\nn=$(cat "$LOGS/health.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/health.n"\n[ "$n" -ge 3 ] && kill -TERM "$(ps -o ppid= -p "$PPID" | tr -d " ")"\nprintf 000\n' > "$R/bin/healthstop3rd"
chmod +x "$R/bin/healthstop3rd"
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
RUNPATH="$R/nosleep:$PATH" HOODRIDE_HEALTH="$R/bin/healthstop3rd" run started_stopped_while_asked --started
echo "case started_stopped_while_asked_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone) asks=$(cat "$R/logs/health.n")"
# …stopped after settling the only copy, while waiting at the top for an
# update's lock (here: TERM on the 5th flock of the run lock — top, unlock,
# settle, unlock, top; the deploy lock's own look not counted): nothing said
# kept — the copy was settled
mkdir -p "$R/flock5"
printf '#!/bin/sh\ncase "$*" in 8|"-u 8") ;; *) exec %s "$@" ;; esac\nn=$(cat "$LOGS/flock.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/flock.n"\n[ "$n" = 5 ] && kill -TERM "$PPID"\nexec %s "$@"\n' "$(command -v flock)" "$(command -v flock)" > "$R/flock5/flock"
chmod +x "$R/flock5/flock"
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
RUNPATH="$R/flock5:$R/nosleep:$PATH" HOODRIDE_HEALTH="$R/bin/health200" run started_stopped_after_settle --started
echo "case started_stopped_after_settle_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone) flocks=$(cat "$R/logs/flock.n" 2>/dev/null || echo 0)"
# (the 80-item check, A21 — reproduced: stopped after the 200, while waiting
# for the lock to settle — TERM on the 3rd flock: top, unlock, settle — the
# copy stayed marked and nothing said it was kept) kept, and said
mkdir -p "$R/flock3"
printf '#!/bin/sh\ncase "$*" in 8|"-u 8") ;; *) exec %s "$@" ;; esac\nn=$(cat "$LOGS/flock.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/flock.n"\n[ "$n" = 3 ] && kill -TERM "$PPID"\nexec %s "$@"\n' "$(command -v flock)" "$(command -v flock)" > "$R/flock3/flock"
chmod +x "$R/flock3/flock"
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
RUNPATH="$R/flock3:$R/nosleep:$PATH" HOODRIDE_HEALTH="$R/bin/health200" run started_stopped_before_settle --started
echo "case started_stopped_before_settle_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone) flocks=$(cat "$R/logs/flock.n" 2>/dev/null || echo 0)"
# (the 80-item check, A25 — reproduced: a deploy by hand running, its new
# version answered once, and the check settled the copy before the deploy's
# own check — the new version then died, the deploy switched back, and the
# way back was gone) a deploy running: waited for, then asked again — here
# it ends (the 2nd sleep releases its lock), the next ask finds the app
# stopped (TERM, as systemd's stop of the check with the app): kept
mkdir -p "$R/deploysleep"
printf '#!/bin/sh\nn=$(cat "$LOGS/ds.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/ds.n"\n[ "$n" = 2 ] && : > "%s/unlock"\n/bin/sleep 0.1\n' "$R" > "$R/deploysleep/sleep"; chmod +x "$R/deploysleep/sleep"
printf '#!/bin/sh\nn=$(cat "$LOGS/hd.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/hd.n"\nif [ "$n" = 1 ]; then printf 200; else kill -TERM "$(ps -o ppid= -p "$PPID" | tr -d " ")"; printf 000; fi\n' > "$R/bin/healthdeploy"; chmod +x "$R/bin/healthdeploy"
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
rm -f "${R:?}/locked" "${R:?}/unlock"
( exec 9>"$R/app/.deploy.lock"; flock 9; : > "$R/locked"; while [ ! -e "$R/unlock" ]; do sleep 0.1; done ) & holder=$!
until [ -e "$R/locked" ]; do sleep 0.1; done
RUNPATH="$R/deploysleep:$PATH" HOODRIDE_HEALTH="$R/bin/healthdeploy" run started_deploy_running --started
: > "${R:?}/unlock"; wait "$holder" 2>/dev/null; rm -f "${R:?}/unlock" "${R:?}/locked"
echo "case started_deploy_running_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone) asks=$(cat "$R/logs/hd.n")"
# …no deploy running (its lock free): settled on the first 200, as before
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
: > "$R/app/.deploy.lock"
RUNPATH="$R/deploysleep:$PATH" HOODRIDE_HEALTH="$R/bin/health200" run started_deploy_free --started
echo "case started_deploy_free_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone)"
# (test-gap review, 2026-12-29 — reproduced: a run KILLED at its copy, then
# a deploy by hand making a later copy: the next run judged "made during
# that run" by the status file's time, moved since by the check marking it
# cut off — and named the LATER copy, losing what came before it) the
# copy's name written down before it's made (switch.sh's "::copying"): that
# one named, whatever was made after
fresh 2026.12.0; latest v2026.12.1
now="$(date +%s)"; mine="$(date -u -d "@$((now + 1))" +%Y%m%d-%H%M%S)"; later="$(date -u -d "@$((now + 2))" +%Y%m%d-%H%M%S)"
setsid env HOODRIDE_TEST=1 HOODRIDE_APP="$R/app" HOODRIDE_STATE="$R/state" HOODRIDE_REQUEST="$R/req" \
  HOODRIDE_LATEST="file://$R/latest.json" HOODRIDE_FETCH="$R/bin/fetch" HOODRIDE_AS="$R/bin/as" \
  HOODRIDE_SYSTEMCTL=false HOODRIDE_WAIT=15 HOODRIDE_COPIES="$R/copies" LOGS="$R/logs" WORKROOT="$R/state/work" \
  DEPLOY_SAYS="::copying $mine|::step copy|::wait" bash "$U" --run > /dev/null 2>&1 & runner=$!; CUR=$runner
for _ in $(seq 300); do grep -qx step=copy "$R/state/status" 2>/dev/null && break; sleep 0.1; done
kill -KILL -- "-$runner" 2>/dev/null; wait "$runner" 2>/dev/null; CUR=
for t in "$mine" "$later"; do mkdir -p "$R/copies/$t"; : > "$R/copies/$t/unsettled"; : > "$R/copies/$t/complete"; done
until [ "$(date +%s)" -gt $((now + 3)) ]; do sleep 0.2; done
# (the check marks it cut off: the status written again, now)
sed -i 's/^state=running$/state=interrupted/' "$R/state/status"
latest v2026.12.0
MASK="$mine" HOODRIDE_HEALTH="$R/bin/health000" run killed_at_copy --run
echo "case killed_at_copy_named: mine=$(grep -c "the database from before: copy $mine, of version 2026.12.0" "$R/run.out") later=$(grep -c "$later" "$R/run.out") carried=$(grep -c "^orig=$mine 2026.12.0$" "$R/state/status")"
# …killed before that copy was finished (no "complete"): named nowhere
fresh 2026.12.0; latest v2026.12.0
mkdir -p "$R/copies/$mine"; : > "$R/copies/$mine/unsettled"
printf 'id=1-2\nstate=interrupted\nstep=copy\nfrom=2026.12.0\nto=2026.12.1\nat=%s\nboot=aaaa-1111\ncopy=%s\norig=\n' "$now" "$mine" > "$R/state/status"
HOODRIDE_HEALTH="$R/bin/health000" run cut_mid_copy --run
echo "case cut_mid_copy_named: $(grep -c "$mine" "$R/run.out")"
# …the copy itself refused (nothing made): its name taken back
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS="::copying 20261224-000001|::step copy|couldn't copy the database|::result unchanged" run copy_refused_unnamed --run
# (test-gap review, 2026-12-29 — A25's other answers) the deploy lock not
# readable as one: a FIFO there (its open given up after 5 s), or no admin
# to try it as — no deploy known to run: settled on the first 200, never
# waited on for good (each run's own time limit fails it)
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
mkfifo "$R/app/.deploy.lock"
CASE_SECS=30 HOODRIDE_HEALTH="$R/bin/health200" run started_deploy_fifo --started
echo "case started_deploy_fifo_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone)"
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
mv "$R/app/releases" "$R/app/releases.real"; ln -s "$R/app/releases.real" "$R/app/releases"
CASE_SECS=30 HOODRIDE_HEALTH="$R/bin/health200" run started_no_admin --started
echo "case started_no_admin_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone)"
# (test-gap review, 2026-12-29 — A21 beside A25) stopped while waiting for a
# deploy by hand to end (TERM at its 2nd wait, the lock still held): the
# copy kept, said so
printf '#!/bin/sh\nn=$(cat "$LOGS/dt.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/dt.n"\n[ "$n" != 2 ] || kill -TERM "$PPID"\n/bin/sleep 0.1\n' > "$R/deploysleep/sleep"
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
rm -f "${R:?}/locked" "${R:?}/unlock"
( exec 9>"$R/app/.deploy.lock"; flock 9; : > "$R/locked"; while [ ! -e "$R/unlock" ]; do sleep 0.1; done ) & holder=$!
until [ -e "$R/locked" ]; do sleep 0.1; done
CASE_SECS=30 RUNPATH="$R/deploysleep:$PATH" HOODRIDE_HEALTH="$R/bin/health200" run started_stopped_in_deploy --started
: > "${R:?}/unlock"; wait "$holder" 2>/dev/null; rm -f "${R:?}/unlock" "${R:?}/locked"
echo "case started_stopped_in_deploy_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone)"
# (review of 2026.12.6 — reproduced: the switch killed once the new version
# was put in place, no result said: "nothing switched, FROM still in place")
# from the start's step on, the new one may be: said as cut off, with how to
# see which — the app asked, never supposed
for step in start health; do
  fresh 2026.12.0; latest v2026.12.1
  DEPLOY_SAYS="::copying 20261225-000004|::step copy|::step changes|::step start$([ "$step" = start ] || echo '|::step health')" run "switch_killed_at_$step" --run
done
# …the app answering, nothing switched: said as that
fresh 2026.12.0; latest v2026.12.1
HOODRIDE_HEALTH="$R/bin/health200" DEPLOY_SAYS="::copying 20261224-000001|::step copy|couldn't copy the database|::result unchanged" run unchanged_answers --run
# (the 80-item check, A12) …a stop on the second ask never comes: the one
# 200, after both copies were made, settled both at once (before: the first
# settled, the second asked about again and said kept when stopped)
printf '#!/bin/sh\nn=$(cat "$LOGS/health.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/health.n"\nif [ "$n" = 1 ]; then printf 200; else kill -TERM "$(ps -o ppid= -p "$PPID" | tr -d " ")"; printf 000; fi\n' > "$R/bin/healthstop2nd"
chmod +x "$R/bin/healthstop2nd"
fresh 2026.12.0
o interrupted health 20261225-000002 "20261225-000001 2026.12.0"
RUNPATH="$R/nosleep:$PATH" HOODRIDE_HEALTH="$R/bin/healthstop2nd" run started_stopped_after_one --started
echo "case started_stopped_after_one_marks: 000001=$([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone) 000002=$([ -e "$R/copies/20261225-000002/unsettled" ] && echo kept || echo gone)"
# held, the lock says no run is going: one still "running" was cut off
fresh 2026.12.0
printf 'id=1-2\nstate=running\nstep=download\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=bbbb-2222\ncopy=\norig=\n' > "$R/state/status"
mkdir -p "$R/state/work"
HOODRIDE_HEALTH="$R/bin/health000" run started_marks_interrupted --started
echo "case started_marks_interrupted_work: $([ -e "$R/state/work" ] && echo left || echo gone)"
# days later: an update that goes down names its own put-back copy — never
# the old one
fresh 2026.12.0; latest v2026.12.1
o newest check "" "20261225-000001 2026.12.0"
HOODRIDE_HEALTH="$R/bin/health200" DEPLOY_SAYS='::step copy|database copied: /c/20261225-000009 (2 file(s))|::step changes|::step start|::step health|::result down' run orig_stale_dropped --run
fresh 2026.12.0; latest v2026.12.1
o newest check "" "20261225-000001 2026.12.0"
HOODRIDE_HEALTH="$R/bin/health200" DEPLOY_SAYS='::step copy|database copied: /c/20261225-000010 (2 file(s))|::step changes|::step start|::step health|::result left_stopped' run orig_stale_own --run

# (round P18) every way a run is cut off after its copy — killed, or a
# power cut (still "running", from an earlier boot) — its own copy carried
for how in 'interrupted aaaa-1111' 'running bbbb-2222'; do
  read -r st bt <<<"$how"
  for sp in copy changes start health; do
    fresh 2026.12.0; latest v2026.12.0
    printf 'id=1-2\nstate=%s\nstep=%s\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=%s\ncopy=20261225-000002\norig=\n' "$st" "$sp" "$bt" > "$R/state/status"
    run "orig_cut_${st}_${sp}" --run
  done
done
# …but one kept from earlier stays the one
fresh 2026.12.0; latest v2026.12.0
o interrupted changes 20261225-000002 "20261225-000001 2026.12.0"
run orig_cut_earlier_kept --run
# not put back (the app couldn't be stopped; changes left running): kept
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|database copied: /c/20261225-000011 (2 file(s))|::step changes|::step start|::step health|::result not_stopped' run orig_own_not_stopped --run
fresh 2026.12.0; latest v2026.12.1
o interrupted changes 20261225-000001 ""
DEPLOY_SAYS='::result changes_running' run orig_changes_running --run
for junk in 'x20261225-000001 2026.12.0' ' 20261225-000001 2026.12.0'; do
  fresh 2026.12.0; latest v2026.12.0
  o failed download "" "$junk"
  run "orig_junk_lead_${junk//[^0-9a-z]/}" --run
done
fresh 2026.12.0; latest v2026.12.0
printf 'id=1-2\nstate=failed\nstep=download\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\ncopy=\norig=../x 2026.12.0\n' > "$R/state/status"
SYSTEMCTL_="$R/bin/systemctl" run follow_orig_junk

# sudo hoodride-update says it on screen too: the earlier stop first, what
# to put back last
fresh 2026.12.0; latest v2026.12.0
printf 'id=1-2\nstate=interrupted\nstep=changes\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\ncopy=20261225-000001\norig=20261225-000001 2026.12.0\n' > "$R/state/status"
SYSTEMCTL_="$R/bin/systemctl" run follow_orig
# (the 80-item check, C11) …the run asking the app first (up, answering on
# the 3rd ask, 1.5 s each): that step said alone, then the list from its
# start — never every step at once
fresh 2026.12.0; latest v2026.12.0
printf 'id=1-2\nstate=interrupted\nstep=changes\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\ncopy=20261225-000001\norig=20261225-000001 2026.12.0\n' > "$R/state/status"
cat > "$R/bin/systemctl_up" <<SH
#!/bin/bash
[ "\$1" = show ] && { echo active; exit 0; }
[ "\$*" = "start --no-block hoodride-update.service" ] || exit 1
bash "$U" --run > /dev/null 2>&1 &
SH
chmod +x "$R/bin/systemctl_up"
printf '#!/bin/sh\nn=$(cat "$LOGS/hf.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/hf.n"\n/bin/sleep 1.5\n[ "$n" -ge 3 ] && printf 200 || printf 000\n' > "$R/bin/health3rdslow"; chmod +x "$R/bin/health3rdslow"
SYSTEMCTL_="$R/bin/systemctl_up" HOODRIDE_HEALTH="$R/bin/health3rdslow" run follow_orig_asks

# ---- (round P1) sudo hoodride-update while one runs (this boot): that one
# followed — never "it didn't start"; one "running" from an earlier boot
# (cut off by a reboot) isn't followed: a new one started
fresh 2026.12.0
printf 'id=1-2\nstate=running\nstep=copy\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' > "$R/state/status"
# (the run's end written only once it says it follows that run)
flip() { ( until grep -q "following it" "$R/run.out" 2>/dev/null; do sleep 0.1; done
  printf 'id=1-2\nstate=%s\nstep=health\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' "$1" > "$R/state/status.new"; mv "$R/state/status.new" "$R/state/status" ) & }
rm -f "${R:?}/run.out"; flip done
SYSTEMCTL_="$R/bin/systemctl" run follow_already_running
stop_helpers
echo "case follow_already_running_started: $(cat "$R/logs/systemctl.args" 2>/dev/null | wc -l)"
fresh 2026.12.0; latest v2026.12.0
printf 'id=1-2\nstate=running\nstep=copy\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=bbbb-2222\n' > "$R/state/status"
SYSTEMCTL_="$R/bin/systemctl" run follow_earlier_boot

# ---- (round P10) the run followed, and no other: another one begun while
# following (its id in the file now) — said so, never its word taken
fresh 2026.12.0
printf 'id=1-2\nstate=running\nstep=copy\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' > "$R/state/status"
rm -f "${R:?}/run.out"
# (round P11: swapped once the follower has printed its steps — it read the
# file — never before: under load "following it" came first)
( until grep -q "copying the database" "$R/run.out" 2>/dev/null; do sleep 0.1; done
  printf 'id=3-4\nstate=newest\nstep=check\nfrom=2026.12.1\nto=2026.12.1\nat=1\nboot=aaaa-1111\norig=20261225-000001 2026.12.0\n' > "$R/state/status.new"; mv "$R/state/status.new" "$R/state/status" ) &
SYSTEMCTL_="$R/bin/systemctl" run follow_other_run
stop_helpers
# (round P20) …the other run's status naming a copy settled since (put
# back, or the app answered after a start): never said
fresh 2026.12.0
rm -f "$R/copies/20261225-000001/unsettled"
printf 'id=1-2\nstate=running\nstep=copy\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' > "$R/state/status"
rm -f "${R:?}/run.out"
( until grep -q "copying the database" "$R/run.out" 2>/dev/null; do sleep 0.1; done
  printf 'id=3-4\nstate=newest\nstep=check\nfrom=2026.12.1\nto=2026.12.1\nat=1\nboot=aaaa-1111\norig=20261225-000001 2026.12.0\n' > "$R/state/status.new"; mv "$R/state/status.new" "$R/state/status" ) &
SYSTEMCTL_="$R/bin/systemctl" run follow_other_settled
stop_helpers
# …and the followed run's own end naming one: said while it's still the way
# back, never once settled
for mark in kept settled; do
  fresh 2026.12.0
  [ "$mark" = kept ] || rm -f "$R/copies/20261225-000001/unsettled"
  printf 'id=1-2\nstate=running\nstep=copy\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' > "$R/state/status"
  rm -f "${R:?}/run.out"
  ( until grep -q "following it" "$R/run.out" 2>/dev/null; do sleep 0.1; done
    printf 'id=1-2\nstate=failed\nstep=download\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\norig=20261225-000001 2026.12.0\n' > "$R/state/status.new"; mv "$R/state/status.new" "$R/state/status" ) &
  SYSTEMCTL_="$R/bin/systemctl" run "follow_end_$mark"
  stop_helpers
done

# ---- (round P11) …and between two reads of ONE look: another run's status
# renamed in right after the run's id was read (a stand-in sed swaps it at
# the state's read) — never its word taken for the followed run's
fresh 2026.12.0
printf 'id=1-2\nstate=running\nstep=copy\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' > "$R/state/status"
mkdir -p "$R/racesed"
cat > "$R/racesed/sed" <<STANDIN
#!/bin/bash
if [ "\$1" = -n ] && [ "\$2" = 's/^state=//p' ]; then
  n=\$(cat "$R/racesed/n" 2>/dev/null || echo 0); n=\$((n+1)); echo \$n > "$R/racesed/n"
  if [ "\$n" = 2 ]; then
    printf 'id=3-4\\nstate=newest\\nstep=check\\nfrom=2026.12.7\\nto=2026.12.7\\nat=1\\nboot=aaaa-1111\\n' > "$R/state/s.new"; /bin/mv "$R/state/s.new" "$R/state/status"
  fi
fi
exec /usr/bin/sed "\$@"
STANDIN
chmod +x "$R/racesed/sed"
PATH="$R/racesed:$PATH" SYSTEMCTL_="$R/bin/systemctl" run follow_read_race
rm -rf "${R:?}/racesed"

# ---- (round P13) …and at the FIRST look, before following: the last run
# (done) read, then another's "running" renamed in before its state was —
# never "already running" taken from the other run's file: that run is
# started-and-followed as any new one
fresh 2026.12.0
printf 'id=1-2\nstate=done\nstep=health\nfrom=2026.11.0\nto=2026.12.0\nat=1\nboot=aaaa-1111\n' > "$R/state/status"
mkdir -p "$R/racesed"
cat > "$R/racesed/sed" <<STANDIN
#!/bin/bash
if [ "\$1" = -n ] && [ "\$2" = 's/^state=//p' ]; then
  n=\$(cat "$R/racesed/n" 2>/dev/null || echo 0); n=\$((n+1)); echo \$n > "$R/racesed/n"
  if [ "\$n" = 1 ]; then
    printf 'id=3-4\\nstate=running\\nstep=download\\nfrom=2026.12.0\\nto=2026.12.1\\nat=1\\nboot=aaaa-1111\\n' > "$R/state/s.new"; /bin/mv "$R/state/s.new" "$R/state/status"
  fi
fi
exec /usr/bin/sed "\$@"
STANDIN
chmod +x "$R/racesed/sed"
rm -f "${R:?}/run.out"
( until grep -q "downloading" "$R/run.out" 2>/dev/null; do sleep 0.1; done
  printf 'id=3-4\nstate=done\nstep=health\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' > "$R/state/status.new"; mv "$R/state/status.new" "$R/state/status" ) &
PATH="$R/racesed:$PATH" SYSTEMCTL_=true run follow_start_race
stop_helpers
rm -rf "${R:?}/racesed"

# ---- (round P13) …and the ENDING look's "from": the version switched back
# to read from that one read — never another's file renamed in meanwhile
fresh 2026.12.0
printf 'id=1-2\nstate=running\nstep=health\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' > "$R/state/status"
mkdir -p "$R/racesed"
cat > "$R/racesed/sed" <<STANDIN
#!/bin/bash
if [ "\$1" = -n ] && [ "\$2" = 's/^state=//p' ]; then
  n=\$(cat "$R/racesed/n" 2>/dev/null || echo 0); n=\$((n+1)); echo \$n > "$R/racesed/n"
  # (2nd state read: the loop's first look — then the run ends, switched back)
  if [ "\$n" = 2 ]; then
    printf 'id=1-2\\nstate=switched_back\\nstep=health\\nfrom=2026.12.0\\nto=2026.12.1\\nat=1\\nboot=aaaa-1111\\n' > "$R/state/s.new"; /bin/mv "$R/state/s.new" "$R/state/status"
  fi
  # (3rd: the ending look — another file renamed in, with other versions)
  if [ "\$n" = 3 ]; then
    printf 'id=1-2\\nstate=switched_back\\nstep=health\\nfrom=2026.12.7\\nto=2026.12.8\\nat=1\\nboot=aaaa-1111\\n' > "$R/state/s.new"; /bin/mv "$R/state/s.new" "$R/state/status"
  fi
fi
exec /usr/bin/sed "\$@"
STANDIN
chmod +x "$R/racesed/sed"
PATH="$R/racesed:$PATH" SYSTEMCTL_="$R/bin/systemctl" run follow_end_race
rm -rf "${R:?}/racesed"

# ---- (round P1) sudo hoodride-update's other endings, said as facts
for ending in down built_here interrupted failed; do
  fresh 2026.12.0; latest v2026.12.1
  printf 'id=1-2\nstate=running\nstep=copy\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' > "$R/state/status"
  rm -f "${R:?}/run.out"; flip "$ending"
  SYSTEMCTL_="$R/bin/systemctl" run "follow_end_$ending"
  stop_helpers
done

# ---- (round P1) deploy.sh's updater form: only VERSION and a folder that's there
out="$(bash "$PROJ/deploy/deploy.sh" --from 2026.12.1 "$R/no-such-folder" 2>&1)"; echo "case deploy_from_missing: exit $? | $out"
out="$(bash "$PROJ/deploy/deploy.sh" --from 2026.12.1 2>&1)"; echo "case deploy_from_two: exit $? | $out"

# ---- (round P2 — systemd.service: a oneshot is "activating" while it runs,
# never "active") deploy.sh's own lines RUN for each state the updater's
# unit can be in (a stand-in systemctl answers it): only inactive, failed or
# no answer let a deploy by hand go on — and the updater's own (--from)
refuse="$(sed -n '/^if \[ -z "\$FROM" \]; then$/,/^fi$/p' "$PROJ/deploy/deploy.sh")"
[ -n "$refuse" ] || echo "case deploy_refuses_lines: missing"
mkdir -p "$R/sc"
for state in activating deactivating active reloading inactive failed none; do
  if [ "$state" = none ]; then printf '#!/bin/sh\nexit 1\n' > "$R/sc/systemctl"
  else printf '#!/bin/sh\n[ "$*" = "show -p ActiveState --value hoodride-update.service" ] && echo %s\n' "$state" > "$R/sc/systemctl"; fi
  chmod +x "$R/sc/systemctl"
  out="$(PATH="$R/sc:$PATH" FROM="" bash -c "set -euo pipefail; $refuse"$'\n''echo went on' 2>&1)"
  echo "case deploy_refuses_$state: exit $? | $(printf '%s' "$out" | tr '\n' '|')"
done
printf '#!/bin/sh\necho activating\n' > "$R/sc/systemctl"
out="$(PATH="$R/sc:$PATH" FROM="$R" bash -c "set -euo pipefail; $refuse"$'\n''echo went on' 2>&1)"
echo "case deploy_refuses_own: exit $? | $out"

# ---- (round P3) deploy.sh's own "the updater's units are this version's"
# lines RUN: each unit compared with this version's, the path unit enabled
# — else stopped, told to run setup.sh (systemd's folder moved under the
# test's, systemctl a stand-in answering is-enabled)
units="$(sed -n "/^# the updater's units must be THIS version's/,/^fi\$/p" "$PROJ/deploy/deploy.sh" | sed "s|/etc/systemd/system|$R/units|g")"
[ -n "$units" ] || echo "case deploy_units_lines: missing"
mkdir -p "$R/units" "$R/uproj/deploy"
cp "$PROJ/deploy/hoodride-update.service" "$PROJ/deploy/hoodride-update.path" "$PROJ/deploy/hoodride-verify.service" "$R/uproj/deploy/"
unitrun() {
  # (round P6: the path unit's own state too — "active" unless named)
  local name="$1" enabled="$2" watching="${3:-active}" out code
  printf '#!/bin/sh\n[ "$*" = "is-enabled --quiet hoodride-update.path" ] && exit %s\n[ "$*" = "show -p ActiveState --value hoodride-update.path" ] && { echo %s; exit 0; }\nexit 1\n' "$enabled" "$watching" > "$R/sc/systemctl"
  chmod +x "$R/sc/systemctl"
  out="$(cd "$R/uproj" && PATH="$R/sc:$PATH" HERE_Q=D bash -c "set -euo pipefail; $units"$'\n''echo went on' 2>&1)"; code=$?
  echo "case deploy_units_$name: exit $code | $(printf '%s' "$out" | tr '\n' '|')"
}
cp "$R/uproj/deploy/hoodride-update.service" "$R/uproj/deploy/hoodride-update.path" "$R/uproj/deploy/hoodride-verify.service" "$R/units/"
unitrun current 0
# (round P20) the check after each start, missing: refused too
rm -f "${R:?}/units/hoodride-verify.service"; unitrun verify_missing 0
cp "$R/uproj/deploy/hoodride-verify.service" "$R/units/"
echo "# old" >> "$R/units/hoodride-update.service"; unitrun service_old 0
cp "${R:?}/uproj/deploy/hoodride-update.service" "${R:?}/units/"; rm -f "${R:?}/units/hoodride-update.path"; unitrun path_missing 0
cp "$R/uproj/deploy/hoodride-update.path" "$R/units/"; unitrun path_not_enabled 1
# (round P6 — systemd.path: a trigger limit hit leaves it enabled, not watching)
unitrun path_not_watching 0 failed
# …and before anything is downloaded or built
echo "case deploy_units_first: $(awk '/^# the updater.s units must be THIS version.s/{u=NR} /^NEW="\$APP\/releases/{n=NR} END{print (u && n && u < n) ? "yes" : "no"}' "$PROJ/deploy/deploy.sh")"

# ---- (round P2) a FIFO in the deploy lock's place: given up on, never a
# run stuck at "settings" for good
fresh 2026.12.0; latest v2026.12.1
mkfifo "$R/app/.deploy.lock"
start=$(date +%s); DEPLOY_SAYS="$ALL_OK" run deploy_lock_fifo --run; echo "case deploy_lock_fifo_secs: $(( $(date +%s) - start < 15 ))"
rm -f "${R:?}/app/.deploy.lock"

# ---- (round P2) the updater's file replaced while it runs (the new
# release's setup.sh installs its own copy): the run goes on as it began —
# all of it read first (`main "$@"; exit`). A copy of update.sh run; the
# stand-in setup.sh writes junk over that copy, in place
fresh 2026.12.0; latest v2026.12.1
cp "$U" "$R/self.sh"
cat > "$R/bin/fetch_self" <<'SH'
#!/bin/bash
"$(dirname "$0")/fetch" "$@" || exit $?
printf 'echo "replaced: $SELF"; : > "$SELF.junk"; printf "echo REPLACED-AND-RUN\\nexit 9\\n" > "$SELF"\necho "setup: done"\n' > "$2/deploy/setup.sh"
SH
chmod +x "$R/bin/fetch_self"
limited env HOODRIDE_TEST=1 HOODRIDE_APP="$R/app" HOODRIDE_STATE="$R/state" HOODRIDE_REQUEST="$R/req" \
  HOODRIDE_LATEST="file://$R/latest.json" HOODRIDE_FETCH="$R/bin/fetch_self" HOODRIDE_AS="$R/bin/as" \
  LOGS="$R/logs" WORKROOT="$R/state/work" SELF="$R/self.sh" DEPLOY_SAYS="$ALL_OK" bash "$R/self.sh" --run > "$R/self.out" 2>&1
code=$?; out="$(cat "$R/self.out" 2>/dev/null)"
echo "case self_replaced: exit $code | $(status)| $(printf '%s' "$out" | grep -c REPLACED-AND-RUN) | $(head -1 "$R/self.sh")"

# ---- (round P3 — flock(1)) one run at a time: a second --run (typed by
# hand beside the service's) stops before touching anything
fresh 2026.12.0; latest v2026.12.1
printf 'id=1-2\nstate=running\nstep=settings\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' > "$R/state/status"
: > "${R:?}/state/.run.lock"; rm -f "${R:?}/locked"
( exec 8<"$R/state/.run.lock"; flock 8; : > "$R/locked"; while [ ! -e "$R/unlock" ]; do sleep 0.1; done ) & holder=$!
until [ -e "$R/locked" ]; do sleep 0.1; done
mkdir -p "$R/state/work/release"; echo theirs > "$R/state/work/release/marker"
run second_run --run
echo "case second_run_work: $(cat "$R/state/work/release/marker" 2>/dev/null || echo GONE)"
# (round P4) --stopped while that run still holds the lock: its status left alone
run stopped_while_held --stopped
echo "case stopped_while_held_work: $(cat "$R/state/work/release/marker" 2>/dev/null || echo GONE)"
: > "${R:?}/unlock"; wait "$holder" 2>/dev/null; rm -f "${R:?}/unlock" "${R:?}/locked"
# (round P5) …and once nobody holds it — the lock file there, as on any
# server after its first update: a run still "running" was cut off
run stopped_lock_free --stopped
# (round P6) …its copy of the release removed then (a run killed never ran
# its own cleanup)
echo "case stopped_lock_free_work: $([ -e "$R/state/work" ] && echo LEFT || echo gone)"
echo "case stopped_lock_free_mode: $(stat -c %a "$R/state/status") $(find "$R/state" -name '.status.*' | wc -l)"
# (round P21) …held a moment (--started reading): waited for, then marked
printf 'id=1-2\nstate=running\nstep=settings\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' > "$R/state/status"
rm -f "${R:?}/locked"
( exec 8<"$R/state/.run.lock"; flock 8; : > "$R/locked"; sleep 1 ) & holder=$!
until [ -e "$R/locked" ]; do sleep 0.1; done
run stopped_held_moment --stopped
wait "$holder" 2>/dev/null; rm -f "${R:?}/locked"

# ---- (round P4) the run lock root's alone (0600 — flock(2) locks a file
# opened only to read: anyone who could open it could hold it) — made so
# again on a server that made it 0644 before
fresh 2026.12.0; latest v2026.12.0
: > "$R/state/.run.lock"; chmod 0644 "$R/state/.run.lock"
run lock_mode --run
echo "case lock_mode_after: $(stat -c %a "$R/state/.run.lock")"

# ---- (round P6) a state folder left writable by others: made root's again
fresh 2026.12.0; latest v2026.12.0
chmod 0777 "$R/state"
run state_loose --run
echo "case state_loose_after: $(stat -c %a "$R/state")"

# ---- (round P6) no running version at all (no "current"): never updated
fresh 2026.12.0; latest v2026.12.1
rm "${R:?}/app/current"
run no_current --run

# ---- (round P4) --stopped with no status at all: nothing written
fresh 2026.12.0; rm -f "${R:?}/state/status"
run stopped_no_status --stopped
echo "case stopped_no_status_file: $([ -e "$R/state/status" ] && echo MADE || echo none)"

# ---- (round P4) root's copy removed however the run ends
fresh 2026.12.0; latest v2026.12.1
FETCH_FAILS=verify run work_after_verify --run; echo "case work_after_verify_left: $([ -e "$R/state/work" ] && echo yes || echo no)"
fresh 2026.12.0; latest v2026.12.1
SETUP_FAILS=1 run work_after_settings --run; echo "case work_after_settings_left: $([ -e "$R/state/work" ] && echo yes || echo no)"
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|::step health|::result switched_back' run work_after_switch --run; echo "case work_after_switch_left: $([ -e "$R/state/work" ] && echo yes || echo no)"

# ---- (round P4 — AWS ECS: each way a rollback ends, its own word) the
# new one couldn't be stopped (still runs); the app left stopped; switched
# back after its database changes failed (it never started)
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|::step changes|::step start|::step health|::result not_stopped' run not_stopped --run
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|::step changes|::step start|::step health|::result left_stopped' run left_stopped --run
# (round P8) database changes left running by a run cut off, not stopped:
# switch.sh's own word — never "still runs" (the app may be stopped), never
# the finish-by-hand advice (the settings step went fine)
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::result changes_running' run changes_running --run
fresh 2026.12.0; latest v2026.12.1
DEPLOY_SAYS='::step copy|::step changes|::result switched_back' run changes_switched_back --run
for ending in not_stopped left_stopped; do
  fresh 2026.12.0; latest v2026.12.1
  printf 'id=1-2\nstate=running\nstep=copy\nfrom=2026.12.0\nto=2026.12.1\nat=1\nboot=aaaa-1111\n' > "$R/state/status"
  rm -f "${R:?}/run.out"; flip "$ending"
  SYSTEMCTL_="$R/bin/systemctl" run "follow_end_$ending"
  stop_helpers
done

# ---- (round P5) every ending said by the step it ended at: the new
# version's database changes failed / it didn't start / it didn't answer —
# then what was done
for st in changes start; do
  for res in switched_back down not_stopped left_stopped; do
    fresh 2026.12.0; latest v2026.12.1
    steps='::step copy|::step changes'; [ "$st" = start ] && steps="$steps|::step start"
    DEPLOY_SAYS="$steps|::result $res" run "ending_${st}_$res" --run
  done
done

# ---- (round P5 — GNU readlink -e) a first deploy (no "current" at all) whose
# new release fails: never "current" pointing at itself — the real
# switch.sh, a real link; stand-ins for systemctl, the copy, the changes
mkdir -p "$R/fd/bin"
cat > "$R/fd/bin/sc" <<'SH'
#!/bin/sh
echo "systemctl $*" >> "$FD/log"
exit 0
SH
cat > "$R/fd/bin/db" <<'SH'
#!/bin/sh
echo "db $*" >> "$FD/log"
exit 0
SH
cat > "$R/fd/bin/mig" <<'SH'
#!/bin/sh
echo "migrate $*" >> "$FD/log"
exit 0
SH
chmod +x "$R/fd/bin/"*
rm -rf "${R:?}/fd/app"; mkdir -p "${R:?}/fd/app/releases/20261225-000001"
out="$(FD="$R/fd" HOODRIDE_APP="$R/fd/app" HOODRIDE_SYSTEMCTL="$R/fd/bin/sc" HOODRIDE_DBCOPY="$R/fd/bin/db" \
  HOODRIDE_MIGRATE="$R/fd/bin/mig" HOODRIDE_HEALTHY=false HOODRIDE_DEPLOY_LOG="$R/fd/log2" HOODRIDE_STEPS=1 \
  timeout -k 5 "${CASE_SECS:-90}" bash "$PROJ/deploy/switch.sh" "$R/fd/app/releases/20261225-000001" 2>&1)"; code=$?
echo "case first_deploy: exit $code | $(printf '%s' "$out" | grep -E '^::result|no release before' | tr '\n' '|') | current=$(if [ -L "$R/fd/app/current" ]; then readlink "$R/fd/app/current" | sed "s|$R|R|"; else echo none; fi)"

# ---- (round P8) "which release is in place" read from "current" itself —
# the app folder reached through a link (as /opt/hoodride may be): the new
# release found in place, the rollback's stop failing (real switch.sh, real
# links; stand-ins for systemctl — its second stop fails — the copy, the changes)
rm -rf "${R:?}/ip"; mkdir -p "${R:?}/ip/real/releases/20261225-000001" "${R:?}/ip/real/releases/20261225-000002" "${R:?}/ip/bin"
ln -s "$R/ip/real" "$R/ip/app"
ln -s "$R/ip/app/releases/20261225-000001" "$R/ip/app/current"
cat > "$R/ip/bin/sc" <<'SH'
#!/bin/sh
echo "$*" >> "$IP/log"
[ "$1" = stop ] && [ "$(grep -c '^stop' "$IP/log")" -ge 2 ] && exit 1
exit 0
SH
printf '#!/bin/sh\nexit 0\n' > "$R/ip/bin/ok"
chmod +x "$R/ip/bin/"*
out="$(IP="$R/ip" HOODRIDE_APP="$R/ip/app" HOODRIDE_SYSTEMCTL="$R/ip/bin/sc" HOODRIDE_DBCOPY="$R/ip/bin/ok" \
  HOODRIDE_MIGRATE="$R/ip/bin/ok" HOODRIDE_HEALTHY=false HOODRIDE_DEPLOY_LOG="$R/ip/log2" \
  timeout -k 5 "${CASE_SECS:-90}" bash "$PROJ/deploy/switch.sh" "$R/ip/app/releases/20261225-000002" 2>&1)"; code=$?
echo "case in_place_linked: exit $code | $(printf '%s' "$out" | grep -o "couldn't stop the app — the database NOT put back ([^)]*)")"

# ---- (round P5) the deploy lock held by the updater's own switch: a deploy
# by hand says an update is running (its unit activating), not "another deploy"
lockmsg="$(sed -n '/^exec 9>"\$APP\/.deploy.lock"$/,/^fi$/p' "$PROJ/deploy/deploy.sh" | sed "s|\$APP/.deploy.lock|$R/dl.lock|")"
[ -n "$lockmsg" ] || echo "case deploy_lock_lines: missing"
( exec 9>"$R/dl.lock"; flock 9; : > "$R/dl.held"; until [ -e "$R/dl.free" ]; do sleep 0.1; done ) & holder=$!
until [ -e "$R/dl.held" ]; do sleep 0.1; done
for state in activating inactive; do
  printf '#!/bin/sh\necho %s\n' "$state" > "$R/sc/systemctl"; chmod +x "$R/sc/systemctl"
  out="$(PATH="$R/sc:$PATH" bash -c "set -euo pipefail; FROM=''; $lockmsg" 2>&1)"
  echo "case deploy_lock_busy_$state: exit $? | $out"
done
# (round P6) …systemctl giving no answer: never "an update is running"
printf '#!/bin/sh\nexit 1\n' > "$R/sc/systemctl"
out="$(PATH="$R/sc:$PATH" bash -c "set -euo pipefail; FROM=''; $lockmsg" 2>&1)"
echo "case deploy_lock_busy_none: exit $? | $out"
# (round P6) …and the updater's own switch (--from) finding a deploy by
# hand there: that one named — never "an update is running", itself
printf '#!/bin/sh\necho activating\n' > "$R/sc/systemctl"
out="$(PATH="$R/sc:$PATH" bash -c "set -euo pipefail; FROM=$R/work; $lockmsg" 2>&1)"
echo "case deploy_lock_busy_from: exit $? | $out"
: > "$R/dl.free"; wait "$holder" 2>/dev/null

# ---- (round P1) as the admin for real: runuser, the releases folder's
# owner (a stand-in runuser on PATH logs it, then runs the command)
fresh 2026.12.0; latest v2026.12.1
mkdir -p "$R/ru"
printf '#!/bin/sh
echo "runuser $*" >> "$LOGS/runuser.log"
[ -e /proc/self/fd/8 ] && echo "runuser: HAS THE RUN LOCK" >> "$LOGS/runuser.log"
while [ "$1" != "--" ]; do shift; done; shift
exec "$@"
' > "$R/ru/runuser"
chmod +x "$R/ru/runuser"
PATH="$R/ru:$PATH" AS="" DEPLOY_SAYS="$ALL_OK" run runuser_real --run
echo "case runuser_lines: $(sed "s|$R|R|g; s|-u $(id -un) |-u ADMIN |" "$R/logs/runuser.log" | tr '\n' '|')"

# ---- (the 80-item check, A3 — reproduced: an update asked within
# milliseconds of an app start found the run lock held a moment by
# --started's read, and was refused "already running" — the panel's request
# used up, nothing run) held a moment: waited for, then the run goes on
fresh 2026.12.0; latest v2026.12.0
: > "${R:?}/state/.run.lock"; rm -f "${R:?}/locked"
( exec 8<"$R/state/.run.lock"; flock 8; : > "$R/locked"; sleep 1 ) & holder=$!
until [ -e "$R/locked" ]; do sleep 0.1; done
run run_held_moment --run
wait "$holder" 2>/dev/null; rm -f "${R:?}/locked"

# ---- (the 80-item check, A4/A9 — reproduced: a run cut off after its own
# copy (Y) while carrying an earlier one (X) — the next run, finding the app
# answering, or going live, settled only X: Y kept its mark, named nowhere,
# until age removed it) the app answered after both: both settled
fresh 2026.12.0; latest v2026.12.0
o interrupted health 20261225-000002 "20261225-000001 2026.12.0"
HOODRIDE_HEALTH="$R/bin/health200" run cut_own_blessed --run
echo "case cut_own_blessed_marks: 000001=$([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone) 000002=$([ -e "$R/copies/20261225-000002/unsettled" ] && echo kept || echo gone)"
fresh 2026.12.0; latest v2026.12.1
o interrupted health 20261225-000002 "20261225-000001 2026.12.0"
HOODRIDE_HEALTH="$R/bin/health000" DEPLOY_SAYS='::step copy|database copied: /c/20261225-000003 (2 file(s))|::step changes|::step start|::step health|::result live' run cut_own_live --run
echo "case cut_own_live_marks: 000001=$([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone) 000002=$([ -e "$R/copies/20261225-000002/unsettled" ] && echo kept || echo gone)"

# ---- (the 80-item check, A14 — reproduced: switched back, the version
# before answering — the earlier copy it carried still named, unsettled)
# the app answered after it: settled, named no more
fresh 2026.12.0; latest v2026.12.1
o interrupted changes 20261225-000001 ""
DEPLOY_SAYS='::step copy|database copied: /c/20261225-000005 (2 file(s))|::step changes|::step start|::step health|::result switched_back' run switched_back_settles --run
echo "case switched_back_settles_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone)"
# (…"down", the version before not answering either: still named, kept —
# orig_first_kept, above)

# ---- (the 80-item check, A28 — reproduced: the app answering only after
# the start's asks gave up — the earlier copy still carried into the next
# copy and switch: a switch that then ended "down" named the EARLIER copy to
# put back, losing what was written on top of it) asked once more before
# the switch: answering, settled — the switch put back its own copy, and
# nothing older is named
printf '#!/bin/sh\nn=$(cat "$LOGS/h.n" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$LOGS/h.n"\n[ "$n" -ge 2 ] && printf 200 || printf 000\n' > "$R/bin/health2nd"; chmod +x "$R/bin/health2nd"
fresh 2026.12.0; latest v2026.12.1
o interrupted health 20261225-000001 ""
HOODRIDE_HEALTH="$R/bin/health2nd" DEPLOY_SAYS='::step copy|database copied: /c/20261225-000005 (2 file(s))|::step changes|::step start|::step health|::result down' run answers_before_switch --run
echo "case answers_before_switch_mark: $([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone)"

# ---- (the 80-item check, A12 — reproduced: one 200 settled only the first
# of the two copies a status carried; the second waited for a second ask
# that never came) one 200 after both were made: both settled at once
# (a sleep stand-in stops the check — as systemd's TERM — if it asks again)
mkdir -p "$R/stopper"
printf '#!/bin/sh\nn=$(cat "$LOGS/sl.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/sl.n"\n[ "$n" -ge 3 ] && kill -TERM "$PPID"\nexit 0\n' > "$R/stopper/sleep"; chmod +x "$R/stopper/sleep"
printf '#!/bin/sh\nn=$(cat "$LOGS/h1.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/h1.n"\n[ "$n" = 1 ] && printf 200 || printf 000\n' > "$R/bin/healthonce"; chmod +x "$R/bin/healthonce"
fresh 2026.12.0
o interrupted health 20261225-000002 "20261225-000001 2026.12.0"
RUNPATH="$R/stopper:$PATH" HOODRIDE_HEALTH="$R/bin/healthonce" run started_one_answer_both --started
echo "case started_one_answer_both_marks: 000001=$([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone) 000002=$([ -e "$R/copies/20261225-000002/unsettled" ] && echo kept || echo gone)"

# ---- (the 80-item check, A5 — reproduced: an update that took the lock
# between the check's 200 and its last look, still carrying the copy, left
# it named: "judged again", and the app had stopped answering) a 200 after
# the copy was made settles it, whichever run's status carries it
printf '#!/bin/sh\nn=$(cat "$LOGS/h5.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$LOGS/h5.n"\nif [ "$n" = 1 ]; then\n  printf "id=9-9\\nstate=down\\nstep=health\\nfrom=2026.12.0\\nto=2026.12.1\\nat=2\\nboot=aaaa-1111\\ncopy=20261225-000005\\norig=20261225-000001 2026.12.0\\n" > "%s/state/.status.other"\n  mv -f "%s/state/.status.other" "%s/state/status"; printf 200\nelse printf 000; fi\n' "$R" "$R" "$R" > "$R/bin/healthother"; chmod +x "$R/bin/healthother"
fresh 2026.12.0
o interrupted changes 20261225-000001 "20261225-000001 2026.12.0"
RUNPATH="$R/stopper:$PATH" HOODRIDE_HEALTH="$R/bin/healthother" run started_other_run_carries --started
echo "case started_other_run_carries_after: $(grep '^orig=' "$R/state/status") mark=$([ -e "$R/copies/20261225-000001/unsettled" ] && echo kept || echo gone)"
