#!/bin/bash
# (round D1) run with sh (dash: no BASH_SOURCE) — handed to bash first
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# One-time server setup (Ubuntu 24.04), run with sudo from the project:
#
#   sudo deploy/setup.sh            # users, folders, settings, services
#   sudo deploy/setup.sh --harden   # also: firewall (SSH only), SSH keys
#                                   # only, automatic security updates,
#                                   # clock sync, swap
#   sudo deploy/setup.sh --new-release-key
#                                   # replaces a DIFFERENT installed release
#                                   # key (only when the project announced a
#                                   # new one — deploy/release_key.sh)
#
# Safe to run again: the settings file keeps its secrets and the tunnel's
# config stays; Hood Ride's own system files (units, sudo/log/update
# settings) are reinstalled as in the project (hand edits to them are lost). Then: fill in /etc/hoodride/env, set up the tunnel
# (SELF_HOSTING.md, step 6), and run deploy/deploy.sh VERSION (step 7).
set -euo pipefail
# (cleanup batch — BashFAQ/028, bug-bash: absolute, CDPATH cleared) —
# FIRST: every line below may use it (round E3: one used it before it was
# set, and set -u stopped every run)
HERE="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null && pwd)"
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
ADMIN="${SUDO_USER:?run with sudo from your own account}"
HARDEN=""; NEW_KEY=""
for arg in "$@"; do
  case "$arg" in
    --harden) HARDEN=1 ;;
    --new-release-key) NEW_KEY=--new-release-key ;;
    *) echo "usage: sudo deploy/setup.sh [--harden] [--new-release-key]"; exit 2 ;;
  esac
done
# (round E2) a different release key installed stops setup HERE, before
# anything is changed — never halfway through
bash "$HERE/release_key.sh" --check ${NEW_KEY:+"$NEW_KEY"}

echo "== users: hoodride (the app), cloudflared (the tunnel, in group hoodride)"
id hoodride >/dev/null 2>&1 || useradd --system --home-dir /var/lib/hoodride --shell /usr/sbin/nologin hoodride
id cloudflared >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin cloudflared
usermod -aG hoodride cloudflared

echo "== /opt/hoodride: releases, built by $ADMIN"
# (round P1 — CVE-2017-16933, CERT POS01-C: root changing an owner through
# a link the user planted hands them any folder) never a link; /opt is
# root's, so /opt/hoodride itself can't be swapped under this — made
# $ADMIN's; what's INSIDE it is theirs to change, so its releases folder
# is made AS $ADMIN (privileges dropped), never chown'd by root. The
# updater runs this file as root, unattended: it must be safe then too
for d in /opt/hoodride /opt/hoodride/releases; do
  [ ! -L "$d" ] || { echo "$d is a link — refused (it must be a folder of its own)"; exit 1; }
done
[ -d /opt/hoodride ] || install -d -m 0755 /opt/hoodride
# (its own login group: not always one of its name)
chown -h "$ADMIN:" /opt/hoodride
chmod 0755 /opt/hoodride
runuser -u "$ADMIN" -- mkdir -p /opt/hoodride/releases

# root's alone (review 2026-11-14): the tunnel's user is in group hoodride
# for the socket, and the group could read every secret — the session key,
# the release cookie that runs code as the app. Only root reads the file:
# systemd's EnvironmentFile and the root-owned hoodride-host helper.
echo "== /etc/hoodride/env: settings and secrets (root:root 0600)"
install -d -o root -g root -m 0700 /etc/hoodride
if [ ! -e /etc/hoodride/env ]; then
  sed -e "s|^SECRET_KEY_BASE=.*|SECRET_KEY_BASE=$(openssl rand -base64 48 | tr -d '\n')|" \
      -e "s|^RELEASE_COOKIE=.*|RELEASE_COOKIE=$(openssl rand -hex 32)|" \
      "$HERE/env.example" > /etc/hoodride/env
  echo "   created (the address and the Google keys come later)"
else
  echo "   exists — left as is"
fi
chown root:root /etc/hoodride/env
chmod 0600 /etc/hoodride/env

echo "== cloudflared (Cloudflare's signed apt repo, to /usr/bin; patched by unattended-upgrades)"
# a one-off .deb never updated itself (2 versions behind by 2026-10-29);
# the repo, as pkg.cloudflare.com documents it (stable, not next.)
install -d -m 0755 /usr/share/keyrings
# (round P1 — curl has no time limit by default: the updater runs this
# unattended) given up after 5 minutes
curl -fsSL --connect-timeout 30 --max-time 300 https://pkg.cloudflare.com/cloudflare-main.gpg -o /usr/share/keyrings/cloudflare-main.gpg
echo "deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main" \
  > /etc/apt/sources.list.d/cloudflared.list
# (round P1) Ubuntu's own daily updates may hold apt's lock (they can take
# about 10 minutes): waited for, up to 10 — apt-get's DPkg::Lock::Timeout;
# the package lists' own lock has no wait: tried 3 times
for try in 1 2 3; do
  apt-get -o DPkg::Lock::Timeout=600 update -qq && break
  [ "$try" = 3 ] && { echo "couldn't update apt's package lists (apt's message above)"; exit 1; }
  sleep 30
done
DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y -qq cloudflared >/dev/null
cat > /etc/apt/apt.conf.d/51hoodride-cloudflared <<'APT'
// Hood Ride: keep the Cloudflare tunnel (cloudflared) patched with the system
Unattended-Upgrade::Origins-Pattern:: "origin=cloudflared,codename=any";
APT
/usr/bin/cloudflared --version | head -1

echo "== released versions: minisign (Ubuntu's own), and the project's key it checks them with"
# deploy.sh VERSION downloads a release and accepts it only if it's signed
# with this key (fetch_release.sh) — root's copy, never one that came with
# a download
# (round E9) minisign is in Ubuntu's "universe" section: a trimmed image
# without it is told how to turn it on (round E10: apt's own message, above
# it, says why — it may be something else)
DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y -qq minisign >/dev/null ||
  { echo "couldn't install minisign (apt's message above). If apt couldn't find it: it's in Ubuntu's \"universe\" section — sudo add-apt-repository universe && sudo apt update, then run setup.sh again"; exit 1; }
bash "$HERE/release_key.sh" ${NEW_KEY:+"$NEW_KEY"}

echo "== security fixes: install ~09:00 UTC, restart at 10:00 UTC only if one needs it (overnight in the US)"
timedatectl set-timezone Etc/UTC
install -m 0644 "$HERE/apt-auto-reboot.conf" /etc/apt/apt.conf.d/52hoodride-reboot
install -d -m 0755 /etc/systemd/system/apt-daily.timer.d /etc/systemd/system/apt-daily-upgrade.timer.d
install -m 0644 "$HERE/apt-daily.timer.conf" /etc/systemd/system/apt-daily.timer.d/hoodride.conf
install -m 0644 "$HERE/apt-daily-upgrade.timer.conf" /etc/systemd/system/apt-daily-upgrade.timer.d/hoodride.conf
systemctl daemon-reload
systemctl restart apt-daily.timer apt-daily-upgrade.timer

echo "== logs: kept 14 days, in daily files (the privacy policy's promise)"
install -d -m 0755 /etc/systemd/journald.conf.d
install -m 0644 "$HERE/journald-hoodride.conf" /etc/systemd/journald.conf.d/hoodride.conf
systemctl restart systemd-journald

echo "== the clock: the app starts only once it's synced (hoodride.service: time-sync.target)"
systemctl enable systemd-time-wait-sync >/dev/null 2>&1
# …at most 3 minutes, as chrony's own wait-for-sync (review 2026-11-14):
# Ubuntu's wait has no limit, and
# a reboot with no time server reachable kept the app — and the tunnel
# after it — down for good. After the cap the app starts anyway (the
# cleanup's clock-jump guard covers a late correction: Hoodride.Sweeper)
install -d -m 0755 /etc/systemd/system/systemd-time-wait-sync.service.d
printf '[Service]\nTimeoutStartSec=180\n' > /etc/systemd/system/systemd-time-wait-sync.service.d/hoodride.conf
systemctl daemon-reload

echo "== services"
install -m 0644 "$HERE/hoodride.service" /etc/systemd/system/hoodride.service
# (round B11) put in place only when it differs: its file's time then says
# when its settings last changed (the restart below goes by it)
tunnel_changed=""
if ! cmp -s "$HERE/cloudflared.service" /etc/systemd/system/cloudflared.service; then
  install -m 0644 "$HERE/cloudflared.service" /etc/systemd/system/cloudflared.service
  tunnel_changed=1
fi
install -d -o root -g cloudflared -m 0750 /etc/cloudflared
[ -e /etc/cloudflared/config.yml ] || install -o root -g cloudflared -m 0640 "$HERE/cloudflared-config.yml" /etc/cloudflared/config.yml
# the deploys' database copies removed once older than 13 days, daily — none
# past the privacy page's 14 (db_copy.sh prune-old)
install -m 0644 "$HERE/hoodride-copies-prune.service" /etc/systemd/system/hoodride-copies-prune.service
install -m 0644 "$HERE/hoodride-copies-prune.timer" /etc/systemd/system/hoodride-copies-prune.timer
# the updater (wizard part 2): the panel's Update button, and sudo
# hoodride-update (update.sh)
install -m 0644 "$HERE/hoodride-update.service" /etc/systemd/system/hoodride-update.service
install -m 0644 "$HERE/hoodride-update.path" /etc/systemd/system/hoodride-update.path
# (round P20) after each start of the app (hoodride.service Wants= it)
install -m 0644 "$HERE/hoodride-verify.service" /etc/systemd/system/hoodride-verify.service
# (round P13 — tmpfiles.d, as DNF does its lock files: removed at boot by
# systemd-tmpfiles-setup, before sysinit.target — path units start after it,
# measured on systemd 255) a request left from before (the path unit's limit
# hit) never starts an update by itself at the next boot. R: a folder tree
# too, never following a link (proven)
printf 'R /var/lib/hoodride/update-request\n' > /etc/tmpfiles.d/hoodride-update.conf
chmod 0644 /etc/tmpfiles.d/hoodride-update.conf
# its status folder, root's, read by the app (its panel shows the steps —
# and, the folder there, that updates are set up)
install -d -o root -g root -m 0755 /var/lib/hoodride-update
# (round P5) its run lock root's alone (update.sh makes it so too) — set
# here, before the update's own restart of the app, on a server that has one
[ ! -e /var/lib/hoodride-update/.run.lock ] || chmod 0600 /var/lib/hoodride-update/.run.lock
systemctl daemon-reload
# (rounds B9–B13) a running tunnel takes its unit's new settings only when
# restarted: restarted when its running copy is older than its settings —
# and always when this run changed them (next batch: a start in the same
# second, or a clock set back, never skips it); a rerun with its settings
# dated later than now: said, not restarted (cleanup batch) (deploy/tunnel_restart.sh —
# every branch run by the tests)
bash "$HERE/tunnel_restart.sh" ${tunnel_changed:+--changed}
systemctl enable hoodride >/dev/null 2>&1
echo "   hoodride enabled (starts at boot once a release is deployed)"
echo "   cloudflared: enable after the tunnel is set up — systemctl enable --now cloudflared"

# deploy.sh stops/starts the app, copies its database while stopped (and
# puts the copy back if the new version fails), and checks it as
# cloudflared: just those, no password, through root-owned helpers — and
# nothing else (sudo_rules.sh)
bash "$HERE/sudo_rules.sh"

# the daily removal of old copies switched on AFTER the helper it runs is
# installed (round 14: right whatever systemd does at a timer's first start);
# a failure said, not a silent stop
systemctl enable --now hoodride-copies-prune.timer >/dev/null 2>&1 ||
  { echo "couldn't switch on hoodride-copies-prune.timer (systemctl status hoodride-copies-prune.timer)"; exit 1; }
echo "   old database copies removed daily (hoodride-copies-prune.timer)"
# the panel's Update button heard AFTER the updater it starts is installed
# (round P6 — systemd.path: started, it acts at once on a request already
# there; one that hit its trigger limit is started again here) a request
# left from before never starts an update by itself: asked again. (Round
# P7, measured on systemd 255: an enabled path unit keeps its trigger
# limit's count for that limit's minute — started again within it, the
# next click is refused once more; SELF_HOSTING says wait a minute first)
# (round P9 — the standard spool layout: root removes entries in a folder
# the user owns whose parent is root's, so the folder itself can't be
# swapped — /var/lib/hoodride under /var/lib; GNU rm -rf never follows a
# link — gnulib fts O_NOFOLLOW. Removed as the app's user instead (round P8),
# a folder tree the app locked could never go: the button, sudo
# hoodride-update and setup.sh all stuck)
# (Round P11 — systemd.service: a step that isn't essential gets the "-"
# prefix, its failure never blocking the run. The updater reads nothing in
# the request, so one it can't remove — an app taken over keeping it alive —
# never stops an update: a request left only starts the updater again,
# until the path unit's limit (10 a minute) stops it, and sudo hoodride-update always runs.)
rm -rf -- /var/lib/hoodride/update-request || echo "updates: the request couldn't be removed — going on"
systemctl enable --now hoodride-update.path >/dev/null 2>&1 ||
  { echo "couldn't switch on hoodride-update.path (systemctl status hoodride-update.path)"; exit 1; }
echo "   updates: the admin panel's Update button, or sudo hoodride-update"

if [ -n "$HARDEN" ]; then
  echo "== firewall: SSH in, nothing else (the tunnel needs no open port)"
  DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y ufw >/dev/null
  ufw default deny incoming >/dev/null; ufw default allow outgoing >/dev/null
  # every port SSH answers on, let in BEFORE the firewall is on: by its
  # settings, its socket (systemd's, on Ubuntu 24.04), and those it holds now
  ssh_ports() {
    {
      sshd -T 2>/dev/null | awk '$1 == "port" { print $2 } $1 == "listenaddress" { sub(/.*:/, "", $2); print $2 }'
      systemctl show -p Listen ssh.socket 2>/dev/null | sed -nE 's/^(Listen=)?.*:([0-9]+) \(Stream\).*$/\2/p'
      ss -Hltnp 2>/dev/null | awk '/\(\("sshd"|,\("sshd"/ && $4 !~ /^(127\.|\[::1\])/ { sub(/.*:/, "", $4); print $4 }'
    } | sort -un | tr '\n' ' ' || true
  }
  # limit: an address opening 6+ SSH connections in 30 s is held back a while
  # (the bots' guessing); with keys only below, it's quieter logs, not a lock
  ufw limit OpenSSH >/dev/null
  for port in $(ssh_ports); do [ "$port" = 22 ] || ufw limit "$port/tcp" >/dev/null; done
  ufw --force enable >/dev/null

  echo "== SSH: keys only (bots try passwords on every new server)"
  # who logs in here: $ADMIN, with sudo — root then has no SSH login at all
  # (2026-11-02). Or root itself, when $ADMIN is an account nobody can log in
  # with (install.sh's, on a server that only has root): root keeps its key,
  # never a password (OpenSSH's own default, prohibit-password). The host's
  # web console (Linode Lish) still takes the root password — not SSH.
  login="$ADMIN"; root_login=no
  case "$(getent passwd "$ADMIN" | cut -d: -f7)" in
    */nologin | */false) login=root; root_login=prohibit-password ;;
  esac
  ssh_conf=/etc/ssh/sshd_config.d/00-hoodride.conf
  # 00-: sshd takes the FIRST value it reads, and Ubuntu's cloud images
  # ship 50-cloudimg-settings.conf with PasswordAuthentication yes
  ssh_want="$(printf '%s\n' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' "PermitRootLogin $root_login")"
  keys="$(getent passwd "$login" | cut -d: -f6)/.ssh/authorized_keys"
  # the keys really used to log in here, as ssh's own log says. (GitHub's
  # checks, 2027-01-01 — reproduced) read to the end first, then compared: a
  # grep that quit early left this printing "write error: Broken pipe"
  keys_used="$(journalctl -q -u ssh --no-pager -o cat -g "^Accepted publickey for $login from " 2>/dev/null |
    grep -vE '\(serial [0-9]+\) CA ' | grep -oE 'SHA256:[A-Za-z0-9+/]+$' | sort -u || true)"
  if [ "$(cat "$ssh_conf" 2>/dev/null || true)" = "$ssh_want" ]; then
    echo "   passwords already off"
  elif ! grep -qE '^(ssh-|ecdsa-|sk-)' "$keys" 2>/dev/null; then
    echo "   SKIPPED: $login has no key in $keys — passwords left on"
  # (wizard part 3 — reproduced: a key only LISTED turned passwords off, and
  # someone without that key any more was locked out) really used to log in,
  # as ssh's own log says; -u ssh: a line another program wrote never counts.
  # (review, 2026-12-30) and that very key still listed — never one a host's
  # web console puts there for minutes (DigitalOcean's, Google's); a
  # certificate's line ends with its authority's print: never counted
  elif ! grep -qxFf <(grep -vE 'dotty_ssh|expire_at|expireOn|expiry-time=' "$keys" | ssh-keygen -lf - 2>/dev/null | awk '$2 ~ /^SHA256:/ { print $2 }') <<<"$keys_used"; then
    echo "   SKIPPED: no key listed for $login has been used to log in (as far as ssh's log goes back) — passwords left on."
    echo "   Once you have: https://github.com/hoodride/hoodride/blob/main/SELF_HOSTING.md#turning-ssh-passwords-off-later"
  else
    # (Ubuntu 24.04 starts sshd at the first connection: before one, its
    # folder isn't there and sshd -t fails whatever the settings)
    install -d -m 0755 /run/sshd
    # (the same — reproduced: settings sshd refused stayed in place, and ssh
    # may not start with them after a reboot) taken away again unless sshd
    # takes them, before any reload
    ssh_before="$(cat "$ssh_conf" 2>/dev/null || true)"
    printf '%s\n' "$ssh_want" > "$ssh_conf"
    ssh_ok=1
    sshd -t || ssh_ok=""
    # (sshd -T names prohibit-password by its old name)
    ssh_has="$(sshd -T 2>/dev/null || true)"
    grep -qx 'passwordauthentication no' <<<"$ssh_has" || ssh_ok=""
    grep -qxE "permitrootlogin (${root_login}$([ "$root_login" = no ] || echo '|without-password'))" <<<"$ssh_has" || ssh_ok=""
    if [ -z "$ssh_ok" ]; then
      if [ -n "$ssh_before" ]; then printf '%s\n' "$ssh_before" > "$ssh_conf"; else rm -f "$ssh_conf"; fi
      echo "   sshd didn't take the new settings — put back as they were, passwords left as they were. Check /etc/ssh/sshd_config.d, then run this again."
      exit 1
    fi
    systemctl try-reload-or-restart ssh
    if [ "$root_login" = no ]; then echo "   passwords off, root login off"; else echo "   passwords off: root logs in with a key only"; fi
  fi

  echo "== automatic security updates"
  DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y unattended-upgrades >/dev/null
  dpkg-reconfigure -f noninteractive unattended-upgrades

  echo "== clock sync (session stamps and tokens use the clock)"
  timedatectl set-ntp true

  echo "== swap: 1 GB, so a memory spike slows things down instead of killing the app"
  if ! swapon --show | grep -q .; then
    fallocate -l 1G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
    grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  fi
fi
echo "== done"
