#!/bin/bash
# deploy/setup.sh's first lines RUN on Linux (round E3 — a line used $HERE
# before it was set, and set -u stopped every run, while a test read only
# its text): a stand-in `id` says root, so setup.sh goes as far as its first
# change — a real one, which fails for this ordinary user — and the release
# key in test mode (deploy/release_key.sh). Each case prints
# "case NAME: exit N | reached=yes|no | what it said".
# Usage: setup_cases.sh PROJECT
set -u
PROJ="$1"
# never as root: past its first lines, setup.sh changes the machine
[ "$(id -u)" != 0 ] || { echo "case setup: run as root — not run"; exit 0; }
R="$(mktemp -d)"
trap 'rm -rf "$R"' EXIT
mkdir -p "$R/deploy" "$R/bin" "$R/installed"
cp "$PROJ/deploy/setup.sh" "$PROJ/deploy/release_key.sh" "$R/deploy/"
# a folder name with a space, as a real one may have
mv "$R/deploy" "$R/my deploy"
D="$R/my deploy"
printf '#!/bin/sh\n[ "$1" = "-u" ] && { echo 0; exit 0; }\nexit 0\n' > "$R/bin/id"
chmod +x "$R/bin/id"
M="$(command -v minisign || echo "$HOME/.local/minisign/usr/bin/minisign")"
"$M" -G -W -p "$R/a.pub" -s "$R/a.key" >/dev/null
"$M" -G -W -p "$R/b.pub" -s "$R/b.key" >/dev/null
cp "$R/a.pub" "$D/release.pub"

run() {
  local name="$1" out code; shift
  out="$(PATH="$R/bin:$PATH" SUDO_USER=someone HOODRIDE_TEST=1 HOODRIDE_KEY_TO="$R/installed/release.pub" \
    bash "$D/setup.sh" "$@" 2>&1)"; code=$?
  local reached=no
  grep -q '^== users:' <<<"$out" && reached=yes
  echo "case $name: exit $code | reached=$reached | $(head -n 3 <<<"$out" | tr '\n' '|')"
}

run a_typo --hardn
run no_key_yet
run harden_no_key_yet --harden
cp "$R/a.pub" "$R/installed/release.pub"
run same_key
cp "$R/b.pub" "$R/installed/release.pub"
run other_key
run other_key_told --new-release-key
run other_key_told_harden --harden --new-release-key
echo "case installed_after: $(cmp -s "$R/installed/release.pub" "$R/b.pub" && echo b-unchanged || echo changed)"

# (round E9) setup.sh's own flag-reading lines RUN with each set of flags:
# --harden must turn hardening on (a test read only its text before)
loop="$(sed -n '/^HARDEN=""; NEW_KEY=""$/,/^done$/p' "$D/setup.sh")"
flags() { local name="$1"; shift; out="$(bash -c "set -u; $loop"$'\n''echo "harden=[$HARDEN] new_key=[$NEW_KEY]"' _ "$@" 2>&1)"; echo "case flags_$name: exit $? | $(printf '%s' "$out" | tr '\n' '|')"; }
flags none
flags harden --harden
flags both --harden --new-release-key
flags key_only --new-release-key
flags typo --hardn

# (2026-12-30) the firewall: every port SSH answers on let in BEFORE it's
# switched on — a server with SSH on 2222 was locked out for good. Its lines
# RUN, the programs stand-ins
fire="$(sed -n '/^  echo "== firewall:/,/^  echo "== SSH: keys only/p' "$D/setup.sh" | sed '$d')"
firewall() {
  local name="$1" set_to="$2" socket="$3" held="$4"
  out="$(set -euo pipefail
    apt-get() { :; }
    ufw() { echo "ufw $*" >&2; }
    sshd() { [ -n "$set_to" ] || return 255; printf 'port 22\nport %s\nlistenaddress [::]:%s\n' "$set_to" "$set_to"; }
    systemctl() { [ -z "$socket" ] || echo "Listen=0.0.0.0:$socket (Stream)"; }
    ss() { printf 'LISTEN 0 1 %s 0.0.0.0:* users:(("sshd",pid=9,fd=3))\nLISTEN 0 1 0.0.0.0:80 0.0.0.0:* users:(("nginx",pid=7,fd=6))\n' "$held"; }
    eval "$fire" 2>&1 >/dev/null)"
  echo "case firewall_$name: exit $? | $(grep -v default <<<"$out" | tr '\n' '|')"
}
firewall plain 22 22 0.0.0.0:22
firewall set_to 2222 "" 0.0.0.0:22
firewall socket "" 2223 0.0.0.0:22
firewall held "" "" "[::]:2224"
# (an open SSH window's own forwarding, this machine only: not let in)
firewall forward 22 "" 127.0.0.1:6010

# (round P1 — CERT POS01-C, CVE-2017-16933) setup.sh's own /opt/hoodride
# lines RUN (the updater runs them as root, unattended): made when missing;
# a LINK in place of either folder refused — the folder it points to left
# as it was (never handed to the admin); releases made AS the admin. Paths
# moved under this test's folder; runuser a stand-in that runs the command
optsec="$(sed -n '/^echo "== \/opt\/hoodride: releases/,/^runuser -u "\$ADMIN" -- mkdir -p \/opt\/hoodride\/releases$/p' "$D/setup.sh" | sed "s|/opt/hoodride|$R/opt/hoodride|g")"
[ -n "$optsec" ] || echo "case opt_section: missing"
mkdir -p "$R/ru"
printf '#!/bin/sh\necho "runuser $*" >> "%s/runuser.log"\nwhile [ "$1" != "--" ]; do shift; done; shift\nexec "$@"\n' "$R" > "$R/ru/runuser"
chmod +x "$R/ru/runuser"
optrun() {
  local name="$1" out code
  out="$(PATH="$R/ru:$PATH" ADMIN="$(id -un)" bash -c "set -euo pipefail; $optsec" 2>&1)"; code=$?
  echo "case opt_$name: exit $code | $(printf '%s' "$out" | sed "s|$R|R|g; s|by $(id -un)$|by ADMIN|" | tr '\n' '|')"
}
rm -rf "$R/opt"; mkdir -p "$R/opt"
optrun fresh
echo "case opt_fresh_made: $([ -d "$R/opt/hoodride/releases" ] && [ ! -L "$R/opt/hoodride/releases" ] && echo yes || echo no) $(sed "s|$R|R|g; s|-u $(id -un) |-u ADMIN |" "$R/runuser.log" | tr '\n' '|')"
optrun again
# a link in place of releases — to a folder only its owner may enter
rm -rf "$R/opt"; mkdir -p "$R/opt/hoodride" "$R/victim"; chmod 0700 "$R/victim"
ln -s "$R/victim" "$R/opt/hoodride/releases"
optrun releases_link
echo "case opt_releases_link_victim: $(stat -c %a "$R/victim")"
# a link in place of /opt/hoodride itself
rm -rf "$R/opt"; mkdir -p "$R/opt"; ln -s "$R/victim" "$R/opt/hoodride"
optrun app_link
echo "case opt_app_link_victim: $(stat -c %a "$R/victim") $(ls -A "$R/victim" | wc -l)"
rm -rf "$R/opt" "$R/victim"

# (round P2) setup.sh's apt lines RUN (the updater runs them unattended):
# the package lists tried 3 times, 30 s apart (a stand-in sleep), then
# said; apt-get always told to wait for the lock (DPkg::Lock::Timeout)
aptsec="$(sed -n '/^for try in 1 2 3; do$/,/^DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y -qq cloudflared/p' "$D/setup.sh")"
[ -n "$aptsec" ] || echo "case apt_section: missing"
mkdir -p "$R/aptx"
printf '#!/bin/sh\necho "sleep $*" >> "%s/aptx/log"\n' "$R" > "$R/aptx/sleep"
cat > "$R/aptx/apt-get" <<SH
#!/bin/sh
echo "apt-get \$*" >> "$R/aptx/log"
case "\$*" in *" update "*)
  n=\$(cat "$R/aptx/n" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "$R/aptx/n"
  [ "\$n" -ge "\${APT_OK_AT:-99}" ] || exit 100 ;;
esac
exit 0
SH
chmod +x "$R/aptx/sleep" "$R/aptx/apt-get"
aptrun() {
  local name="$1" out code; rm -f "$R/aptx/log" "$R/aptx/n"
  out="$(PATH="$R/aptx:$PATH" APT_OK_AT="$2" bash -c "set -euo pipefail; $aptsec" 2>&1)"; code=$?
  echo "case apt_$name: exit $code | $(printf '%s' "$out" | tr '\n' '|') | $(tr '\n' '|' < "$R/aptx/log")"
}
aptrun first 1
aptrun third 3
aptrun never 99

# (wizard part 3) setup.sh's own SSH lines RUN: passwords go off only once a
# key has really been USED to log in (ssh's own log), never because one is
# listed — and settings sshd refuses are taken away again. LOGIN is who
# really logs in: the account itself, or root when the account can't log in
# (the installer's, on a server that only has root). Paths moved under this
# test's folder; sshd, systemctl, journalctl and getent stand-ins
sshsec="$(sed -n '/^  echo "== SSH: keys only/,/^  echo "== automatic security updates"/p' "$D/setup.sh" | sed '$d' | sed "s|/etc/ssh|$R/ssh/etc|g; s|/run/sshd|$R/ssh/run|g")"
[ -n "$sshsec" ] || echo "case ssh_section: missing"
mkdir -p "$R/ssh/bin" "$R/ssh/home/.ssh" "$R/ssh/roothome/.ssh"
cat > "$R/ssh/bin/getent" <<SH
#!/bin/sh
case "\$2" in
  root) echo "root:x:0:0:root:$R/ssh/roothome:/bin/bash" ;;
  hoodride-deploy) echo "hoodride-deploy:x:990:990::/nonexistent:/usr/sbin/nologin" ;;
  *) echo "\$2:x:1000:1000::$R/ssh/home:/bin/bash" ;;
esac
SH
cat > "$R/ssh/bin/sshd" <<SH
#!/bin/bash
case "\$1" in
  -t) [ -d "$R/ssh/run" ] || { echo "Missing privilege separation directory: /run/sshd" >&2; exit 255; }
    [ -z "\${SSHD_BAD:-}" ] || { echo "bad configuration option" >&2; exit 255; } ;;
  -T) [ -z "\${SSHD_YES:-}" ] || { echo "passwordauthentication yes"; exit 0; }; cat "$R/ssh/etc/sshd_config.d/"*.conf 2>/dev/null | tr A-Z a-z | sed 's/prohibit-password/without-password/' ;;
esac
SH
printf '#!/bin/sh\necho "systemctl $*" >> "%s/ssh/log"\n' "$R" > "$R/ssh/bin/systemctl"
cat > "$R/ssh/bin/journalctl" <<'SH'
#!/bin/bash
# "KEY_USED" is who logged in with a key; -g PATTERN as journalctl's
while [ $# -gt 0 ]; do [ "$1" = -g ] && pat="$2"; shift; done
line="${KEY_USED:+Accepted publickey for $KEY_USED from 1.2.3.4 port 5 ssh2: ${KEY_KIND:-ED25519} $KEY_PRINT}"
for _ in $(seq "${KEY_TIMES:-1}"); do printf '%s\n' "$line"; done | grep -E "$pat"
SH
chmod +x "$R/ssh/bin/"*
# two real keys: one's print is what ssh's log says was used
for k in mine other; do ssh-keygen -q -t ed25519 -N '' -C me -f "$R/ssh/$k"; done
export KEY_PRINT; KEY_PRINT="$(ssh-keygen -lf "$R/ssh/mine.pub" | awk '{ print $2 }')"
sshrun() { # NAME ACCOUNT KEY_LISTED_FOR
  local name="$1" out code
  rm -rf "$R/ssh/run" "$R/ssh/etc" "$R/ssh/log" "$R/ssh/home/.ssh/authorized_keys" "$R/ssh/roothome/.ssh/authorized_keys"
  mkdir -p "$R/ssh/etc/sshd_config.d"; : > "$R/ssh/log"
  [ -z "${BEFORE:-}" ] || printf '%s\n' "$BEFORE" > "$R/ssh/etc/sshd_config.d/00-hoodride.conf"
  case "$3" in
    root) cp "$R/ssh/mine.pub" "$R/ssh/roothome/.ssh/authorized_keys" ;;
    user) { echo "# my keys"; cat "$R/ssh/other.pub" "$R/ssh/mine.pub"; } > "$R/ssh/home/.ssh/authorized_keys" ;;
    another) cp "$R/ssh/other.pub" "$R/ssh/home/.ssh/authorized_keys" ;;
    console) sed 's/ me$/ {"os_user":"root","expire_at":"2026-12-30T10:00:00Z"}-dotty_ssh/' "$R/ssh/mine.pub" > "$R/ssh/roothome/.ssh/authorized_keys" ;;
  esac
  # (GitHub's checks, 2027-01-01) broken-pipe signals ignored, as GitHub's
  # machines and systemd have them: a grep that quit early left its writer
  # printing "grep: write error: Broken pipe" among setup.sh's own lines
  out="$(trap '' PIPE; PATH="$R/ssh/bin:$PATH" ADMIN="$2" bash -c "set -euo pipefail; $sshsec" 2>&1)"; code=$?
  echo "case ssh_$name: exit $code | file=$(cat "$R/ssh/etc/sshd_config.d/00-hoodride.conf" 2>/dev/null | tr '\n' ',') | reloads=$(grep -c 'try-reload-or-restart ssh' "$R/ssh/log") | $(printf '%s' "$out" | sed 1d | sed "s|$R|R|g" | tr '\n' '|')"
}
KEY_USED=ann sshrun user_key_used ann user
KEY_USED=ann KEY_TIMES=5000 sshrun user_key_used_often ann user
sshrun user_key_never_used ann user
KEY_USED=root sshrun user_only_root_used_one ann user
KEY_USED=ann sshrun user_no_key ann none
# (review, 2026-12-30) the key used isn't listed any more; a host's web
# console's own key (DigitalOcean's), gone in minutes: neither lets them in
KEY_USED=ann sshrun user_used_key_gone ann another
KEY_USED=root sshrun root_console_key hoodride-deploy console
# a certificate's line ends with its authority's print, not a listed key's
KEY_USED=ann KEY_KIND="ED25519-CERT SHA256:abc ID me (serial 0) CA ED25519" sshrun user_certificate ann user
KEY_USED=root sshrun root_key_used hoodride-deploy root
sshrun root_key_never_used hoodride-deploy root
KEY_USED=root sshrun root_no_key hoodride-deploy none
# run again, long after (no login with a key in the log any more): left as it is
BEFORE="PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no" sshrun already_off ann user
KEY_USED=ann SSHD_BAD=1 sshrun refused_settings ann user
KEY_USED=ann SSHD_YES=1 sshrun not_in_effect ann user
KEY_USED=ann SSHD_BAD=1 BEFORE="PermitRootLogin no" sshrun refused_settings_before ann user

# (round E10) setup.sh's own "released versions" lines RUN, with each set of
# flags and a stand-in apt-get: root's key is installed with no flag too
# (a test read only their text before — a condition around them went unseen)
section="$(sed -n '/^echo "== released versions/,/^echo "== security fixes/p' "$D/setup.sh" | sed '$d')"
mkdir -p "$R/apt-ok" "$R/apt-bad"
printf '#!/bin/sh\necho "apt-get $*" >> "%s/apt.log"\n' "$R" > "$R/apt-ok/apt-get"
printf '#!/bin/sh\necho "E: Unable to locate package minisign" >&2; exit 100\n' > "$R/apt-bad/apt-get"
chmod +x "$R/apt-ok/apt-get" "$R/apt-bad/apt-get"
released() {
  local name="$1" apt="$2" start="$3"; shift 3
  rm -f "$R/installed/release.pub" "$R/apt.log"
  [ "$start" = none ] || cp "$R/$start.pub" "$R/installed/release.pub"
  out="$(PATH="$R/$apt:$PATH" HOODRIDE_TEST=1 HOODRIDE_KEY_TO="$R/installed/release.pub" \
    bash -c "set -euo pipefail; HERE=\"\$1\"; NEW_KEY=\"\$2\"; HARDEN=\"\$3\"; $section" _ "$D" "$@" 2>&1)"; code=$?
  local got=none
  cmp -s "$R/installed/release.pub" "$R/a.pub" && got=a
  cmp -s "$R/installed/release.pub" "$R/b.pub" && got=b
  echo "case released_$name: exit $code | installed=$got | apt=$(grep -c minisign "$R/apt.log" 2>/dev/null || echo 0) | $(tail -n 1 <<<"$out")"
}
released plain apt-ok none "" ""
released harden apt-ok none "" 1
released same apt-ok a "" ""
released new_key apt-ok b --new-release-key ""
released apt_fails apt-bad none "" ""

# (round E10) deploy.sh's own key-check lines RUN, root's key path pointed
# at a test file: the message fits what is installed (a text check let the
# two be swapped)
cp "$PROJ/deploy/deploy.sh" "$R/deploy.sh.copy"
block="$(sed -n '/^if \[ -n "\$VERSION" \] && ! cmp -s deploy\/release.pub/,/^fi$/p' "$R/deploy.sh.copy" | sed "s|/usr/local/share/hoodride/release.pub|$R/installed/release.pub|g")"
mkdir -p "$R/proj/deploy"; cp "$R/a.pub" "$R/proj/deploy/release.pub"
keymsg() {
  local name="$1" start="$2"
  rm -f "$R/installed/release.pub"
  [ "$start" = none ] || cp "$R/$start.pub" "$R/installed/release.pub"
  out="$(cd "$R/proj" && bash -c "set -euo pipefail; VERSION=2026.12.0; HERE_Q=D; $(grep '^key_id()' "$R/deploy.sh.copy")"$'\n'"$block"$'\n''echo passed' 2>&1)"; code=$?
  echo "case keymsg_$name: exit $code | $(printf '%s' "$out" | tr '\n' '|')"
}
keymsg none none
keymsg other b
keymsg same a

# (round E11) a key's id is the one IN the key (bytes 2-9 of its second line,
# minisign's format), not its first line's comment, which is free text and
# drops leading zeros: the ids expected, from minisign's comment zero-padded
idof() { local x; x="0000000000000000$(sed -n 's/^untrusted comment: minisign public key //p' "$1")"; echo "${x: -16}"; }
echo "case key_ids: $(idof "$R/a.pub") $(idof "$R/b.pub")"
# a key file whose comment names another key than the one in it
{ sed -n 1p "$R/a.pub"; sed -n 2p "$R/b.pub"; } > "$R/lying.pub"
eval "$(grep '^key_id()' "$D/release_key.sh")"
echo "case key_id_lying: $(key_id "$R/lying.pub")"
keymsg_file() {
  local name="$1" file="$2"
  cp "$file" "$R/installed/release.pub"
  out="$(cd "$R/proj" && bash -c "set -euo pipefail; VERSION=2026.12.0; HERE_Q=D; $(grep '^key_id()' "$R/deploy.sh.copy")"$'\n'"$block"$'\n''echo passed' 2>&1)"; code=$?
  echo "case keymsg_$name: exit $code | $(printf '%s' "$out" | tr '\n' '|')"
}
keymsg_file lying "$R/lying.pub"

# (round E11) deploy.sh's own pruning lines RUN: the newest 3 releases kept —
# a FOLDER.part a killed download left (newest of all) never counted as one
# (from its comment through the second loop's end: the leftover notice too)
prune="$(awk '/^# keep the newest 3/{on=1} on{print} /a stopped download or build left/{told=1} told&&/^done$/{exit}' "$R/deploy.sh.copy")"
A="$R/app"; mkdir -p "$A/releases"
for r in 20261201-000001 20261202-000001 20261203-000001 20261204-000001 20261205-000001.part; do mkdir -p "$A/releases/$r"; done
ln -s "$A/releases/20261204-000001" "$A/current"
said="$(APP="$A"; eval "$prune" 2>&1)"; code=$?
echo "case prune_left: $(ls "$A/releases" | tr '\n' ' ')"
# (round E12) the leftover is only told about, never removed by a deploy
echo "case prune_said: exit $code | $(printf '%s' "$said" | sed "s|$A|A|g" | tr '\n' '|')"
# (round E12) after a rollback the live release can be older than the
# newest 3: it is never removed
rm -rf "$A"; mkdir -p "$A/releases"
for r in 20261201-000001 20261202-000001 20261203-000001 20261204-000001 20261205-000001; do mkdir -p "$A/releases/$r"; done
ln -s "$A/releases/20261201-000001" "$A/current"
(APP="$A"; eval "$prune")
echo "case prune_rolled_back: $(ls "$A/releases" | tr '\n' ' ')"

# (the 80-item check, A1 — reproduced: each failed update left its release
# folder, and the next one that went live kept the newest 3 by name — the
# failed ones — removing the last good release) deploy.sh's own switch
# lines RUN: a release that never went live is removed (Capistrano's
# rollback deletes the failed release); one switch.sh left in place (the
# app couldn't be stopped) is the live one: kept
switch_block="$(sed -n '/^switched=0$/,/^fi$/p' "$R/deploy.sh.copy")"
rm -rf "$A"; mkdir -p "$A/releases/20261201-000001" "$A/releases/20261202-000001" "$R/sw"
ln -s "$A/releases/20261201-000001" "$A/current"
printf '#!/bin/bash\necho "switched back"; exit 1\n' > "$R/sw/switch.sh"; chmod +x "$R/sw/switch.sh"
said="$(set -euo pipefail; APP="$A"; HERE="$R/sw"; systemctl() { case "$*" in *migrate*) echo inactive ;; *) echo 0 ;; esac; }; NEW="$A/releases/20261202-000001"; eval "$switch_block"; echo "went on" 2>&1)"; code=$?
echo "case switch_failed: exit $code | $(ls "$A/releases" | tr '\n' ' ')| $(printf '%s' "$said" | tr '\n' '|')"
printf '#!/bin/bash\nln -sfn "$1" "%s/current"; echo "couldn'"'"'t stop the app"; exit 1\n' "$A" > "$R/sw/switch.sh"
said="$(set -euo pipefail; APP="$A"; HERE="$R/sw"; systemctl() { case "$*" in *migrate*) echo inactive ;; *) echo 0 ;; esac; }; NEW="$A/releases/20261202-000002"; mkdir -p "$NEW"; eval "$switch_block"; echo "went on" 2>&1)"; code=$?
echo "case switch_failed_in_place: exit $code | $(ls "$A/releases" | tr '\n' ' ')| $(printf '%s' "$said" | tr '\n' '|')"
# (test-gap review, 2026-12-29 — reproduced: switch.sh's "changed
# meanwhile" — NEW started and answers, "current" relinked elsewhere by
# hand — removed NEW, the folder the app runs from) exit 4: kept
rm -rf "$A"; mkdir -p "$A/releases/20261201-000001" "$A/releases/20261202-000003"
ln -s "$A/releases/20261202-000003" "$A/current"
printf '#!/bin/bash\nln -sfn "%s/releases/20261201-000001" "%s/current"; echo "changed meanwhile"; exit 4\n' "$A" "$A" > "$R/sw/switch.sh"
said="$(set -euo pipefail; APP="$A"; HERE="$R/sw"; systemctl() { case "$*" in *migrate*) echo inactive ;; *) echo 0 ;; esac; }; NEW="$A/releases/20261202-000003"; eval "$switch_block"; echo "went on" 2>&1)"; code=$?
echo "case switch_changed_meanwhile: exit $code | $(ls "$A/releases" | tr '\n' ' ')| $(printf '%s' "$said" | tr '\n' '|')"
# (the same review) a release that never went live and can't be removed:
# said, with how — the deploy still stopped
rm -rf "$A"; mkdir -p "$A/releases/20261201-000001" "$A/releases/20261202-000004"
ln -s "$A/releases/20261201-000001" "$A/current"
printf '#!/bin/bash\necho "switched back"; exit 1\n' > "$R/sw/switch.sh"
said="$(set -euo pipefail; rm() { return 1; }; systemctl() { case "$*" in *migrate*) echo inactive ;; *) echo 0 ;; esac; }; APP="$A"; HERE="$R/sw"; NEW="$A/releases/20261202-000004"; eval "$switch_block"; echo "went on" 2>&1)"; code=$?
echo "case switch_failed_unremovable: exit $code | $(ls "$A/releases" | tr '\n' ' ')| $(printf '%s' "$said" | sed "s|$A|A|g" | tr '\n' '|')"
# (test-gap review, 2026-12-29 — Capistrano #1922: never the release in
# use) a plain failure, but the app runs from NEW — as its command line
# says (-root FOLDER): kept
rm -rf "$A"; mkdir -p "$A/releases/20261201-000001" "$A/releases/20261202-000005"
ln -s "$A/releases/20261201-000001" "$A/current"
printf '#!/bin/bash\necho "switched back"; exit 1\n' > "$R/sw/switch.sh"
bash -c 'sleep 60; :' fakebeam -root "$A/releases/20261202-000005" & fake=$!
said="$(set -euo pipefail; systemctl() { case "$*" in *migrate*) echo inactive ;; *) echo "$fake" ;; esac; }; APP="$A"; HERE="$R/sw"; NEW="$A/releases/20261202-000005"; eval "$switch_block"; echo "went on" 2>&1)"; code=$?
kill "$fake" 2>/dev/null; wait "$fake" 2>/dev/null
echo "case switch_failed_in_use: exit $code | $(ls "$A/releases" | tr '\n' ' ')| $(printf '%s' "$said" | tr '\n' '|')"
# (the same) no app running: removed, as before
rm -rf "$A"; mkdir -p "$A/releases/20261201-000001" "$A/releases/20261202-000006"
ln -s "$A/releases/20261201-000001" "$A/current"
said="$(set -euo pipefail; systemctl() { case "$*" in *migrate*) echo inactive ;; *) echo 0 ;; esac; }; APP="$A"; HERE="$R/sw"; NEW="$A/releases/20261202-000006"; eval "$switch_block"; echo "went on" 2>&1)"; code=$?
echo "case switch_failed_none_running: exit $code | $(ls "$A/releases" | tr '\n' ' ')| $(printf '%s' "$said" | tr '\n' '|')"
# (review of 2026.12.6 — reproduced: the database changes that couldn't be
# stopped still ran from the folder removed) kept: while they run, while
# they stop, or systemctl not answering at all
for how in active deactivating silent; do
  rm -rf "$A"; mkdir -p "$A/releases/20261201-000001" "$A/releases/20261202-000007"
  ln -s "$A/releases/20261201-000001" "$A/current"
  said="$(set -euo pipefail; systemctl() { [ "$how" != silent ] || return 1; case "$*" in *hoodride-migrate) echo "$how" ;; *migrate-check) echo inactive ;; *) echo 0 ;; esac; }; APP="$A"; HERE="$R/sw"; NEW="$A/releases/20261202-000007"; eval "$switch_block"; echo "went on" 2>&1)"; code=$?
  echo "case switch_failed_changes_$how: exit $code | $(ls "$A/releases" | tr '\n' ' ')"
done

# (round E12) no release folder at all: pruning does nothing, and fails nothing
rm -rf "$A"; mkdir -p "$A/releases"
said="$(set -euo pipefail; APP="$A"; eval "$prune" 2>&1)"; echo "case prune_none: exit $? | $said"

# (round E12) a key file that can't be read: "unreadable", and nothing else said
: > "$R/empty.pub"; echo "only one line" > "$R/oneline.pub"
eval "$(grep '^key_id()' "$D/release_key.sh")"
echo "case key_id_bad: [$(key_id "$R/empty.pub" 2>&1)] [$(key_id "$R/oneline.pub" 2>&1)] [$(key_id "$R/missing.pub" 2>&1)]"
eval "$(grep '^key_id()' "$R/deploy.sh.copy")"
echo "case key_id_bad_deploy: [$(key_id "$R/empty.pub" 2>&1)] [$(key_id "$R/missing.pub" 2>&1)]"

# (round E12) deploy.sh's own build-or-fetch lines RUN without a version and
# without Erlang/Elixir (~/beam, install_beam.sh): told what to run, nothing built
build="$(sed -n '/^NEW="\$APP\/releases/,/^fi$/p' "$R/deploy.sh.copy" | sed 1d)"
mkdir -p "$R/stub" "$R/home-nobeam" "$R/home-beam/beam"
# (it makes the folder it's given, as mix release does; BUILD_FAILS: it stops half way)
printf '#!/bin/sh\nmkdir -p "$1"; echo "built $*"\n[ -z "${BUILD_FAILS:-}" ] || exit 1\n' > "$R/stub/build_release.sh"; chmod +x "$R/stub/build_release.sh"
echo 'echo "env loaded"' > "$R/home-beam/beam/env.sh"
for h in nobeam beam fails; do
  rm -rf "$R/N" "$R/N.part"
  out="$(set -euo pipefail; VERSION=""; FROM=""; NEW="$R/N"; HERE="$R/stub"; HERE_Q=D; HOME="$R/home-${h/fails/beam}"; [ "$h" != fails ] || export BUILD_FAILS=1; eval "$build" 2>&1)"; code=$?
  # (round E13) a build that stopped half way leaves FOLDER.part, never a FOLDER counted as a release
  echo "case build_$h: exit $code | $(printf '%s' "$out" | sed "s|$R|R|g" | tr '\n' '|') | N=$([ -d "$R/N" ] && echo yes || echo no) part=$([ -d "$R/N.part" ] && echo yes || echo no)"
done

# (wizard part 2) the updater's form RUN: root's checked folder copied whole
# beside the new name, renamed once whole; anyone may read it, only this
# account write it — whatever the modes in root's copy (one owner-only, one
# anyone-may-write); root's copy left as it was
rm -rf "$R/N" "$R/N.part" "$R/checked"; mkdir -p "$R/checked/bin" "$R/checked/lib/x"
echo app > "$R/checked/bin/hoodride"; chmod 0700 "$R/checked/bin/hoodride"
echo open > "$R/checked/lib/x/f"; chmod 0666 "$R/checked/lib/x/f"; chmod 0777 "$R/checked/lib/x"
out="$(set -euo pipefail; VERSION=2026.12.1; FROM="$R/checked"; NEW="$R/N"; HERE="$R/stub"; HERE_Q=D; eval "$build" 2>&1)"; code=$?
echo "case build_from: exit $code | $(printf '%s' "$out" | tr '\n' '|') | N=$([ -d "$R/N" ] && echo yes || echo no) part=$([ -d "$R/N.part" ] && echo yes || echo no) | $(stat -c %a "$R/N/bin/hoodride" "$R/N/lib/x/f" "$R/N/lib/x" 2>&1 | tr '\n' ' ')| root's: $(stat -c %a "$R/checked/bin/hoodride" "$R/checked/lib/x/f" | tr '\n' ' ')"
# a copy that can't be made (no such folder): stops, nothing named a release
rm -rf "$R/N" "$R/N.part"
out="$(set -euo pipefail; VERSION=2026.12.1; FROM="$R/gone"; NEW="$R/N"; HERE="$R/stub"; HERE_Q=D; eval "$build" 2>&1)"; code=$?
echo "case build_from_gone: exit $code | N=$([ -d "$R/N" ] && echo yes || echo no)"

# (round E13) the app folder reached through a link (/opt moved to another
# disk, say), the live release the oldest after a rollback: still kept
rm -rf "$R/realdisk" "$R/linked"; mkdir -p "$R/realdisk/app/releases"
for r in 20261201-000001 20261202-000001 20261203-000001 20261204-000001 20261205-000001; do mkdir -p "$R/realdisk/app/releases/$r"; done
ln -s "$R/realdisk" "$R/linked"
ln -s "$R/linked/app/releases/20261201-000001" "$R/realdisk/app/current"
said="$(set -euo pipefail; APP="$R/linked/app"; eval "$prune" 2>&1)"
echo "case prune_linked_app: $(ls "$R/realdisk/app/releases" | tr '\n' ' ')| current=$([ -d "$R/realdisk/app/current/" ] && echo ok || echo GONE)"

# (round E13) a folder name with a line break in it: nothing else removed
A="$R/app"; rm -rf "$A"; mkdir -p "$A/releases"
for r in 20261201-000001 20261202-000001 20261203-000001 20261204-000001 20261205-000001; do mkdir -p "$A/releases/$r"; done
# ("+" sorts before "/" in C order: the stray "+lib" line comes first, as one to remove)
mkdir -p "$A/releases/0odd"$'\n'"+lib" "$A/+lib"; touch "$A/+lib/keep"
ln -s "$A/releases/20261205-000001" "$A/current"
said="$(set -euo pipefail; export LC_ALL=C; APP="$A"; cd "$A"; eval "$prune" 2>&1)"
echo "case prune_newline: lib=$([ -e "$A/+lib/keep" ] && echo kept || echo GONE) left=$(ls "$A/releases" | wc -l)"

# (round E14) folders parked in releases/ by hand (not a deploy's name):
# never counted, never removed
A="$R/app"; rm -rf "$A"; mkdir -p "$A/releases"
for r in 20261201-000001 20261202-000001 20261203-000001 20261204-000001 20261205-000001 backup "old copy"; do mkdir -p "$A/releases/$r"; done
ln -s "$A/releases/20261205-000001" "$A/current"
said="$(set -euo pipefail; APP="$A"; eval "$prune" 2>&1)"
echo "case prune_parked: $(ls "$A/releases" | tr '\n' ' ')"

# (round E14) an old release that can't be removed (a folder only its owner
# may read, made read-only): said — the deploy, already live, not failed
A="$R/app"; rm -rf "$A"; mkdir -p "$A/releases"
for r in 20261201-000001 20261202-000001 20261203-000001 20261204-000001; do mkdir -p "$A/releases/$r"; done
mkdir -p "$A/releases/20261201-000001/ro"; touch "$A/releases/20261201-000001/ro/f"; chmod 0500 "$A/releases/20261201-000001/ro"
ln -s "$A/releases/20261204-000001" "$A/current"
said="$(set -euo pipefail; APP="$A"; eval "$prune" 2>&1)"; code=$?
# (round E15) rm's own reason shown, then the command to remove it
echo "case prune_rm_fails: exit $code | $(printf '%s' "$said" | sed "s|$A|A|g" | tr '\n' '|')"
chmod -R u+rwX "$A"
