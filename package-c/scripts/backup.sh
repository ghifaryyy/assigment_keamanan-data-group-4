#!/bin/sh
# TASK B1 — take a backup of the database.  Run with:  make backup
#
# Steps, in this order:
#  1. create the backup folder (BACKUP_DIR, default "backups") with permission 700
#  Tip: put `umask 077` near the top, then every file the script creates is owner-only.
#  2. dump the database:   docker compose exec -T db sh -c 'pg_dump ...' | gzip > <file>
#     file name: backup_YYYYmmdd_HHMMSS.sql.gz
#     use --clean --if-exists --no-owner --no-privileges so a restore replaces the tables
#     and also works on another machine
#  3. make sure the file is a valid, non-empty dump (gzip -t, and it contains "CREATE TABLE");
#     a failed pg_dump still leaves a tiny valid .gz, so a bare exit code is not enough
#     (tip: dump to <file>.part first and rename it only after the check passes)
#  4. write the SHA-256 checksum next to it: <file>.sha256  in the format "<hex>  <file name>"
#     (sha256sum on Linux, shasum -a 256 on macOS)
#  5. set permission 600 on the backup and on the checksum file
#  6. keep only the newest N backups, N = `go run ./cmd/policy retention_count`
# Check your work with: make check-backup
set -eu
umask 077
BACKUP_DIR="${BACKUP_DIR:-backups}"
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

STAMP="$(date +%Y%m%d_%H%M%S)"
FILE="$BACKUP_DIR/backup_${STAMP}.sql.gz"
RAW="$FILE.raw"
PART="$FILE.part"

cleanup() {
  rm -f "$RAW" "$PART"
}
trap cleanup EXIT HUP INT TERM

docker compose exec -T db sh -c \
  'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists --no-owner --no-privileges' \
  > "$RAW"

gzip -c "$RAW" > "$PART"
if ! gzip -t "$PART"; then
  echo "backup gzip validation failed" >&2
  exit 1
fi
if ! gunzip -c "$PART" | grep -q "CREATE TABLE"; then
  echo "backup does not contain a valid table dump" >&2
  exit 1
fi

mv "$PART" "$FILE"
if command -v sha256sum >/dev/null 2>&1; then
  SUM="$(sha256sum "$FILE" | cut -d' ' -f1)"
else
  SUM="$(shasum -a 256 "$FILE" | cut -d' ' -f1)"
fi
printf '%s  %s\n' "$SUM" "$(basename "$FILE")" > "$FILE.sha256"
chmod 600 "$FILE" "$FILE.sha256"

KEEP="$(go run ./cmd/policy retention_count)"
COUNT=0
ls -1t "$BACKUP_DIR"/backup_*.sql.gz 2>/dev/null | while IFS= read -r OLD; do
  COUNT=$((COUNT + 1))
  if [ "$COUNT" -gt "$KEEP" ]; then
    rm -f "$OLD" "$OLD.sha256"
  fi
done
