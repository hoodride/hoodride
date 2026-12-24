#!/bin/bash
# The build machine's downloads RUN on Linux with a stand-in curl (round E11:
# a checksum check made `|| true`, or moved below the unpack, went through a
# test that read only the text): deploy/install_beam.sh (GitHub's release
# build runs it) and checks.yml's gitleaks step. A download whose checksum
# doesn't match must stop it before anything is unpacked or run. Each case
# prints "case NAME: exit N | what was left".
# Usage: downloads_cases.sh PROJECT GITLEAKS_STEP_FILE
set -u
PROJ="$1"; GL="$2"
R="$(mktemp -d)"
trap 'chmod -R u+rwX "$R" 2>/dev/null; rm -rf "$R"' EXIT
mkdir -p "$R/bin" "$R/serve"
export CURLLOG="$R/curl.log" SERVE="$R/serve" PYLOG="$R/python.log" MARK="$R/installed.mark"

# curl: the file served from $SERVE by its name, else other bytes than published
cat > "$R/bin/curl" <<'EOF'
#!/bin/bash
out=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in -o) out="$2"; shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac
done
echo "$url" >> "$CURLLOG"
if [ -e "$SERVE/$(basename "$url")" ]; then cp "$SERVE/$(basename "$url")" "$out"; else echo "other bytes" > "$out"; fi
EOF
# python3 (install_beam.sh unpacks Elixir with it): noted, never run
printf '#!/bin/sh\necho "python3 $*" >> "$PYLOG"\n' > "$R/bin/python3"
chmod +x "$R/bin/curl" "$R/bin/python3"

# Erlang's file, as builds.hex.pm's: one folder, ./Install inside (noted when run)
mkdir -p "$R/otp-src/OTP"
printf '#!/bin/sh\necho ran > "$MARK"\n' > "$R/otp-src/OTP/Install"
chmod +x "$R/otp-src/OTP/Install"
tar czf "$R/otp-good.tar.gz" -C "$R/otp-src" OTP

beam() {
  local name="$1" script="$2" h="$R/home-$1"
  rm -f "$CURLLOG" "$PYLOG" "$MARK"; mkdir -p "$h"
  out="$(HOME="$h" PATH="$R/bin:$PATH" bash "$script" 2>&1)"; code=$?
  echo "case beam_$name: exit $code | otp=$([ -e "$h/beam/otp" ] && echo yes || echo no) installed=$([ -e "$MARK" ] && echo yes || echo no) downloads=$(wc -l < "$CURLLOG") python=$([ -e "$PYLOG" ] && echo yes || echo no) elixir=$([ -e "$h/beam/elixir" ] && echo yes || echo no) | $(grep -m1 -i 'FAILED' <<<"$out")"
}

# Erlang's download isn't the published one: nothing unpacked, nothing run
beam bad_otp "$PROJ/deploy/install_beam.sh"

# Erlang's is (its checksum, in a copy of the script, made this stand-in's),
# Elixir's isn't: Erlang set up, Elixir never unpacked
cp "$PROJ/deploy/install_beam.sh" "$R/ib.sh"
cp "$R/otp-good.tar.gz" "$R/serve/OTP-29.1.2.tar.gz"
good="$(sha256sum "$R/otp-good.tar.gz" | cut -d' ' -f1)"
sed -i "s/^OTP_SHA=[0-9a-f]\{64\}/OTP_SHA=$good/" "$R/ib.sh"
echo "case beam_otp_sha_set: $(grep -c "^OTP_SHA=$good" "$R/ib.sh")"
beam bad_elixir "$R/ib.sh"
rm -f "$R/serve/"*

# checks.yml's gitleaks step, as GitHub runs it (bash -e -o pipefail)
gl() {
  local name="$1" step="$2" h="$R/home-gl-$1"
  rm -f "$CURLLOG"; mkdir -p "$h" "$R/rt-$1"; : > "$R/ghpath-$1"
  out="$(HOME="$h" RUNNER_TEMP="$R/rt-$1" GITHUB_PATH="$R/ghpath-$1" PATH="$R/bin:$PATH" \
    bash --noprofile --norc -eo pipefail "$step" 2>&1)"; code=$?
  echo "case gl_$name: exit $code | bin=$([ -e "$h/.local/bin" ] && echo yes || echo no) gitleaks=$([ -e "$h/.local/bin/gitleaks" ] && echo yes || echo no) path=$(wc -l < "$R/ghpath-$1") | $(grep -m1 -i 'FAILED' <<<"$out")"
}
gl bad "$GL"
# the same step with its checksum made a stand-in file's: unpacked (the
# stand-in itself works)
mkdir -p "$R/gl-src"; printf '#!/bin/sh\n' > "$R/gl-src/gitleaks"
f="$(sed -n 's/^ *f="\(gitleaks_.*\)"$/\1/p' "$GL")"; v="$(sed -n 's/^ *v=//p' "$GL")"
tar czf "$R/serve/${f//\$\{v\}/$v}" -C "$R/gl-src" gitleaks
good="$(sha256sum "$R/serve/${f//\$\{v\}/$v}" | cut -d' ' -f1)"
sed "s/^\( *\)sha=[0-9a-f]\{64\}$/\1sha=$good/" "$GL" > "$R/gl-good.sh"
gl good "$R/gl-good.sh"
