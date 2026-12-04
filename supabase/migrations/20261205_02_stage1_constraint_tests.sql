-- =====================================================================
-- A782 — 1-кезең: ШЕКТЕУЛЕР ТЕСТІ (тек DRY_RUN ішінде орындалады)
-- Уақытша тест деректерін жасап, ережелердің нақты жұмыс істейтінін тексереді.
-- Соңында әдейі қате шығарылады: транзакция ешқашан сақталмайды.
-- =====================================================================
create temp table t_results (n serial, name text, ok boolean, detail text) on commit drop;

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

-- Тест ID-лері: a1–a5 аккаунттар, g1–g3 гильдиялар, t1 турнир, r1/r3 тіркеулер
select pg_temp.ok('0. Тест аккаунттары', $$insert into public.accounts (id, telegram_id, display_name) values
  ('00000000-0000-4000-8000-0000000000a1', -990000000001, 'Test A1'),
  ('00000000-0000-4000-8000-0000000000a2', -990000000002, 'Test A2'),
  ('00000000-0000-4000-8000-0000000000a3', -990000000003, 'Test A3'),
  ('00000000-0000-4000-8000-0000000000a4', -990000000004, 'Test A4'),
  ('00000000-0000-4000-8000-0000000000a5', -990000000005, 'Test A5'),
  ('00000000-0000-4000-8000-0000000000a6', -990000000006, 'Test A6'),
  ('00000000-0000-4000-8000-0000000000a7', -990000000007, 'Test A7')$$);
select pg_temp.ok('0. Тест гильдиялары (2 × Free Fire, 1 × Standoff 2)', $$insert into public.guilds (id, slug, name, game) values
  ('00000000-0000-4000-8000-0000000000b1', 'test-g1', 'Test G1', 'Free Fire'),
  ('00000000-0000-4000-8000-0000000000b2', 'test-g2', 'Test G2', 'Free Fire'),
  ('00000000-0000-4000-8000-0000000000b3', 'test-g3', 'Test G3', 'Standoff 2')$$);
select pg_temp.ok('0. Гильдиялар одаққа қосылады', $$insert into public.guild_alliance_memberships (guild_id) values
  ('00000000-0000-4000-8000-0000000000b1'), ('00000000-0000-4000-8000-0000000000b2'), ('00000000-0000-4000-8000-0000000000b3')$$);
select pg_temp.ok('0. G1: басшы A1, мүше A2', $$insert into public.guild_members (guild_id, account_id, role) values
  ('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a1', 'leader'),
  ('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a2', 'member')$$);
select pg_temp.ok('0. G2 басшысы A6, G3 басшысы A7', $$insert into public.guild_members (guild_id, account_id, role) values
  ('00000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000a6', 'leader'),
  ('00000000-0000-4000-8000-0000000000b3', '00000000-0000-4000-8000-0000000000a7', 'leader')$$);
select pg_temp.ok('0. Логотип, баннер және түс сақталады', $$update public.guilds set logo_url = 'https://example.com/l.png', banner_url = 'https://example.com/b.png', accent_color = '#E11D48' where id = '00000000-0000-4000-8000-0000000000b1'$$);
select pg_temp.fails('0. Түс тек #RRGGBB форматында', $$update public.guilds set accent_color = 'red' where id = '00000000-0000-4000-8000-0000000000b1'$$, '23514');
select pg_temp.fails('0. Баннер тек https сілтемесі', $$update public.guilds set banner_url = 'http://example.com/b.png' where id = '00000000-0000-4000-8000-0000000000b1'$$, '23514');
select pg_temp.ok_now('0. Бастапқы күй commit-ке жарамды (әр белсенді гильдияда басшы бар)', $$select 1$$);
select pg_temp.is_true('0. Мүшенің ойыны гильдиядан автоматты алынды', $$(select game from public.guild_members where account_id = '00000000-0000-4000-8000-0000000000a2') = 'Free Fire'$$);

-- 1. Бір ойын бойынша екі гильдия
select pg_temp.fails('1а. Бір ойында екінші гильдияға кіру тоқтатылды', $$insert into public.guild_members (guild_id, account_id) values ('00000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000a2')$$, '23505');
select pg_temp.ok('1б. Басқа ойындағы гильдияға кіруге болады', $$insert into public.guild_members (guild_id, account_id) values ('00000000-0000-4000-8000-0000000000b3', '00000000-0000-4000-8000-0000000000a2')$$);

-- 2. Екі басшы, бірнеше орынбасар
select pg_temp.fails('2а. Бір гильдияда екінші басшы тоқтатылды', $$insert into public.guild_members (guild_id, account_id, role) values ('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a3', 'leader')$$, '23505');
select pg_temp.ok('2б. Бірнеше орынбасар болады', $$insert into public.guild_members (guild_id, account_id, role) values
  ('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a3', 'deputy'),
  ('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a4', 'deputy')$$);
select pg_temp.fails('2в. Ескі officer рөлі қабылданбайды', $$insert into public.guild_members (guild_id, account_id, role) values ('00000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000a5', 'officer')$$, '23514');

-- 3. Басшылықты беру
select pg_temp.fails('3а. Мүше емес адамға басшылық берілмейді', $$select public.a782_transfer_guild_leadership('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a5', '00000000-0000-4000-8000-0000000000a1', 'guild_leader', 'тест')$$, 'P0001');
select pg_temp.fails('3б. Басшы емес адам басшылықты бере алмайды', $$select public.a782_transfer_guild_leadership('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a3', '00000000-0000-4000-8000-0000000000a2', 'guild_leader', 'тест')$$, 'P0001');
select pg_temp.fails('3в. Себепсіз ауыстыру тоқтатылды', $$select public.a782_transfer_guild_leadership('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a2', '00000000-0000-4000-8000-0000000000a1', 'guild_leader', '')$$, 'P0001');
select pg_temp.ok('3г. Басшылық A1-ден A2-ге берілді', $$select public.a782_transfer_guild_leadership('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a2', '00000000-0000-4000-8000-0000000000a1', 'guild_leader', 'тест: ауыстыру')$$);
select pg_temp.is_true('3д. A2 басшы, A1 орынбасар, басшы біреу, тарихқа жазылды', $$
  (select role from public.guild_members where guild_id = '00000000-0000-4000-8000-0000000000b1' and account_id = '00000000-0000-4000-8000-0000000000a2' and left_at is null) = 'leader'
  and (select role from public.guild_members where guild_id = '00000000-0000-4000-8000-0000000000b1' and account_id = '00000000-0000-4000-8000-0000000000a1' and left_at is null) = 'deputy'
  and (select count(*) from public.guild_members where guild_id = '00000000-0000-4000-8000-0000000000b1' and role = 'leader' and left_at is null) = 1
  and (select count(*) from public.audit_log where action = 'guild.leadership_transferred') = 1$$);

select pg_temp.ok_now('3е. Ауыстырудан кейін commit-те басшы біреу (тексеріс өтеді)', $$select 1$$);
select pg_temp.fails_now('3ж. Басшы кетсе, белсенді гильдия басшысыз қалмайды', $$update public.guild_members set left_at = now() where guild_id = '00000000-0000-4000-8000-0000000000b1' and role = 'leader' and left_at is null$$, 'P0001');
select pg_temp.fails_now('3з. Басшыны орынбасар етіп, жаңа басшысыз қалдыруға болмайды', $$update public.guild_members set role = 'deputy' where guild_id = '00000000-0000-4000-8000-0000000000b1' and role = 'leader' and left_at is null$$, 'P0001');
select pg_temp.fails_now('3и. Белсенді гильдия басшысыз құрылмайды', $$insert into public.guilds (id, slug, name, game) values ('00000000-0000-4000-8000-0000000000b4', 'test-g4', 'Test G4', 'Free Fire')$$, 'P0001');

-- 4. Турнир құрамы
select pg_temp.ok('4. Тест турнирі', $$insert into public.tournaments (id, slug, title, game, starts_at) values ('00000000-0000-4000-8000-0000000000c1', 'test-t1', 'Test Cup', 'Free Fire', now() + interval '1 day')$$);
select pg_temp.ok('4. G1 мен G2 (Free Fire) турнирге тіркелді', $$insert into public.tournament_registrations (id, tournament_id, guild_id, registered_by, status) values
  ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a2', 'approved'),
  ('00000000-0000-4000-8000-0000000000d2', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000a6', 'approved')$$);
select pg_temp.fails('4. Standoff 2 гильдиясы Free Fire турниріне тіркелмейді', $$insert into public.tournament_registrations (tournament_id, guild_id, registered_by) values ('00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b3', '00000000-0000-4000-8000-0000000000a7')$$, '23503');
select pg_temp.is_true('4. Тіркеудің ойыны турнирден алынды', $$(select string_agg(distinct game, ',') from public.tournament_registrations) = 'Free Fire'$$);
select pg_temp.fails('4а. Бір гильдия бір турнирге екі рет тіркелмейді', $$insert into public.tournament_registrations (tournament_id, guild_id, registered_by) values ('00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a2')$$, '23505');
select pg_temp.ok('4б. A2 G1 құрамында (негізгі), A3 қосалқы', $$insert into public.tournament_roster (registration_id, tournament_id, guild_id, account_id, slot) values
  ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a2', 'main'),
  ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a3', 'substitute')$$);
select pg_temp.ok('4. A3 G1-ден шықты (құрамда қалды)', $$update public.guild_members set left_at = now() where guild_id = '00000000-0000-4000-8000-0000000000b1' and account_id = '00000000-0000-4000-8000-0000000000a3' and left_at is null$$);
select pg_temp.ok('4. A3 G2-ге қосылды', $$insert into public.guild_members (guild_id, account_id) values ('00000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000a3')$$);
select pg_temp.fails('4в. Бір турнирде екі гильдияның атынан қатысу тоқтатылды', $$insert into public.tournament_roster (registration_id, tournament_id, guild_id, account_id) values ('00000000-0000-4000-8000-0000000000d2', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000a3')$$, '23505');
select pg_temp.fails('4г. Мүше емес ойыншы құрамға қосылмайды', $$insert into public.tournament_roster (registration_id, tournament_id, guild_id, account_id) values ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a5')$$, 'P0001');
select pg_temp.ok('4. A5 G3-ке (Standoff 2) мүше болды', $$insert into public.guild_members (guild_id, account_id) values ('00000000-0000-4000-8000-0000000000b3', '00000000-0000-4000-8000-0000000000a5')$$);
select pg_temp.fails('4д. Басқа гильдияның тіркеуімен қосылмайды', $$insert into public.tournament_roster (registration_id, tournament_id, guild_id, account_id) values ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b3', '00000000-0000-4000-8000-0000000000a5')$$, '23503');

-- 5–6. Одақтан шығу, қайта қосылу, нәтиже сақталуы
select pg_temp.ok('6. G1 турнирде 1-орын алды', $$insert into public.tournament_results (tournament_id, guild_id, place) values ('00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000b1', 1)$$);
select pg_temp.ok('6. G1-ге 100 рейтинг ұпайы жазылды', $$insert into public.rating_events (guild_id, kind, points, tournament_id, reason) values ('00000000-0000-4000-8000-0000000000b1', 'tournament_place', 100, '00000000-0000-4000-8000-0000000000c1', 'Тест: 1-орын')$$);
select pg_temp.is_true('6а. G1 рейтингте 100 ұпаймен', $$exists (select 1 from public.guild_ratings where guild_id = '00000000-0000-4000-8000-0000000000b1' and points = 100)$$);
select pg_temp.fails('5а. Себепсіз шығу тоқтатылды', $$update public.guild_alliance_memberships set left_at = now() where guild_id = '00000000-0000-4000-8000-0000000000b1' and left_at is null$$, '23514');
select pg_temp.ok('5б. G1 одақтан шықты', $$update public.guild_alliance_memberships set left_at = now(), leave_reason = 'Тест: шығу' where guild_id = '00000000-0000-4000-8000-0000000000b1' and left_at is null$$);
select pg_temp.is_true('5в. Шыққан G1 ағымдағы рейтингте көрінбейді', $$not exists (select 1 from public.guild_ratings where guild_id = '00000000-0000-4000-8000-0000000000b1')$$);
select pg_temp.is_true('6б. Шыққаннан кейін нәтиже мен 100 ұпай сақталды', $$(select count(*) from public.tournament_results where guild_id = '00000000-0000-4000-8000-0000000000b1') = 1
  and (select sum(points) from public.rating_events where guild_id = '00000000-0000-4000-8000-0000000000b1') = 100$$);
select pg_temp.ok('5г. G1 қайта қосылды', $$insert into public.guild_alliance_memberships (guild_id) values ('00000000-0000-4000-8000-0000000000b1')$$);
select pg_temp.fails('5д. Бір уақытта екі белсенді мүшелік тоқтатылды', $$insert into public.guild_alliance_memberships (guild_id) values ('00000000-0000-4000-8000-0000000000b1')$$, '23505');
select pg_temp.is_true('5е. Тарихта 2 жазба, рейтинг қайта көрінеді', $$(select count(*) from public.guild_alliance_memberships where guild_id = '00000000-0000-4000-8000-0000000000b1') = 2
  and exists (select 1 from public.guild_ratings where guild_id = '00000000-0000-4000-8000-0000000000b1' and points = 100)$$);
select pg_temp.fails('6в. Рейтинг жазбасын өзгерту тоқтатылды', $$update public.rating_events set points = 999$$, 'P0001');
select pg_temp.fails('6г. Рейтинг жазбасын өшіру тоқтатылды', $$delete from public.rating_events$$, 'P0001');
select pg_temp.fails('6д. Әрекеттер тарихын өшіру тоқтатылды', $$delete from public.audit_log$$, 'P0001');
select pg_temp.fails('6е. Нәтижесі бар гильдияны өшіру тоқтатылды', $$delete from public.guilds where id = '00000000-0000-4000-8000-0000000000b1'$$, '23503');

select pg_temp.fails('6ж. Бір турнир үшін орын ұпайы қайта берілмейді', $$insert into public.rating_events (guild_id, kind, points, tournament_id, reason) values ('00000000-0000-4000-8000-0000000000b1', 'tournament_place', 50, '00000000-0000-4000-8000-0000000000c1', 'Қайталау')$$, '23505');
select pg_temp.ok('6з. Қате ұпай тек жеке түзету жазбасымен өзгереді', $$insert into public.rating_events (guild_id, kind, points, tournament_id, reason) values ('00000000-0000-4000-8000-0000000000b1', 'manual_adjustment', -10, '00000000-0000-4000-8000-0000000000c1', 'Тест: түзету')$$);
select pg_temp.is_true('6и. Рейтинг: 100 − 10 = 90', $$(select points from public.guild_ratings where guild_id = '00000000-0000-4000-8000-0000000000b1') = 90$$);

-- Мәртебе
select pg_temp.fails('Себепсіз тоқтату (suspended) тоқтатылды', $$update public.guilds set status = 'suspended' where id = '00000000-0000-4000-8000-0000000000b2'$$, '23514');
select pg_temp.ok('Себебімен және мерзімімен тоқтату', $$update public.guilds set status = 'suspended', suspended_reason = 'Тест', suspended_until = now() + interval '7 days' where id = '00000000-0000-4000-8000-0000000000b2'$$);
select pg_temp.fails('Белсенді гильдияда тоқтату себебі қалмайды', $$update public.guilds set status = 'active' where id = '00000000-0000-4000-8000-0000000000b2'$$, '23514');

select pg_temp.ok_now('Тоқтатылған гильдияның басшысы кете алады', $$update public.guild_members set left_at = now() where guild_id = '00000000-0000-4000-8000-0000000000b2' and role = 'leader' and left_at is null$$);

-- 7. Рұқсатсыз кіру
select pg_temp.is_true('7. Тест anon/authenticated рөлдеріне ауыса алады', $$pg_has_role('anon', 'MEMBER') and pg_has_role('authenticated', 'MEMBER')$$);
select pg_temp.denied('7а. anon гильдияларды оқи алмайды', 'anon', $$select count(*) from public.guilds$$);
select pg_temp.denied('7б. authenticated аккаунттарды оқи алмайды', 'authenticated', $$select count(*) from public.accounts$$);
select pg_temp.denied('7в. anon гильдия қоса алмайды', 'anon', $$insert into public.guilds (slug, name, game) values ('x-hack', 'Hack', 'X')$$);
select pg_temp.denied('7г. anon рейтингті оқи алмайды', 'anon', $$select count(*) from public.guild_ratings$$);
select pg_temp.denied('7д. authenticated тарихты оқи алмайды', 'authenticated', $$select count(*) from public.audit_log$$);
select pg_temp.denied('7е. anon басшылықты ауыстыра алмайды', 'anon', $$select public.a782_transfer_guild_leadership('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000a2', 'owner', 'hack')$$);
select pg_temp.denied('7ж. authenticated құрамды өзгерте алмайды', 'authenticated', $$delete from public.tournament_roster$$);
select pg_temp.is_true('7з. 13 жаңа кестенің бәрінде RLS қосулы', $$(select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind = 'r' and c.relrowsecurity and c.relname in ('accounts', 'guilds', 'guild_alliance_memberships',
  'guild_members', 'guild_applications', 'tournaments', 'tournament_registrations', 'tournament_roster', 'tournament_results',
  'rating_events', 'news', 'complaints', 'audit_log')) = 13$$);
select pg_temp.is_true('7и. claim_daily_cosmetic search_path бекітілді', $$exists (select 1 from pg_proc where proname = 'claim_daily_cosmetic' and array_to_string(proconfig, ',') like '%search_path=%')$$);

-- 8. Сервердің (service_role) құқықтары — нәтижесі кері қайтарылады
select pg_temp.is_true('8. Тест service_role рөліне ауыса алады', $$pg_has_role('service_role', 'MEMBER')$$);
select pg_temp.as_role('8а. service_role аккаунттарды оқиды', 'service_role', $$select count(*) from public.accounts$$);
select pg_temp.as_role_steps('8б. service_role гильдия мен басшыны бір транзакцияда қосады (commit тексерісі өтеді)', 'service_role', array[
  $$insert into public.guilds (id, slug, name, game) values ('00000000-0000-4000-8000-0000000000b9', 'test-g9', 'Test G9', 'Free Fire')$$,
  $$insert into public.guild_alliance_memberships (guild_id) values ('00000000-0000-4000-8000-0000000000b9')$$,
  $$insert into public.guild_members (guild_id, account_id, role) values ('00000000-0000-4000-8000-0000000000b9', '00000000-0000-4000-8000-0000000000a5', 'leader')$$]);
select pg_temp.as_role_steps('8б2. service_role басшысыз белсенді гильдия құра алмайды', 'service_role', array[
  $$insert into public.guilds (id, slug, name, game) values ('00000000-0000-4000-8000-0000000000b8', 'test-g8', 'Test G8', 'Free Fire')$$], 'P0001');
select pg_temp.as_role('8в. service_role мүшені өзгертеді', 'service_role', $$update public.guild_members set role = 'deputy' where guild_id = '00000000-0000-4000-8000-0000000000b1' and account_id = '00000000-0000-4000-8000-0000000000a4'$$);
select pg_temp.as_role('8г. service_role рейтингке жазады', 'service_role', $$insert into public.rating_events (guild_id, kind, points, reason) values ('00000000-0000-4000-8000-0000000000b1', 'manual_adjustment', 5, 'Тест: service_role')$$);
select pg_temp.as_role('8д. service_role тарихқа жазады', 'service_role', $$insert into public.audit_log (actor_kind, action, entity_type) values ('system', 'test.service_role', 'test')$$);
select pg_temp.as_role('8е. service_role басшылықты ауыстырады', 'service_role', $$select public.a782_transfer_guild_leadership('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000a2', 'owner', 'Тест: service_role')$$);
select pg_temp.as_role('8ж. service_role рейтинг көрінісін оқиды', 'service_role', $$select count(*) from public.guild_ratings$$);
select pg_temp.as_role_steps('8з. service_role журналды өзгерте алмайды', 'service_role', array[$$update public.audit_log set action = 'x'$$], '42501');
select pg_temp.as_role_steps('8и. service_role журналды өшіре алмайды', 'service_role', array[$$delete from public.rating_events$$], '42501');

-- 9. claim_daily_cosmetic search_path өзгергеннен кейін (сынақ telegram_id; кері қайтарылады)
select pg_temp.is_true('9. Сынақ ID-і (теріс сан) нақты аккаунттардың ешқайсысында жоқ', $$not exists (select 1 from public.users where telegram_id = -990000000099)
  and not exists (select 1 from public.cosmetic_tokens where telegram_id = -990000000099)$$);
select pg_temp.ok('9. Сынақ пайдаланушысы', $$insert into public.users (telegram_id, username, display_name, tokens) values (-990000000099, '@a782_test', 'A782 Test', 0)$$);
select pg_temp.is_true('9а. Бірінші алу: +5', $$(select claimed and balance = 5 from public.claim_daily_cosmetic(-990000000099))$$);
select pg_temp.is_true('9б. Сол күні екінші рет берілмейді', $$(select not claimed and balance = 5 from public.claim_daily_cosmetic(-990000000099))$$);
select pg_temp.as_role('9в. Сервер (service_role) шақыра алады', 'service_role', $$select * from public.claim_daily_cosmetic(-990000000099)$$);
select pg_temp.denied('9г. anon шақыра алмайды', 'anon', $$select * from public.claim_daily_cosmetic(-990000000099)$$);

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
