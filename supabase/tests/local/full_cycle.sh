#!/bin/bash
# Толық цикл: shim → 1-кезең → 2-кезең миграциясы → VERIFY → UNDO → 1-кезең күйімен салыстыру.
cd "$HOME/index" || exit 1
PG=/opt/homebrew/opt/postgresql@16/bin; P="$PG/psql -h 127.0.0.1 -p ${PGPORT:-54329} -U postgres -X -q"
DB=t_full_$$; $P -c "create database $DB" >/dev/null || exit 1
trap "$P -c 'drop database $DB' >/dev/null" EXIT
fp() { $P -d $DB -At -c "select md5(string_agg(p.proname || pg_get_functiondef(p.oid), '' order by p.proname)) || ':' || (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public') from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public'"; }
$P -d $DB -v ON_ERROR_STOP=1 -f testenv/supabase_shim.sql >/dev/null 2>&1 || { echo "shim failed"; exit 1; }
$P -d $DB -v ON_ERROR_STOP=1 -f stage1/20261205_01_stage1_schema.sql >/dev/null || { echo "stage1 failed"; exit 1; }
before=$(fp); echo "1-кезең қолданылды"
$P -d $DB -v ON_ERROR_STOP=1 -f stage2/20261206_01_stage2_guilds.sql >/dev/null || { echo "❌ 2-кезең миграциясы сәтсіз"; exit 1; }
echo "2-кезең миграциясы қолданылды"
$P -d $DB -At -F ' | ' -f stage2/20261206_03_stage2_verify.sql | grep -E "ҚОРЫТЫНДЫ|❌" | cut -c1-200
$P -d $DB -v ON_ERROR_STOP=1 -f stage2/20261206_99_stage2_undo.sql 2>&1 | grep -E "ERROR" | cut -c1-200
after=$(fp)
[ "$before" = "$after" ] && echo "✅ UNDO-дан кейін функциялар мен кестелер 1-кезеңмен бірдей" || echo "❌ UNDO-дан кейін айырма бар"
echo "Bucket саны UNDO-дан кейін: $($P -d $DB -At -c 'select count(*) from storage.buckets')"
