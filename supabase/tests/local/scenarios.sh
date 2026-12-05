#!/bin/bash
# DRY_RUN ішінде тексеру мүмкін емес жағдайлар (нақты PostgreSQL, бөлек сессиялар):
#  A) 1-кезеңде гильдия бұрыннан бар → миграция ойынды тізімге өзі қосады
#  B) guild-media bucket бұрыннан бар → миграция тоқтайды (42710)
#  C) Қатар: басшылық ауысып жатқанда бұрынғы басшы профильді өзгерте алмайды
#  D) Қатар: басшы бұғатталып жатқанда оның басқару әрекеті өтпейді
#  E) Қатар: гильдия тоқтатылып жатқанда басшы өтінімді қабылдай алмайды
cd "$HOME/index" || exit 1
PG=/opt/homebrew/opt/postgresql@16/bin; P="$PG/psql -h 127.0.0.1 -p ${PGPORT:-54329} -U postgres -X -q"
pass=0; fail=0; ok() { echo "✅ $1"; pass=$((pass+1)); }; bad() { echo "❌ $1"; fail=$((fail+1)); }
newdb() { DB=t_sc_$$_$1; $P -c "create database $DB" >/dev/null; $P -d $DB -v ON_ERROR_STOP=1 -f testenv/supabase_shim.sql >/dev/null 2>&1; $P -d $DB -v ON_ERROR_STOP=1 -f stage1/20261205_01_stage1_schema.sql >/dev/null; }
q() { $P -d $DB -At -c "$1" 2>&1; }
drop() { $P -c "drop database $DB" >/dev/null; }

# A
newdb a
q "begin;
insert into public.accounts (id, telegram_id, display_name) values ('00000000-0000-4000-8000-00000000aa01', 999999990000101, 'Old Leader');
insert into public.guilds (id, slug, name, game) values ('00000000-0000-4000-8000-00000000ab01', 'old-guild', 'Old Guild', 'Free Fire');
insert into public.guild_alliance_memberships (guild_id) values ('00000000-0000-4000-8000-00000000ab01');
insert into public.guild_members (guild_id, game, account_id, role) values ('00000000-0000-4000-8000-00000000ab01', 'Free Fire', '00000000-0000-4000-8000-00000000aa01', 'leader');
commit;" >/dev/null
if $P -d $DB -v ON_ERROR_STOP=1 -f ${MIG:-stage2/20261206_01_stage2_guilds.sql} >/dev/null 2>&1 && [ "$(q "select count(*) from public.games where name = 'Free Fire'")" = 1 ]; then ok "A. Бар гильдияның ойыны тізімге қосылды, миграция өтті ($(q "select slug from public.games"))"; else bad "A. Бар гильдиямен миграция өтпеді"; fi
drop

# B
newdb b
q "insert into storage.buckets (id, name, public) values ('guild-media', 'guild-media', false)" >/dev/null
out=$($P -d $DB -v ON_ERROR_STOP=1 -f ${MIG:-stage2/20261206_01_stage2_guilds.sql} 2>&1)
if echo "$out" | grep -q "бұрыннан бар" && [ "$(q "select to_regclass('public.games') is null")" = t ]; then ok "B. Бар bucket-те миграция тоқтады, ештеңе сақталмады"; else bad "B. Бар bucket тексерілмеді"; fi
drop

# H: 2-кезең қолданылмаған (мысалы, B жағдайы) → UNDO тоқтайды, бұрыннан бар bucket өшпейді
newdb h
q "insert into storage.buckets (id, name, public) values ('guild-media', 'guild-media', false)" >/dev/null
out=$($P -d $DB -v ON_ERROR_STOP=1 -f stage2/20261206_99_stage2_undo.sql 2>&1)
if echo "$out" | grep -q "қолданылмаған" && [ "$(q "select count(*) from storage.buckets")" = 1 ]; then ok "H. Қолданылмаған дерекқорда UNDO бөтен bucket-ке тимеді"; else bad "H. $out"; fi
drop

# C–E: ортақ дерек
newdb c
$P -d $DB -v ON_ERROR_STOP=1 -f ${MIG:-stage2/20261206_01_stage2_guilds.sql} >/dev/null 2>&1
q "insert into public.games (slug, name) values ('test-ff', 'Test FF');
select public.a782_create_guild(null, 'cc-guild', 'CC Guild', 'Test FF', '', '', '', 999999990000201, 'Leader', '');
select public.a782_ensure_account(999999990000202, 'Member', null), public.a782_ensure_account(999999990000203, 'Applicant', null);" >/dev/null
L=$(q "select id from public.accounts where telegram_id = 999999990000201"); M=$(q "select id from public.accounts where telegram_id = 999999990000202"); A=$(q "select id from public.accounts where telegram_id = 999999990000203"); G=$(q "select id from public.guilds where slug = 'cc-guild'")
q "select public.a782_apply_to_guild('$M', '$G', ''); select public.a782_decide_application('$L', 'guild_leader', (select id from public.guild_applications where account_id = '$M'), true); select public.a782_apply_to_guild('$A', '$G', '');" >/dev/null

# C: 1-сессия басшылықты береді және 2 секунд ұстайды; 2-сессия сол кезде бұрынғы басшы ретінде профильді өзгертпек
( q "begin; select public.a782_transfer_guild_leadership('$G', '$M', '$L', 'guild_leader', 'Тест қатар'); select pg_sleep(2); commit;" >/dev/null ) &
sleep 0.5; out=$(q "select public.a782_update_guild_profile('$L', 'guild_leader', '$G', 'Hacked', '', '', '')"); wait
if echo "$out" | grep -q "Рұқсат жоқ" && [ "$(q "select name from public.guilds where id = '$G'")" = "CC Guild" ]; then ok "C. Ауыстыру кезінде бұрынғы басшының өзгерісі өтпеді (күтіп, қайта тексерілді)"; else bad "C. Ескі басшы өтіп кетті: $out"; fi

# D: жаңа басшы M. 1-сессия M-ді бұғаттайды; 2-сессия M ретінде мүшені шығармақ
( q "begin; update public.accounts set status = 'blocked' where id = '$M'; select pg_sleep(2); commit;" >/dev/null ) &
sleep 0.5; out=$(q "select public.a782_manage_member('$M', 'guild_leader', '$G', '$L', 'remove', 'тест')"); wait
if echo "$out" | grep -q "Рұқсат жоқ" && [ "$(q "select count(*) from public.guild_members where guild_id = '$G' and account_id = '$L' and left_at is null")" = 1 ]; then ok "D. Бұғаттау кезінде басшының әрекеті өтпеді"; else bad "D. Бұғатталған басшы өтіп кетті: $out"; fi
q "update public.accounts set status = 'active' where id = '$M'" >/dev/null

# E: 1-сессия гильдияны тоқтатады; 2-сессия басшы ретінде өтінімді қабылдамақ
( q "begin; select public.a782_set_guild_status(null, '$G', 'suspended', 'Тест', null); select pg_sleep(2); commit;" >/dev/null ) &
sleep 0.5; out=$(q "select public.a782_decide_application('$M', 'guild_leader', (select id from public.guild_applications where account_id = '$A' and status = 'pending'), true)"); wait
if echo "$out" | grep -q "тоқтатылған" && [ "$(q "select count(*) from public.guild_members where account_id = '$A'")" = 0 ]; then ok "E. Тоқтату кезінде өтінім қабылданбады"; else bad "E. Тоқтатылған гильдия мүше қабылдады: $out"; fi

# F: PostgREST STABLE функцияларды read-only транзакцияда орындайды — басқару көрінісі сонда да істеуі керек
out=$(q "begin read only; select public.a782_guild_manage_view('$M', 'guild_leader', '$G') is not null; commit;")
if echo "$out" | grep -q "^t$"; then ok "F. Басқару көрінісі read-only транзакцияда істейді"; else bad "F. read-only қатесі: $out"; fi
# G: басшылық берілетін адам сол сәтте бұғатталып жатыр → ауыстыру өтпеуі керек
q "select public.a782_set_guild_status(null, '$G', 'active', '', null)" >/dev/null
( q "begin; update public.accounts set status = 'blocked' where id = '$L'; select pg_sleep(2); commit;" >/dev/null ) &
sleep 0.5; out=$(q "select public.a782_transfer_guild_leadership('$G', '$L', '$M', 'guild_leader', 'Тест қатар')"); wait
if echo "$out" | grep -q "Бұғатталған адамға" && [ "$(q "select role from public.guild_members where guild_id = '$G' and account_id = '$M' and left_at is null")" = leader ]; then ok "G. Бұғатталып жатқан адамға басшылық берілмеді"; else bad "G. $out"; fi
drop
echo "Нәтиже: $pass өтті, $fail өтпеді"
