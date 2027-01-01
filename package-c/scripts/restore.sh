#!/bin/sh
# TASK B2 — restore a backup.  Run with:  make restore FILE=backups/backup_XXXX.sql.gz
#
# Steps:
#  1. check that FILE was given and exists, and that FILE.sha256 exists
#  2. REFUSE a file that is not intact: compute the SHA-256 of FILE itself and compare
#     it with the first field of FILE.sha256; also check gzip -t. Exit with an error
#     BEFORE touching the database if anything is wrong.
#  3. load the dump:   gunzip -c FILE | docker compose exec -T db sh -c 'psql ... -v ON_ERROR_STOP=1 --single-transaction'
#     --single-transaction: if one statement fails, nothing is changed (all or nothing)
set -eu
FILE="${1:-}"
umask 077

if [ -z "$FILE" ]; then
  echo "usage: sh scripts/restore.sh FILE" >&2
  exit 1
fi
if [ ! -f "$FILE" ]; then
  echo "backup file not found: $FILE" >&2
  exit 1
fi
if [ ! -f "$FILE.sha256" ]; then
  echo "checksum file not found: $FILE.sha256" >&2
  exit 1
fi

if command -v sha256sum >/dev/null 2>&1; then
  ACTUAL="$(sha256sum "$FILE" | cut -d' ' -f1)"
else
  ACTUAL="$(shasum -a 256 "$FILE" | cut -d' ' -f1)"
fi
EXPECTED="$(cut -d' ' -f1 "$FILE.sha256")"
if [ -z "$EXPECTED" ] || [ "$ACTUAL" != "$EXPECTED" ]; then
  echo "backup checksum mismatch" >&2
  exit 1
fi
if ! gzip -t "$FILE"; then
  echo "backup gzip validation failed" >&2
  exit 1
fi

RAW="$FILE.restore.raw"
trap 'rm -f "$RAW"' EXIT HUP INT TERM
gunzip -c "$FILE" > "$RAW"
docker compose exec -T db sh -c \
  'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 --single-transaction' \
  < "$RAW"
