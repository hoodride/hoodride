#!/bin/bash
# deploy/install.sh RUN on Linux: every check of the server, and every way
# its download can be wrong. A throwaway key pair, releases served from a
# folder, a root of its own ($AT) and stand-ins for id, uname, ss, df and
# apt-get — nothing of this machine is read or changed. Piped into bash, as
# people run it. Each case prints "case NAME: exit N | begun=yes|no
# release=yes|no | what it said".
# Its parts share nothing: run at once, each in a folder of its own.
# Usage: install_cases.sh PROJECT [PART]
set -u
PROJ="${1:?usage: install_cases.sh PROJECT [PART]}"
PART="${2:-}"
if [ -z "$PART" ]; then
  ALL="$(mktemp -d)"
  for PART in server app left paste shell says refused cut1 cut2; do bash "$0" "$PROJ" "$PART" > "$ALL/$PART" 2>&1 & done
  wait; cat "$ALL"/*; rm -rf "${ALL:?}"; exit 0
fi
R="$(mktemp -d)"
trap 'chmod -R u+rwX "${R:?}" 2>/dev/null; rm -rf "${R:?}"' EXIT
M="$(command -v minisign || echo "$HOME/.local/minisign/usr/bin/minisign")"
[ -x "$M" ] || { echo "case setup: no minisign — sudo apt install minisign"; exit 0; }
SCRIPT="$PROJ/deploy/install.sh"
C=1111111111111111111111111111111111111111
V=2026.12.9
CFKEY=kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk

mkdir -p "$R/bin" "$R/mini"
ln -s "$M" "$R/mini/minisign"
minisign() { "$M" "$@"; }
minisign -G -W -p "$R/key.pub" -s "$R/key.key" >/dev/null
minisign -G -W -p "$R/other.pub" -s "$R/other.key" >/dev/null

# the stand-ins: each says what the case set (and notes that it ran)
stand_in() { printf '#!/bin/bash\necho "%s $*" >> "%s/ran"\n%s\n' "$1" "$R" "$2" > "$R/bin/$1"; chmod +x "$R/bin/$1"; }
# (id -u: root; id -u NAME: whether that account is there)
stand_in id 'if [ -n "${2:-}" ]; then grep -qx "$2" "$HOODRIDE_AT/accounts" && echo 5; else echo "${T_UID:-0}"; fi'
stand_in useradd '[ -z "${T_NO_ACCOUNT:-}" ] || { echo "useradd: failed" >&2; exit 1; }; echo "${@: -1}" >> "$HOODRIDE_AT/accounts"'
stand_in uname 'echo "${T_ARCH:-x86_64}"'
stand_in ss 'case "$1" in *u*) cat "$HOODRIDE_AT/ssu" ;; *) cat "$HOODRIDE_AT/ss" ;; esac'
stand_in df 'printf "Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/sda 25186308 1 %s 1%% /\n" "${T_FREE:-17191300}"'
stand_in apt-get 'case "$*" in *update*) exit "${T_UPDATE:-0}";; *) [ "${T_INSTALL:-0}" = 0 ] || exit 100; ln -sf "'"$M"'" "'"$R"'/bin/minisign";; esac'

stand_in runuser 'while [ "$1" != -- ]; do shift; done; shift; exec "$@"'
stand_in chown ':'
# (what SSH is set to, and its socket: port 22 unless the case says)
stand_in sshd 'printf "port %s\nlistenaddress 0.0.0.0:%s\n" "${T_SSH:-22}" "${T_SSH:-22}"'
stand_in systemctl 'case "$*" in "show -p Listen"*) echo "Listen=[::]:${T_SOCKET:-22} (Stream)";; "is-active"*) [ -n "${T_ACTIVE:-}" ];; restart*) [ -z "${T_TUNNEL_FAILS:-}" ];; *hoodride-setup.path) [ -z "${T_PATH_FAILS:-}" ];; esac'

# release VERSION [KEY] [INSIDE] [COMMENT]
release() {
  local v="$1" key="${2:-$R/key.key}" inside="${3:-$1}" f="hoodride-$1.tar.gz"
  local app="$R/app" dir="$R/served/v$1"
  local comment="${4:-hoodride $v $f $C}"
  chmod -R u+rwX "$app" 2>/dev/null; rm -rf "$app" "$dir"
  mkdir -p "$app/bin" "$app/lib/hoodride-$inside/priv" "$app/deploy" "$dir"
  # its app: Hoodride.Tunnel's stand-in — reads its four lines, answers as the
  # address says; notes its command line and what's around it
  cat > "$app/bin/hoodride" <<SH
#!/bin/bash
read -r address; read -r key; read -r name; read -r secret
echo "app args=[\$*] host=\$PHX_HOST key=\${#key} name=\$name secret=\${#secret} fds=\$([ -e /proc/self/fd/3 ] && echo open || echo closed) in=\$PWD" >> "$R/ran"
case "\$key" in *"Bearer "*) key="\${key##*Bearer }"; key="\${key%%\"*}" ;; esac
# (CFKEY, not written out here: the key is looked for in every file)
[[ "\$key" =~ ^k{40}\$ ]] || { echo "key That doesn't look like a Cloudflare key."; exit 0; }
case "\$address" in
  taken*) echo "no \$address is already in use: it points to A 203.0.113.5." ;;
  crash*) echo "boom" >&2; exit 1 ;;
  oddcheck*) echo "connected \$address acc1 11111111-2222-3333-4444-555555555555 a/b&c x|y" ;;
  odd*) echo 'connected a/b&c x y' ;;
  halfodd*) echo "connected \$address acc1 11111111-2222-3333-4444-555555555555 0x4AAsite x|y" ;;
  halfnone*) echo "connected \$address acc1 11111111-2222-3333-4444-555555555555 0x4AAsite" ;;
  nocheck*) echo "connected \$address acc1 11111111-2222-3333-4444-555555555555 - Cloudflare refused this key (no). It needs the permission: Turnstile Sites Write." ;;
  *) echo "some log line"; echo "connected \$address acc1 11111111-2222-3333-4444-555555555555 0x4AAsite 0x4AA-sec_ret" ;;
esac
SH
  chmod 0700 "$app/bin/hoodride"
  cp "$PROJ/deploy/"{cloudflared-config.yml,setup_keys.sh,hoodride-setup.path,hoodride-setup.service} "$app/deploy/"
  cat > "$app/deploy/deploy.sh" <<'SH'
#!/bin/bash
echo "deploy $1 $2 $([ -f "$3/deploy/setup.sh" ] && echo release-folder) in=$PWD lock=$([ -e /proc/self/fd/9 ] && echo held || echo free)" >> "$T_RAN"
echo "[info] == Running 20260101 Migration.up/0 forward"
sleep "${T_SLOW:-0}"
[ -z "${T_DEPLOY_FAILS:-}" ] || { echo "deploy: broke"; exit 1; }
mkdir -p "$HOODRIDE_AT/opt/hoodride/current"; cp "$3/RELEASE" "$HOODRIDE_AT/opt/hoodride/current/"
SH
  echo private > "$app/lib/hoodride-$inside/priv/file"; chmod 0600 "$app/lib/hoodride-$inside/priv/file"
  echo open > "$app/lib/hoodride-$inside/open"; chmod 0666 "$app/lib/hoodride-$inside/open"
  # its setup: says who for, with what, whether it holds the installer's lock
  # or could read its input — and stops when the case says so
  cat > "$app/deploy/setup.sh" <<'SH'
#!/bin/bash
echo "setup $* for ${SUDO_USER:-nobody} lock=$([ -e /proc/self/fd/9 ] && echo held || echo free) input=$(wc -c)" >> "$T_RAN"
[ -z "${T_SETUP_FAILS:-}" ] || { echo "E: apt broke"; exit 100; }
mkdir -p "$HOODRIDE_AT/etc/hoodride" "$HOODRIDE_AT/etc/cloudflared" "$HOODRIDE_AT/etc/systemd/system" "$HOODRIDE_AT/usr/local/sbin"
printf '#!/bin/bash\n[ -z "${T_LINK_FAILS:-}" ] || { echo "admin link: no"; exit 1; }\necho "One-time admin link:"; echo "https://rides.example.com/admin/claim?code=abc-_1"\n' > "$HOODRIDE_AT/usr/local/sbin/hoodride-admin-link"
chmod +x "$HOODRIDE_AT/usr/local/sbin/hoodride-admin-link"
[ -e "$HOODRIDE_AT/etc/hoodride/env" ] || printf 'PHX_HOST=hood.example.com\nTURNSTILE_SITE_KEY=\nTURNSTILE_SECRET_KEY=\nSECRET_KEY_BASE=abc/+=\n' > "$HOODRIDE_AT/etc/hoodride/env"
SH
  tar czf "$dir/$f" -C "$app" .
  minisign -S -s "$key" -m "$dir/$f" -x "$dir/$f.minisig" -t "$comment" >/dev/null
}

# a new server's root: Ubuntu 24.04, 1 GB, SSH and the resolver listening
server() {
  AT="$R/at-$1"; mkdir -p "$AT/etc" "$AT/opt" "$AT/proc" "$AT/run/systemd/system" "$AT/var/lib"
  printf 'NAME="Ubuntu"\nVERSION_ID="24.04"\nID=ubuntu\nID_LIKE=debian\n' > "$AT/etc/os-release"
  printf 'MemTotal:         984536 kB\nMemFree: 1 kB\n' > "$AT/proc/meminfo"
  echo ann > "$AT/accounts"
  # what's typed on the terminal; the address answering from outside
  printf 'rides.example.com\n\n%s\n' "$CFKEY" > "$AT/typed"
  mkdir -p "$AT/site/rides.example.com/api"; echo ok > "$AT/site/rides.example.com/api/health"
  cat > "$AT/ss" <<'EOF'
LISTEN 0      4096      127.0.0.54:53    0.0.0.0:*    users:(("systemd-resolve",pid=1,fd=17))
LISTEN 0      4096   127.0.0.53%lo:53    0.0.0.0:*    users:(("systemd-resolve",pid=1,fd=15))
LISTEN 0      4096         0.0.0.0:22    0.0.0.0:*    users:(("sshd",pid=9,fd=3),("systemd",pid=1,fd=99))
LISTEN 0      4096            [::]:22       [::]:*    users:(("sshd",pid=9,fd=4),("systemd",pid=1,fd=100))
LISTEN 0      4096           [::1]:631      [::]:*    users:(("cupsd",pid=8,fd=4))
EOF
  cat > "$AT/ssu" <<'EOF'
UNCONN 0      0         127.0.0.54:53    0.0.0.0:*    users:(("systemd-resolve",pid=1,fd=16))
UNCONN 0      0      127.0.0.53%lo:53    0.0.0.0:*    users:(("systemd-resolve",pid=1,fd=14))
UNCONN 0      0    192.0.2.7%eth0:68    0.0.0.0:*    users:(("systemd-network",pid=2,fd=20))
UNCONN 0      0    [fe80::1]%eth0:546       [::]:*    users:(("systemd-network",pid=2,fd=21))
UNCONN 0      0          127.0.0.1:323   0.0.0.0:*    users:(("chronyd",pid=3,fd=5))
EOF
}

# run NAME [ARGS…]: the script piped into bash, on the server AT
run() {
  local name="$1" out code begun=no got=no; shift
  : > "$R/ran"
  out="$(T_RAN="$R/ran" SUDO_USER="${WHO-ann}" HOODRIDE_TEST="${TESTMODE-1}" HOODRIDE_AT="$AT" HOODRIDE_VERSION="${VER-$V}" \
    HOODRIDE_KEY="$(sed -n 2p "$R/key.pub")" HOODRIDE_RELEASES="${SOURCE:-file://$R/served}" \
    PATH="$R/bin:${MINI-$R/mini:}/usr/bin:/bin" bash -s -- "$@" < "${FILE:-$SCRIPT}" 2>&1)"
  code=$?
  [ -e "$AT/var/lib/hoodride-install/begun" ] && begun=yes
  [ -e "$AT/var/lib/hoodride-install/release" ] && got=yes
  echo "case $name: exit $code | begun=$begun release=$got | $(printf '%s' "$out" | tr '\n' '|')"
}

ran() { grep -E "$1" "$R/ran" | tr '\n' ';'; }
wait_for() { local i; for i in $(seq 1 100); do eval "$1" && return 0; sleep 0.1; done; return 1; }
release "$V"

if [ "$PART" = server ]; then
# ---------- the server ----------
server good; run good
echo "case good_left: $(ls -A "$AT/var/lib/hoodride-install" | sort | tr '\n' ' ')$(stat -c %a "$AT/var/lib/hoodride-install")"
# the same release unpacked by fetch_release.sh: the same files, the same modes
HOODRIDE_TEST=1 HOODRIDE_RELEASE_KEY="$R/key.pub" HOODRIDE_RELEASES="file://$R/served" PATH="$R/mini:$PATH" \
  bash "$PROJ/deploy/fetch_release.sh" "$V" "$R/fetched" signed >/dev/null 2>&1
tree() { (cd "$1" && find . -printf '%P %m %y\n' | sort; find . -type f -print0 | sort -z | xargs -0 sha256sum); }
[ -d "$R/fetched" ] && [ "$(tree "$AT/var/lib/hoodride-install/release")" = "$(tree "$R/fetched")" ] &&
  echo "case same_as_fetch: yes" || echo "case same_as_fetch: no"
# run again: carried on
run again
# one that Hood Ride's setup had begun on: still carried on
mkdir -p "$AT/opt/hoodride" "$AT/etc/hoodride" "$AT/etc/cloudflared"; run carried_on
# ---------- setting up the server ----------
said_setup() { grep '^setup ' "$R/ran"; }
account() { echo "$(grep '^useradd' "$R/ran" || echo 'none made') | owner=$(cat "$AT/var/lib/hoodride-install/owner" 2>/dev/null)"; }
server s1; run setup_ann; echo "case setup_ann_ran: $(said_setup) | $(account)"
# a server that only has root: logged in as root, or root's own sudo
server s2; WHO="" run setup_root; echo "case setup_root_ran: $(said_setup) | $(account)"
server s3; WHO=root run setup_root_sudo; echo "case setup_root_sudo_ran: $(said_setup) | $(account)"
# stopped part way, then carried on — by someone else: still the first account
server s4; WHO="" T_SETUP_FAILS=1 run setup_stops
mkdir -p "$AT/opt/hoodride"; run setup_carried_on; echo "case setup_carried_on_ran: $(said_setup) | $(account)"
# the account can't be made: nothing set up, not begun
server s5; WHO="" T_NO_ACCOUNT=1 run no_account; echo "case no_account_ran: $(said_setup || echo nothing)"
# the release refused: no setup at all
server s6; VER=2026.12.99 run refused_first; echo "case refused_first_ran: $(said_setup || echo nothing)"
server good2; run good2 >/dev/null

fi
if [ "$PART" = app ]; then
# ---------- the address, and the app ----------
ID=11111111-2222-3333-4444-555555555555
server c1; run conn
echo "case conn_app: $(ran '^app' | sed -E 's/hoodride-[0-9a-f]{8} /hoodride-HEX /')"
echo "case conn_as: $(ran '^runuser' | sed -E 's/ (env|bash) .*//')$(grep -c "^runuser -u hoodride " "$R/ran") $(grep -c "^runuser -u ann -- bash .*/deploy.sh --from $V " "$R/ran")"
secret="$(sed -n 2p "$AT/var/lib/hoodride-install/tunnel")"
[ "$(cat "$AT/etc/cloudflared/$ID.json")" = "{\"AccountTag\":\"acc1\",\"TunnelSecret\":\"$secret\",\"TunnelID\":\"$ID\"}" ] && echo "case conn_json: right" || echo "case conn_json: wrong"
echo "case conn_config: $(grep -vE '^ *#|^$' "$AT/etc/cloudflared/config.yml" | tr '\n' '|')"
echo "case conn_env: $(tr '\n' '|' < "$AT/etc/hoodride/env")"
echo "case conn_modes: $(cd "$AT" && stat -c %a "etc/cloudflared/$ID.json" etc/cloudflared/config.yml etc/hoodride/env var/lib/hoodride-install/tunnel | tr '\n' ' ')$(ran '^chown root' | sed "s|$AT||g; s|$ID|ID|g")"
echo "case conn_deploy: $(ran '^deploy')$(ran '^systemctl')"
# the key: on no command line, in no file but the one it was typed in
echo "case conn_key_seen: ran=$(grep -c "$CFKEY" "$R/ran") files=$(grep -rl "$CFKEY" "$AT" | sed "s|$AT/||" | tr '\n' ' ')tmp=$(find "$AT" -name '*.new' | wc -l)"
# run again once running: nothing asked, nothing started twice
: > "$AT/typed"; T_ACTIVE=1 run conn_again; echo "case conn_again_ran: app=$(grep -c '^app' "$R/ran") deploy=$(grep -c '^deploy' "$R/ran")"
# in use, a crash, an odd answer: said, asked again
server c2; printf 'taken.example.com\n\n%s\ncrash.example.com\n\n%s\nodd.example.com\n\n%s\nrides.example.com\n\n%s\n' $CFKEY $CFKEY $CFKEY $CFKEY > "$AT/typed"
run conn_asked_again; echo "case conn_same_tunnel: $(grep '^app' "$R/ran" | sed 's/.*name=//; s/ .*//' | sort -u | wc -l)"
# a slip in the address: typed again before anything is asked of Cloudflare
server c11; printf 'ridez.example.com\nn\nrides.example.com\n\n%s\n' $CFKEY > "$AT/typed"; run conn_slip
echo "case conn_slip_ran: $(grep -c '^app' "$R/ran") $(grep '^PHX_HOST' "$AT/etc/hoodride/env")"
# the bot check couldn't be made, or its keys read oddly: said, and on it goes
for one in nocheck oddcheck halfodd halfnone; do
  server "$one"; printf '%s.example.com\n\n%s\n' "$one" $CFKEY > "$AT/typed"; mv "$AT/site/rides.example.com" "$AT/site/$one.example.com"
  run "$one"; echo "case ${one}_env: $(tr '\n' '|' < "$AT/etc/hoodride/env")"
done
# settings from a run cut off at this step, for another address: that check's
# keys never kept beside this address (sign-in would be refused)
old_env() { mkdir -p "$AT/etc/hoodride" "$AT/var/lib/hoodride-install"; : > "$AT/var/lib/hoodride-install/begun"; printf "$1" > "$AT/etc/hoodride/env"; }
server nocheck_old; printf 'nocheck.example.com\n\n%s\n' $CFKEY > "$AT/typed"; mv "$AT/site/rides.example.com" "$AT/site/nocheck.example.com"
old_env 'PHX_HOST=a.example.com\nTURNSTILE_SITE_KEY=old1\nTURNSTILE_SECRET_KEY=old2\nSECRET_KEY_BASE=abc\n'
run nocheck_old; echo "case nocheck_old_env: $(tr '\n' '|' < "$AT/etc/hoodride/env")"
# the two lines missing: added
server nolines; old_env 'PHX_HOST=a.example.com\nSECRET_KEY_BASE=abc\n'
run nolines; echo "case nolines_env: $(tr '\n' '|' < "$AT/etc/hoodride/env")"
# cut off while the settings are written: the old ones whole, not an empty file
server env_cut; old_env 'PHX_HOST=a.example.com\nSECRET_KEY_BASE=abc\n'
cat > "$R/bin/sed" <<'SH'
#!/bin/bash
[ "$1" != -f ] || kill -9 $$
exec /usr/bin/sed "$@"
SH
chmod +x "$R/bin/sed"; run env_cut; rm "$R/bin/sed"
echo "case env_cut_env: $(tr '\n' '|' < "$AT/etc/hoodride/env")$([ -e "$AT/var/lib/hoodride-install/connected" ] && echo connected)"
# no more answers: stops, and carries on later with the same tunnel
server c3; printf 'taken.example.com\n\n%s\n' $CFKEY > "$AT/typed"; run conn_no_answer
one="$(cat "$AT/var/lib/hoodride-install/tunnel")"; printf 'rides.example.com\n\n%s\n' $CFKEY > "$AT/typed"; run conn_later
[ "$one" = "$(cat "$AT/var/lib/hoodride-install/tunnel")" ] && echo "case conn_kept: yes" || echo "case conn_kept: no"
server c4; rm "$AT/typed"; run no_terminal
server c5; T_DEPLOY_FAILS=1 run app_fails; : > "$AT/typed"; run app_later
server c6; T_TUNNEL_FAILS=1 run tunnel_fails
server c7; rm -r "$AT/site"; HOODRIDE_TRIES=2 run no_answer_outside

# the setup page opened: the helper and its units in place, the mark there
server c8; run setup_page
echo "case setup_page_files: $(cd "$AT" && stat -c '%a %n' usr/local/sbin/hoodride-setup-keys etc/systemd/system/hoodride-setup.* var/lib/hoodride-install/setup-open | tr '\n' ' ')$(cmp "$AT/usr/local/sbin/hoodride-setup-keys" "$PROJ/deploy/setup_keys.sh" && echo same) $(ran '^systemctl (daemon|enable.*setup)')"
server c9; T_LINK_FAILS=1 run link_fails
server c10; T_PATH_FAILS=1 run path_fails

# another run holding the lock
(exec 8>"$AT/var/lib/hoodride-install/.lock"; flock 8; run second_at_once)

fi
if [ "$PART" = left ]; then
# (2026-12-31, the spare-server test) the connection cut while it waited for
# an answer: the server kept that run, holding the lock, for two hours — "run
# the same line again" was refused. A run left at a question gives way.
# (typed: a pipe held open, nobody answering)
server left; rm "$AT/typed"; mkfifo "$AT/typed"; exec 7<>"$AT/typed"
STATE="$AT/var/lib/hoodride-install"
run left_waiting > "$R/left" 7>&- & left=$!
wait_for '[ -s "$STATE/asking" ]' && echo "case left_asking: yes" || echo "case left_asking: no"
rm "$AT/typed"; printf 'rides.example.com\n\n%s\n' "$CFKEY" > "$AT/typed"
run took_over
exec 7>&-; wait "$left"; cat "$R/left"
echo "case took_over_left: $([ -e "$STATE/asking" ] && echo asking || echo nothing)"
# (review, 2026-12-31) the same, paused with Ctrl-Z: a stopped process keeps
# its end waiting until it's woken — every later run was refused, for good
server paused; rm "$AT/typed"; mkfifo "$AT/typed"; exec 7<>"$AT/typed"
STATE="$AT/var/lib/hoodride-install"
run paused_waiting > "$R/left" 7>&- & left=$!
wait_for '[ -s "$STATE/asking" ]'; old="$(cat "$STATE/asking")"; kill -STOP "$old"
rm "$AT/typed"; printf 'rides.example.com\n\n%s\n' "$CFKEY" > "$AT/typed"
run paused_took_over
kill -CONT "$old" 2>/dev/null; kill "$old" 2>/dev/null; exec 7>&-; wait "$left"; cat "$R/left"
# the mark names a process that isn't the one holding the lock (its number
# used again by another program): never stopped, and the lock still refuses
server reused; mkdir -p "$AT/var/lib/hoodride-install"; sleep 60 & other=$!
echo "$other" > "$AT/var/lib/hoodride-install/asking"
(exec 8>"$AT/var/lib/hoodride-install/.lock"; flock 8; run number_reused)
kill "$other" 2>/dev/null && echo "case number_reused_other: still running" || echo "case number_reused_other: stopped"
# on a real terminal (script's), quiet for a while: something invisible is
# sent, so the connection isn't dropped for being idle; the answers count
server beat; rm "$AT/typed"; ln -s /dev/tty "$AT/typed"
export T_RAN="$R/ran" SUDO_USER=ann HOODRIDE_TEST=1 HOODRIDE_AT="$AT" HOODRIDE_VERSION="$V" HOODRIDE_RELEASES="file://$R/served"
HOODRIDE_KEY="$(sed -n 2p "$R/key.pub")"; export HOODRIDE_KEY
# (0.3 s, with this run's own number: its sleeps told from any other's)
export HOODRIDE_BEAT="0.3$$" T_SLOW=2
(wait_for 'grep -qa "web address people will open" "$R/tty"'; sleep 2; echo rides.example.com; sleep 0.5; echo; sleep 0.5; echo "$CFKEY"; sleep 3) |
  PATH="$R/bin:$R/mini:/usr/bin:/bin" timeout 60 script -qec "bash -s < '$SCRIPT'" /dev/null > "$R/tty" 2>&1
beats="$(tr -dc '\000' < "$R/tty" | wc -c)"
echo "case beat: $([ "$beats" -ge 3 ] && echo sent || echo "quiet ($beats)") $(grep -qa 'Your site is running' "$R/tty" && echo finished) $(grep -qa "$CFKEY" "$R/tty" && echo KEY-SHOWN || echo key-hidden)"
sleep 1; echo "case beat_left: $(pgrep -fc "^sleep $HOODRIDE_BEAT$")"
# (review, 2026-12-31) after the last question too: the app starting says
# nothing for minutes, and a connection dropped then never shows the link
beats="$(sed -n '/starting it/,$p' "$R/tty" | tr -dc '\000' | wc -c)"
echo "case beat_start: $([ "$beats" -ge 3 ] && echo sent || echo "quiet ($beats)")"
# a run left on a real terminal, its next beat a minute off: that wait
# doesn't keep the lock once the run is stopped
# (the terminal outlives the run, as under sudo: closing, it would end the
# wait by itself)
export HOODRIDE_BEAT=60 T_SLOW=0
server beat_lock; rm "$AT/typed"; ln -s /dev/tty "$AT/typed"; export HOODRIDE_AT="$AT"
STATE="$AT/var/lib/hoodride-install"; mkfifo "$R/hold"; exec 7<>"$R/hold"
PATH="$R/bin:$R/mini:/usr/bin:/bin" timeout 60 script -qec "bash -s < '$SCRIPT'; sleep 20" /dev/null < "$R/hold" > "$R/tty" 2>&1 7>&- & left=$!
wait_for '[ -s "$STATE/asking" ]' || echo "case beat_lock_asking: no"
rm "$AT/typed"; printf 'rides.example.com\n\n%s\n' "$CFKEY" > "$AT/typed"
run beat_lock
exec 7>&-; kill "$left" 2>/dev/null; wait "$left"
unset HOODRIDE_BEAT T_SLOW
unset T_RAN SUDO_USER HOODRIDE_TEST HOODRIDE_AT HOODRIDE_VERSION HOODRIDE_RELEASES HOODRIDE_KEY

fi
# typing at a terminal: once it has asked
asked() { local i; for i in $(seq 1 150); do [ "$(grep -ca "$1" "$R/tty")" -ge "${2:-1}" ] && break; sleep 0.1; done; sleep 0.4; }
address() { asked 'The web address people will open'; printf 'rides.example.com\n'; sleep 0.4; printf '\n'; }
if [ "$PART" = paste ]; then
# (2026-12-31, seen: the owner's own install) Cloudflare's page has two copy
# buttons: the lower one copies an example command, two lines, the key in the
# second. Only the first was read: the key spilled onto the screen, and the
# next question was the address — where the right key, pasted again, showed.
# On a real terminal, typed as a paste is
# paste NAME: this case's typing comes on its input
paste() {
  server "$1"; rm "$AT/typed"; ln -s /dev/tty "$AT/typed"; : > "$R/ran"; : > "$R/tty"
  T_RAN="$R/ran" SUDO_USER=ann HOODRIDE_TEST=1 HOODRIDE_AT="$AT" HOODRIDE_VERSION="$V" HOODRIDE_RELEASES="file://$R/served" \
    HOODRIDE_KEY="$(sed -n 2p "$R/key.pub")" PATH="$R/bin:$R/mini:/usr/bin:/bin" \
    timeout 40 script -qec "trap : INT; bash -s < '$SCRIPT'; echo; stty -a | grep -ow -- '-*echo'" /dev/null > "$R/tty" 2>&1
  echo "case $1: $(grep -qa "$CFKEY" "$R/tty" && echo KEY-SHOWN || echo key-hidden) $(grep -qa 'Your site is running' "$R/tty" && echo finished) addresses=$(grep -ca 'The web address people will open' "$R/tty") keys=$(grep -ca 'The Cloudflare key:' "$R/tty") $(tail -n 1 "$R/tty" | tr -d '\r')"
  tr -d '\000\r' < "$R/tty" | tr '\n' '|' | sed "s/^/case $1_said: /"; echo
}
example() { printf 'curl -X GET "https://api.cloudflare.com/client/v4/user/tokens/verify" \\\n  -H "Authorization: Bearer %s"' "$CFKEY"; }
: > "$R/tty"; (address; asked 'The Cloudflare key:'; example; sleep 0.5; printf '\n'; sleep 4) | paste paste_example
# junk of several lines, the key among them, then the key alone: only the key
# asked for again, nothing pasted ever shown
: > "$R/tty"; (address; asked 'The Cloudflare key:'; printf 'first line\nsecond %s\nthird %s' "$CFKEY" "$CFKEY"; sleep 0.2; asked 'The Cloudflare key:' 2; printf '%s\n' "$CFKEY"; sleep 4) | paste paste_junk
# --- on a real terminal
: > "$R/tty"; (address; asked 'The Cloudflare key:'; example | sed 's/$/\r/'; sleep 0.5; printf '\n'; sleep 4) | paste paste_windows
# the address in that example alone, no key in it: said what to press (it
# waited in silence, four lines long, as if frozen), then the key asked again
: > "$R/tty"; (address; asked 'The Cloudflare key:'; printf 'https://api.cloudflare.com/client/v4/user/tokens/verify\n'; asked 'Press Enter once more'; printf '\n'; sleep 0.4; printf '\n'; asked 'The Cloudflare key:' 2; printf '%s\n' "$CFKEY"; sleep 4) | paste paste_url
# Ctrl-C, and Ctrl-D, at the hidden question: what's typed shows again after
: > "$R/tty"; (address; asked 'The Cloudflare key:'; printf '\003'; sleep 2) | paste ctrl_c
: > "$R/tty"; (address; asked 'The Cloudflare key:'; printf '\004'; sleep 2) | paste ctrl_d
fi
if [ "$PART" = shell ]; then
# the same installer run as a person does, from a shell that goes on reading
# the terminal once it ends (script's own command above reads nothing more)
# at_shell NAME: its typing comes on its input
at_shell() {
  server "$1"; rm "$AT/typed"; ln -s /dev/tty "$AT/typed"; : > "$R/ran"; : > "$R/tty"
  T_RAN="$R/ran" SUDO_USER=ann HOODRIDE_TEST=1 HOODRIDE_AT="$AT" HOODRIDE_VERSION="$V" HOODRIDE_RELEASES="file://$R/served" \
    HOODRIDE_KEY="$(sed -n 2p "$R/key.pub")" PATH="$R/bin:$R/mini:/usr/bin:/bin" HOME="$R" PS1='ready> ' \
    timeout 50 script -qec "bash --norc --noprofile -i" /dev/null > "$R/tty" 2>&1
  echo "case $1: $(grep -qa "$CFKEY" "$R/tty" && echo KEY-SHOWN || echo key-hidden) $(grep -qa 'Your site is running' "$R/tty" && echo finished) ran=$([ -e "$R/pwned3" ] && echo yes || echo no) $(grep -qa 'this one goes on' "$R/tty" && echo took-over)"
  tr -d '\000\r' < "$R/tty" | tr '\n' '|' | sed "s/^/case $1_said: /"; echo
}
install_line() { printf "bash -s < '%s'\n" "$SCRIPT"; }
# more pasted than the key: never left for the shell to run once this ends
: > "$R/tty"; (asked 'ready>'; install_line; address; asked 'The Cloudflare key:'; printf '%s\ntouch %s/pwned3\ntouch %s/pwned3' "$CFKEY" "$R" "$R"; asked 'Your site is running'; sleep 2; printf '\n'; sleep 0.5; printf 'exit\n') | at_shell paste_more
# paused with Ctrl-Z at the hidden question, and run again
: > "$R/tty"; (asked 'ready>'; install_line; address; asked 'The Cloudflare key:'; printf '\032'; asked 'Stopped'; install_line; asked 'The web address people will open' 2; printf 'rides.example.com\n'; sleep 0.4; printf '\n'; asked 'The Cloudflare key:' 2; printf '%s\n' "$CFKEY"; asked 'Your site is running'; printf 'exit\nexit\n') | at_shell paused_shell
fi
if [ "$PART" = says ]; then
# the key in the address's place: refused there, said, never repeated back
server key_as_address; printf 'cfut_%s\nrides.example.com\n\n%s\n' "$CFKEY" "$CFKEY" > "$AT/typed"; run key_as_address
# a key it won't take: the key again, not the address
server key_again; printf 'rides.example.com\n\nnot a key\n%s\n' "$CFKEY" > "$AT/typed"; run key_again

# every other way people answer (typed, from a file)
# says NAME LINES…: this case's answers, in order
says() { local n="$1"; shift; server "$n"; printf '%s\n' "$@" > "$AT/typed"; run "$n"; echo "case ${n}_host: $(grep '^PHX_HOST' "$AT/etc/hoodride/env") asked=$(grep -c '^app' "$R/ran")"; }
OK=(rides.example.com "" "$CFKEY")
# --- the address
says a_empty "" "   " "${OK[@]}"
says a_as_copied "  HTTPS://Rides.Example.com/  " "" "$CFKEY"
says a_wrong rides 192.0.2.1 rides.example.com/app "rides example.com" me@example.com rides.example.com:8080 \
  -a.example.com a..com .example.com example.com. "bücher.example" $'rides\e[D.example.com' '*' '$(touch '"$R"'/pwned2).com' '`id`.com' 'a\' "${OK[@]}"
echo "case a_wrong_ran: $([ -e "$R/pwned2" ] && echo yes || echo no)"
says a_too_long "$(printf 'a%.0s' $(seq 1 64)).example.com" "$(printf 'aaaaaaaaa.%.0s' $(seq 1 26))com" "${OK[@]}"
# --- "spelled right?": yes, no, and neither
says s_yes rides.example.com YES "$CFKEY"
says s_no ridez.example.com No rides.example.com y "$CFKEY"
says s_other rides.example.com rides.example.com maybe "" "$CFKEY"
says s_key rides.example.com "cfut_$CFKEY" "" "$CFKEY"
# the whole account's key, where the typing shows: its own way to change it
says a_global "cfk_$CFKEY" "${OK[@]}"
says s_global rides.example.com "cfk_$CFKEY" "" "$CFKEY"
# --- the key
says k_empty rides.example.com "" "" "   " "$CFKEY"
says k_three_wrong rides.example.com "" one "two words" 'back\slash' "$CFKEY"
# --- after a try that failed for the address's sake: Enter keeps it
says e_kept crash.example.com "" "$CFKEY" "" "$CFKEY" rides.example.com "" "$CFKEY"
# the terminal gone, at each question
says g_address ""
says g_spelled rides.example.com
says g_key rides.example.com ""
says g_key_again rides.example.com "" wrong
fi
if [ "$PART" = refused ]; then
server not_root; T_UID=1000 run not_root
server debian; printf 'ID=debian\nVERSION_ID="12"\n' > "$AT/etc/os-release"; run debian
server newer; printf 'ID=ubuntu\nVERSION_ID="26.04"\n' > "$AT/etc/os-release"; run newer_ubuntu
server no_os; rm "$AT/etc/os-release"; run no_os_release
# its lines read, never run
server os_code; printf 'ID=ubuntu\nVERSION_ID="24.04"\ntouch %s/pwned\n' "$R" > "$AT/etc/os-release"; run os_code
echo "case os_code_ran: $([ -e "$R/pwned" ] && echo yes || echo no)"
server arm; T_ARCH=aarch64 run arm
server container; rmdir "$AT/run/systemd/system"; run container
server small; echo 'MemTotal: 480000 kB' > "$AT/proc/meminfo"; run small_memory
server full; T_FREE=2000000 run little_disk
# (review, 2026-12-30) begun, its own swap file on the disk now: it carries on
server swapped; T_DEPLOY_FAILS=1 T_FREE=4000000 run fails_part_way; : > "$AT/typed"; T_FREE=2900000 run less_disk_later
# its own tunnel running by then (QUIC: a UDP socket): it carries on; on a
# server it never began on, that program is someone else's
QUIC='UNCONN 0      0                  *:43121       *:*    users:(("cloudflared",pid=7,fd=8))'
server tunnelled; T_DEPLOY_FAILS=1 run fails_before_tunnel; : > "$AT/typed"; echo "$QUIC" >> "$AT/ssu"; run own_tunnel_later
server strange_quic; echo "$QUIC" >> "$AT/ssu"; run strange_tunnel
server installed; mkdir -p "$AT/opt/hoodride"; run installed
server settings; mkdir -p "$AT/etc/hoodride"; run settings_left
server tunnel; mkdir -p "$AT/etc/systemd/system"; touch "$AT/etc/systemd/system/cloudflared.service"; run other_tunnel
server tunnel2; mkdir -p "$AT/etc/cloudflared"; run other_tunnel_folder
server web
cat >> "$AT/ss" <<'EOF'
LISTEN 0 511 0.0.0.0:80 0.0.0.0:* users:(("nginx",pid=7,fd=6),("nginx",pid=6,fd=6))
LISTEN 0 511 [::]:80 [::]:* users:(("nginx",pid=7,fd=7))
LISTEN 0 80 *:3306 *:* users:(("mysqld",pid=5,fd=7))
LISTEN 0 80 0.0.0.0:2222 0.0.0.0:* users:(("sshd",pid=5,fd=7))
LISTEN 0 80 0.0.0.0:111 0.0.0.0:* users:(("rpcbind",pid=5,fd=7),("systemd",pid=1,fd=7))
EOF
run other_programs
run ports_ok --close-ports
# SSH on a port of its own, the system holding it (Ubuntu's ssh.socket): not
# "another program" — by its settings, or by the socket's own
server ssh1; sed -i 's/:22 /:2222 /; s/"sshd",pid=9,fd=[34]),(//' "$AT/ss"; T_SSH=2222 run ssh_moved
T_SOCKET=2222 run ssh_socket_moved
# an account the app itself would be: refused
# a VPN: UDP only, the kernel's own socket (no program's name)
server vpn; echo 'UNCONN 0      0            0.0.0.0:51820 0.0.0.0:*' >> "$AT/ssu"; run vpn
server noudp; rm "$AT/ssu"; run udp_unread
# a person's account of that name, whoever runs it
server name_taken; echo hoodride >> "$AT/accounts"; WHO="" run name_taken
server app_name; echo hoodride >> "$AT/accounts"; WHO=hoodride run account_hoodride
server tunnel_name; echo cloudflared >> "$AT/accounts"; WHO=cloudflared run account_cloudflared
server all; printf 'ID=debian\nVERSION_ID="12"\n' > "$AT/etc/os-release"; T_ARCH=aarch64 T_FREE=1000 run all_at_once
# a check that itself fails: said, never a silent stop (or a silent pass)
server noss; rm "$AT/ss"; run ports_unread
server nodf; mv "$R/bin/df" "$R/df.kept"; stand_in df 'exit 1'; run disk_unread; mv "$R/df.kept" "$R/bin/df"
server nomem; rm "$AT/proc/meminfo"; run memory_unread
server flag; run wrong_flag --nope
server unstamped; VER="" run unstamped
server linked; ln -s "$R" "$AT/var/lib/hoodride-install"; run linked_state

# ---------- the download ----------
server t; release 2026.12.10; echo x >> "$R/served/v2026.12.10/hoodride-2026.12.10.tar.gz"; VER=2026.12.10 run tampered
server o; release 2026.12.11 "$R/other.key"; VER=2026.12.11 run other_key
server r; mkdir -p "$R/served/v2026.12.12"
for x in "" .minisig; do cp "$R/served/v$V/hoodride-$V.tar.gz$x" "$R/served/v2026.12.12/hoodride-2026.12.12.tar.gz$x"; done
VER=2026.12.12 run renamed
server i; release 2026.12.13 "$R/key.key" 2026.12.1; VER=2026.12.13 run other_inside
server m; VER=2026.12.14 run missing
server b; release 2026.12.15; head -c 70000 /dev/zero > "$R/served/v2026.12.15/hoodride-2026.12.15.tar.gz.minisig"; VER=2026.12.15 run too_big
server h; SOURCE=http://127.0.0.1:1 run plain_http
server c; release 2026.12.16 "$R/key.key" 2026.12.16 "hoodride 2026.12.16 hoodride-2026.12.16.tar.gz short"; VER=2026.12.16 run no_commit
# not in test mode: nothing set changes what's trusted (unstamped: stops)
server n; TESTMODE="" run not_test_mode

# ---------- minisign, from apt ----------
# (this machine's own hidden: only the folders without it)
if [ ! -x /usr/bin/minisign ]; then
  server a1; rm -f "$R/bin/minisign"; MINI="" run apt_installs; echo "case apt_asked: $(grep -c '^apt-get' "$R/ran")"
  server a2; rm -f "$R/bin/minisign"; MINI="" T_UPDATE=100 run apt_no_lists
  server a3; rm -f "$R/bin/minisign"; MINI="" T_INSTALL=1 run apt_no_minisign
  rm -f "$R/bin/minisign"
fi

fi
case "$PART" in cut*)
# ---------- cut off, or run by sh ----------
# cut after every line but the last, and in the middle of the last: nothing ran
server cut; bad=0; n="$(wc -l < "$SCRIPT")"; : > "$R/ran_cut"
# (every other line in each of its two parts)
for i in $(seq "${PART#cut}" 2 $((n - 1))); do
  head -n "$i" "$SCRIPT" > "$R/cut.sh"
  FILE="$R/cut.sh" run cut >/dev/null; [ ! -s "$R/ran" ] || bad=$((bad + 1))
done
echo "case cut_off_${PART#cut}: lines=$((n - 1)) ran_something=$bad left=$(ls -A "$AT/var/lib" | wc -l)"
out="$(HOODRIDE_TEST=1 HOODRIDE_AT="$AT" PATH="$R/bin:/usr/bin:/bin" dash < "$SCRIPT" 2>&1)"; code=$?
echo "case by_sh: exit $code | $out"
;; esac
