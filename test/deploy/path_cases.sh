#!/bin/bash
# deploy.sh's own folder RUN on Linux (cleanup batch — BashFAQ/028: the
# script's folder made absolute BEFORE any cd): its own lines, read out of
# deploy.sh, run from a copy of the project's deploy folder three ways —
# ./deploy.sh from inside it, deploy/deploy.sh from the project, its full
# path from elsewhere. Each: the project folder it moved to, and every
# helper deploy.sh calls ("$HERE/….sh") found there.
# Each case prints "case NAME: exit N | what it said".
# Usage: path_cases.sh PROJECT
set -u
PROJ="$1"
R="$(mktemp -d)"
trap 'rm -rf "$R"' EXIT
D="$PROJ/deploy/deploy.sh"
FOLDER="$(grep -E '^HERE=' "$D")"
TO_PROJECT="$(grep -E '^cd "\$HERE/\.\."$' "$D")"
HELPERS="$(grep -oE '"\$HERE/[a-z_]+\.sh"' "$D" | tr -d '"' | sed 's/^\$HERE\///' | sort -u | tr '\n' ' ')"
# (any other way to its folder — a relative "$(dirname "$0")" read after
# the cd — would miss when run as ./deploy.sh)
LEFT="$(grep -c 'dirname "\$0"' "$D")"
echo "case lines: exit 0 | folder=${FOLDER:+yes} to_project=${TO_PROJECT:+yes} helpers=$HELPERS dirname0=$LEFT"

mkdir -p "$R/proj/deploy" "$R/elsewhere"
for h in $HELPERS; do printf '#!/bin/bash\n' > "$R/proj/deploy/$h"; done
cat > "$R/proj/deploy/deploy.sh" <<SH
#!/bin/bash
set -euo pipefail
$FOLDER
$TO_PROJECT
for h in $HELPERS; do [ -f "\$HERE/\$h" ] || { echo "missing \$h"; exit 1; }; done
echo "at \$(basename "\$PWD")"
SH
chmod +x "$R/proj/deploy/deploy.sh"

run() {
  local name="$1" dir="$2" cmd="$3" out code
  out="$(cd "$dir" && $cmd 2>&1)"
  code=$?
  echo "case $name: exit $code | $(printf '%s' "$out" | tr '\n' '|')"
}

run inside "$R/proj/deploy" "./deploy.sh"
run project "$R/proj" "deploy/deploy.sh"
run full "$R/elsewhere" "$R/proj/deploy/deploy.sh"
# (round C1 — bug-bash: with CDPATH set, cd prints the folder it found —
# captured into HERE, a second line)
mkdir -p "$R/cdp/deploy"
CDPATH="$R/cdp" run cdpath "$R/proj" "deploy/deploy.sh"

# (round D1) run with sh — dash on Ubuntu, which has no BASH_SOURCE: each
# script's own first line hands it to bash
GUARD="$(grep -E '^\[ -n "\$\{BASH_VERSION:-\}" \] \|\| exec bash' "$D")"
printf '%s\n%s\necho "bash=${BASH_VERSION:+yes}"\n' '#!/bin/sh' "$GUARD" > "$R/guarded.sh"
if command -v dash >/dev/null; then
  out="$(dash "$R/guarded.sh" 2>&1)"; code=$?
  echo "case dash: exit $code | guard=${GUARD:+yes} $out"
else
  # (no dash here: plain sh instead — never a line that passes by itself)
  out="$(sh "$R/guarded.sh" 2>&1)"; code=$?
  echo "case dash: exit $code | guard=${GUARD:+yes} $out"
fi
