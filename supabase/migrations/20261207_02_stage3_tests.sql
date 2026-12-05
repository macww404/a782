-- =====================================================================
-- A782 — 3-кезең: ТЕСТТЕР (тек DRY_RUN ішінде; соңында әдейі қате — ештеңе сақталмайды)
-- Тест Telegram ID-лері: 999999990000101…112. Басында базада жоқ екені тексеріледі.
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

-- ===================== 3-кезең тесттері =====================
create function pg_temp.tid(p text) returns uuid language sql as $f$ select id from public.tournaments where slug = p $f$;
create function pg_temp.reg(p_t text, p_g text) returns uuid language sql as $f$
  select id from public.tournament_registrations where tournament_id = pg_temp.tid(p_t) and guild_id = pg_temp.gid(p_g) order by created_at desc, id limit 1 $f$;
create function pg_temp.join_guild(n int, g text) returns void language plpgsql as $f$
begin
  perform public.a782_ensure_account(999999990000000 + n, 'Player ' || n, null);
  perform public.a782_apply_to_guild(pg_temp.acc(n), pg_temp.gid(g), '');
  perform public.a782_decide_application(null, 'owner', pg_temp.app(n, g), true);
end $f$;

select pg_temp.is_true('0. Тест Telegram ID-лері базада жоқ (101–112)', $$not exists (select 1 from public.accounts where telegram_id between 999999990000101 and 999999990000112)$$);
select pg_temp.ok('0а. Тест ойындары', $$insert into public.games (slug, name, sort_order) values ('test3-ff', 'Test3 FF', 9000), ('test3-so', 'Test3 SO', 9001)$$);
select pg_temp.ok('0б. Гильдиялар: F1, F2, F3 (Test3 FF), S1 (Test3 SO)', $$select public.a782_create_guild(null, 'test3-f1', 'Test3 F1', 'Test3 FF', '', '', '', 999999990000101, 'L101', ''),
  public.a782_create_guild(null, 'test3-f2', 'Test3 F2', 'Test3 FF', '', '', '', 999999990000102, 'L102', ''),
  public.a782_create_guild(null, 'test3-f3', 'Test3 F3', 'Test3 FF', '', '', '', 999999990000107, 'L107', ''),
  public.a782_create_guild(null, 'test3-s1', 'Test3 S1', 'Test3 SO', '', '', '', 999999990000103, 'L103', '')$$);
select pg_temp.ok('0в. Мүшелер: 104,105 → F1; 106 → F2; 108 → F3; 104 → S1 (басқа ойын)', $$select pg_temp.join_guild(104, 'test3-f1'), pg_temp.join_guild(105, 'test3-f1'), pg_temp.join_guild(106, 'test3-f2'), pg_temp.join_guild(108, 'test3-f3'), pg_temp.join_guild(104, 'test3-s1')$$);

-- А. Ойындар арасындағы шекара
select pg_temp.is_true('А1. Бір ойыншы әртүрлі ойындардың гильдияларында бола алады', $$(select count(*) from public.guild_members where account_id = pg_temp.acc(104) and left_at is null) = 2$$);
select pg_temp.fails('А2. Бір ойын бойынша екінші гильдияға кіре алмайды', $$select public.a782_apply_to_guild(pg_temp.acc(104), pg_temp.gid('test3-f2'), ''), public.a782_decide_application(null, 'owner', pg_temp.app(104, 'test3-f2'), true)$$, '23505');
select pg_temp.fails('А3. Гильдияның ойынын басқа ойынға ауыстыруға болмайды', $$update public.guilds set game = 'Test3 SO' where slug = 'test3-f1'$$, '23514');
select pg_temp.ok('А4. Ойынның атауын өзгерту каскадпен өтеді', $$update public.games set name = 'Test3 FF R' where slug = 'test3-ff'$$);
select pg_temp.is_true('А5. Атау өзгергенде гильдия мен мүшелер сол ойында қалды', $$(select game from public.guilds where slug = 'test3-f1') = 'Test3 FF R' and not exists (select 1 from public.guild_members where guild_id = pg_temp.gid('test3-f1') and game <> 'Test3 FF R')$$);
select pg_temp.ok('А6. Атауды қайтару', $$update public.games set name = 'Test3 FF' where slug = 'test3-ff'$$);

-- Б. Турнир құру және мәртебе
select pg_temp.ok('Б1. Иесі турнир құрады (жоба)', $$select public.a782_admin_save_tournament(null, null, 'test3-cup', 'Test3 Cup', 'test3-ff', 'Сипат', 'Ереже', 'Жүлде', 2, 2, 3, 1, null, null, now() + interval '1 day', null)$$);
select pg_temp.fails('Б2. Белгісіз ойынмен турнир құрылмайды', $$select public.a782_admin_save_tournament(null, null, 'test3-x', 'Test3 X', 'no-such-game', '', '', '', null, 1, 5, 2, null, null, now() + interval '1 day', null)$$, 'P0002');
select pg_temp.fails('Б3. Құрам шегі min > max қабылданбайды', $$select public.a782_admin_save_tournament(null, null, 'test3-y', 'Test3 Y', 'test3-ff', '', '', '', null, 5, 2, 0, null, null, now() + interval '1 day', null)$$, '23514');
select pg_temp.is_true('Б4. Жоба ашық тізімде жоқ', $$jsonb_array_length(public.a782_tournament_list('test3-ff')) = 0$$);
select pg_temp.fails('Б5. Жобаға тіркелуге болмайды', $$select public.a782_register_guild(pg_temp.acc(101), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f1'))$$, 'P0002');
select pg_temp.fails('Б6. Тікелей аяқтауға болмайды', $$select public.a782_admin_set_tournament_status(null, pg_temp.tid('test3-cup'), 'finished')$$, 'P0001');
select pg_temp.ok('Б7. Тіркеуді ашу', $$select public.a782_admin_set_tournament_status(null, pg_temp.tid('test3-cup'), 'registration')$$);
select pg_temp.fails('Б8. Турнирдің ойынын ауыстыруға болмайды', $$update public.tournaments set game = 'Test3 SO' where slug = 'test3-cup'$$, '23514');

-- В. Тіркеу
select pg_temp.fails('В1. Басқа ойынның гильдиясы тіркелмейді', $$select public.a782_register_guild(pg_temp.acc(103), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-s1'))$$, '23514');
select pg_temp.fails('В2. Тікелей енгізуде де ойын сәйкестігі FK-мен тексеріледі', $$insert into public.tournament_registrations (tournament_id, guild_id, game, registered_by) values (pg_temp.tid('test3-cup'), pg_temp.gid('test3-s1'), 'Test3 SO', pg_temp.acc(103))$$, '23503');
select pg_temp.fails('В3. Бөтен басшы тіркей алмайды', $$select public.a782_register_guild(pg_temp.acc(103), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f1'))$$, '42501');
select pg_temp.ok('В4. F1, F2, F3 тіркеледі', $$select public.a782_register_guild(pg_temp.acc(101), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f1')),
  public.a782_register_guild(pg_temp.acc(102), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f2')),
  public.a782_register_guild(pg_temp.acc(107), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f3'))$$);
select pg_temp.fails('В5. Қайта тіркеу', $$select public.a782_register_guild(pg_temp.acc(101), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f1'))$$, '23505');

-- Г. Құрам
select pg_temp.fails('Г1. Басқа гильдияның мүшесі құрамға кірмейді', $$select public.a782_set_roster(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101), pg_temp.acc(106)], '{}')$$, '23514');
select pg_temp.fails('Г2. Қайталанған ойыншы', $$select public.a782_set_roster(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101), pg_temp.acc(104)], array[pg_temp.acc(104)])$$, '22023');
select pg_temp.fails('Г3. Негізгі құрам шектен аз', $$select public.a782_set_roster(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101)], '{}')$$, '22023');
select pg_temp.fails('Г4. Қосалқы шектен көп', $$select public.a782_set_roster(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101), pg_temp.acc(104)], array[pg_temp.acc(105), pg_temp.acc(102)])$$, '22023');
select pg_temp.fails('Г5. Бөтен басшы құрамды өзгерте алмайды', $$select public.a782_set_roster(pg_temp.acc(102), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101), pg_temp.acc(104)], '{}')$$, '42501');
select pg_temp.ok('Г6. F1 құрамы: 101, 104 + қосалқы 105', $$select public.a782_set_roster(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101), pg_temp.acc(104)], array[pg_temp.acc(105)])$$);
select pg_temp.ok('Г7. Құрамды ауыстыру ескісін алып тастайды', $$select public.a782_set_roster(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'), array[pg_temp.acc(101), pg_temp.acc(104)], array[pg_temp.acc(105)])$$);
select pg_temp.is_true('Г8. Белсенді құрамда дәл 3 адам', $$(select count(*) from public.tournament_roster where registration_id = pg_temp.reg('test3-cup', 'test3-f1') and removed_at is null) = 3$$);
select pg_temp.ok('Г9. Гильдиядан шыққан 105 құрамнан автоматты алынады', $$select public.a782_manage_member(pg_temp.acc(101), 'guild_leader', pg_temp.gid('test3-f1'), pg_temp.acc(105), 'remove', 'Тест шығару')$$);
select pg_temp.is_true('Г10. 105 құрамда жоқ', $$not exists (select 1 from public.tournament_roster where account_id = pg_temp.acc(105) and removed_at is null)$$);

-- Д. Иесінің шешімі және орын саны
select pg_temp.ok('Д1. Құрамсыз F2 қабылданады (құрам міндетті емес)', $$select public.a782_admin_decide_registration(null, pg_temp.reg('test3-cup', 'test3-f2'), true)$$);
select pg_temp.ok('Д2. F1 қабылданады', $$select public.a782_admin_decide_registration(null, pg_temp.reg('test3-cup', 'test3-f1'), true)$$);
select pg_temp.ok('Д3. F3 құрамы (міндетті емес, бірақ сақталады)', $$select public.a782_set_roster(pg_temp.acc(107), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f3'), array[pg_temp.acc(107), pg_temp.acc(108)], '{}')$$);
select pg_temp.is_true('Д4. F2 құрамсыз қабылданған', $$(select status from public.tournament_registrations where id = pg_temp.reg('test3-cup', 'test3-f2')) = 'approved' and not exists (select 1 from public.tournament_roster where registration_id = pg_temp.reg('test3-cup', 'test3-f2') and removed_at is null)$$);
select pg_temp.fails('Д5. Орын қалмаса (max 2) F3 қабылданбайды', $$select public.a782_admin_decide_registration(null, pg_temp.reg('test3-cup', 'test3-f3'), true)$$, 'P0001');
select pg_temp.ok('Д5а. Иесі F3-ті қабылдамайды', $$select public.a782_admin_decide_registration(null, pg_temp.reg('test3-cup', 'test3-f3'), false)$$);
select pg_temp.is_true('Д5б. Қабылданбаған F3 құрамы босатылды', $$not exists (select 1 from public.tournament_roster where registration_id = pg_temp.reg('test3-cup', 'test3-f3') and removed_at is null)$$);
select pg_temp.fails('Д6. Шектен аз max_guilds қойылмайды', $$select public.a782_admin_save_tournament(null, pg_temp.tid('test3-cup'), 'test3-cup', 'Test3 Cup', 'test3-ff', '', '', '', 1, 2, 3, 1, null, null, now() + interval '1 day', null)$$, 'P0001');

-- Е. Басталу және нәтиже
select pg_temp.ok('Е1. Турнир басталады', $$select public.a782_admin_set_tournament_status(null, pg_temp.tid('test3-cup'), 'ongoing')$$);
select pg_temp.is_true('Е2. Шешімсіз F3 автоматты қабылданбады', $$(select status from public.tournament_registrations where id = pg_temp.reg('test3-cup', 'test3-f3')) = 'rejected'$$);
select pg_temp.fails('Е3. Басталғаннан кейін тіркелмейді', $$select public.a782_register_guild(pg_temp.acc(107), 'guild_leader', pg_temp.tid('test3-cup'), pg_temp.gid('test3-f3'))$$, 'P0001');
select pg_temp.fails('Е4. Басталғаннан кейін қайтарып алынбайды', $$select public.a782_withdraw_registration(pg_temp.acc(101), 'guild_leader', pg_temp.reg('test3-cup', 'test3-f1'))$$, 'P0001');
select pg_temp.fails('Е5. Нәтижеде басқа ойынның гильдиясы — тоқтатылады', $$select public.a782_admin_record_results(null, pg_temp.tid('test3-cup'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test3-s1'), 'place', 1)))$$, '23514');
select pg_temp.fails('Е6. Нәтижеде қабылданбаған гильдия — тоқтатылады', $$select public.a782_admin_record_results(null, pg_temp.tid('test3-cup'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test3-f3'), 'place', 1)))$$, '23514');
select pg_temp.fails('Е7. Қайталанған орын', $$select public.a782_admin_record_results(null, pg_temp.tid('test3-cup'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test3-f1'), 'place', 1), jsonb_build_object('guild_id', pg_temp.gid('test3-f2'), 'place', 1)))$$, '22023');
select pg_temp.fails('Е8. Тікелей енгізуде басқа ойынның гильдиясы FK-мен тоқтатылады', $$insert into public.tournament_results (tournament_id, guild_id, game, place) values (pg_temp.tid('test3-cup'), pg_temp.gid('test3-s1'), 'Test3 SO', 9)$$, '23503');
select pg_temp.ok('Е9. Нәтиже: F1 — 1, F2 — 2', $$select public.a782_admin_record_results(null, pg_temp.tid('test3-cup'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test3-f1'), 'place', 1), jsonb_build_object('guild_id', pg_temp.gid('test3-f2'), 'place', 2)))$$);
select pg_temp.is_true('Е10. Турнир аяқталды, нәтиже ойынмен сақталды', $$(select status from public.tournaments where id = pg_temp.tid('test3-cup')) = 'finished' and (select count(*) from public.tournament_results where tournament_id = pg_temp.tid('test3-cup') and game = 'Test3 FF') = 2$$);
select pg_temp.fails('Е11. Аяқталған турнирді болдырмауға болмайды', $$select public.a782_admin_set_tournament_status(null, pg_temp.tid('test3-cup'), 'cancelled')$$, 'P0001');
select pg_temp.is_true('Е12. Нәтиже енгізу ұпай бермейді (формула бекітілмеген)', $$not exists (select 1 from public.rating_events where tournament_id = pg_temp.tid('test3-cup'))$$);

-- Ж. Рейтинг формуласы: тек иесі бекіткеннен кейін
select pg_temp.fails('Ж1. Формуласыз ұпай берілмейді', $$select public.a782_admin_award_tournament_rating(null, pg_temp.tid('test3-cup'))$$, 'P0001');
select pg_temp.fails('Ж2. Өсетін орын кестесі қабылданбайды', $$select public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[10,20],"participation":1,"min_guilds":2}', '')$$, '23514');
select pg_temp.fails('Ж3. Артық кілт қабылданбайды', $$select public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[20,10],"participation":1,"min_guilds":2,"bonus":5}', '')$$, '23514');
select pg_temp.fails('Ж3а. match_win шектен тыс', $$select public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[20,10],"participation":1,"min_guilds":2,"match_win":1001}', '')$$, '23514');
select pg_temp.fails('Ж4. Бөлшек ұпай қабылданбайды', $$select public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[20.5,10],"participation":1,"min_guilds":2}', '')$$, '23514');
select pg_temp.ok('Ж5. Жоба нұсқасы сақталады (v1)', $$select public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[100,60],"participation":10,"min_guilds":2}', 'Тест')$$);
select pg_temp.fails('Ж6. Жоба нұсқасымен ұпай берілмейді', $$select public.a782_admin_award_tournament_rating(null, pg_temp.tid('test3-cup'))$$, 'P0001');
select pg_temp.ok('Ж7. Иесі бекітеді', $$select public.a782_admin_approve_rating_formula(null, (select id from public.rating_formulas where game = 'Test3 FF' and version = 1))$$);
select pg_temp.is_true('Ж8. Ұпай беріледі: 2 орын + 2 қатысу', $$public.a782_admin_award_tournament_rating(null, pg_temp.tid('test3-cup')) = 4$$);
select pg_temp.fails('Ж9. Қайта берілмейді', $$select public.a782_admin_award_tournament_rating(null, pg_temp.tid('test3-cup'))$$, 'P0001');
select pg_temp.is_true('Ж10. Оқиғалар осы ойынмен және формуламен жазылды', $$(select count(*) from public.rating_events where tournament_id = pg_temp.tid('test3-cup') and game = 'Test3 FF' and formula_id is not null) = 4$$);
select pg_temp.ok('Ж11. Екінші нұсқа бекітілгенде біріншісі retired', $$select public.a782_admin_approve_rating_formula(null, public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[50],"participation":0,"min_guilds":3}', ''))$$);
select pg_temp.is_true('Ж12. Бір ойында бір ғана бекітілген формула', $$(select string_agg(version || status, ',' order by version) from public.rating_formulas where game = 'Test3 FF') = '1retired,2approved'$$);

-- З. Тәуелсіз рейтинг
select pg_temp.fails('З1. Басқа ойынның гильдиясына осы ойынның рейтингі жазылмайды (FK)', $$insert into public.rating_events (guild_id, game, kind, points, reason) values (pg_temp.gid('test3-s1'), 'Test3 FF', 'manual_adjustment', 5, 'Тест')$$, '23503');
select pg_temp.fails('З2. Басқа ойынның турниріне байланған оқиға жазылмайды (FK)', $$insert into public.rating_events (guild_id, game, kind, points, tournament_id, reason) values (pg_temp.gid('test3-s1'), 'Test3 SO', 'participation', 5, pg_temp.tid('test3-cup'), 'Тест')$$, '23503');
select pg_temp.ok('З3. S1-ге өз ойынында 500 ұпай', $$insert into public.rating_events (guild_id, game, kind, points, reason) values (pg_temp.gid('test3-s1'), 'Test3 SO', 'manual_adjustment', 500, 'Тест түзету')$$);
select pg_temp.is_true('З4. FF рейтингі: тек F1 (110) және F2 (70); S1 жоқ', $$(select string_agg((e->>'slug') || ':' || (e->>'points') || ':' || (e->>'rank'), ',' order by (e->>'rank')::int) from jsonb_array_elements(public.a782_game_rating('test3-ff')->'entries') e) = 'test3-f1:110:1,test3-f2:70:2'$$);
select pg_temp.is_true('З5. SO рейтингі: тек S1, FF ұпайлары әсер етпеді', $$(select string_agg((e->>'slug') || ':' || (e->>'points'), ',') from jsonb_array_elements(public.a782_game_rating('test3-so')->'entries') e) = 'test3-s1:500'$$);
select pg_temp.is_true('З6. Ұпайсыз F3 рейтингте жоқ (жалған нөл орындар көрсетілмейді)', $$position('test3-f3' in public.a782_game_rating('test3-ff')::text) = 0$$);
select pg_temp.is_true('З7. Каталогта тек осы ойынның гильдиялары, ұпай осы ойыннан', $$(select string_agg((g->>'slug') || ':' || (g->>'points'), ',' order by g->>'slug') from jsonb_array_elements(public.a782_game_guilds('test3-ff')->'guilds') g) = 'test3-f1:110,test3-f2:70,test3-f3:0'$$);
select pg_temp.is_true('З8. SO каталогында FF гильдиясы жоқ', $$(select string_agg(g->>'slug', ',') from jsonb_array_elements(public.a782_game_guilds('test3-so')->'guilds') g) = 'test3-s1'$$);
select pg_temp.ok('З9. F2-ге 8 күн бұрынғы ескі ұпай (орын өзгерісін тексеру)', $$insert into public.rating_events (guild_id, game, kind, points, reason, created_at) values (pg_temp.gid('test3-f2'), 'Test3 FF', 'manual_adjustment', 1000, 'Ескі түзету', now() - interval '8 days')$$);
select pg_temp.is_true('З10. Орын өзгерісі: F2 бұрын да 1 (0), F1 жаңа (null)', $$(select string_agg((e->>'slug') || ':' || (e->>'rank') || ':' || coalesce(e->>'prev_rank', '-') || ':' || coalesce(e->>'change', '-'), ',' order by (e->>'rank')::int) from jsonb_array_elements(public.a782_game_rating('test3-ff')->'entries') e) = 'test3-f2:1:1:0,test3-f1:2:-:-'$$);
select pg_temp.is_true('З11. Ойындар тізімі: тест ойындары, FF формуласы v2', $$exists (select 1 from jsonb_array_elements(public.a782_game_list()) g where g->>'slug' = 'test3-ff' and (g->>'formula_version')::int = 2 and (g->>'guilds')::int = 3 and (g->>'tournaments')::int = 1)$$);
select pg_temp.fails('З12. Мұрағаттағы/жоқ ойынның рейтингі', $$select public.a782_game_rating('no-such-game')$$, 'P0002');

-- И. Оқу беттері және құпиялылық
select pg_temp.is_true('И1. Турнир беті: F1 басшысы өз құрамын көреді, Telegram ID жоқ', $$(public.a782_tournament_detail('test3-cup', pg_temp.acc(101))->'my'->'guild'->>'slug') = 'test3-f1' and position('99999999000' in public.a782_tournament_detail('test3-cup', pg_temp.acc(101))::text) = 0$$);
select pg_temp.is_true('И2. Басқа ойынның басшысына «my» блогы берілмейді', $$public.a782_tournament_detail('test3-cup', pg_temp.acc(103))->'my' = 'null'::jsonb$$);
select pg_temp.is_true('И3. Нәтиже мен «ұпай берілді» белгісі көрінеді', $$jsonb_array_length(public.a782_tournament_detail('test3-cup', null)->'results') = 2 and (public.a782_tournament_detail('test3-cup', null)->>'rating_awarded')::boolean$$);
select pg_temp.is_true('И4. Иесінің панелі: тіркеулер мен формулалар', $$jsonb_array_length(public.a782_admin_tournaments('test3-ff')->'tournaments'->0->'registrations') = 3 and jsonb_array_length(public.a782_admin_tournaments('test3-ff')->'formulas') = 2$$);
select pg_temp.denied('И5. anon рейтинг функциясын шақыра алмайды', 'anon', $$select public.a782_game_rating('test3-ff')$$);
select pg_temp.denied('И6. authenticated формулаларды оқи алмайды', 'authenticated', $$select * from public.rating_formulas$$);
select pg_temp.denied('И7. authenticated турнир құра алмайды', 'authenticated', $$select public.a782_admin_save_tournament(null, null, 'test3-z', 'Test3 Z', 'test3-ff', '', '', '', null, 1, 5, 2, null, null, now() + interval '1 day', null)$$);
select pg_temp.is_true('И8. Барлық жазу әрекеттері журналда', $$(select count(*) from public.audit_log where entity_type in ('tournament', 'rating_formula') and entity_id in (pg_temp.tid('test3-cup')::text, (select id::text from public.rating_formulas where game = 'Test3 FF' and version = 1))) >= 10$$);

-- К. Иесі гильдияны тізімнен қосады, матчтар гильдияға есептеледі
select pg_temp.ok('К1. Екінші турнир (max 2)', $$select public.a782_admin_save_tournament(null, null, 'test3-cup2', 'Test3 Cup 2', 'test3-ff', '', 'Ойыншы саны: 2–3', '', 2, 1, 5, 2, null, null, now() + interval '2 days', null)$$);
select pg_temp.ok('К1а. Тіркеуді ашу', $$select public.a782_admin_set_tournament_status(null, pg_temp.tid('test3-cup2'), 'registration')$$);
select pg_temp.fails('К2. Басқа ойынның гильдиясы қосылмайды', $$select public.a782_admin_add_guild(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-s1'))$$, '23514');
select pg_temp.ok('К3. F1 және F2 тікелей қосылады', $$select public.a782_admin_add_guild(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1')), public.a782_admin_add_guild(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f2'))$$);
select pg_temp.fails('К4. Қайта қосу', $$select public.a782_admin_add_guild(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1'))$$, '23505');
select pg_temp.fails('К5. Орын қалмаса F3 қосылмайды', $$select public.a782_admin_add_guild(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f3'))$$, 'P0001');
select pg_temp.is_true('К6. Қосылғандар бірден қабылданған', $$(select count(*) from public.tournament_registrations where tournament_id = pg_temp.tid('test3-cup2') and status = 'approved') = 2$$);
select pg_temp.fails('К7. Басталмаған турнирге матч енгізілмейді', $$select public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1'), pg_temp.gid('test3-f2'), 1, 0, '')$$, 'P0001');
select pg_temp.ok('К8. Турнир басталады (құрамсыз)', $$select public.a782_admin_set_tournament_status(null, pg_temp.tid('test3-cup2'), 'ongoing')$$);
select pg_temp.fails('К9. Басталған турнирге гильдия қосылмайды', $$select public.a782_admin_add_guild(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f3'))$$, 'P0001');
select pg_temp.fails('К10. Басқа ойынның гильдиясымен матч', $$select public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1'), pg_temp.gid('test3-s1'), 1, 0, '')$$, '23514');
select pg_temp.fails('К11. Турнирге қабылданбаған гильдиямен матч', $$select public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1'), pg_temp.gid('test3-f3'), 1, 0, '')$$, '23514');
select pg_temp.fails('К12. Гильдия өзімен ойнамайды', $$select public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1'), pg_temp.gid('test3-f1'), 1, 0, '')$$, '22023');
select pg_temp.fails('К13. Тікелей енгізуде басқа ойын FK-мен тоқтатылады', $$insert into public.tournament_matches (tournament_id, game, guild_a, guild_b, score_a, score_b) values (pg_temp.tid('test3-cup2'), 'Test3 FF', pg_temp.gid('test3-f1'), pg_temp.gid('test3-s1'), 1, 0)$$, '23503');
select pg_temp.ok('К14. Матчтар: F1 3:1 F2, F2 2:2 F1, F2 5:0 F1', $$select public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f1'), pg_temp.gid('test3-f2'), 3, 1, '1-тур'),
  public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f2'), pg_temp.gid('test3-f1'), 2, 2, '2-тур'),
  public.a782_admin_record_match(null, pg_temp.tid('test3-cup2'), pg_temp.gid('test3-f2'), pg_temp.gid('test3-f1'), 5, 0, 'қате')$$);
select pg_temp.ok('К15. Қате матч өшіріледі', $$select public.a782_admin_delete_match(null, (select id from public.tournament_matches where round = 'қате'))$$);
select pg_temp.is_true('К16. Турнир кестесі: F1 1-1-0, F2 0-1-1', $$(select string_agg((e->>'slug') || ':' || (e->>'wins') || '-' || (e->>'draws') || '-' || (e->>'losses'), ',') from jsonb_array_elements(public.a782_tournament_detail('test3-cup2', null)->'standings') e) = 'test3-f1:1-1-0,test3-f2:0-1-1'
  and jsonb_array_length(public.a782_tournament_detail('test3-cup2', null)->'matches') = 2$$);
select pg_temp.is_true('К17. Рейтинг пен каталогта жеңіс/тең/жеңіліс (тек осы ойын)', $$(select (e->>'wins') || '-' || (e->>'draws') || '-' || (e->>'losses') from jsonb_array_elements(public.a782_game_rating('test3-ff')->'entries') e where e->>'slug' = 'test3-f1') = '1-1-0'
  and (select g->>'losses' from jsonb_array_elements(public.a782_game_guilds('test3-ff')->'guilds') g where g->>'slug' = 'test3-f2') = '1'
  and (select g->>'wins' from jsonb_array_elements(public.a782_game_guilds('test3-so')->'guilds') g where g->>'slug' = 'test3-s1') = '0'$$);
select pg_temp.is_true('К18. Иесінің панелі: матчтар және қосуға болатын гильдиялар (тек осы ойын)', $$jsonb_array_length((select t from jsonb_array_elements(public.a782_admin_tournaments('test3-ff')->'tournaments') t where t->>'slug' = 'test3-cup2')->'matches') = 2
  and position('test3-s1' in (public.a782_admin_tournaments('test3-ff')->'guilds')::text) = 0 and jsonb_array_length(public.a782_admin_tournaments('test3-ff')->'guilds') = 3$$);
select pg_temp.ok('К19. Нәтиже: F1 — 1, F2 — 2', $$select public.a782_admin_record_results(null, pg_temp.tid('test3-cup2'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test3-f1'), 'place', 1), jsonb_build_object('guild_id', pg_temp.gid('test3-f2'), 'place', 2)))$$);
select pg_temp.fails('К20. Аяқталған турнирдің матчы өшірілмейді', $$select public.a782_admin_delete_match(null, (select id from public.tournament_matches where round = '1-тур'))$$, 'P0001');
select pg_temp.ok('К21. v3 формула match_win: 15 бекітіледі', $$select public.a782_admin_approve_rating_formula(null, public.a782_admin_save_rating_formula(null, 'test3-ff', '{"type":"placement_table","places":[30,20],"participation":0,"min_guilds":2,"match_win":15}', ''))$$);
select pg_temp.is_true('К22. Ұпай: 2 орын + 1 жеңіс оқиғасы', $$public.a782_admin_award_tournament_rating(null, pg_temp.tid('test3-cup2')) = 3$$);
select pg_temp.is_true('К23. Жеңіс ұпайы F1-ге (15), марапат жазылды', $$(select sum(points) from public.rating_events where tournament_id = pg_temp.tid('test3-cup2') and kind = 'verified_activity' and guild_id = pg_temp.gid('test3-f1')) = 15
  and (select events from public.tournament_awards where tournament_id = pg_temp.tid('test3-cup2')) = 3$$);
select pg_temp.fails('К24. Қайта марапатталмайды', $$select public.a782_admin_award_tournament_rating(null, pg_temp.tid('test3-cup2'))$$, 'P0001');
select pg_temp.denied('К25. authenticated матч енгізе алмайды', 'authenticated', $$select public.a782_admin_record_match(null, null, null, null, 1, 0, '')$$);
update public.guilds set banner_url = 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || id || '/banner-' || md5(slug) || '.png' where slug in ('test3-f1', 'test3-f3');
select pg_temp.is_true('К26. TOP 3 карточкасында гильдияның нақты баннері (рейтинг API)', $$(select e->>'banner_url' from jsonb_array_elements(public.a782_game_rating('test3-ff')->'entries') e where e->>'slug' = 'test3-f1') like '%/guilds/' || pg_temp.gid('test3-f1') || '/banner-%'$$);
select pg_temp.is_true('К27. Баннер тек 1–3 орынға беріледі', $$not exists (select 1 from jsonb_array_elements(public.a782_game_rating('test3-ff')->'entries') e where (e->>'rank')::int > 3 and e->>'banner_url' is not null)$$);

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
