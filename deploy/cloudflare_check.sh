#!/bin/bash
# (round D1) run with sh (dash: no BASH_SOURCE) — handed to bash first
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# What does Cloudflare ADD to our pages on the way out? (run by deploy.sh;
# also by hand: deploy/cloudflare_check.sh)
#
# Compares each page as the app sends it (its Unix socket, as cloudflared
# reaches it) with the page as visitors get it (https://$PHX_HOST), and
# lists every script, stylesheet or inline block only Cloudflare's copy
# has. Anything not in cloudflare_expected.txt is a WARNING: the CSP
# blocks what it doesn't list, so a new Cloudflare feature (analytics,
# email scrambling, …) would silently fail — or, if allowed, change what
# the privacy policy has to say. This replaced CSP violation reports
# (owner, 2026-10-29), whose one real catch was exactly that.
# Never fails the deploy: it warns.
set -uo pipefail
# (cleanup batch — BashFAQ/028, bug-bash: absolute, CDPATH cleared)
HERE="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null && pwd)"
# (the site's name only — never the rest of that file: sudo_rules.sh)
HOST="$(sudo -n /usr/local/sbin/hoodride-host 2>/dev/null)"
[ -n "$HOST" ] || { echo "cloudflare check: no PHX_HOST — skipped"; exit 0; }
UA='Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1'

# every external script/stylesheet and every inline <script>/<style>, one
# per line — by site + file name, not the full address: Cloudflare's carry
# version codes that change with its releases (beacon.min.js/vce7…,
# /cdn-cgi/scripts/5c5dd728/…), which would warn for nothing
parts() {
  grep -oiE '<script[^>]*>|<link[^>]*rel="?stylesheet[^>]*>|<style[^>]*>' |
    sed -E 's/.*(src|href)="([^"?]*)[^"]*".*/\2/I; s/^<(script|style)[^>]*>$/inline \1/I' |
    sed -E 's#^https?://([^/]+)/([^/]+).*#\1/\2#; s#^/cdn-cgi/.*/([^/]+)$#/cdn-cgi/…/\1#' |
    sort -u
}

new=0 missed=0
for page in / /privacy; do
  # (2026-12-31, the spare-server test) a page that doesn't answer — a new
  # server's address before its tunnel is up — isn't compared: Cloudflare's
  # own error page came instead, its styles reported as added to ours
  # (the answer's status said: 403 is Cloudflare's own challenge in front of
  # the page — something added too — 000 no answer at all)
  ours="$(sudo -n -u cloudflared /usr/local/sbin/hoodride-socket-get "$page" "$HOST")" || ours=""
  theirs="$(curl -s --compressed --max-time 15 -A "$UA" -H 'Accept: text/html' -w '\n%{http_code}' \
    -H 'Sec-Fetch-Dest: document' -H 'Sec-Fetch-Mode: navigate' "https://$HOST$page")" || true
  status="${theirs##*$'\n'}"
  theirs="${theirs%$'\n'*}"
  # (3xx: the admin's own Privacy Policy page, sent on to — compared too)
  if [ -z "$ours" ] || [[ "$status" != [23]?? ]] || [ -z "$theirs" ]; then
    if [ -z "$ours" ]; then status="the app itself didn't answer"; fi
    echo "cloudflare check: couldn't open $page ($status) — not checked"
    missed=1
    continue
  fi
  added="$(comm -13 <(parts <<<"$ours") <(parts <<<"$theirs"))"
  while IFS= read -r a; do
    [ -z "$a" ] && continue
    if grep -qxF "$page $a" "$HERE/cloudflare_expected.txt" 2>/dev/null; then
      echo "cloudflare check: $page + $a (known)"
    else
      echo "cloudflare check: WARNING — $page + $a is NEW (Cloudflare adds it; the CSP may block it — see HoodrideWeb.CSP)"
      new=1
    fi
  done <<<"$added"
done
[ "$new$missed" = 00 ] && echo "cloudflare check: nothing new added by Cloudflare"
exit 0
