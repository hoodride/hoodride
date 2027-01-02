#!/bin/bash
# Hood Ride on a new server, in one line (wizard part 3; SELF_HOSTING.md):
#
#   curl -fsSL https://github.com/hoodride/hoodride/releases/latest/download/install.sh | sudo bash
#
# It checks the server first (anything wrong: all of it said at once, nothing
# changed), then downloads the release this script belongs to and accepts it
# only if it's signed with the project's key (below).
#
# The standard: everything is in main, called on the LAST line — a download
# cut off part way runs nothing (Tailscale's installer). The version is
# stamped in when a release is built: a script and a release that don't
# belong together are never mixed.
if [ -z "${BASH_VERSION:-}" ]; then
  echo "install: this needs bash — end the line with: | sudo bash"
  exit 1
fi

main() {
  set -euo pipefail
  umask 022
  export LC_ALL=C DEBIAN_FRONTEND=noninteractive

  # stamped by the release build; the same key as deploy/release.pub (a test
  # keeps them equal)
  local VERSION="@VERSION@"
  local KEY="RWRvwwEzSE4VxfHkj/ddYnxPq1ljTbCo6JWuAuR22anYwimhAhYq7EdK"
  local FROM=https://github.com/hoodride/hoodride/releases/download
  local LINE="curl -fsSL https://github.com/hoodride/hoodride/releases/latest/download/install.sh | sudo bash"
  local PROTO="=https" AT="" SITE=https:// TTY=/dev/tty
  # (tests only: a throwaway key, releases from a folder, another root)
  if [ -n "${HOODRIDE_TEST:-}" ]; then
    VERSION="${HOODRIDE_VERSION:-$VERSION}"; KEY="${HOODRIDE_KEY:-$KEY}"
    FROM="${HOODRIDE_RELEASES:-$FROM}"; PROTO="=https,file"; AT="${HOODRIDE_AT:-}"
    SITE="file://$AT/site/"; TTY="$AT/typed"
  fi
  # this installer's own folder, root's: what it downloads, and the mark that
  # an install was begun here and may be carried on
  local STATE="$AT/var/lib/hoodride-install"

  local CLOSE_PORTS="" arg
  for arg in "$@"; do
    case "$arg" in
      --close-ports) CLOSE_PORTS=1 ;;
      *) echo "usage: … | sudo bash    or    … | sudo bash -s -- --close-ports"; exit 2 ;;
    esac
  done
  # (2026-12-31, seen) "run it again": run what? By then the line is far
  # up the screen — so the line itself, wherever it's needed (clig.dev:
  # suggest the command to run next)
  local AGAIN=$'\n\n'"   $LINE${CLOSE_PORTS:+ -s -- --close-ports}"
  [ "$(id -u)" = 0 ] || { echo "install: this needs sudo — end the line with: | sudo bash"; exit 1; }
  [[ "$VERSION" =~ ^20[0-9]{2}\.(1[0-2]|[1-9])\.(0|[1-9][0-9]*)$ ]] ||
    { echo "install: this copy of the script has no version — use the one on the releases page: https://github.com/hoodride/hoodride/releases"; exit 1; }

  echo "== Hood Ride $VERSION: checking this server"
  check_server
  echo "   this server is fine"

  exec 3<"$TTY"
  # one at a time (flock: let go however this ends)
  [ ! -L "$STATE" ] || { echo "install: $STATE is a link — refused"; exit 1; }
  mkdir -p "$STATE"
  # (the app's account reads the release in it; nothing secret is kept here)
  chmod 0755 "$STATE"
  exec 9>"$STATE/.lock"
  # (2026-12-31, seen) a connection cut at a question: the server keeps that
  # run, and its lock, for two hours. One left at a question gives way (it's
  # changing nothing); any other is let be
  if ! flock -n 9; then
    local old=""
    read -r old 2>/dev/null < "$STATE/asking" || true
    # (-CONT: one paused with Ctrl-Z only ends once it's woken. In a shell's
    # background it's stopped again as it puts the terminal back — SIGTTOU —
    # so one still holding the lock a few seconds on is ended outright)
    if [[ "$old" =~ ^[0-9]+$ ]] && [ "/proc/$old/fd/9" -ef "$STATE/.lock" ] && kill "$old" 2>/dev/null &&
      { kill -CONT "$old" 2>/dev/null || true; } &&
      { flock -w 5 9 || { [ "/proc/$old/fd/9" -ef "$STATE/.lock" ] && kill -9 "$old" 2>/dev/null && flock -w 10 9; }; }; then
      rm -f "$STATE/asking"
      echo "   (an earlier run was left waiting for an answer: stopped, this one goes on)"
    else
      echo "install: another install is running on this server — let it end"; exit 1
    fi
  fi

  stay_awake

  echo "== downloading it, and checking its signature"
  get_release

  echo "== setting up the server (a few minutes)"
  set_up

  echo "== connecting your web address, through Cloudflare"
  connect

  echo "== starting the app"
  start_app

  open_setup
}

# Whose the app's releases are: the account that ran sudo — or, on a server
# that only has root, one made here that nobody can log in with. Root goes
# on logging in as before: no login is changed, none can be lost. Kept, so a
# run carried on by someone else gives nothing to another account.
owner() {
  local who="${SUDO_USER:-}"
  if [ -s "$STATE/owner" ]; then
    who="$(cat "$STATE/owner")"
  elif [ -z "$who" ] || [ "$who" = root ]; then
    who=hoodride-deploy
  fi
  if ! id -u "$who" >/dev/null 2>&1; then
    [ "$who" = hoodride-deploy ] || { echo "install: the account $who isn't on this server" >&2; return 1; }
    useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "$who" || return 1
  fi
  printf '%s\n' "$who" > "$STATE/owner"
  echo "$who"
}

# The release's own setup.sh, hardened. Safe to run again: carried on from
# wherever it stopped.
set_up() {
  local who
  who="$(owner)" || { echo "install: couldn't make the app's account (above). Once that's fixed, run this again:$AGAIN"; exit 1; }
  # from here on this server is being changed: an install begun here
  touch "$STATE/begun"
  # (the lock never handed to what setup starts: it would stay held)
  SUDO_USER="$who" bash "$STATE/release/deploy/setup.sh" --harden </dev/null 3<&- 9>&- ||
    { echo "install: setting up the server stopped (its own words are above). Once that's fixed, run this again (it carries on):$AGAIN"; exit 1; }
}

# The address asked for, and a limited Cloudflare key: used once, by the
# app's own user (Hoodride.Tunnel), on its input — never on a command line,
# never written down. The answers come from the terminal: this script itself
# is the input. Wrong: said, and asked again.
connect() {
  local address="" key name secret said word address_said account id site rest edits settings one more empty line
  if [ ! -s "$STATE/connected" ]; then
    # the tunnel's name and its secret, made once and kept (root's alone): a
    # run cut off part way finds the same tunnel, never makes a second
    if [ ! -s "$STATE/tunnel" ]; then
      (umask 077 && printf 'hoodride-%s\n%s\n' "$(openssl rand -hex 4)" "$(openssl rand -base64 32)" > "$STATE/tunnel.new")
      mv -f "$STATE/tunnel.new" "$STATE/tunnel"
    fi
    { read -r name && read -r secret; } < "$STATE/tunnel"
    # Cloudflare's own form, opened already filled in (its token template
    # links; every word below as its pages say it, 2026-12-30)
    echo "   Your domain must be on Cloudflare (free). Make a key there: log in to Cloudflare in your"
    echo "   browser, then open this link. It fills in Cloudflare's form for you."
    link_help "   "
    echo
    echo "https://dash.cloudflare.com/profile/api-tokens?permissionGroupKeys=%5B%7B%22key%22%3A%22argotunnel%22%2C%22type%22%3A%22edit%22%7D%2C%7B%22key%22%3A%22dns%22%2C%22type%22%3A%22edit%22%7D%2C%7B%22key%22%3A%22zone%22%2C%22type%22%3A%22read%22%7D%2C%7B%22key%22%3A%22challenge_widgets%22%2C%22type%22%3A%22edit%22%7D%5D&accountId=%2A&zoneId=all&name=Hood%20Ride%20setup"
    echo
    echo "   It should list four permissions: DNS Write, Zone Read, Cloudflare Tunnel Write,"
    echo "   Turnstile Sites Write. Then:"
    echo "   1. Next to \"Zone policy\", press the pencil. Change \"All zones\" to \"Specific zone\","
    echo "      and pick your domain in the box beside it."
    echo "   2. Further down, at \"Token expiration\", press \"7 days\"."
    echo "   3. Press \"Continue to summary\", then \"Create Token\"."
    echo "   4. Copy the key with the small button right beside it: Cloudflare shows it only once."
    echo "   The same steps with pictures:"
    echo "   https://github.com/hoodride/hoodride/blob/main/SELF_HOSTING.md#the-cloudflare-key"
    echo "   It's used once and not kept here: delete it there afterwards."
    echo
    while :; do
      ask_address
      echo "   Don't open it yet: your link comes at the end."
      echo
      echo "   Now the Cloudflare key. To paste it: right-click once (on a Mac: Command and V), then press"
      echo "   Enter. It's kept hidden, like a password: nothing shows as you paste."
      # the key asked for until Cloudflare takes it — alone, hidden each time.
      # (2026-12-31, seen: after a wrong one the address was asked first, and
      # the right key, pasted there, showed on the screen)
      while :; do
        ask "   The Cloudflare key: " key hidden
        # (that example command, its lines ended some other way: the key is
        # still to come. Said, never waited for in silence; two empty ones:
        # there's no more of it)
        more=""; empty=""
        while [[ "$key" == *api.cloudflare.com* && "$key" != *Bearer* && "$more" != .... && "$empty" != .. ]]; do
          ask "   Press Enter once more: " line hidden
          [[ "$line" =~ [^[:space:]] ]] && empty="" || empty+=.
          key+=" $line"; line=""; more+=.
        done
        if [[ ! "$key" =~ [^[:space:]] ]]; then
          shown
          echo "   Nothing came through. Copy the key, right-click once here, then press Enter."
          continue
        fi
        echo "   asking Cloudflare…"
        said="$(printf '%s\n' "$address" "$key" "$name" "$secret" | cloudflare)" || said=""
        key=""
        shown
        case "$said" in
          "key "*) echo "   ${said#key }"
            echo "   Paste the key again. Or press Ctrl-C to stop, and run this later:$AGAIN"
            echo ;;
          *) break ;;
        esac
      done
      read -r word address_said account id site rest <<<"$said" || true
      if [ "$word" = connected ] && [[ "$address_said $account $id" =~ ^[a-z0-9.-]+\ [A-Za-z0-9]+\ [A-Za-z0-9-]+$ ]]; then address="$address_said"; break; fi
      case "$said" in
        "no "*) echo "   ${said#no }" ;;
        *) echo "   The Cloudflare step stopped without an answer (its own words, if any, are above)." ;;
      esac
      echo "   Nothing is lost: try again, or press Ctrl-C and run this later:$AGAIN"
      echo
    done
    # written whole or not at all, before the mark: the tunnel's key (the
    # tunnel's user reads it), its settings, the app's own address
    keep "$AT/etc/cloudflared/$id.json" cloudflared 0640 <<<"{\"AccountTag\":\"$account\",\"TunnelSecret\":\"$secret\",\"TunnelID\":\"$id\"}"
    sed -e "s/TUNNEL_ID/$id/g" -e "s/hood\.example\.com/$address/" "$STATE/release/deploy/cloudflared-config.yml" |
      keep "$AT/etc/cloudflared/config.yml" cloudflared 0640
    # the bot check on sign-in (Turnstile): its two keys — or why not, and on
    # we go: the site works without it
    if ! { [[ "$site" =~ ^[A-Za-z0-9_-]{2,}$ ]] && [[ "$rest" =~ ^[A-Za-z0-9_-]+$ ]]; }; then
      [ "$site" = - ] || rest="Cloudflare's answer couldn't be read."
      echo "   The bot check on sign-in couldn't be set up; the rest goes on. $rest"
      # (emptied: keys a run cut off here left are another address's)
      site="" rest=""
    fi
    edits="s/^PHX_HOST=.*/PHX_HOST=$address/"$'\n'"s/^TURNSTILE_SITE_KEY=.*/TURNSTILE_SITE_KEY=$site/"$'\n'"s/^TURNSTILE_SECRET_KEY=.*/TURNSTILE_SECRET_KEY=$rest/"
    # (from a file, never the command line: others on the server can read
    # that; read whole first, so one cut off never empties the settings)
    settings="$(sed -f <(printf '%s\n' "$edits") "$AT/etc/hoodride/env")"
    for one in "TURNSTILE_SITE_KEY=$site" "TURNSTILE_SECRET_KEY=$rest"; do
      [[ $'\n'"$settings" == *$'\n'"${one%%=*}="* ]] || settings+=$'\n'"$one"
    done
    printf '%s\n' "$settings" | keep "$AT/etc/hoodride/env" root 0600
    printf '%s\n' "$address" > "$STATE/connected"
  fi
  ADDRESS="$(cat "$STATE/connected")"
  echo "   $ADDRESS is connected"
}

# The address people will open, into $address: one a site can have, spelled
# right as they say (once connected, it's kept). After a try that failed,
# Enter keeps the one typed before.
ask_address() {
  local LC_ALL=C typed right before="$address" part="[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?"
  while :; do
    if [ -n "$before" ]; then
      ask "   The web address people will open (Enter keeps $before): " typed
    else
      ask "   The web address people will open (example.com or rides.example.com): " typed
    fi
    if a_key "$typed"; then continue; fi
    # (as Hoodride.Tunnel.address takes it: any capitals, https:// and a / or not)
    typed="${typed//[[:space:]]/ }"; typed="${typed#"${typed%%[! ]*}"}"; typed="${typed%"${typed##*[! ]}"}"
    typed="${typed,,}"; typed="${typed#http://}"; typed="${typed#https://}"; typed="${typed%/}"
    if [ -z "$typed" ] && [ -n "$before" ]; then address="$before"; return 0; fi
    if ! [[ "$typed" =~ ^($part\.)+$part$ && "${typed##*.}" =~ [a-z] && "${#typed}" -le 253 ]]; then
      echo "   That isn't a web address like rides.example.com. Type yours."
      continue
    fi
    while :; do
      ask "   People will open $typed — spelled right? (Enter for yes, n to type it again) " right
      if a_key "$right"; then continue; fi
      case "$right" in
        ""|[yY]|[yY][eE][sS]) address="$typed"; return 0 ;;
        [nN]|[nN][oO]) break ;;
        *) echo "   Press Enter for yes, or type n and press Enter." ;;
      esac
    done
  done
}

# A Cloudflare key typed where the typing shows (its own form: cfut_, cfat_,
# cfk_ — its "Token formats" page): said, and to be replaced. Never repeated
a_key() {
  [[ "$1" =~ cf[a-z]{1,3}_[A-Za-z0-9_-]{20} ]] || return 1
  if [[ "$1" == *cfk_* ]]; then
    echo "   That's your Global API Key: it opens your whole Cloudflare account, and it showed on your screen."
    echo "   Change it: on Cloudflare, My Profile, API Tokens, then \"Change\" beside Global API Key. Here,"
    echo "   make a limited key with the link above, and paste it only when this asks for the Cloudflare key."
    return 0
  fi
  echo "   That's a Cloudflare key, not an answer to this — and it showed on your screen. Get a new one:"
  echo "   on Cloudflare's page, the three dots beside \"Hood Ride setup\", then Roll. The old one stops"
  echo "   working. Copy the new one, and paste it only when this asks for the Cloudflare key."
}

# How a link is opened from a terminal: a plain click does nothing (Microsoft's
# and Apple's own pages, 2026-12-31)
link_help() {
  echo "$1(Copy the link into your browser. Or click it: on Windows, hold Ctrl and click;"
  echo "$1on a Mac, hold Command and double-click.)"
}

# Never silent: a connection quiet for some minutes is dropped on its way
# (2026-12-31, seen: between 3 and 5) — at a question, while the app starts,
# or while a new address is waited for, and its link never seen. A NUL twice
# a minute, which terminals don't show, until this ends (however it ends).
# (without the lock and the terminal's input: they'd stay held)
stay_awake() {
  # (however this ends, the terminal shows what's typed again)
  trap echo_on EXIT
  [ -t 1 ] || return 0
  (while sleep "${HOODRIDE_BEAT:-30}" >/dev/null 2>&1; do kill -0 "$$" 2>/dev/null && printf '\0' || exit 0; done) 3<&- 9>&- 2>/dev/null &
  trap "echo_on; kill $! 2>/dev/null || true" EXIT
}

# After a hidden answer: whatever was pasted beyond it thrown away unseen —
# it would show, answer the next question, or run as a command once this
# ends — then what's typed shows again. (-n: a last line without its Enter
# too; stdin flushed around a password, as getpass does)
shown() {
  [ -t 3 ] || return 0
  while read -rs -t 0.3 -n 4096 <&3; do :; done
  echo_on
}
echo_on() { [ ! -t 3 ] || stty echo <&3 2>/dev/null || true; }

# One question on the terminal, its answer in the variable named; no
# terminal, or it's gone: stop (never a loop asking no one). Hidden: the
# caller calls shown once it's done with the answer. (Without -r: a line
# ending in \ goes on in the next, as in the command Cloudflare's page
# copies — the key is in its second line. No key has a \ in it)
ask() {
  local answer="" gone=""
  printf '%s' "$1"
  # waiting: a run started again may take over (main)
  echo "$$" > "$STATE/asking"
  if [ "${3:-}" = hidden ]; then
    [ ! -t 3 ] || stty -echo <&3 2>/dev/null || true
    # shellcheck disable=SC2162
    read -s answer <&3 || gone=1
    echo
  else
    read -r answer <&3 || gone=1
  fi
  rm -f "$STATE/asking"
  [ -z "$gone" ] || [ -n "$answer" ] ||
    { echo; echo "install: there's nobody to ask — run this from a terminal (it carries on):$AGAIN"; exit 1; }
  printf -v "$2" '%s' "$answer"
}

# Hoodride.Tunnel in the release just checked, as the app's own user, with
# nothing of root's around it (the settings it starts with are stand-ins:
# the app's real secrets aren't handed to it)
cloudflare() {
  local tmp code=0
  tmp="$(mktemp -d)"
  chown hoodride "$tmp"
  # (from /: the folder this was run in, root's or the person's own home, is
  # closed to that user, and Erlang can't start in one it can't read)
  (cd / && runuser -u hoodride -- env -i PATH=/usr/bin:/bin LANG=C.UTF-8 HOME=/nonexistent \
    RELEASE_TMP="$tmp" RELEASE_COOKIE=unused SECRET_KEY_BASE=unused-unused-unused-unused-unused-unused-unused-unused-unused-unused \
    PHX_HOST=unused.invalid DATABASE_PATH=/nonexistent/none.db \
    "$STATE/release/bin/hoodride" eval 'IO.puts(Hoodride.Release.connect_tunnel())' 3<&- 9>&-) | tail -n 1 || code=$?
  rm -rf -- "${tmp:?}"
  return "$code"
}

# its input into FILE, GROUP's to read: beside it first, then renamed
keep() {
  (umask 077 && cat > "$1.new")
  chown "root:$2" "$1.new"
  chmod "$3" "$1.new"
  mv -fT "$1.new" "$1"
}

# The app started by the release's own deploy.sh, as the account that owns
# its releases (as each update does); then the tunnel; then asked from
# outside, the way people will reach it.
start_app() {
  local who try
  who="$(owner)"
  if [ "$(cat "$AT/opt/hoodride/current/RELEASE" 2>/dev/null || true)" = "$VERSION" ] && systemctl is-active --quiet hoodride; then
    echo "   already running"
  else
    # (2026-12-31, the spare-server test) pages of the database's own
    # messages: kept in a file, as npm keeps its log — shown if it fails
    echo "   starting it (this can take a few minutes)"
    (cd / && runuser -u "$who" -- bash "$STATE/release/deploy/deploy.sh" --from "$VERSION" "$STATE/release" </dev/null 3<&- 9>&-) > "$STATE/start.log" 2>&1 ||
      { cat "$STATE/start.log"; echo "install: the app didn't start (its own words are above). Once that's fixed, run this again (it carries on):$AGAIN"; exit 1; }
    rm -f "$STATE/start.log"
  fi
  systemctl enable --quiet cloudflared && systemctl restart cloudflared ||
    { echo "install: the tunnel didn't start: journalctl -u cloudflared -n 50. Then run this again:$AGAIN"; exit 1; }
  echo "   waiting for ${SITE}$ADDRESS (a new address can take a few minutes)"
  for try in $(seq 1 "${HOODRIDE_TRIES:-60}"); do
    if curl -fsS -o /dev/null --max-time 10 "${SITE}$ADDRESS/api/health" 2>/dev/null; then
      echo "   it answers: ${SITE}$ADDRESS"
      return 0
    fi
    sleep "${HOODRIDE_TEST:+0.}5"
  done
  echo "install: the app runs here, but ${SITE}$ADDRESS doesn't answer yet. See: journalctl -u cloudflared -n 50 — then run this again (it carries on):$AGAIN"
  exit 1
}

# The rest is done in the browser: the helper that saves the Google keys put
# in place (deploy/setup_keys.sh — it takes itself, and this installer's
# folder, away once the first admin signs in), then the one-time link. Run
# again: a new link, the older one stops working.
open_setup() {
  local link units="$AT/etc/systemd/system"
  install -m 0755 "$STATE/release/deploy/setup_keys.sh" "$AT/usr/local/sbin/hoodride-setup-keys"
  install -m 0644 "$STATE/release/deploy/hoodride-setup.service" "$units/hoodride-setup.service"
  install -m 0644 "$STATE/release/deploy/hoodride-setup.path" "$units/hoodride-setup.path"
  (umask 022 && : > "$STATE/setup-open")
  systemctl daemon-reload && systemctl enable --quiet --now hoodride-setup.path ||
    { echo "install: the setup page's helper didn't start: systemctl status hoodride-setup.path. Then run this again:$AGAIN"; exit 1; }
  # (UTF-8 for it: Elixir warns about anything else, just above the link)
  link="$(LC_ALL=C.UTF-8 "$AT/usr/local/sbin/hoodride-admin-link" 3<&- 9>&- | tail -n 1)" || link=""
  [[ "$link" =~ ^https://[a-z0-9.-]+/admin/claim\?code=[A-Za-z0-9_-]+$ ]] ||
    { echo "install: couldn't make your setup link. Run this again:$AGAIN"; exit 1; }
  echo
  echo "Your site is running. Finish in your browser. Open this link (it works for an hour, and only"
  echo "in the first browser that opens it; whoever opens it can become the admin, so don't share it):"
  echo
  echo "   $link"
  echo
  link_help ""
  echo
  # (2026-12-31, seen) a network that looked the address up before it existed
  # goes on answering "no such address" for a while (RFC 2308; Cloudflare's
  # zones say 30 minutes): nothing here can end that
  echo "Your browser says it can't find the site? It was looked up on your network before it existed:"
  echo "that usually clears within 30 minutes. A phone on mobile data can often open it sooner. More ways:"
  echo "   https://github.com/hoodride/hoodride/blob/main/SELF_HOSTING.md#cant-find-the-site"
  echo
  echo "Now delete the Cloudflare key, it isn't needed any more: https://dash.cloudflare.com/profile/api-tokens"
  echo "(the three dots beside \"Hood Ride setup\", then Delete)."
  echo
  if ! grep -q '^TURNSTILE_SITE_KEY=.' "$AT/etc/hoodride/env" || ! grep -q '^TURNSTILE_SECRET_KEY=.' "$AT/etc/hoodride/env"; then
    echo "The bot check on sign-in (Cloudflare Turnstile) is off. Your site works without it. To turn it on:"
    echo "   https://github.com/hoodride/hoodride/blob/main/GOOGLE_SETUP.md#turnstile-the-bot-check-on-sign-in"
    echo
  fi
  echo "Three Cloudflare settings to check once, with pictures:"
  echo "   https://github.com/hoodride/hoodride/blob/main/SELF_HOSTING.md#cloudflare-settings"
  echo
  echo "Link too old, or opened in another browser already? Run this again for a new one:$AGAIN"
}

# Everything that would stop an install, ALL said at once, before anything
# changes.
check_server() {
  local problems=() os="" id="" at mem free listening
  at="$AT/etc/os-release"
  # (its lines read, never run)
  if [ -r "$at" ]; then
    id="$(sed -nE 's/^ID="?([^"]*)"?$/\1/p' "$at" | head -n 1)"
    os="$(sed -nE 's/^VERSION_ID="?([^"]*)"?$/\1/p' "$at" | head -n 1)"
  fi
  [ "$id $os" = "ubuntu 24.04" ] ||
    problems+=("It needs Ubuntu 24.04 — this server has ${id:-an unknown system}${os:+ $os}.")
  [ "$(uname -m)" = x86_64 ] ||
    problems+=("It needs an x86-64 (amd64) processor — this one is $(uname -m).")
  [ -d "$AT/run/systemd/system" ] ||
    problems+=("It needs systemd running — a container usually has none.")

  # a "1 GB" server shows less than 1 GB (hoodride.app's own: 984536 kB)
  mem="$(sed -nE 's/^MemTotal: +([0-9]+) kB$/\1/p' "$AT/proc/meminfo" 2>/dev/null || true)"
  if [ -z "$mem" ]; then
    problems+=("Its memory couldn't be read (/proc/meminfo).")
  elif [ "$mem" -lt 870400 ]; then
    problems+=("It needs 1 GB of memory — this server has $((mem / 1024)) MB.")
  fi
  # the app (about 100 MB a version, 3 kept), 1 GB of swap, the logs — asked
  # before the first change only: carrying on, part of it is used already
  free="$(df -Pk "$AT/opt" 2>/dev/null | awk 'NR == 2 { print $4 }' || true)"
  if ! [[ "$free" =~ ^[0-9]+$ ]]; then
    problems+=("Its free disk space couldn't be read (df -Pk /opt).")
  elif [ "$free" -lt 3145728 ] && [ ! -e "$STATE/begun" ]; then
    problems+=("It needs 3 GB of free disk — this server has $((free / 1024)) MB.")
  fi

  # its two questions are asked on the terminal: this script is the input
  { true <"$TTY"; } 2>/dev/null ||
    problems+=("There's no terminal to ask you on. Log in to the server and run it there.")

  # the app's and the tunnel's own accounts are made by setup: never a
  # person's, who may use sudo
  local name
  for name in hoodride cloudflared; do
    if [ "${SUDO_USER:-}" = "$name" ]; then
      problems+=("Your account here is called $name, a name Hood Ride needs for itself. Log in with another one, and run it there.")
    elif [ ! -e "$STATE/begun" ] && [ ! -e "$AT/etc/hoodride" ] && [ ! -e "$AT/opt/hoodride" ] && [ ! -e "$AT/etc/cloudflared" ] && id -u "$name" >/dev/null 2>&1; then
      problems+=("An account here is called $name, a name Hood Ride needs for itself. Use a server of its own.")
    fi
  done

  # already here? Never over an install — only one THIS script began goes on
  if [ ! -e "$STATE/begun" ]; then
    if [ -e "$AT/opt/hoodride" ] || [ -e "$AT/etc/hoodride" ]; then
      problems+=("Hood Ride is already on this server. To update it: sudo hoodride-update")
    fi
    # setup puts its own tunnel service in place: another one's is never replaced
    if [ -e "$AT/etc/systemd/system/cloudflared.service" ] || [ -e "$AT/etc/cloudflared" ]; then
      problems+=("This server already runs a Cloudflare Tunnel, and Hood Ride would replace it. Use a server of its own.")
    fi
  fi

  # setup turns on a firewall that lets in SSH only: a website or a database
  # already answering here would go dark
  if [ -z "$CLOSE_PORTS" ]; then
    if ! listening="$(open_ports)"; then
      problems+=("The programs answering on the network couldn't be listed (ss).")
    elif [ -n "$listening" ]; then
      problems+=("Other programs here answer on the network: $listening. Hood Ride's firewall would close them. Use a server of its own — or, if closing them is fine, end the line with: | sudo bash -s -- --close-ports")
    fi
  fi

  [ "${#problems[@]}" -gt 0 ] || return 0
  if [ -e "$STATE/begun" ]; then
    echo "install: this server isn't ready to carry on. Nothing more was changed."
  else
    echo "install: this server isn't ready. Nothing was changed."
  fi
  printf '  - %s\n' "${problems[@]}"
  exit 1
}

# The ports SSH answers on: by its settings, by its socket (systemd's, on
# Ubuntu 24.04), and those it holds now. setup.sh lets the same ones through
# its firewall (its own copy of these lines; a test keeps them equal)
ssh_ports() {
  {
    sshd -T 2>/dev/null | awk '$1 == "port" { print $2 } $1 == "listenaddress" { sub(/.*:/, "", $2); print $2 }'
    systemctl show -p Listen ssh.socket 2>/dev/null | sed -nE 's/^(Listen=)?.*:([0-9]+) \(Stream\).*$/\2/p'
    ss -Hltnp 2>/dev/null | awk '/\(\("sshd"|,\("sshd"/ && $4 !~ /^(127\.|\[::1\])/ { sub(/.*:/, "", $4); print $4 }'
  } | sort -un | tr '\n' ' ' || true
}

# Ports open to others: "nginx (port 80), openvpn (UDP port 1194)". Not SSH
# (allowed through), not this machine's own (loopback), not rpcbind (on some
# hosts' images; nothing of the owner's), not the server's own network and
# clock programs (UDP: they ask, nobody needs to reach them) — nor, once this
# script has begun, its own tunnel, which only calls out (QUIC, UDP 7844)
open_ports() {
  local ours=""
  [ ! -e "$STATE/begun" ] || ours=1
  { ss -Hltnp 2>/dev/null && ss -Hlunp 2>/dev/null; } | awk -v ours="$ours" -v ssh=" $(ssh_ports) " '
    {
      addr = $4; port = addr; sub(/.*:/, "", port)
      sub(/:[0-9]+$/, "", addr); sub(/%.*$/, "", addr); gsub(/[][]/, "", addr)
      if (addr ~ /^127\./ || addr == "::1" || addr ~ /^::ffff:127\./) next
      udp = $1 == "UNCONN"
      if (!udp && (port == 22 || index(ssh, " " port " "))) next
      if (udp && (port == 68 || port == 546)) next
      name = "a program"
      if (match($0, /\(\("[^"]+"/)) name = substr($0, RSTART + 3, RLENGTH - 4)
      if (name == "rpcbind" || port == 111) next
      if (udp && ours && name == "cloudflared") next
      if (udp && name ~ /^(systemd-|dhclient|dhcpcd|chronyd|ntpd)/) next
      item = name " (" (udp ? "UDP " : "") "port " port ")"
      if (!(item in seen)) { seen[item] = 1; out = out (out == "" ? "" : ", ") item }
    }
    END { printf "%s", out }'
}

# The release, downloaded and unpacked into $STATE/release once its signature
# holds — the same rules as fetch_release.sh (it comes IN the release, so it
# can't check the first one; a test unpacks one release both ways and
# compares them).
get_release() {
  local f="hoodride-$VERSION.tar.gz" file most got said commit try
  local work="$STATE/work" to="$STATE/release"
  if ! command -v minisign >/dev/null; then
    # Ubuntu's own daily updates may hold apt's lock on a new server: waited for
    for try in 1 2 3; do
      apt-get -o DPkg::Lock::Timeout=600 update -qq </dev/null && break
      [ "$try" = 3 ] && { echo "install: couldn't update apt's package lists (apt's message above). Run this again:$AGAIN"; exit 1; }
      sleep "${HOODRIDE_TEST:+0.}30"
    done
    apt-get -o DPkg::Lock::Timeout=600 install -y -qq minisign </dev/null >/dev/null ||
      { echo "install: couldn't install minisign (apt's message above). If apt couldn't find it: sudo add-apt-repository universe — then run this again:$AGAIN"; exit 1; }
  fi

  rm -rf -- "$work" "$to"
  mkdir "$work"
  for file in "$f" "$f.minisig"; do
    case "$file" in *.minisig) most=64K ;; *) most=512M ;; esac
    curl -fsSL --proto "$PROTO" --proto-redir "$PROTO" --connect-timeout 30 \
      --speed-limit 1024 --speed-time 60 --max-time 1800 --retry 3 --retry-max-time 1800 \
      --max-filesize "$most" -o "$work/$file" "$FROM/v$VERSION/$file" </dev/null ||
      { got=$?
        if [ "$got" = 63 ]; then
          echo "install: $file is larger than the $most limit — not installed: report it (SECURITY.md)."
        else
          echo "install: couldn't download $file. Check this server's connection, then run this again:$AGAIN"
        fi
        exit 1; }
  done

  said="$(minisign -V -H -P "$KEY" -m "$work/$f" -x "$work/$f.minisig" 2>&1)" ||
    { echo "install: the download isn't signed with the project's key — not installed."
      echo "  A download damaged on the way looks the same, so run this again:$AGAIN"
      echo
      echo "  If it says the same again: stop there, and report it (SECURITY.md)."
      exit 1; }
  # signed for this version and this file, and a whole commit id
  commit="$(sed -nE "s/^Trusted comment: hoodride ${VERSION//./\\.} ${f//./\\.} ([0-9a-f]{40})$/\\1/p" <<<"$said")"
  [ -n "$commit" ] ||
    { echo "install: the download was signed for something else ($(grep '^Trusted comment:' <<<"$said" || true)) — don't install it: report it (SECURITY.md)."; exit 1; }

  mkdir "$to.part" 2>/dev/null || { rm -rf -- "$to.part"; mkdir "$to.part"; }
  tar xzf "$work/$f" -C "$to.part" --no-same-owner </dev/null ||
    { echo "install: the download didn't unpack. Check the free space (df -h /var), then run this again:$AGAIN"; exit 1; }
  chmod -R u+rwX,go+rX,go-w,ug-s "$to.part"
  [ -x "$to.part/bin/hoodride" ] && [ -d "$to.part/lib/hoodride-$VERSION" ] && [ -f "$to.part/deploy/setup.sh" ] ||
    { echo "install: the download isn't Hood Ride $VERSION — don't install it: report it (SECURITY.md)."; exit 1; }
  # what the updater and deploy.sh read later: its commit and its version
  # (never written through a link the file might carry)
  rm -f "$to.part/COMMIT" "$to.part/RELEASE"
  printf '%s\n' "$commit" > "$to.part/COMMIT"
  printf '%s\n' "$VERSION" > "$to.part/RELEASE"
  chmod 0644 "$to.part/COMMIT" "$to.part/RELEASE"
  mv -T "$to.part" "$to"
  rm -rf -- "$work"
  echo "   Hood Ride $VERSION, signed with the project's key"
}

main "$@"
