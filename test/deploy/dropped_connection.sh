#!/bin/bash
# The ssh connection dropping DURING the health check, on Linux (real
# symlinks, real SIGPIPE): the deploy's output reader dies, then a hang-up.
# Run by DeployRollbackTest through WSL. Usage: dropped_connection.sh PROJECT SWITCH
set -u
PROJ="$1"; SWITCH="$2"
OLD=20261111-080000; NEW=20261111-090000
R="$(mktemp -d)"; A="$R/app"; mkdir -p "$A/releases/$OLD" "$A/releases/$NEW" "$R/db"
ln -sfn "$A/releases/$OLD" "$A/current"; printf 'accounts v1\n' > "$R/db/hoodride.db"

cat > "$R/systemctl.sh" <<SC
#!/bin/bash
rel="\$(basename "\$(readlink -f "$A/current")")"
case "\$1" in
  stop) echo stop >> "$A/log"; echo inactive > "$A/state" ;;
  start) echo "start \$rel" >> "$A/log"; echo active > "$A/state"; [ "\$rel" = "$NEW" ] && echo "changed" >> "$R/db/hoodride.db"; exit 0 ;;
  # (B5: db_copy.sh's restore asks — running until a stop)
  show) cat "$A/state" 2>/dev/null || echo active ;;
esac
SC
printf '#!/bin/bash\n[ "$1" = restore ] && echo restore >> "%s/log"\nexec bash "%s/deploy/db_copy.sh" "$@"\n' "$A" "$PROJ" > "$R/dbcopy.sh"
# (round B7: the release phase's database changes — a stand-in, never the
# real sudo, which would wait for a password)
printf '#!/bin/bash\nif [ "$1" = --stop ]; then echo "migrate stop" >> "%s/log"; exit 0; fi\necho "migrate $(basename "$1")" >> "%s/log"\n' "$A" "$A" > "$R/migrate.sh"

# the check, on the new release: the connection drops (reader killed,
# then a hang-up to the deploy), and it never answers
cat > "$R/health.sh" <<'HC'
#!/bin/bash
rel="$(basename "$(readlink -f "$HOODRIDE_APP/current")")"
[ "$rel" = "$FAKE_NEW" ] || exit 0
kill "$(cat "$FAKE_R/reader")"
sleep 0.5
kill -HUP "$1"
sleep 1
exit 1
HC

# the reader: what ssh would be, writing its pid first
cat > "$R/reader.sh" <<'RD'
#!/bin/bash
echo $$ > "$FAKE_R/reader"
exec cat > /dev/null
RD
chmod +x "$R"/*.sh

export HOODRIDE_DB_DIR="$R/db" HOODRIDE_DB_COPIES="$R/copies" HOODRIDE_APP="$A" \
  HOODRIDE_DEPLOY_LOG="$R/deploy.log" HOODRIDE_SYSTEMCTL="$R/systemctl.sh" \
  HOODRIDE_DBCOPY="$R/dbcopy.sh" HOODRIDE_MIGRATE="$R/migrate.sh" FAKE_R="$R" FAKE_NEW="$NEW" \
  HOODRIDE_HEALTHY="$R/health.sh \$PPID"
bash "$SWITCH" "$A/releases/$NEW" | "$R/reader.sh"
sleep 2
echo "live: $(basename "$(readlink -f "$A/current")")"
echo "log: $(tr '\n' ',' < "$A/log")"
echo "db: $(tr '\n' '|' < "$R/db/hoodride.db")"
