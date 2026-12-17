#!/usr/bin/env bash
# Ежедневная резервная копия БД darkknight: mysqldump -> gzip, права 600, хранится 14 последних копий.
# Запускается от root (cron). Доступ к MySQL: через сокет root (по умолчанию в Ubuntu) или через файл
# /etc/darkknight/backup.cnf ([client] user=... password=...), если он есть (права 600).
set -euo pipefail
umask 077

DB_NAME="${DB_NAME:-darkknight}"
DEST="${BACKUP_DIR:-/var/backups/darkknight}"
KEEP="${KEEP:-14}"
CNF="/etc/darkknight/backup.cnf"

install -d -m 700 "$DEST"
stamp="$(date -u +%Y%m%d-%H%M%S)"
out="$DEST/${DB_NAME}-${stamp}.sql.gz"
tmp="${out}.part"
trap 'rm -f "$tmp"' EXIT   # недописанный файл не остаётся при любой ошибке

args=(--single-transaction --routines --triggers --no-tablespaces --default-character-set=utf8mb4)
if [[ -f "$CNF" ]]; then args=(--defaults-extra-file="$CNF" "${args[@]}"); fi

mysqldump "${args[@]}" "$DB_NAME" | gzip -9 > "$tmp"
# в потоке не должно быть тихой ошибки: pipefail уже вернул бы код, но проверим, что файл не пустой
[[ -s "$tmp" ]] || { echo "Пустая копия, отмена" >&2; rm -f "$tmp"; exit 1; }
mv "$tmp" "$out"
chmod 600 "$out"

# оставляем KEEP последних копий
mapfile -t old < <(ls -1t "$DEST"/"${DB_NAME}"-*.sql.gz 2>/dev/null | tail -n +"$((KEEP + 1))")
if ((${#old[@]})); then rm -f -- "${old[@]}"; fi
echo "$(date -u +%FT%TZ) готово: $out ($(du -h "$out" | cut -f1)), всего копий: $(ls -1 "$DEST"/"${DB_NAME}"-*.sql.gz | wc -l)"
