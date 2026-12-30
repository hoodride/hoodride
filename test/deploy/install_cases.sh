#!/bin/bash
# deploy/install.sh RUN on Linux: every check of the server, and every way
# its download can be wrong. A throwaway key pair, releases served from a
# folder, a root of its own ($AT) and stand-ins for id, uname, ss, df and
# apt-get — nothing of this machine is read or changed. Piped into bash, as
# people run it. Each case prints "case NAME: exit N | begun=yes|no
# release=yes|no | what it said".
# Usage: install_cases.sh PROJECT
set -u
PROJ="${1:?usage: install_cases.sh PROJECT}"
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
case "\$address" in
  taken*) echo "no \$address is already in use: it points to A 203.0.113.5." ;;
  crash*) echo "boom" >&2; exit 1 ;;
  odd*) echo 'connected a/b&c x y' ;;
  *) echo "some log line"; echo "connected \$address acc1 11111111-2222-3333-4444-555555555555" ;;
esac
SH
  chmod 0700 "$app/bin/hoodride"
  cp "$PROJ/deploy/"{cloudflared-config.yml,setup_keys.sh,hoodride-setup.path,hoodride-setup.service} "$app/deploy/"
  cat > "$app/deploy/deploy.sh" <<'SH'
#!/bin/bash
echo "deploy $1 $2 $([ -f "$3/deploy/setup.sh" ] && echo release-folder) in=$PWD lock=$([ -e /proc/self/fd/9 ] && echo held || echo free)" >> "$T_RAN"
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
[ -e "$HOODRIDE_AT/etc/hoodride/env" ] || printf 'PHX_HOST=hood.example.com\nSECRET_KEY_BASE=abc/+=\n' > "$HOODRIDE_AT/etc/hoodride/env"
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

release "$V"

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

# ---------- the address, and the app ----------
ID=11111111-2222-3333-4444-555555555555
ran() { grep -E "$1" "$R/ran" | tr '\n' ';'; }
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

# ---------- cut off, or run by sh ----------
# cut after every line but the last, and in the middle of the last: nothing ran
server cut; bad=0; n="$(wc -l < "$SCRIPT")"; : > "$R/ran_cut"
for i in $(seq 1 $((n - 1))); do
  head -n "$i" "$SCRIPT" > "$R/cut.sh"
  FILE="$R/cut.sh" run cut >/dev/null; [ ! -s "$R/ran" ] || bad=$((bad + 1))
done
echo "case cut_off: lines=$((n - 1)) ran_something=$bad left=$(ls -A "$AT/var/lib" | wc -l)"
out="$(HOODRIDE_TEST=1 HOODRIDE_AT="$AT" PATH="$R/bin:/usr/bin:/bin" dash < "$SCRIPT" 2>&1)"; code=$?
echo "case by_sh: exit $code | $out"
