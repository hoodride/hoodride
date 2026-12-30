#!/bin/bash
# deploy/setup_keys.sh on stand-ins (Linux; run by release_pipeline_test.exs):
# each case prints "case NAME: exit N | the answer | what was run | the settings"
set -euo pipefail
PROJ="${1:?the project folder}"
R="$(mktemp -d)"; trap 'rm -rf "${R:?}"' EXIT
mkdir "$R/bin"; export T_RAN="$R/ran"
printf '#!/bin/bash\nwhile [ "$1" != -- ]; do echo "$1" >> "$T_RAN.as"; shift; done; shift; exec "$@"\n' > "$R/bin/runuser"
printf '#!/bin/bash\necho "$*" >> "$T_RAN"\ncase "$1" in restart) [ -z "${T_RESTART_FAILS:-}" ];; esac\n' > "$R/bin/systemctl"
chmod +x "$R/bin/"*
ID=123456789-abc123def.apps.googleusercontent.com
SECRET=GOCSPX-abcdef_ghijklmnop

server() {
  rm -rf "${R:?}/at"; AT="$R/at"; : > "$T_RAN"; : > "$T_RAN.as"
  mkdir -p "$AT/var/lib/hoodride-install/release" "$AT/var/lib/hoodride" "$AT/etc/hoodride" "$AT/etc/systemd/system" "$AT/usr/local/sbin"
  touch "$AT/var/lib/hoodride-install/setup-open" "$AT/etc/systemd/system/hoodride-setup.path" "$AT/etc/systemd/system/hoodride-setup.service" "$AT/usr/local/sbin/hoodride-setup-keys"
  printf 'A=1\nGOOGLE_CLIENT_ID=\n# x $(id) \\n\nGOOGLE_CLIENT_SECRET=\nB="2 3"\n' > "$AT/etc/hoodride/env"; chmod 600 "$AT/etc/hoodride/env"
  Q="$AT/var/lib/hoodride/setup-request"; S="$AT/var/lib/hoodride-install"
}
run() {
  local code=0
  PATH="$R/bin:$PATH" HOODRIDE_TEST=1 HOODRIDE_AT="$AT" timeout 20 bash "$PROJ/deploy/setup_keys.sh" > "$R/out" 2>&1 || code=$?
  echo "case $1: exit $code | $(cat "$S/keys" 2>/dev/null || echo none) | $(tr '\n' ';' < "$T_RAN") | $(tr '\n' '~' < "$AT/etc/hoodride/env") | request=$([ -e "$Q" ] || [ -L "$Q" ] && echo left || echo gone)"
}
ask() { printf "$@" > "$Q"; }

server; ask 'keys\n%s\n%s\n' $ID $SECRET; run saved
echo "case saved_mode: $(stat -c %a "$AT/etc/hoodride/env") as=$(tr '\n' ' ' < "$T_RAN.as")told=$(grep -c "$SECRET" "$R/out" || true)"
ask 'keys\n%s\n%s\n' $ID ${SECRET}2; run saved_again
server; printf 'A=1' > "$AT/etc/hoodride/env"; ask 'keys\n%s\n%s' $ID $SECRET; run not_there_yet
server; printf 'GOOGLE_CLIENT_ID=a\nGOOGLE_CLIENT_ID=b\n' > "$AT/etc/hoodride/env"; ask 'keys\n%s\n%s' $ID $SECRET; run twice
# anything but Google's two keys
for bad in 'x' '' 'keys\n' "keys\n$ID\n" "keys\n$ID\nshort\n" "keys\n$ID\n$SECRET\nSECRET_KEY_BASE=x\n" "keys\n$ID x\n$SECRET\n" "keys\nme.example.com\n$SECRET\n" "keys\n$ID\n$SECRET\$(id)\n" "keys\n$ID\n$SECRET\r\n"; do
  server; ask "$bad"; run bad
done
server; head -c 3000000 /dev/zero > "$Q"; run bad
# a folder, a pipe, a link in its place: never followed, never waited on
server; mkdir "$Q"; run folder
server; mkfifo "$Q"; run pipe
server; echo keep > "$R/other"; ln -s "$R/other" "$Q"; run link; echo "case link_target: $(cat "$R/other")"
# setup over: nothing saved
server; rm "$S/setup-open"; ask 'keys\n%s\n%s\n' $ID $SECRET; run closed
server; rm "$S/setup-open"; ln -s /etc/hostname "$S/setup-open"; ask 'keys\n%s\n%s\n' $ID $SECRET; run closed_link
server; ask 'keys\n%s\n%s\n' $ID $SECRET; T_RESTART_FAILS=1 run restart_fails
# an earlier try's answer never stays while a new one is worked on
server; echo refused > "$S/keys"; ask 'keys\n%s\n%s\n' $ID $SECRET
printf '#!/bin/bash\ncat "%s/keys" >> "$T_RAN" 2>/dev/null || echo "no answer yet" >> "$T_RAN"\n' "$S" > "$R/bin/systemctl.new"; cp "$R/bin/systemctl" "$R/systemctl.kept"; cat "$R/bin/systemctl.new" > "$R/bin/systemctl"
run old_answer; cat "$R/systemctl.kept" > "$R/bin/systemctl"
server; ask 'done\n'; run finished; echo "case finished_left: $(cd "$AT" && find var/lib/hoodride-install etc/systemd usr -type f 2>/dev/null | wc -l) env=$([ -f "$AT/etc/hoodride/env" ] && echo kept)"
