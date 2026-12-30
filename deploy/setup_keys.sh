#!/bin/bash
# The Google keys typed in the browser while a new server is being set up
# (wizard part 3): the app may only ASK — it writes one small file in its
# own folder (/var/lib/hoodride/setup-request); systemd sees it
# (hoodride-setup.path) and runs this as root, which checks it, saves those
# TWO settings in /etc/hoodride/env, nothing else, and restarts the app.
#
# Only on a server being installed: install.sh puts it there
# (/usr/local/sbin/hoodride-setup-keys) with its two units, and "done" (the
# first admin signed in) takes all of it away again. Never part of an update.
#
# The request, one of:
#   keys        then the client ID, then the client secret: a line each
#   done
# How it went, one word, for the page: STATE/keys — saved | refused | failed
set -euo pipefail

main() {
  local AT="" word id secret extra line text="" had_id="" had_secret=""
  if [ -n "${HOODRIDE_TEST:-}" ]; then AT="${HOODRIDE_AT:?}"; else
    [ "$(id -u)" = 0 ] || { echo "setup: run by the server itself (hoodride-setup.service)"; exit 1; }
  fi
  local STATE="$AT/var/lib/hoodride-install" ENV="$AT/etc/hoodride/env"
  local REQUEST="$AT/var/lib/hoodride/setup-request"

  # read as the APP's user, never root: a link put there opens only what the
  # app could open itself; a pipe can't hold it up; never more than a little.
  # (NULs dropped: bash can't hold them)
  local asked
  asked="$(timeout 5 runuser -u hoodride -- head -c 1000 -- "$REQUEST" 2>/dev/null | tr -d '\0')" || asked=""
  # the last answer first: no request and no answer = being worked on (the
  # page never shows an earlier try's). Then the request, before anything
  # else: left there, it would start this again
  rm -f -- "$STATE/keys"
  rm -rf -- "$REQUEST"

  # setup is over (or never was): nothing is saved, whoever asks
  [ -f "$STATE/setup-open" ] && [ ! -L "$STATE/setup-open" ] || { echo "setup: not open — nothing changed"; exit 0; }

  { IFS= read -r word; IFS= read -r id; IFS= read -r secret; IFS= read -r extra; } <<<"$asked" || true
  case "$word" in
    done) finish; return 0 ;;
    keys) ;;
    *) echo "setup: not a request — nothing changed"; answer refused; return 0 ;;
  esac
  # (the forms Google gives them in; only these letters reach the file)
  if [ -n "$extra" ] || [ "${#id}" -gt 200 ] ||
    ! [[ "$id" =~ ^[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com$ ]] ||
    ! [[ "$secret" =~ ^[A-Za-z0-9_-]{16,128}$ ]]; then
    echo "setup: not Google's keys — nothing changed"
    answer refused
    return 0
  fi

  trap 'answer failed' ERR
  # every other line kept as it is; written beside it, then renamed: never
  # half a settings file
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      GOOGLE_CLIENT_ID=*) [ -z "$had_id" ] || continue; had_id=1; line="GOOGLE_CLIENT_ID=$id" ;;
      GOOGLE_CLIENT_SECRET=*) [ -z "$had_secret" ] || continue; had_secret=1; line="GOOGLE_CLIENT_SECRET=$secret" ;;
    esac
    text+="$line"$'\n'
  done < "$ENV"
  [ -n "$had_id" ] || text+="GOOGLE_CLIENT_ID=$id"$'\n'
  [ -n "$had_secret" ] || text+="GOOGLE_CLIENT_SECRET=$secret"$'\n'
  (umask 077 && printf '%s' "$text" > "$ENV.new")
  mv -fT "$ENV.new" "$ENV"
  systemctl restart hoodride
  trap - ERR
  answer saved
  echo "setup: the Google keys are saved, the app restarted"
}

answer() {
  printf '%s\n' "$1" > "$STATE/keys.new"
  chmod 0644 "$STATE/keys.new"
  mv -fT "$STATE/keys.new" "$STATE/keys"
}

# setup over: the mark first (from here nothing is ever saved), then the
# installer's folder, the units and this script itself
finish() {
  rm -f -- "$STATE/setup-open"
  rm -rf -- "${STATE:?}"
  systemctl disable --quiet --now hoodride-setup.path || true
  rm -f -- "$AT/etc/systemd/system/hoodride-setup.path" "$AT/etc/systemd/system/hoodride-setup.service" "$AT/usr/local/sbin/hoodride-setup-keys"
  systemctl daemon-reload || true
  echo "setup: finished — this helper is gone"
}

main "$@"
