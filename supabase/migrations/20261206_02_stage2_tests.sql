-- =====================================================================
-- A782 — 2-кезең: ТЕСТТЕР (тек DRY_RUN ішінде; соңында әдейі қате — ештеңе сақталмайды)
-- Тест Telegram ID-лері: 999999990000001…009. Басында базада жоқ екені тексеріледі.
-- =====================================================================
create temp table t_results (n serial, name text, ok boolean, detail text) on commit drop;
insert into public.a782_settings (key, value) values ('storage_origin', 'https://abcdefghijklmnopqrst.supabase.co') on conflict (key) do update set value = excluded.value;

-- Орындалуы керек әрекет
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

-- Тоқтатылуы керек әрекет (күтілген қате коды)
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

-- Шарт ақиқат болуы керек
create function pg_temp.is_true(p_name text, p_condition text) returns void language plpgsql as $f$
declare v boolean;
begin
  execute 'select (' || p_condition || ')' into v;
  insert into t_results (name, ok, detail) values (p_name, coalesce(v, false), case when coalesce(v, false) then null else 'шарт орындалмады' end);
end $f$;

-- Рұқсатсыз рөл бұл әрекетті орындай алмауы керек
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

-- Транзакция соңындағы (commit) тексерістерді дәл қазір іске қосу
create function pg_temp.ok_now(p_name text, p_sql text) returns void language plpgsql as $f$
begin
  begin
    execute p_sql;
    set constraints all immediate;
    set constraints all deferred;
  exception when others then
    insert into t_results (name, ok, detail) values (p_name, false, sqlstate || ' ' || sqlerrm);
    return;
  end;
  insert into t_results (name, ok) values (p_name, true);
end $f$;

create function pg_temp.fails_now(p_name text, p_sql text, p_state text) returns void language plpgsql as $f$
begin
  begin
    execute p_sql;
    set constraints all immediate;
  exception when others then
    set constraints all deferred;
    insert into t_results (name, ok, detail) values (p_name, sqlstate = p_state,
      case when sqlstate = p_state then null else 'күтілген ' || p_state || ', келді ' || sqlstate || ' ' || sqlerrm end);
    return;
  end;
  set constraints all deferred;
  insert into t_results (name, ok, detail) values (p_name, false, 'тоқтатылмады — шектеу жұмыс істемеді');
end $f$;

-- Рұқсаты бар рөл әрекетті орындай алуы керек (нәтиже кері қайтарылады)
create function pg_temp.as_role(p_name text, p_role text, p_sql text) returns void language plpgsql as $f$
declare v_ok boolean; v_detail text;
begin
  begin
    begin
      perform set_config('role', p_role, true);
    exception when others then
      raise exception using errcode = 'A7821', message = 'рөлге ауыса алмады: ' || sqlerrm;
    end;
    execute p_sql;
    raise exception using errcode = 'A7822', message = 'ok';
  exception
    when sqlstate 'A7822' then v_ok := true;
    when others then v_ok := false; v_detail := sqlstate || ' ' || sqlerrm;
  end;
  insert into t_results (name, ok, detail) values (p_name, v_ok, v_detail);
end $f$;

-- Бір рөлдің атынан бірнеше қадам + commit сәтіндегі тексерістер; күтілген нәтиже: ok немесе қате коды
create function pg_temp.as_role_steps(p_name text, p_role text, p_steps text[], p_expect text default 'ok') returns void language plpgsql as $f$
declare v_state text; v_msg text; q text;
begin
  begin
    begin
      perform set_config('role', p_role, true);
    exception when others then
      raise exception using errcode = 'A7821', message = 'рөлге ауыса алмады: ' || sqlerrm;
    end;
    foreach q in array p_steps loop execute q; end loop;
    set constraints all immediate;
    raise exception using errcode = 'A7822', message = 'ok';
  exception when others then
    v_state := sqlstate; v_msg := sqlerrm;
  end;
  set constraints all deferred;
  insert into t_results (name, ok, detail) values (p_name,
    (p_expect = 'ok' and v_state = 'A7822') or (p_expect <> 'ok' and v_state = p_expect),
    case when (p_expect = 'ok' and v_state = 'A7822') or (p_expect <> 'ok' and v_state = p_expect) then null
         else 'күтілген ' || p_expect || ', келді ' || v_state || ' ' || v_msg end);
end $f$;

-- Қысқа көмекшілер
create function pg_temp.acc(n int) returns uuid language sql as $f$ select id from public.accounts where telegram_id = 999999990000000 + n $f$;
create function pg_temp.gid(p text) returns uuid language sql as $f$ select id from public.guilds where slug = p $f$;
create function pg_temp.app(n int, p text) returns uuid language sql as $f$
  select a.id from public.guild_applications a where a.account_id = pg_temp.acc(n) and a.guild_id = pg_temp.gid(p) order by (a.status = 'pending') desc, a.created_at desc, a.id limit 1 $f$;  -- бір транзакцияда now() бірдей: алдымен қаралмағаны

select pg_temp.is_true('0. Тест Telegram ID-лері базада жоқ', $$not exists (select 1 from public.accounts where telegram_id between 999999990000001 and 999999990000009)$$);
select pg_temp.ok('0. Тест ойындары', $$insert into public.games (slug, name) values ('test-ff', 'Test FF'), ('test-so', 'Test SO')$$);
select pg_temp.fails('0. Бір ойын екі рет (үлкен-кіші әріп) қосылмайды', $$insert into public.games (slug, name) values ('test-ff2', 'test ff')$$, '23505');

-- 1. Атомарлық құру
select pg_temp.fails('1а. Тізімде жоқ ойынмен гильдия құрылмайды', $$select public.a782_create_guild(null, 'test-x', 'Test X', 'Unknown', '', '', '', 999999990000001, 'Leader One', '')$$, '23503');
select pg_temp.is_true('1б. Сәтсіз құрудан кейін ештеңе қалмады (аккаунт та)', $$not exists (select 1 from public.guilds where slug = 'test-x') and pg_temp.acc(1) is null$$);
select pg_temp.ok('1в. Гильдия + басшы + одақ + тарих бір транзакцияда', $$select public.a782_create_guild(null, 'test-g1', 'Test G1', 'Test FF', 'Сипаттама', 'https://t.me/test_g1', '#E11D48', 999999990000001, 'Leader One', 'Тест')$$);
select pg_temp.is_true('1г. Құрылғаны: одақта, басшы бар, тарихқа жазылды', $$
  exists (select 1 from public.guild_alliance_memberships where guild_id = pg_temp.gid('test-g1') and left_at is null)
  and (select role from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(1) and left_at is null) = 'leader'
  and exists (select 1 from public.audit_log where action = 'guild.created' and entity_id = pg_temp.gid('test-g1')::text)$$);
select pg_temp.ok_now('1д. Commit тексерісі өтеді', $$select 1$$);
select pg_temp.ok('1е. G2 (Test FF) және G3 (Test SO)', $$select public.a782_create_guild(null, 'test-g2', 'Test G2', 'Test FF', '', '', '', 999999990000002, 'Leader Two', ''),
  public.a782_create_guild(null, 'test-g3', 'Test G3', 'Test SO', '', '', '', 999999990000003, 'Leader Three', '')$$);
select pg_temp.fails('1ж. Бір ойында екі гильдияға басшы болуға болмайды', $$select public.a782_create_guild(null, 'test-g4', 'Test G4', 'Test FF', '', '', '', 999999990000001, 'Leader One', '')$$, '23505');
select pg_temp.is_true('1з. Сәтсіз құрудан G4 қалмады', $$not exists (select 1 from public.guilds where slug = 'test-g4')$$);
select pg_temp.fails('1и. Қате slug', $$select public.a782_create_guild(null, 'Bad Slug!', 'Test Bad', 'Test FF', '', '', '', 999999990000008, 'X', '')$$, '23514');
select pg_temp.fails('1к. Теріс Telegram ID қабылданбайды', $$select public.a782_ensure_account(-5, 'X', null)$$, '22023');

-- 2. Профиль және сурет
select pg_temp.ok('2а. Басшы өз гильдиясын өзгертеді', $$select public.a782_update_guild_profile(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'Test G1 Pro', 'Жаңа', 'https://t.me/test_g1', '#0EA5E9')$$);
select pg_temp.fails('2б. Басқа гильдияның басшысы өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(2), 'guild_leader', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('2в. Белгісіз рөл өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(1), 'bot', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('2г. Түс тек #RRGGBB', $$select public.a782_update_guild_profile(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'Test G1 Pro', '', '', 'red')$$, '23514');
select pg_temp.ok('2д. Иесі кез келген гильдияны өзгертеді', $$select public.a782_update_guild_profile(null, 'owner', pg_temp.gid('test-g2'), 'Test G2 Pro', '', '', '#22C55E')$$);
select pg_temp.ok('2е. Басшы логотип орнатады', $$select public.a782_set_guild_media(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-aaaaaaaaaaaaaaaa.png')$$);
select pg_temp.is_true('2ж. Ауыстырғанда бұрынғы сілтеме қайтарылады (ескі файлды өшіру үшін)', $$(select public.a782_set_guild_media(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-bbbbbbbbbbbbbbbb.png')) like '%/logo-aaaaaaaaaaaaaaaa.png'$$);
select pg_temp.fails('2з. Басқа басшы суретті өзгерте алмайды', $$select public.a782_set_guild_media(pg_temp.acc(2), 'guild_leader', pg_temp.gid('test-g1'), 'banner', 'https://example.com/b.png')$$, '42501');
select pg_temp.fails('2и. http сілтеме қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'banner', 'http://example.com/b.png')$$, '23514');
select pg_temp.fails('2к. Белгісіз сурет түрі', $$select public.a782_set_guild_media(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'avatar', 'https://example.com/b.png')$$, '22023');

-- 3. Өтінімдер
select pg_temp.ok('3. Ойыншылар (4, 5, 7)', $$select public.a782_ensure_account(999999990000004, 'Player Four', null), public.a782_ensure_account(999999990000005, 'Player Five', null), public.a782_ensure_account(999999990000007, 'Player Seven', null)$$);
select pg_temp.ok('3а. Өтінім жіберу', $$select public.a782_apply_to_guild(pg_temp.acc(4), pg_temp.gid('test-g1'), 'Сәлем')$$);
select pg_temp.fails('3б. Қайталанған өтінім', $$select public.a782_apply_to_guild(pg_temp.acc(4), pg_temp.gid('test-g1'), 'Тағы')$$, '23505');
select pg_temp.fails('3в. Басқа гильдияның басшысы өтінімді қарай алмайды', $$select public.a782_decide_application(pg_temp.acc(2), 'guild_leader', pg_temp.app(4, 'test-g1'), true)$$, '42501');
select pg_temp.ok('3г. Басшы қабылдады', $$select public.a782_decide_application(pg_temp.acc(1), 'guild_leader', pg_temp.app(4, 'test-g1'), true)$$);
select pg_temp.is_true('3д. Мүше болды, өтінім approved', $$exists (select 1 from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(4) and role = 'member' and left_at is null)
  and (select status from public.guild_applications where id = pg_temp.app(4, 'test-g1')) = 'approved'$$);
select pg_temp.fails('3е. Қаралған өтінімді қайта қарауға болмайды', $$select public.a782_decide_application(pg_temp.acc(1), 'guild_leader', pg_temp.app(4, 'test-g1'), false)$$, 'P0002');
select pg_temp.fails('3ж. Бір ойында екінші гильдияға өтінім берілмейді', $$select public.a782_apply_to_guild(pg_temp.acc(4), pg_temp.gid('test-g2'), '')$$, '23505');
select pg_temp.ok('3з. Басқа ойындағы гильдияға өтінім', $$select public.a782_apply_to_guild(pg_temp.acc(4), pg_temp.gid('test-g3'), '')$$);
select pg_temp.fails('3и. Бөтен адам өтінімді қайтарып ала алмайды', $$select public.a782_withdraw_application(pg_temp.acc(5), pg_temp.app(4, 'test-g3'))$$, 'P0002');
select pg_temp.ok('3к. Өзі қайтарып алады', $$select public.a782_withdraw_application(pg_temp.acc(4), pg_temp.app(4, 'test-g3'))$$);
select pg_temp.ok('3л. 5 өтінім берді', $$select public.a782_apply_to_guild(pg_temp.acc(5), pg_temp.gid('test-g1'), '')$$);
select pg_temp.ok('3л2. Басшы қабылдамады', $$select public.a782_decide_application(pg_temp.acc(1), 'guild_leader', pg_temp.app(5, 'test-g1'), false)$$);
select pg_temp.is_true('3м. Қабылданбаған адам мүше болмады', $$not exists (select 1 from public.guild_members where account_id = pg_temp.acc(5))$$);
select pg_temp.ok('3н. Бұғатталған аккаунт', $$update public.accounts set status = 'blocked' where id = pg_temp.acc(7)$$);
select pg_temp.fails('3о. Бұғатталған аккаунт өтінім бере алмайды', $$select public.a782_apply_to_guild(pg_temp.acc(7), pg_temp.gid('test-g1'), '')$$, '42501');

-- 4. Мүшелерді басқару
select pg_temp.ok('4а. Орынбасар тағайындау', $$select public.a782_manage_member(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(4), 'promote', 'Тест')$$);
select pg_temp.fails('4б. Орынбасар профильді өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(4), 'guild_leader', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('4в. Орынбасар мүшелерді басқара алмайды', $$select public.a782_manage_member(pg_temp.acc(4), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(4), 'demote', '')$$, '42501');
select pg_temp.fails('4г. Басшыны шығаруға болмайды', $$select public.a782_manage_member(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(1), 'remove', '')$$, 'P0001');
select pg_temp.fails('4д. Басқа гильдияның басшысы мүшені шығара алмайды', $$select public.a782_manage_member(pg_temp.acc(2), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(4), 'remove', '')$$, '42501');
select pg_temp.fails('4е. Мүше емес адамды басқаруға болмайды', $$select public.a782_manage_member(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(5), 'promote', '')$$, 'P0002');
select pg_temp.ok('4ж. Орынбасарды қайта мүше ету', $$select public.a782_manage_member(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(4), 'demote', '')$$);
select pg_temp.ok('4з. Мүшені шығару', $$select public.a782_manage_member(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(4), 'remove', 'Тест')$$);
select pg_temp.is_true('4и. Шыққан мүше тарихта қалды', $$exists (select 1 from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(4) and left_at is not null)$$);

-- 5. Басшылық
select pg_temp.ok('5а. 5 қайта өтінім берді', $$select public.a782_apply_to_guild(pg_temp.acc(5), pg_temp.gid('test-g1'), '')$$);
select pg_temp.ok('5а2. Басшы қабылдады', $$select public.a782_decide_application(pg_temp.acc(1), 'guild_leader', pg_temp.app(5, 'test-g1'), true)$$);
select pg_temp.ok('5б. Басшы басшылықты мүшеге береді', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test-g1'), pg_temp.acc(5), pg_temp.acc(1), 'guild_leader', 'Тест: ауыстыру')$$);
select pg_temp.is_true('5в. Жаңа басшы 5, бұрынғы басшы орынбасар', $$(select role from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(5) and left_at is null) = 'leader'
  and (select role from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(1) and left_at is null) = 'deputy'$$);
select pg_temp.fails('5г. Бұрынғы басшы енді профильді өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.ok('5д. Иесі Telegram ID арқылы мүше емес адамды басшы етеді', $$select public.a782_admin_set_leader(null, pg_temp.gid('test-g1'), 999999990000006, 'Leader Six', 'Тест: иесі')$$);
select pg_temp.is_true('5е. 6 — басшы, 5 — орынбасар, басшы біреу', $$(select role from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(6) and left_at is null) = 'leader'
  and (select role from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(5) and left_at is null) = 'deputy'
  and (select count(*) from public.guild_members where guild_id = pg_temp.gid('test-g1') and role = 'leader' and left_at is null) = 1$$);
select pg_temp.ok_now('5ж. Commit тексерісі өтеді', $$select 1$$);
select pg_temp.fails('5з. Басқа ойын гильдиясының басшысын бұл ойында басшы етуге болмайды (бір ойын — бір гильдия)', $$select public.a782_admin_set_leader(null, pg_temp.gid('test-g2'), 999999990000006, 'Leader Six', 'Тест')$$, '23505');

-- 6. Мәртебе және одақ
select pg_temp.fails('6а. Себепсіз тоқтату', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g2'), 'suspended', '', null)$$, '23514');
select pg_temp.fails('6б. Белгісіз мәртебе', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g2'), 'deleted', 'x', null)$$, '22023');
select pg_temp.ok('6в. Тоқтату (себеп, мерзім)', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g2'), 'suspended', 'Тест себеп', now() + interval '7 days')$$);
select pg_temp.ok('6г. Жасыру', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g3'), 'hidden', '', null)$$);
select pg_temp.fails('6д. Тоқтатылған гильдияға өтінім берілмейді', $$select public.a782_apply_to_guild(pg_temp.acc(4), pg_temp.gid('test-g2'), '')$$, 'P0001');
select pg_temp.is_true('6е. Каталогта G1 мен тоқтатылған G2 бар, жасырын G3 жоқ', $$(select array_agg(x->>'slug' order by x->>'slug') from jsonb_array_elements(public.a782_guild_catalog()) x where x->>'slug' like 'test-%') = array['test-g1', 'test-g2']$$);
select pg_temp.is_true('6ж. Жасырын гильдияның профилі ашылмайды', $$public.a782_guild_profile('test-g3') is null$$);
select pg_temp.is_true('6з. Профильде мүшелер, басшы, viewer бар', $$(select jsonb_array_length(p->'members') = 3 and p->'members'->0->>'role' = 'leader' and p->'viewer'->>'role' = 'deputy'
  from (select public.a782_guild_profile('test-g1', pg_temp.acc(5)) p) s)$$);
select pg_temp.is_true('6и. Ашық профиль мен каталогта Telegram ID жоқ', $$position('99999999000000' in public.a782_guild_profile('test-g1')::text) = 0
  and position('99999999000000' in public.a782_guild_catalog()::text) = 0$$);
select pg_temp.is_true('6к. Иесінің тізімінде басшының Telegram ID-і бар', $$position('999999990000006' in public.a782_admin_guild_list()::text) > 0$$);
select pg_temp.fails('6л. Себепсіз одақтан шығару', $$select public.a782_set_alliance(null, pg_temp.gid('test-g1'), false, '')$$, '23514');
select pg_temp.ok('6м. Одақтан шығару', $$select public.a782_set_alliance(null, pg_temp.gid('test-g1'), false, 'Тест шығу')$$);
select pg_temp.is_true('6н. Шыққан гильдия каталогта жоқ', $$not exists (select 1 from jsonb_array_elements(public.a782_guild_catalog()) x where x->>'slug' = 'test-g1')$$);
select pg_temp.fails('6о. Одақтан тыс гильдияға өтінім берілмейді', $$select public.a782_apply_to_guild(pg_temp.acc(4), pg_temp.gid('test-g1'), '')$$, 'P0001');
select pg_temp.ok('6п. Қайта қабылдау', $$select public.a782_set_alliance(null, pg_temp.gid('test-g1'), true, 'Қайта')$$);
select pg_temp.fails('6р. Екі рет қабылдауға болмайды', $$select public.a782_set_alliance(null, pg_temp.gid('test-g1'), true, '')$$, '23505');
select pg_temp.is_true('6с. Одақ тарихында 2 жазба', $$(select count(*) from public.guild_alliance_memberships where guild_id = pg_temp.gid('test-g1')) = 2$$);
select pg_temp.fails_now('6т. Иесі де басшыны жай шығара алмайды (алдымен ауыстыру керек)', $$select public.a782_manage_member(null, 'owner', pg_temp.gid('test-g2'), pg_temp.acc(2), 'remove', '')$$, 'P0001');

-- 7. Басқару деректері және тарих
select pg_temp.fails('7а. Басқа басшы басқару деректерін көре алмайды', $$select public.a782_guild_manage_view(pg_temp.acc(2), 'guild_leader', pg_temp.gid('test-g1'))$$, '42501');
select pg_temp.is_true('7б. Басшы мүшелер мен өтінімдерді көреді', $$(select jsonb_array_length(v->'members') = 3 and v ? 'applications' from (select public.a782_guild_manage_view(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1')) v) s)$$);
select pg_temp.is_true('7в. Әрекеттер тарихы толық жазылды', $$(select count(distinct action) from public.audit_log where entity_id in (pg_temp.gid('test-g1')::text, pg_temp.gid('test-g2')::text, pg_temp.gid('test-g3')::text)) >= 10$$);

-- 8. Рұқсатсыз кіру және сервер құқығы
select pg_temp.denied('8а. anon ойындарды оқи алмайды', 'anon', $$select count(*) from public.games$$);
select pg_temp.denied('8б. anon гильдия құра алмайды', 'anon', $$select public.a782_create_guild(null, 'h', 'Hack', 'Test FF', '', '', '', 1, 'h', '')$$);
select pg_temp.denied('8в. authenticated каталогты шақыра алмайды', 'authenticated', $$select public.a782_guild_catalog()$$);
select pg_temp.denied('8г. authenticated өтінім бере алмайды', 'authenticated', $$select public.a782_apply_to_guild(null, null, '')$$);
select pg_temp.denied('8д. anon басқару деректерін ала алмайды', 'anon', $$select public.a782_guild_manage_view(null, 'owner', null)$$);
select pg_temp.denied('8е. anon иесінің тізімін ала алмайды', 'anon', $$select public.a782_admin_guild_list()$$);
select pg_temp.as_role('8ж. service_role каталогты оқиды', 'service_role', $$select public.a782_guild_catalog()$$);
select pg_temp.as_role('8з. service_role гильдия құрады', 'service_role', $$select public.a782_create_guild(null, 'test-g9', 'Test G9', 'Test SO', '', '', '', 999999990000009, 'Leader Nine', '')$$);
select pg_temp.as_role('8и. service_role ойын қосады', 'service_role', $$insert into public.games (slug, name) values ('test-x2', 'Test X2')$$);
select pg_temp.is_true('8к. games кестесінде RLS қосулы', $$(select relrowsecurity from pg_class where oid = 'public.games'::regclass)$$);
select pg_temp.is_true('8л. guild-media: ашық, 3 МБ, тек PNG/JPEG/WebP', $$exists (select 1 from storage.buckets where id = 'guild-media' and public and file_size_limit = 3145728
  and allowed_mime_types @> array['image/png', 'image/jpeg', 'image/webp'] and cardinality(allowed_mime_types) = 3)$$);
select pg_temp.denied('8м. anon Storage-қа файл жаза алмайды', 'anon', $$insert into storage.objects (bucket_id, name) values ('guild-media', 'guilds/hack/logo.png')$$);
select pg_temp.denied('8н. authenticated Storage-қа файл жаза алмайды', 'authenticated', $$insert into storage.objects (bucket_id, name) values ('guild-media', 'guilds/hack/banner.png')$$);

-- 9. Қауіпсіздік түзетулері: бұғатталған басшы, қабылдау сәтіндегі тексеріс, архив/тоқтатылған, Storage жолы, рөл
select pg_temp.is_true('9.0. Тест Telegram ID-лері (10–15) базада жоқ', $$not exists (select 1 from public.accounts where telegram_id between 999999990000010 and 999999990000015)$$);
select pg_temp.ok('9.1. G5 (Test SO), басшы 10, ойыншылар 12–15', $$select public.a782_create_guild(null, 'test-g5', 'Test G5', 'Test SO', '', '', '', 999999990000010, 'Leader Ten', ''),
  public.a782_ensure_account(999999990000012, 'P12', null), public.a782_ensure_account(999999990000013, 'P13', null),
  public.a782_ensure_account(999999990000014, 'P14', null), public.a782_ensure_account(999999990000015, 'P15', null)$$);
select pg_temp.ok('9.2. 12–15 өтінім берді', $$select public.a782_apply_to_guild(pg_temp.acc(12), pg_temp.gid('test-g5'), ''), public.a782_apply_to_guild(pg_temp.acc(13), pg_temp.gid('test-g5'), ''),
  public.a782_apply_to_guild(pg_temp.acc(14), pg_temp.gid('test-g5'), ''), public.a782_apply_to_guild(pg_temp.acc(15), pg_temp.gid('test-g5'), '')$$);
select pg_temp.ok('9.3. Басшы 12-ні қабылдады', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(12, 'test-g5'), true)$$);
-- 9а. Бұғатталған басшы (1, 3-мәселе)
select pg_temp.ok('9а. Басшы 10 бұғатталды', $$update public.accounts set status = 'blocked' where id = pg_temp.acc(10)$$);
select pg_temp.fails('9а1. Бұғатталған басшы профильді өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('9а2. Бұғатталған басшы суретті өзгерте алмайды', $$select public.a782_set_guild_media(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g5') || '/logo-cccccccccccccccc.png')$$, '42501');
select pg_temp.fails('9а3. Бұғатталған басшы мүшені шығара алмайды', $$select public.a782_manage_member(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), pg_temp.acc(12), 'remove', '')$$, '42501');
select pg_temp.fails('9а4. Бұғатталған басшы өтінімді қарай алмайды', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(13, 'test-g5'), true)$$, '42501');
select pg_temp.fails('9а5. Бұғатталған басшы басқару деректерін көре алмайды', $$select public.a782_guild_manage_view(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'))$$, '42501');
select pg_temp.fails('9а6. Бұғатталған басшы басшылықты ауыстыра алмайды', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test-g5'), pg_temp.acc(12), pg_temp.acc(10), 'guild_leader', 'Тест')$$, '42501');
select pg_temp.ok('9а7. Басшы 10 бұғаттан шықты', $$update public.accounts set status = 'active' where id = pg_temp.acc(10)$$);
select pg_temp.ok('9а8. Мүше 12 бұғатталды', $$update public.accounts set status = 'blocked' where id = pg_temp.acc(12)$$);
select pg_temp.fails('9а9. Басшы бұғатталған мүшеге басшылық бере алмайды', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test-g5'), pg_temp.acc(12), pg_temp.acc(10), 'guild_leader', 'Тест')$$, '42501');
select pg_temp.fails('9а10. Иесі де бұғатталған адамға басшылық бере алмайды', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test-g5'), pg_temp.acc(12), null, 'owner', 'Тест')$$, '42501');
select pg_temp.fails('9а11. Иесі Telegram ID арқылы да бұғатталған адамды басшы ете алмайды', $$select public.a782_admin_set_leader(null, pg_temp.gid('test-g5'), 999999990000012, 'P12', 'Тест')$$, '42501');
select pg_temp.ok('9а12. Мүше 12 бұғаттан шықты', $$update public.accounts set status = 'active' where id = pg_temp.acc(12)$$);
-- 9б. Қабылдау сәтінде қайта тексеру (2-мәселе)
select pg_temp.ok('9б. Өтінім берген 13 кейін бұғатталды', $$update public.accounts set status = 'blocked' where id = pg_temp.acc(13)$$);
select pg_temp.fails('9б1. Бұғатталған адамның өтінімі қабылданбайды', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(13, 'test-g5'), true)$$, '42501');
select pg_temp.is_true('9б2. 13 мүше болмады, өтінім әлі pending', $$not exists (select 1 from public.guild_members where account_id = pg_temp.acc(13))
  and (select status from public.guild_applications where id = pg_temp.app(13, 'test-g5')) = 'pending'$$);
select pg_temp.ok('9б3. Бұғатталған адамның өтінімінен бас тартуға болады', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(13, 'test-g5'), false)$$);
-- 9в. Тоқтатылған гильдия (4-мәселе): басшыға тек көру, шығару/төмендету, бас тарту
select pg_temp.ok('9в. G5 тоқтатылды', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g5'), 'suspended', 'Тест', null)$$);
select pg_temp.fails('9в1. Басшы өтінімді қабылдай алмайды', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(14, 'test-g5'), true)$$, 'P0001');
select pg_temp.fails('9в2. Иесі де тоқтатылған гильдияға мүше қабылдамайды', $$select public.a782_decide_application(null, 'owner', pg_temp.app(14, 'test-g5'), true)$$, 'P0001');
select pg_temp.fails('9в3. Басшы орынбасар тағайындай алмайды', $$select public.a782_manage_member(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), pg_temp.acc(12), 'promote', '')$$, 'P0001');
select pg_temp.fails('9в4. Басшы профильді өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), 'Test G5 X', '', '', '')$$, 'P0001');
select pg_temp.fails('9в5. Басшы суретті өзгерте алмайды', $$select public.a782_set_guild_media(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g5') || '/logo-cccccccccccccccc.png')$$, 'P0001');
select pg_temp.fails('9в6. Басшы басшылықты ауыстыра алмайды', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test-g5'), pg_temp.acc(12), pg_temp.acc(10), 'guild_leader', 'Тест')$$, 'P0001');
select pg_temp.ok('9в7. Басшы өтінімнен бас тартады', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(15, 'test-g5'), false)$$);
select pg_temp.ok('9в8. Басшы басқару деректерін көреді', $$select public.a782_guild_manage_view(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'))$$);
select pg_temp.ok('9в9. Иесі профильді өзгертеді', $$select public.a782_update_guild_profile(null, 'owner', pg_temp.gid('test-g5'), 'Test G5', '', '', '')$$);
-- 9г. Одақтан шыққан гильдия (2-мәселе)
select pg_temp.ok('9г. G5 белсенді, бірақ одақтан шықты', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g5'), 'active', '', null), public.a782_set_alliance(null, pg_temp.gid('test-g5'), false, 'Тест')$$);
select pg_temp.fails('9г1. Одақтан тыс гильдия мүше қабылдамайды (басшы)', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(14, 'test-g5'), true)$$, 'P0001');
select pg_temp.fails('9г2. Одақтан тыс гильдия мүше қабылдамайды (иесі)', $$select public.a782_decide_application(null, 'owner', pg_temp.app(14, 'test-g5'), true)$$, 'P0001');
select pg_temp.ok('9г3. Одаққа қайта қабылданды', $$select public.a782_set_alliance(null, pg_temp.gid('test-g5'), true, 'Қайта')$$);
-- 9д. Архив (4-мәселе): ешкім өзгерте алмайды, тек көру
select pg_temp.ok('9д. G5 архивке жіберілді', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g5'), 'archived', '', null)$$);
select pg_temp.fails('9д1. Басшы мүшені шығара алмайды', $$select public.a782_manage_member(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), pg_temp.acc(12), 'remove', '')$$, 'P0001');
select pg_temp.fails('9д2. Иесі де мүшені шығара алмайды', $$select public.a782_manage_member(null, 'owner', pg_temp.gid('test-g5'), pg_temp.acc(12), 'remove', '')$$, 'P0001');
select pg_temp.fails('9д3. Иесі орынбасар тағайындай алмайды', $$select public.a782_manage_member(null, 'owner', pg_temp.gid('test-g5'), pg_temp.acc(12), 'promote', '')$$, 'P0001');
select pg_temp.fails('9д4. Өтінімді қарауға болмайды', $$select public.a782_decide_application(null, 'owner', pg_temp.app(14, 'test-g5'), false)$$, 'P0001');
select pg_temp.fails('9д5. Профильді өзгертуге болмайды', $$select public.a782_update_guild_profile(null, 'owner', pg_temp.gid('test-g5'), 'X', '', '', '')$$, 'P0001');
select pg_temp.fails('9д6. Суретті өзгертуге болмайды', $$select public.a782_set_guild_media(null, 'owner', pg_temp.gid('test-g5'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g5') || '/logo-cccccccccccccccc.png')$$, 'P0001');
select pg_temp.fails('9д7. Басшылықты ауыстыруға болмайды', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test-g5'), pg_temp.acc(12), null, 'owner', 'Тест')$$, 'P0001');
select pg_temp.fails('9д8. Telegram ID арқылы да басшы тағайындалмайды', $$select public.a782_admin_set_leader(null, pg_temp.gid('test-g5'), 999999990000014, 'P14', 'Тест')$$, 'P0001');
select pg_temp.ok('9д9. Басқару деректерін көруге болады', $$select public.a782_guild_manage_view(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'))$$);
select pg_temp.is_true('9д10. Архивтегі құрам өзгермеді, 14 мүше болмады', $$(select count(*) from public.guild_members where guild_id = pg_temp.gid('test-g5') and left_at is null) = 2
  and not exists (select 1 from public.guild_members where account_id = pg_temp.acc(14))$$);
-- 9е. Storage жолы (5-мәселе): тек осы гильдияның UUID папкасы, еркін URL жоқ
select pg_temp.fails('9е1. Басқа гильдияның папкасы қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g2') || '/logo-dddddddddddddddd.png')$$, '23514');
select pg_temp.fails('9е2. Бөтен сайттың сілтемесі қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://evil.example.com/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-dddddddddddddddd.png')$$, '23514');
select pg_temp.fails('9е3. ../ арқылы басқа папкаға өту қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/../' || pg_temp.gid('test-g2') || '/logo-dddddddddddddddd.png')$$, '23514');
select pg_temp.fails('9е4. Логотип орнына баннер файлы қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/banner-dddddddddddddddd.png')$$, '23514');
select pg_temp.fails('9е5. SVG/басқа кеңейтім қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-dddddddddddddddd.svg')$$, '23514');
select pg_temp.fails('9е6. Басқа гильдияның басшысы дұрыс жолмен де өзгерте алмайды', $$select public.a782_set_guild_media(pg_temp.acc(2), 'guild_leader', pg_temp.gid('test-g1'), 'banner', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/banner-dddddddddddddddd.png')$$, '42501');
select pg_temp.ok('9е7. Дұрыс жол қабылданады (баннер)', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'banner', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/banner-dddddddddddddddd.webp')$$);
select pg_temp.is_true('9е8. Суретті алып тастау бұрынғы сілтемені қайтарады', $$(select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'banner', null)) like '%/banner-dddddddddddddddd.webp'$$);
select pg_temp.is_true('9е8б. Баннер өшірілді (келесі сұраныста тексеріледі)', $$(select banner_url from public.guilds where id = pg_temp.gid('test-g1')) is null$$);
-- 9ж. Рөл тек белгілі мәндерден (6-мәселенің SQL бөлігі; иесін сессиядан анықтау — бэкенд тесттерінде)
select pg_temp.fails('9ж1. Белгісіз рөл «admin»', $$select public.a782_update_guild_profile(pg_temp.acc(6), 'admin', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('9ж2. Үлкен әріппен «OWNER» өтпейді', $$select public.a782_update_guild_profile(pg_temp.acc(6), 'OWNER', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('9ж3. Актор жоқ басшы рөлі өтпейді', $$select public.a782_update_guild_profile(null, 'guild_leader', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('9ж4. Белгісіз әрекет түрі', $$select public.a782_require_manager(pg_temp.gid('test-g1'), null, 'owner', 'delete')$$, '22023');

-- 10. Codex аудитінен кейінгі түзетулер
select pg_temp.fails('10а. Шешімсіз (NULL) өтінім қаралмайды', $$select public.a782_decide_application(null, 'owner', pg_temp.app(14, 'test-g5'), null)$$, '22023');
select pg_temp.fails('10б. NULL одақ әрекеті тыйылған', $$select public.a782_set_alliance(null, pg_temp.gid('test-g1'), null, 'x')$$, '22023');
select pg_temp.fails('10в. Архивтегі гильдия одақтан шығарылмайды', $$select public.a782_set_alliance(null, pg_temp.gid('test-g5'), false, 'Тест')$$, 'P0001');
select pg_temp.is_true('10г. Архивтегі гильдияның одақ тарихы өзгермеді', $$(select count(*) from public.guild_alliance_memberships where guild_id = pg_temp.gid('test-g5') and left_at is null) = 1$$);

-- ---------- 11. Storage хостын бекіту және медиа тазалау кезегі ----------
select pg_temp.fails('11а. Баптауға http мекенжай жазылмайды', $$update public.a782_settings set value = 'http://abcdefghijklmnopqrst.supabase.co' where key = 'storage_origin'$$, '23514');
select pg_temp.fails('11б. Баптауға бөтен домен жазылмайды', $$update public.a782_settings set value = 'https://abcdefghijklmnopqrst.supabase.co.evil.com' where key = 'storage_origin'$$, '23514');
select pg_temp.fails('11в. Басқа Supabase жобасының хосты қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://zzzzzzzzzzzzzzzzzzzz.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-eeeeeeeeeeeeeeee.png')$$, '23514');
select pg_temp.fails('11г. Басқа bucket қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/avatars/guilds/' || pg_temp.gid('test-g1') || '/logo-eeeeeeeeeeeeeeee.png')$$, '23514');
select pg_temp.fails('11д. Жеке (signed) жол қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/sign/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-eeeeeeeeeeeeeeee.png')$$, '23514');
select pg_temp.is_true('11е. Ауыстырылған логотип тазалау кезегінде (replaced)', $$exists (select 1 from public.guild_media_cleanup where object_path = 'guilds/' || pg_temp.gid('test-g1') || '/logo-aaaaaaaaaaaaaaaa.png' and reason = 'replaced' and state = 'pending')$$);
select pg_temp.is_true('11ж. Алынған баннер тазалау кезегінде (removed)', $$exists (select 1 from public.guild_media_cleanup where object_path = 'guilds/' || pg_temp.gid('test-g1') || '/banner-dddddddddddddddd.webp' and reason = 'removed')$$);
select pg_temp.fails('11з. Кезекке ../ жолы қойылмайды', $$select public.a782_media_cleanup_enqueue('guilds/' || pg_temp.gid('test-g1') || '/../x/logo-ffffffffffffffff.png', 'rejected', 0)$$, '23514');
select pg_temp.fails('11и. Кезекке рұқсатсыз себеп қойылмайды', $$select public.a782_media_cleanup_enqueue('guilds/' || pg_temp.gid('test-g1') || '/logo-ffffffffffffffff.png', 'replaced', 0)$$, '22023');
select pg_temp.ok('11к. Қабылданбаған жаңа файл кезекке қойылады', $$select public.a782_media_cleanup_enqueue('guilds/' || pg_temp.gid('test-g1') || '/logo-ffffffffffffffff.png', 'rejected', 0)$$);
select pg_temp.ok('11л. Қолданыстағы логотип кезекке түсті (белгісіз нәтиже сценарийі)', $$select public.a782_media_cleanup_enqueue(substr((select logo_url from public.guilds where id = pg_temp.gid('test-g1')), length(public.a782_media_prefix()) + 1), 'uncertain', 0)$$);
create temp table t_claim on commit drop as select public.a782_media_cleanup_claim(100) as v;
select pg_temp.is_true('11м. Қолданыстағы файл өшіруге берілмейді және кезектен алынады', $$not exists (select 1 from public.guild_media_cleanup c join public.guilds g on g.id = pg_temp.gid('test-g1') where g.logo_url like '%/' || c.object_path) and position((select substr(logo_url, length(public.a782_media_prefix()) + 1) from public.guilds where id = pg_temp.gid('test-g1')) in (select v::text from t_claim)) = 0$$);
select pg_temp.is_true('11н. Мерзімі жеткен файлдар беріледі, жалға алынады', $$jsonb_array_length((select v from t_claim)) >= 3 and not exists (select 1 from public.guild_media_cleanup where state = 'pending' and attempts = 0 and next_attempt_at <= now())$$);
select pg_temp.is_true('11о. Жалға алынғандар қайта берілмейді', $$jsonb_array_length(public.a782_media_cleanup_claim(100)) = 0$$);
select pg_temp.ok('11п. Сәтсіз өшіру тіркеледі', $$select public.a782_media_cleanup_result(((select v from t_claim)->0->>'id')::bigint, false, 'storage 500')$$);
select pg_temp.is_true('11р. Сәтсіздіктен кейін кідіріс және қате мәтіні', $$exists (select 1 from public.guild_media_cleanup where id = ((select v from t_claim)->0->>'id')::bigint and state = 'pending' and last_error = 'storage 500' and next_attempt_at > now())$$);
select pg_temp.ok('11с. Сәтті өшіру', $$select public.a782_media_cleanup_result(((select v from t_claim)->1->>'id')::bigint, true, null)$$);
select pg_temp.is_true('11т. Сәтті өшірілген жазба кезектен шықты', $$not exists (select 1 from public.guild_media_cleanup where id = ((select v from t_claim)->1->>'id')::bigint)$$);
update public.guild_media_cleanup set attempts = 12 where id = ((select v from t_claim)->2->>'id')::bigint;
select pg_temp.ok('11у. 12-сәтсіздік тіркеледі', $$select public.a782_media_cleanup_result(((select v from t_claim)->2->>'id')::bigint, false, 'x')$$);
select pg_temp.is_true('11ф. 12 сәтсіздіктен кейін failed (шексіз қайталанбайды)', $$(select state from public.guild_media_cleanup where id = ((select v from t_claim)->2->>'id')::bigint) = 'failed'$$);
select pg_temp.fails('11ф1. Өшіру кезегіндегі файлды қайта тіркеуге болмайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/' || (select object_path from public.guild_media_cleanup where id = ((select v from t_claim)->0->>'id')::bigint))$$, '23514');
update public.guild_media_cleanup set attempts = 12, next_attempt_at = now() - interval '1 minute' where id = ((select v from t_claim)->0->>'id')::bigint;
select pg_temp.ok('11ф2а. Claim', $$select public.a782_media_cleanup_claim(100)$$);
select pg_temp.is_true('11ф2. Жұмысшы құласа да 12 талпыныстан кейін failed (claim кезінде)', $$(select state from public.guild_media_cleanup where id = ((select v from t_claim)->0->>'id')::bigint) = 'failed'$$);
select pg_temp.ok('11ф3. Мерзімі өткен жұмысшының нәтижесі еленбейді', $$select public.a782_media_cleanup_result(((select v from t_claim)->0->>'id')::bigint, false, 'кеш')$$);
select pg_temp.is_true('11ф4. Ескі нәтиже жазбаны өзгертпеді', $$(select last_error from public.guild_media_cleanup where id = ((select v from t_claim)->0->>'id')::bigint) <> 'кеш'$$);
select pg_temp.fails('11х. Шек 100-ден аспайды', $$select public.a782_media_cleanup_claim(1000)$$, '22023');
select pg_temp.denied('11ц. anon кезекті оқи алмайды', 'anon', $$select * from public.guild_media_cleanup$$);
select pg_temp.denied('11ч. authenticated баптауды оқи алмайды', 'authenticated', $$select * from public.a782_settings$$);
select pg_temp.denied('11ш. anon кезек функциясын шақыра алмайды', 'anon', $$select public.a782_media_cleanup_claim(1)$$);
select pg_temp.ok('11щ. Баптауды алып тастау (тест)', $$delete from public.a782_settings where key = 'storage_origin'$$);
select pg_temp.fails('11ы. Storage мекенжайы бапталмаса сурет орнатылмайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-eeeeeeeeeeeeeeee.png')$$, '55000');
select pg_temp.ok('11і. Суретті алып тастау баптаусыз да жұмыс істейді', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', null)$$);

select pg_temp.is_true('12а. 6 негізгі ойын бар, әдепкі бөлім — Free Fire', $$(select string_agg(slug, ',' order by sort_order, name) from public.games where slug in ('free-fire','brawl-stars','roblox','minecraft','clash-of-clans','standoff-2')) = 'free-fire,brawl-stars,roblox,minecraft,clash-of-clans,standoff-2' and (select slug from public.games where status = 'active' order by sort_order, name limit 1) = 'free-fire'$$);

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
