#!/bin/bash
# Таза дерекқор: shim → 1-кезең (production-дағы) → берілген SQL файлдары. Нәтиже соңғы хабар.
PG=/opt/homebrew/opt/postgresql@16/bin; P="$PG/psql -h 127.0.0.1 -p ${PGPORT:-54329} -U postgres -X -q"
DB=t_$$; $P -c "create database $DB" >/dev/null || exit 1
trap "$P -c 'drop database $DB' >/dev/null" EXIT
$P -d $DB -v ON_ERROR_STOP=1 -f "$(dirname "$0")/supabase_shim.sql" >/dev/null || exit 1
[ -n "${SKIP_STAGE1:-}" ] || $P -d $DB -v ON_ERROR_STOP=1 -f "$HOME/index/stage1/20261205_01_stage1_schema.sql" >/dev/null || { echo "stage1 failed"; exit 1; }
for f in "$@"; do echo "== $(basename "$f")"; $P -d $DB -v ON_ERROR_STOP=1 -f "$f" 2>&1 | grep -E "ERROR|NOTICE|DRY_RUN|✅|❌" | cut -c1-600; done
