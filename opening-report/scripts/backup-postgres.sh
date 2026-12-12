#!/usr/bin/env bash
# Production Postgres -> S3 backup job for chesswiz-play.
# Mirrors ebarb's proven backup pattern: live dump, integrity/schema check,
# atomic local placement with 0600 permissions, 14-copy local retention, and
# encrypted offsite upload to S3.
set -euo pipefail
umask 077

export PATH="${HOME}/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${CHESSWIZ_ENV_FILE:-${APP_DIR}/.env.production}"

BACKUP_DIR="${CHESSWIZ_BACKUP_DIR:-${HOME}/backups/chesswiz-play}"
LOG_FILE="${BACKUP_DIR}/backup.log"
LOCK_FILE="${BACKUP_DIR}/.backup.lock"
CONTAINER_NAME="${CHESSWIZ_POSTGRES_CONTAINER:-chesswiz-play-postgres-1}"
RETENTION_COUNT="${CHESSWIZ_BACKUP_RETENTION:-14}"
SECRETS_FILE="${CHESSWIZ_AWS_SECRETS_FILE:-${HOME}/.config/private-secrets.env}"
S3_BUCKET="${CHESSWIZ_BACKUP_BUCKET:-chesswiz-047191093731}"
S3_PREFIX="${CHESSWIZ_BACKUP_PREFIX:-backups/chesswiz-play}"
S3_PREFIX="${S3_PREFIX#/}"
S3_PREFIX="${S3_PREFIX%/}"

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

timestamp() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}

log() {
  local msg
  msg="$(timestamp) $*"
  printf '%s\n' "$msg" >> "$LOG_FILE"
  if [[ -t 1 ]]; then
    printf '%s\n' "$msg"
  fi
}

notify_failure() {
  local summary="$1"
  local body="$2"
  if command -v notify-send >/dev/null 2>&1; then
    notify-send -u critical "$summary" "$body" 2>/dev/null || true
  fi
}

read_env_value() {
  local file="$1"
  local key="$2"
  local line val=""
  [[ -f "$file" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    if [[ "$line" == export[[:space:]]* ]]; then
      line="${line#export}"
      line="${line#"${line%%[![:space:]]*}"}"
    fi
    if [[ "$line" == "${key}="* ]]; then
      val="${line#*=}"
      if [[ "$val" == \"*\" && ${#val} -ge 2 ]]; then
        val="${val:1:${#val}-2}"
      elif [[ "$val" == \'*\' && ${#val} -ge 2 ]]; then
        val="${val:1:${#val}-2}"
      fi
    fi
  done < "$file"
  printf '%s' "$val"
}

# Prevent overlapping backup runs.
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  log "ERROR: another chesswiz-play backup is already running"
  exit 1
fi

if [[ -z "${POSTGRES_USER:-}" ]]; then
  POSTGRES_USER="$(read_env_value "$ENV_FILE" "POSTGRES_USER")"
fi
if [[ -z "${POSTGRES_DB:-}" ]]; then
  POSTGRES_DB="$(read_env_value "$ENV_FILE" "POSTGRES_DB")"
fi
POSTGRES_USER="${POSTGRES_USER:-scidb}"
POSTGRES_DB="${POSTGRES_DB:-scidb}"

STAMP="$(date -u +%Y%m%d-%H%M%SZ)"
FILENAME="chesswiz-play-${STAMP}.sql.gz"
FINAL_FILE="${BACKUP_DIR}/${FILENAME}"
TMP_FILE=""

cleanup() {
  if [[ -n "${TMP_FILE}" && -e "${TMP_FILE}" ]]; then
    rm -f -- "${TMP_FILE}"
  fi
}
trap cleanup EXIT

log "starting postgres backup (container=${CONTAINER_NAME} db=${POSTGRES_DB} user=${POSTGRES_USER})"

TMP_FILE="$(mktemp "${BACKUP_DIR}/.${FILENAME}.tmp.XXXXXX")"
chmod 600 "$TMP_FILE"

# Exclude static public CC0 puzzle rows (`public.ics_puzzles`, 5M+ rows / ~2 GB,
# re-importable from database.lichess.org) while preserving the full table/index schema
# and all user/game/account/attempt/theme-count data so daily S3 backups stay lean (~KB).
if ! docker exec "$CONTAINER_NAME" \
  pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --no-owner --no-privileges \
    --exclude-table-data=public.ics_puzzles \
  2>>"$LOG_FILE" | gzip -9 > "$TMP_FILE"; then
  log "ERROR: pg_dump or gzip failed"
  notify_failure "chesswiz-play backup FAILED" "pg_dump/gzip failed — see ${LOG_FILE}"
  exit 1
fi

if [[ ! -s "$TMP_FILE" ]]; then
  log "ERROR: backup archive is empty"
  notify_failure "chesswiz-play backup FAILED" "backup archive is empty — see ${LOG_FILE}"
  exit 1
fi

if ! gzip -t "$TMP_FILE" 2>>"$LOG_FILE"; then
  log "ERROR: gzip integrity check failed"
  notify_failure "chesswiz-play backup FAILED" "gzip -t failed — see ${LOG_FILE}"
  exit 1
fi

if ! gzip -dc "$TMP_FILE" 2>>"$LOG_FILE" | awk '
  /PostgreSQL database dump/ { has_header = 1 }
  /play_matches/ { has_play_matches = 1 }
  /alembic_version/ { has_alembic = 1 }
  /CREATE TABLE public\.ics_puzzles/ { has_puzzles_schema = 1 }
  /COPY public\.ics_puzzles / { has_puzzles_data = 1 }
  END { exit !(has_header && has_play_matches && has_alembic && has_puzzles_schema && !has_puzzles_data) }
'; then
  log "ERROR: dump verification failed (missing required PostgreSQL/schema markers or unexpected ics_puzzles data)"
  notify_failure "chesswiz-play backup FAILED" "dump verification failed — see ${LOG_FILE}"
  exit 1
fi

chmod 600 "$TMP_FILE"
mv -f -- "$TMP_FILE" "$FINAL_FILE"
TMP_FILE=""

SIZE_BYTES="$(stat -c %s "$FINAL_FILE")"
log "local backup verified: ${FINAL_FILE} (${SIZE_BYTES} bytes)"

# Retain the newest RETENTION_COUNT local backups (UTC timestamp filenames sort chronologically).
shopt -s nullglob
backups=("${BACKUP_DIR}"/chesswiz-play-*.sql.gz)
shopt -u nullglob
if (( ${#backups[@]} > RETENTION_COUNT )); then
  prune_count=$(( ${#backups[@]} - RETENTION_COUNT ))
  for (( i = 0; i < prune_count; i++ )); do
    rm -f -- "${backups[i]}"
    log "pruned old local backup: ${backups[i]}"
  done
fi

S3_URI="s3://${S3_BUCKET}/${S3_PREFIX}/${FILENAME}"
if ! command -v aws >/dev/null 2>&1; then
  log "ERROR: aws CLI not found in PATH; offsite upload failed"
  notify_failure "chesswiz-play offsite backup FAILED" "aws CLI not found — see ${LOG_FILE}"
  exit 1
fi

if (
  if [[ -f "$SECRETS_FILE" ]]; then
    set -a
    # shellcheck disable=SC1090
    . "$SECRETS_FILE"
    set +a
  fi
  export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-west-2}"
  aws s3 cp "$FINAL_FILE" "$S3_URI" --sse AES256 --only-show-errors
) >>"$LOG_FILE" 2>&1; then
  log "offsite upload complete: ${S3_URI} (SSE=AES256)"
else
  log "ERROR: offsite upload FAILED: ${S3_URI}"
  notify_failure "chesswiz-play offsite backup FAILED" "S3 upload failed — see ${LOG_FILE}"
  exit 1
fi

log "backup complete"

# Keep backup.log bounded.
if [[ -f "$LOG_FILE" ]]; then
  log_lines="$(wc -l < "$LOG_FILE")"
  if (( log_lines > 5000 )); then
    log_tmp="$(mktemp "${BACKUP_DIR}/.backup.log.tmp.XXXXXX")"
    tail -n 2500 "$LOG_FILE" > "$log_tmp"
    chmod 600 "$log_tmp"
    mv -f -- "$log_tmp" "$LOG_FILE"
  fi
fi
