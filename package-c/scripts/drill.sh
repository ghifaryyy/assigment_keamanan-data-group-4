#!/bin/sh
# TASK B3 — disaster drill.  Run with:  make drill
#
# It proves that your backup works and measures your real RTO. Steps:
#  1. RPO check: find the newest backup in BACKUP_DIR; compare its age with
#     `go run ./cmd/policy rpo_hours`
#  2. take a fresh backup (sh scripts/backup.sh); count the rows of participants and users
#  3. the disaster: wipe the WHOLE database content, not just one table:
#       DROP SCHEMA public CASCADE; CREATE SCHEMA public;
#  4. note the start time, restore the newest backup (sh scripts/restore.sh <file>), note the end time
#  5. count the rows again: they must be equal to step 2
#  6. compare the elapsed seconds with `go run ./cmd/policy rto_minutes`
#  7. make a corrupted copy of the backup (for example cut it in half and copy the
#     checksum file next to it) and check that scripts/restore.sh REFUSES it; delete the copy
#  Print PASS or FAIL for each step and exit with an error if any step failed.
#  Print a short summary at the end (rows before/after, seconds vs RTO, backup age vs RPO):
#  this output goes on slide 9 and into the report appendix.
#  Helper for SQL from the shell (the same one check-backup.sh uses):
#    sql() { docker compose exec -T db sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -t -A -c "$1"' sh "$1"; }
#    sql 'SELECT COUNT(*) FROM participants'
#  File age in seconds: $(date +%s) minus  stat -c %Y FILE  (Linux)  or  stat -f %m FILE  (macOS)
# Check your work with: make check-backup
set -eu
BACKUP_DIR="${BACKUP_DIR:-backups}"
umask 077
FAILS=0

pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILS=$((FAILS + 1)); }
sql() { docker compose exec -T db sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -t -A -c "$1"' sh "$1"; }
file_age_seconds() {
  local_file="$1"
  NOW="$(date +%s)"
  if MTIME="$(stat -c %Y "$local_file" 2>/dev/null)"; then
    echo "$((NOW - MTIME))"
  else
    MTIME="$(stat -f %m "$local_file")"
    echo "$((NOW - MTIME))"
  fi
}

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
NEWEST="$(ls -1t "$BACKUP_DIR"/backup_*.sql.gz 2>/dev/null | head -n 1)"
RPO_H="$(go run ./cmd/policy rpo_hours)"
RTO_M="$(go run ./cmd/policy rto_minutes)"

if [ -n "$NEWEST" ] && [ -f "$NEWEST.sha256" ]; then
  AGE="$(file_age_seconds "$NEWEST")"
  if [ "$AGE" -le "$((RPO_H * 3600))" ]; then
    pass "RPO: newest backup is ${AGE}s old (limit $((RPO_H * 3600))s)"
  else
    fail "RPO: newest backup is ${AGE}s old (limit $((RPO_H * 3600))s)"
  fi
else
  fail "RPO: no existing backup found"
  AGE=0
fi

if sh scripts/backup.sh; then
  pass "fresh backup created"
else
  fail "fresh backup failed"
  exit 1
fi
NEWEST="$(ls -1t "$BACKUP_DIR"/backup_*.sql.gz 2>/dev/null | head -n 1)"
if [ -z "$NEWEST" ]; then
  echo "FAIL  fresh backup missing"; exit 1
fi

BEFORE_PART="$(sql 'SELECT COUNT(*) FROM participants')"
BEFORE_USERS="$(sql 'SELECT COUNT(*) FROM users')"
pass "row counts before disaster: participants=$BEFORE_PART users=$BEFORE_USERS"

if sql 'DROP SCHEMA public CASCADE; CREATE SCHEMA public;' >/dev/null; then
  pass "database wiped through public schema"
else
  fail "database wipe failed"
  exit 1
fi

START="$(date +%s)"
if sh scripts/restore.sh "$NEWEST"; then
  END="$(date +%s)"
  ELAPSED=$((END - START))
  pass "backup restored in ${ELAPSED}s"
else
  END="$(date +%s)"
  ELAPSED=$((END - START))
  fail "backup restore failed"
fi

AFTER_PART="$(sql 'SELECT COUNT(*) FROM participants')"
AFTER_USERS="$(sql 'SELECT COUNT(*) FROM users')"
if [ "$BEFORE_PART" = "$AFTER_PART" ] && [ "$BEFORE_USERS" = "$AFTER_USERS" ]; then
  pass "row counts restored: participants=$AFTER_PART users=$AFTER_USERS"
else
  fail "row counts differ: before $BEFORE_PART/$BEFORE_USERS, after $AFTER_PART/$AFTER_USERS"
fi

if [ "$ELAPSED" -le "$((RTO_M * 60))" ]; then
  pass "RTO: restore took ${ELAPSED}s (limit $((RTO_M * 60))s)"
else
  fail "RTO: restore took ${ELAPSED}s (limit $((RTO_M * 60))s)"
fi

BAD="$BACKUP_DIR/backup_corrupt_drill.sql.gz"
BAD_SUM="$BAD.sha256"
SIZE="$(wc -c < "$NEWEST" | tr -d ' ')"
HALF=$((SIZE / 2))
head -c "$HALF" "$NEWEST" > "$BAD"
cp "$NEWEST.sha256" "$BAD_SUM"
if sh scripts/restore.sh "$BAD" >/dev/null 2>&1; then
  fail "corrupted backup was accepted"
else
  pass "corrupted backup refused"
fi
rm -f "$BAD" "$BAD_SUM"

echo "Summary: rows before=$BEFORE_PART/$BEFORE_USERS, rows after=$AFTER_PART/$AFTER_USERS, backup age=${AGE}s, restore=${ELAPSED}s, RPO=${RPO_H}h, RTO=${RTO_M}m"
if [ "$FAILS" -ne 0 ]; then
  exit 1
fi
echo "PASS  drill completed"
