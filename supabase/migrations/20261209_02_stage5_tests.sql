-- =====================================================================
-- A782 — 5-кезең: ТЕСТТЕР (тек DRY_RUN ішінде; соңында әдейі қате — ештеңе сақталмайды)
-- Деректер ойдан шығарылған. Тест Telegram ID-лері: 999999990000501…512. Басында базада жоқ екені тексеріледі.
-- Жазу/импорт тесттері service_role атынан орындалады (нақты сервердегідей).
-- =====================================================================
create temp table t_results (n serial, name text, ok boolean, detail text) on commit drop;
grant all on t_results to service_role;
grant usage on sequence t_results_n_seq to service_role;

create function pg_temp.ok(p_name text, p_sql text) returns void language plpgsql as $f$
begin
  begin
    execute p_sql;
  exception when others then
    insert into t_results (name, ok, detail) values (p_name, false, sqlstate || ' ' || sqlerrm);
    return;
  end;
  insert into t_results (name, ok) values (p_name, true);
end $f$;

create function pg_temp.fails(p_name text, p_sql text, p_state text) returns void language plpgsql as $f$
begin
  begin
    execute p_sql;
  exception when others then
    insert into t_results (name, ok, detail) values (p_name, sqlstate = p_state,
      case when sqlstate = p_state then null else 'күтілген ' || p_state || ', келді ' || sqlstate || ' ' || sqlerrm end);
    return;
  end;
  insert into t_results (name, ok, detail) values (p_name, false, 'тоқтатылмады — шектеу жұмыс істемеді');
end $f$;

create function pg_temp.is_true(p_name text, p_condition text) returns void language plpgsql as $f$
declare v boolean;
begin
  begin
    execute 'select (' || p_condition || ')' into v;
  exception when others then
    insert into t_results (name, ok, detail) values (p_name, false, sqlstate || ' ' || sqlerrm);
    return;
  end;
  insert into t_results (name, ok, detail) values (p_name, coalesce(v, false), case when coalesce(v, false) then null else 'шарт орындалмады' end);
end $f$;

create function pg_temp.denied(p_name text, p_role text, p_sql text) returns void language plpgsql as $f$
declare v_ok boolean; v_detail text;
begin
  begin
    begin
      perform set_config('role', p_role, true);
    exception when others then
      raise exception using errcode = 'A7821', message = 'рөлге ауыса алмады: ' || sqlerrm;
    end;
    execute p_sql;
    raise exception using errcode = 'A7820', message = 'рұқсатсыз орындалды';
  exception
    when insufficient_privilege then v_ok := true;
    when sqlstate 'A7820' then v_ok := false; v_detail := sqlerrm;
    when sqlstate 'A7821' then v_ok := false; v_detail := sqlerrm;
    when others then v_ok := false; v_detail := sqlstate || ' ' || sqlerrm;
  end;
  insert into t_results (name, ok, detail) values (p_name, v_ok, v_detail);
end $f$;

-- Алдын ала: тест ID-лері бос
select pg_temp.is_true('А0. Тест Telegram ID-лері мен legacy id-лері базада жоқ',
  $$not exists (select 1 from public.accounts where telegram_id between 999999990000501 and 999999990000512 or legacy_site_id like 'a5a5%')$$);

-- Бот арқылы бұрын құрылған аккаунттар (сайт аккаунтынсыз) — 504 сайт аккаунтымен байланысуы керек; 505 басқа сайт id-сіне байланған
insert into public.accounts (telegram_id, display_name) values (999999990000504, 'BotUser4');
insert into public.accounts (telegram_id, legacy_site_id, display_name) values (999999990000505, 'a5a5ffffffffffff', 'Other5');

-- Ойдан шығарылған JSONBin құжаты
create temp table t_fx (name text primary key, doc jsonb) on commit drop;
grant select on t_fx to service_role;
insert into t_fx values ('main', $j${
  "owner": {"name": "A782", "telegram": "https://t.me/test", "bio": {"kk": "Сәлем", "ru": "Привет", "en": "Hi"}},
  "appearance": {"accent": "#7c3aed", "copy": {"heroTitle": "Тест"}},
  "prizes": [{"id": "p1", "label": "10 токен", "kind": "tokens", "val": 10, "chanceBps": 7000, "rarity": "Common"},
             {"id": "p2", "label": "Купон", "kind": "coupon", "val": 15, "chanceBps": 3000, "rarity": "Rare"}],
  "games": [{"id": "mc", "name": "Minecraft", "icon": "cube", "status": "live", "link": "https://t.me/x", "desc": {"kk": "a", "ru": "b", "en": "c"}}],
  "vipPlans": [{"id": "vip-free", "tier": "VIP-FREE", "name": "VIP-FREE", "price": 0, "durationDays": 7, "active": true}],
  "vipDesigns": {"VIP-FREE": {"color": "#fff"}},
  "coupons": {"SALE10": {"pct": 10, "uses": 3}},
  "products": [], "modpacks": [{"id": "m1", "title": "Pack"}], "stream": {"title": {"kk": "Эфир"}, "schedule": []}, "server": {"ip": "play.test"},
  "wheelRevision": 3, "wheelCost": 1, "gameChatLinksMigrated": true, "blackRussiaChatAdded": true,
  "users": [
    {"id": "a5a5000000000001", "email": "Real.One@Example.com", "nick": "One", "salt": "s1", "pass": "11111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111", "tickets": 5, "tokens": 120.5, "diamonds": 0,
     "wins": [{"id": "w1", "title": "10 токен", "prizeId": "p1", "requestId": "rq-aaaaaaaaaaaaaaaa", "code": "", "date": "01/12/2026"}],
     "codes": {"CP-AAAAAA": 15}, "vip": {"tier": "VIP-PLUS", "until": 1893456000000}, "library": [{"kind": "modpack", "id": "m1"}],
     "avatar": "https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/site-media/u/1.webp", "banner": "", "bio": "data: not an image", "lastSpinAt": 1764950000000},
    {"id": "a5a5000000000002", "email": "tg999999990000502@telegram.invalid", "nick": "Two", "salt": "s2", "pass": "22222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222", "tickets": 0, "tokens": 0, "diamonds": 3,
     "telegramId": 999999990000502, "tg": "@two", "wins": [], "codes": {}},
    {"id": "a5a5000000000003", "email": "three@example.com", "nick": "Three", "salt": "s3", "pass": "33333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333", "tickets": 1, "tokens": 0, "diamonds": 0,
     "telegramId": "999999990000503", "vipTrialUsed": true, "unknownExtra": {"keep": [1, 2, 3]}},
    {"id": "a5a5000000000004", "email": "tg999999990000504@telegram.invalid", "nick": "", "salt": "s4", "pass": "44444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444", "tickets": 2, "tokens": 0, "diamonds": 0,
     "telegramId": 999999990000504}
  ],
  "orders": [
    {"id": "ORD-3", "type": "vip", "userId": "a5a5000000000003", "total": 0, "status": "pending", "date": "2026-12-03T10:00:00.000Z"},
    {"id": "TRIAL-ABC", "type": "vip-trial", "userId": "a5a5000000000003", "planId": "vip-free", "total": 0, "status": "paid", "date": "2026-12-02T10:00:00.000Z"},
    {"id": "ORD-1", "type": "product", "userId": "a5a5000000000001", "total": 500, "status": "paid", "date": "2026-12-01T10:00:00.000Z"}
  ],
  "giveaways": [
    {"id": "gw-new", "title": "Жаңа", "participants": ["a5a5000000000001", "a5a5000000000002"], "status": "open"},
    {"id": "gw-old", "title": "Ескі", "participants": ["a5a5000000000003"], "winner": "a5a5000000000003", "status": "done"}
  ],
  "spinReceipts": {
    "a5a5000000000001:rq-aaaaaaaaaaaaaaaa": {"index": 0, "prize": {"id": "p1", "kind": "tokens", "val": 10}, "code": null, "winId": "w1", "requestId": "rq-aaaaaaaaaaaaaaaa", "revision": 3},
    "a5a5000000000002:rq-bbbbbbbbbbbbbbbb": {"index": 1, "prize": {"id": "p2", "kind": "coupon", "val": 15}, "code": "CP-BBBBBB", "winId": "w2", "requestId": "rq-bbbbbbbbbbbbbbbb", "revision": 3}
  },
  "sessions": {
    "h:1111111111111111111111111111111111111111111111111111111111111111": {"uid": "a5a5000000000001", "exp": 4102444800000},
    "h:2222222222222222222222222222222222222222222222222222222222222222": {"uid": "a5a5000000000002", "exp": 4102444800000}
  }
}$j$);
-- Қате құжаттар (импорт тоқтауы керек)
insert into t_fx select 'tg_conflict', jsonb_set(doc, '{users,3,telegramId}', '999999990000505') from t_fx where name = 'main';
insert into t_fx select 'img', jsonb_set(doc, '{users,0,avatar}', '"data:image/png;base64,AAAA"') from t_fx where name = 'main';
insert into t_fx select 'neg', jsonb_set(doc, '{users,1,tickets}', '-1') from t_fx where name = 'main';
insert into t_fx select 'dup_email', jsonb_set(doc, '{users,2,email}', '"REAL.ONE@example.com"') from t_fx where name = 'main';
insert into t_fx values ('not_a782', '{"users": []}');

set role service_role;

-- ---------- И. Импорт ----------
select pg_temp.fails('И1. Импорттан бұрын жазу тоқтатылады', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"x","rev":0,"value":1}]}')$$, '55000');
select pg_temp.fails('И2. A782 емес құжат тоқтатылады', $$select public.a782_site_import((select doc from t_fx where name = 'not_a782'), repeat('a', 64))$$, '22023');
select pg_temp.fails('И3. SHA-256 жоқ/қате болса тоқтатылады', $$select public.a782_site_import((select doc from t_fx where name = 'main'), 'abc')$$, '22023');
select pg_temp.fails('И4. Telegram басқа сайт аккаунтына байланған → 23505, ештеңе жазылмайды', $$select public.a782_site_import((select doc from t_fx where name = 'tg_conflict'), repeat('b', 64))$$, '23505');
select pg_temp.fails('И5. data:image сурет дерекқорға түспейді', $$select public.a782_site_import((select doc from t_fx where name = 'img'), repeat('b', 64))$$, '23514');
select pg_temp.fails('И6. Теріс баланс тоқтатылады', $$select public.a782_site_import((select doc from t_fx where name = 'neg'), repeat('b', 64))$$, '23514');
select pg_temp.fails('И7. Бірдей email (регистрсіз) тоқтатылады', $$select public.a782_site_import((select doc from t_fx where name = 'dup_email'), repeat('b', 64))$$, '23505');
select pg_temp.is_true('И8. Сәтсіз импорттардан кейін ештеңе қалмады (accounts та өзгермеді)',
  $$not exists (select 1 from public.site_users) and not exists (select 1 from public.site_import_manifest)
    and (select count(*) from public.accounts where legacy_site_id like 'a5a5%') = 1
    and (select legacy_site_id from public.accounts where telegram_id = 999999990000504) is null$$);
select pg_temp.ok('И9. Импорт сәтті', $$select public.a782_site_import((select doc from t_fx where name = 'main'), repeat('c', 64))$$);
select pg_temp.is_true('И10. Сандар: 4 пайдаланушы, 3 Telegram, 3 тапсырыс, 2 конкурс, 2 түбіртек, 2 сессия көшірілмеді',
  $$(select counts from public.site_import_manifest) @> '{"users":4,"telegram_links":3,"orders":3,"giveaways":2,"spin_receipts":2,"sessions_skipped":2}'$$);
select pg_temp.is_true('И11. Экспорт бастапқы құжатпен дәл бірдей (сессиясыз; массив реті де)',
  $$public.a782_site_export(false) = ((select doc from t_fx where name = 'main') || '{"sessions":{}}')$$);
select pg_temp.is_true('И12. Ескі сессиялар көшірілмеді', $$not exists (select 1 from public.site_sessions)$$);
select pg_temp.is_true('И13. Құпия сөз хэштері (salt+pass) өзгеріссіз',
  $$(select bool_and(s.doc -> 'salt' = u -> 'salt' and s.doc -> 'pass' = u -> 'pass') from public.site_users s
      join jsonb_array_elements((select doc from t_fx where name = 'main') -> 'users') u on u ->> 'id' = s.legacy_id) and (select count(*) from public.site_users) = 4$$);
select pg_temp.is_true('И14. Бот аккаунты (504) сайт аккаунтымен байланды — жаңа аккаунт құрылмады',
  $$(select count(*) from public.accounts where telegram_id = 999999990000504) = 1
    and (select a.legacy_site_id from public.accounts a where a.telegram_id = 999999990000504) = 'a5a5000000000004'
    and (select s.account_id from public.site_users s where s.legacy_id = 'a5a5000000000004') = (select id from public.accounts where telegram_id = 999999990000504)$$);
select pg_temp.is_true('И15. Telegram байланыстары: 502 (сан), 503 (жол) дұрыс аккаунтта; email-аккаунтта Telegram жоқ',
  $$(select a.telegram_id from public.site_users s join public.accounts a on a.id = s.account_id where s.legacy_id = 'a5a5000000000002') = 999999990000502
    and (select a.telegram_id from public.site_users s join public.accounts a on a.id = s.account_id where s.legacy_id = 'a5a5000000000003') = 999999990000503
    and (select a.telegram_id from public.site_users s join public.accounts a on a.id = s.account_id where s.legacy_id = 'a5a5000000000001') is null$$);
select pg_temp.is_true('И16. accounts.email тек нақты email (telegram.invalid жазылмайды)',
  $$(select count(*) from public.accounts where email like '%telegram.invalid') = 0
    and (select a.email from public.site_users s join public.accounts a on a.id = s.account_id where s.legacy_id = 'a5a5000000000001') = 'real.one@example.com'$$);
select pg_temp.is_true('И17. Бос ник → "Player" (accounts.display_name), doc-тағы ник өзгермейді',
  $$(select a.display_name from public.accounts a where a.telegram_id = 999999990000504) = 'Player'
    and (select s.doc ->> 'nick' from public.site_users s where s.legacy_id = 'a5a5000000000004') = ''$$);
select pg_temp.is_true('И18. Сол SHA қайта берілсе — өзгеріссіз (already_imported)',
  $$public.a782_site_import((select doc from t_fx where name = 'main'), repeat('c', 64)) ->> 'status' = 'already_imported' and (select count(*) from public.site_users) = 4$$);
select pg_temp.fails('И19. Басқа SHA қайта импорт тоқтатылады', $$select public.a782_site_import((select doc from t_fx where name = 'main'), repeat('d', 64))$$, '55000');

-- ---------- Ж. Жазу (тек өзгерген жолдар) ----------
select pg_temp.is_true('Ж1. Жүктеу: құжат + revision (бәрі 1)',
  $$(public.a782_site_load() -> 'revs' -> 'users' ->> 'a5a5000000000001')::int = 1 and jsonb_array_length(public.a782_site_load() -> 'doc' -> 'users') = 4
    and public.a782_site_load() -> 'imported' = 'true'$$);
create temp table t_ids (k text primary key, id uuid) on commit drop;
grant all on t_ids to service_role;
insert into t_ids values ('c1', gen_random_uuid()), ('c2', gen_random_uuid()), ('c3', gen_random_uuid());
select pg_temp.ok('Ж2. Пайдаланушы жаңартылды (rev 1 → 2)',
  $$select public.a782_site_commit((select id from t_ids where k = 'c1'),
     jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000001', 'rev', 1,
       'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000001') || '{"tickets": 4}'))))$$);
select pg_temp.is_true('Ж3. Тек сол жол өзгерді: revision 2, басқалары 1',
  $$(select revision from public.site_users where legacy_id = 'a5a5000000000001') = 2 and (select max(revision) from public.site_users where legacy_id <> 'a5a5000000000001') = 1
    and (select (doc ->> 'tickets')::int from public.site_users where legacy_id = 'a5a5000000000001') = 4$$);
select pg_temp.is_true('Ж4. Сол commit_id қайталанса — duplicate, екінші рет қолданылмайды',
  $$public.a782_site_commit((select id from t_ids where k = 'c1'),
     jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000001', 'rev', 1,
       'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000001') || '{"tickets": 4}')))) ->> 'status' = 'duplicate'
    and (select revision from public.site_users where legacy_id = 'a5a5000000000001') = 2$$);
select pg_temp.fails('Ж5. Ескі revision → 40001 (басқа жазудың үстінен баспайды)',
  $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object(
     'orders', jsonb_build_array(jsonb_build_object('id', 'ORD-NEW', 'rev', 0, 'doc', '{"id":"ORD-NEW","userId":"a5a5000000000001","total":1}'::jsonb)),
     'users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000001', 'rev', 1, 'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000001')))))$$, '40001');
select pg_temp.is_true('Ж6. Сәтсіз жазу толық кері қайтты (бірге жіберілген тапсырыс жоқ)', $$not exists (select 1 from public.site_orders where id = 'ORD-NEW')$$);
select pg_temp.ok('Ж7. Жаңа тіркелу (rev 0) + Telegram',
  $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000006","rev":0,"doc":{"id":"a5a5000000000006","email":"tg999999990000506@telegram.invalid","nick":"Six","salt":"s6","pass": "66666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666","tickets":0,"tokens":0,"diamonds":0,"telegramId":999999990000506}}]}')$$);
select pg_temp.is_true('Ж8. Жаңа аккаунт accounts-та (Telegram 506, legacy id)',
  $$exists (select 1 from public.accounts a join public.site_users s on s.account_id = a.id where a.telegram_id = 999999990000506 and a.legacy_site_id = 'a5a5000000000006')$$);
select pg_temp.fails('Ж9. Бар пайдаланушыны rev 0-мен "жаңа" деп жазу → 40001',
  $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000006","rev":0,"doc":{"id":"a5a5000000000006","email":"x6@example.com","salt":"s","pass":"00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000"}}]}')$$, '40001');
select pg_temp.fails('Ж10. Басқа сайт аккаунтының Telegram-ымен тіркелу → 23505',
  $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000007","rev":0,"doc":{"id":"a5a5000000000007","email":"seven@example.com","salt":"s","pass":"00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000","telegramId":999999990000502}}]}')$$, '23505');
select pg_temp.fails('Ж11. Пайдаланушыны өшіру мүмкін емес (doc null)',
  $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000006","rev":1,"doc":null}]}')$$, '22023');
select pg_temp.fails('Ж12. data:image аватар жазылмайды',
  $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000006', 'rev', 1,
     'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000006') || '{"avatar":"data:image/webp;base64,AAAA"}'))))$$, '23514');
select pg_temp.fails('Ж13. Теріс билет саны жазылмайды',
  $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000006', 'rev', 1,
     'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000006') || '{"tickets":-5}'))))$$, '23514');
select pg_temp.fails('Ж14. Бірдей email (регистрсіз) жаңа тіркелуде тоқтатылады',
  $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000008","rev":0,"doc":{"id":"a5a5000000000008","email":"THREE@example.com","salt":"s","pass":"00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000"}}]}')$$, '23505');
-- Telegram байланыстыру / ажырату
select pg_temp.ok('Ж15. Email аккаунтына жаңа Telegram байланды',
  $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000001', 'rev', 2,
     'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000001') || '{"telegramId": 999999990000501}'))))$$);
select pg_temp.is_true('Ж16. accounts.telegram_id жаңартылды', $$(select a.telegram_id from public.accounts a join public.site_users s on s.account_id = a.id where s.legacy_id = 'a5a5000000000001') = 999999990000501$$);
select pg_temp.fails('Ж17. Басқа аккаунттың Telegram-ын байлау → 23505 (біріктіру жоқ)',
  $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000001', 'rev', 3,
     'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000001') || '{"telegramId": 999999990000503}'))))$$, '23505');
select pg_temp.ok('Ж18. Telegram ажыратылды',
  $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000001', 'rev', 3,
     'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000001') - 'telegramId'))))$$);
select pg_temp.is_true('Ж19. Ажыратылғаннан кейін accounts.telegram_id бос, аккаунт сақталды',
  $$(select a.telegram_id from public.accounts a join public.site_users s on s.account_id = a.id where s.legacy_id = 'a5a5000000000001') is null$$);
-- Тапсырыс / конкурс / баптау / түбіртек / сессия
select pg_temp.ok('Ж20. Жаңа тапсырыс және конкурс',
  $$select public.a782_site_commit(gen_random_uuid(), '{"orders":[{"id":"ORD-4","rev":0,"doc":{"id":"ORD-4","userId":"a5a5000000000002","total":7}}],"giveaways":[{"id":"gw-3","rev":0,"doc":{"id":"gw-3","title":"Үш","participants":[]}}]}')$$);
select pg_temp.is_true('Ж21. Жаңалары массив басында (unshift реті сақталады)',
  $$public.a782_site_export() -> 'orders' -> 0 ->> 'id' = 'ORD-4' and public.a782_site_export() -> 'giveaways' -> 0 ->> 'id' = 'gw-3'
    and public.a782_site_export() -> 'orders' -> 3 ->> 'id' = 'ORD-1'$$);
select pg_temp.ok('Ж22. Конкурсқа қатысу (тек сол конкурс жолы)',
  $$select public.a782_site_commit(gen_random_uuid(), '{"giveaways":[{"id":"gw-new","rev":1,"doc":{"id":"gw-new","title":"Жаңа","participants":["a5a5000000000001","a5a5000000000002","a5a5000000000003"],"status":"open"}}]}')$$);
select pg_temp.ok('Ж23. Конкурс өшірілді (rev тексерілді)', $$select public.a782_site_commit(gen_random_uuid(), '{"giveaways":[{"id":"gw-3","rev":1,"doc":null}]}')$$);
select pg_temp.fails('Ж24. Ескі rev-пен баптау → 40001', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"wheelCost","rev":0,"value":2}]}')$$, '40001');
select pg_temp.ok('Ж25. Баптау жаңартылды және жаңа баптау қосылды', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"wheelCost","rev":1,"value":2},{"key":"newFlag","rev":0,"value":true}]}')$$);
select pg_temp.fails('Ж25а. rev жоқ/null → 22023 (қақтығыс тексерісі айналып өтілмейді)', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"wheelCost","value":3}]}')$$, '22023');
select pg_temp.fails('Ж25ә. rev null → 22023', $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000006","rev":null,"doc":{"id":"a5a5000000000006"}}]}')$$, '22023');
select pg_temp.fails('Ж25б. doc кілті жоқ → өшірілмейді (22023)', $$select public.a782_site_commit(gen_random_uuid(), '{"orders":[{"id":"ORD-1","rev":1}]}')$$, '22023');
select pg_temp.fails('Ж25в. value: null баптауды өшірмейді (тек delete: true)', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"newFlag","rev":1,"value":null}]}')$$, '22023');
select pg_temp.ok('Ж25г. delete: true баптауды өшіреді', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"newFlag","rev":1,"value":null,"delete":true}]}');
  select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"newFlag","rev":0,"value":true}]}')$$);
select pg_temp.fails('Ж25ғ. Құпия сөз хэші жоқ пайдаланушы жазылмайды', $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000009","rev":0,"doc":{"id":"a5a5000000000009","email":"nine@example.com","salt":"s"}}]}')$$, '23514');
reset role;
insert into public.accounts (telegram_id, legacy_site_id, display_name, email) values (999999990000510, 'a5a5000000000010', 'Ten', 'bot10@example.com');
set role service_role;
select pg_temp.fails('Ж25е. legacy id сәйкес аккаунттың басқа Telegram-ы ауыстырылмайды (23505)', $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000010","rev":0,"doc":{"id":"a5a5000000000010","email":"ten@example.com","salt":"s","pass":"00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000","telegramId":999999990000511}}]}')$$, '23505');
select pg_temp.ok('Ж25ж. legacy id сәйкес, Telegram сәйкес — қабылданады; бар email басылмайды', $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000010","rev":0,"doc":{"id":"a5a5000000000010","email":"ten@example.com","salt":"s","pass":"00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000","telegramId":999999990000510}}]}')$$);
select pg_temp.is_true('Ж25з. accounts.email өзгермеді', $$(select email from public.accounts where telegram_id = 999999990000510) = 'bot10@example.com'$$);
select pg_temp.fails('Ж25д. DATA:IMAGE (бас әріп) те тыйым салынған', $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000006', 'rev', 1,
     'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000006') || '{"avatar":"DATA:IMAGE/png;base64,AAAA"}'))))$$, '23514');
select pg_temp.is_true('Ж26. Экспортта баптаулар жаңа', $$public.a782_site_export() -> 'wheelCost' = '2' and public.a782_site_export() -> 'newFlag' = 'true'$$);
select pg_temp.ok('Ж27. Жаңа түбіртек; сол түбіртек қайта (басқа commit) — қауіпсіз',
  $$select public.a782_site_commit(gen_random_uuid(), '{"spin_receipts":[{"key":"a5a5000000000003:rq-cccccccccccccccc","doc":{"index":0,"winId":"w3"}}]}');
    select public.a782_site_commit(gen_random_uuid(), '{"spin_receipts":[{"key":"a5a5000000000003:rq-cccccccccccccccc","doc":{"index":0,"winId":"w3"}}]}')$$);
select pg_temp.fails('Ж28. Түбіртекті өзгерту → 40001', $$select public.a782_site_commit(gen_random_uuid(), '{"spin_receipts":[{"key":"a5a5000000000003:rq-cccccccccccccccc","doc":{"index":1,"winId":"w9"}}]}')$$, '40001');
select pg_temp.ok('Ж29. Жаңа сессия жазылды, мерзімі өткені де',
  $$select public.a782_site_commit(gen_random_uuid(), '{"sessions":[{"key":"h:3333333333333333333333333333333333333333333333333333333333333333","doc":{"uid":"a5a5000000000003","exp":4102444800000}},{"key":"h:4444444444444444444444444444444444444444444444444444444444444444","doc":{"uid":"a5a5000000000003","exp":1000}}]}')$$);
select pg_temp.is_true('Ж30. Жүктеуде тек мерзімі өтпеген сессия; exp дәл қайтады',
  $$public.a782_site_load() -> 'doc' -> 'sessions' = '{"h:3333333333333333333333333333333333333333333333333333333333333333":{"uid":"a5a5000000000003","exp":4102444800000}}'$$);
select pg_temp.ok('Ж31. Сессия өшірілді (шығу)', $$select public.a782_site_commit(gen_random_uuid(), '{"sessions":[{"key":"h:3333333333333333333333333333333333333333333333333333333333333333","doc":null}]}')$$);
select pg_temp.is_true('Ж32. Шыққаннан кейін сессия жоқ', $$public.a782_site_load() -> 'doc' -> 'sessions' = '{}'$$);
insert into t_ids values ('f1', gen_random_uuid());
select pg_temp.is_true('Ж32а. Жетпеген жазуды жабу → cancelled; кейін жеткен сол жазу қолданылмайды',
  $$public.a782_site_commit_fence((select id from t_ids where k = 'f1')) = 'cancelled'
    and public.a782_site_commit((select id from t_ids where k = 'f1'), '{"settings":[{"key":"fenced","rev":0,"value":1}]}') ->> 'status' = 'duplicate'
    and not exists (select 1 from public.site_settings where key = 'fenced')$$);
select pg_temp.is_true('Ж32ә. Бұрын қолданылған жазуды жабу → applied (өзгеріссіз)', $$public.a782_site_commit_fence((select id from t_ids where k = 'c1')) = 'applied'
    and (select revision from public.site_users where legacy_id = 'a5a5000000000001') >= 2$$);
select pg_temp.fails('Ж33. Белгісіз өзгеріс түрі', $$select public.a782_site_commit(gen_random_uuid(), '{"everything":[]}')$$, '22023');
select pg_temp.fails('Ж34. Бос жазу', $$select public.a782_site_commit(gen_random_uuid(), '{}')$$, '22023');
select pg_temp.fails('Ж35. Қате сессия кілті (ашық токен) жазылмайды', $$select public.a782_site_commit(gen_random_uuid(), '{"sessions":[{"key":"plain-token","doc":{"uid":"a5a5000000000003","exp":4102444800000}}]}')$$, '23514');
select pg_temp.is_true('Ж36. Бұрынғы деректер жоғалмады: ұтыс, купон, VIP, кітапхана, белгісіз өріс',
  $$(select doc -> 'wins' -> 0 ->> 'id' = 'w1' and doc -> 'codes' ? 'CP-AAAAAA' and doc -> 'vip' ->> 'tier' = 'VIP-PLUS' and jsonb_array_length(doc -> 'library') = 1
      from public.site_users where legacy_id = 'a5a5000000000001')
    and (select doc -> 'unknownExtra' = '{"keep":[1,2,3]}' from public.site_users where legacy_id = 'a5a5000000000003')$$);

reset role;

-- ---------- Қ. Қауіпсіздік ----------
select pg_temp.denied('Қ1. anon жаза алмайды', 'anon', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[]}')$$);
select pg_temp.denied('Қ2. authenticated жүктей алмайды', 'authenticated', $$select public.a782_site_load()$$);
select pg_temp.denied('Қ3. anon импорттай алмайды', 'anon', $$select public.a782_site_import('{}', repeat('a', 64))$$);
select pg_temp.denied('Қ4. anon site_users оқи алмайды', 'anon', $$select * from public.site_users$$);
select pg_temp.denied('Қ5. authenticated сессия кестесін оқи алмайды', 'authenticated', $$select * from public.site_sessions$$);
select pg_temp.denied('Қ6. service_role түбіртекті өзгерте алмайды', 'service_role', $$update public.site_spin_receipts set doc = '{}'$$);
select pg_temp.denied('Қ7. service_role пайдаланушыны өшіре алмайды', 'service_role', $$delete from public.site_users$$);
select pg_temp.denied('Қ8. service_role импорт манифесін өзгерте алмайды', 'service_role', $$delete from public.site_import_manifest$$);
select pg_temp.is_true('Қ10. site-media bucket: ашық оқу, 1 МБ, тек PNG/JPEG/WebP', $$exists (select 1 from storage.buckets where id = 'site-media' and public and file_size_limit = 1048576
  and allowed_mime_types @> array['image/png','image/jpeg','image/webp'] and cardinality(allowed_mime_types) = 3)$$);
select pg_temp.is_true('Қ9. 8 кестеде RLS қосулы', $$(select count(*) from pg_class where relrowsecurity and relname in
  ('site_users','site_orders','site_giveaways','site_spin_receipts','site_sessions','site_settings','site_commits','site_import_manifest') and relnamespace = 'public'::regnamespace) = 8$$);

-- Нәтиже: әдейі қате ретінде көрсетіледі, сондықтан ештеңе сақталмайды
do $$
declare v_total int; v_passed int; v_failed text;
begin
  select count(*), count(*) filter (where ok) into v_total, v_passed from t_results;
  select string_agg(name || ' → ' || coalesce(detail, ''), ' | ' order by n) into v_failed from t_results where not ok;
  if v_passed = v_total then
    raise exception 'DRY_RUN НӘТИЖЕСІ: ✅ %/% тест өтті. Ештеңе сақталмады — бұл хабар әдейі шығарылады.', v_passed, v_total;
  else
    raise exception 'DRY_RUN НӘТИЖЕСІ: ❌ %/% өтті. Өтпегендері: %', v_passed, v_total, v_failed;
  end if;
end $$;

-- Қосымша сақтандыру
rollback;
