-- =====================================================================
-- A782 — 4-кезең: ТЕСТТЕР (тек DRY_RUN ішінде; соңында әдейі қате — ештеңе сақталмайды)
-- Тест Telegram ID-лері: 999999990000201…212. Басында базада жоқ екені тексеріледі.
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

-- ===================== 4-кезең тесттері =====================
create function pg_temp.join_guild(n int, g text) returns void language plpgsql as $f$
begin
  perform public.a782_ensure_account(999999990000000 + n, 'Player ' || n, null);
  perform public.a782_apply_to_guild(pg_temp.acc(n), pg_temp.gid(g), '');
  perform public.a782_decide_application(null, 'owner', pg_temp.app(n, g), true);
end $f$;
create function pg_temp.tid(p text) returns uuid language sql as $f$ select id from public.tournaments where slug = p $f$;
create function pg_temp.fx(p_round text) returns uuid language sql as $f$ select id from public.tournament_fixtures where round = p_round $f$;
create function pg_temp.notes(p_kind text) returns bigint language sql as $f$ select count(*) from public.a782_notifications where kind = p_kind $f$;

select pg_temp.is_true('0. Тест Telegram ID-лері базада жоқ (201–212)', $$not exists (select 1 from public.accounts where telegram_id between 999999990000201 and 999999990000212)$$);
select pg_temp.ok('0а. Тест ойындары мен гильдиялар: F1, F2 (Test4 FF), S1 (Test4 SO)', $$insert into public.games (slug, name, sort_order) values ('test4-ff', 'Test4 FF', 9100), ('test4-so', 'Test4 SO', 9101);
  select public.a782_create_guild(null, 'test4-f1', 'Test4 F1', 'Test4 FF', '', '', '', 999999990000201, 'L201', ''),
         public.a782_create_guild(null, 'test4-f2', 'Test4 F2', 'Test4 FF', '', '', '', 999999990000202, 'L202', ''),
         public.a782_create_guild(null, 'test4-s1', 'Test4 S1', 'Test4 SO', '', '', '', 999999990000203, 'L203', '')$$);
select pg_temp.ok('0б. 204 → F1 мүшесі; 205 F1-ге өтінім берді', $$select pg_temp.join_guild(204, 'test4-f1'), public.a782_ensure_account(999999990000205, 'P205', null);
  select public.a782_apply_to_guild(pg_temp.acc(205), pg_temp.gid('test4-f1'), '')$$);

-- П. Басшы құқықтары
select pg_temp.is_true('П1. Әдепкі: Owner баптамаған басшыда барлық құқық', $$(public.a782_leader_permissions(pg_temp.gid('test4-f1'))->>'custom')::boolean = false and jsonb_array_length(public.a782_leader_permissions(pg_temp.gid('test4-f1'))->'perms') = 11$$);
select pg_temp.ok('П2. Басшы сипаттаманы өзгертеді (әдепкі құқық)', $$select public.a782_update_guild_profile(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'Test4 F1', 'Сипат', '', '')$$);
select pg_temp.ok('П3. Owner F1 басшысына тек турнир және матч есебі құқығын қалдырады', $$select public.a782_admin_set_leader_perms(null, pg_temp.gid('test4-f1'), array['tournaments', 'match_reports'])$$);
select pg_temp.fails('П4. Сипаттама құқығы жоқ', $$select public.a782_update_guild_profile(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'Test4 F1', 'Жаңа', '', '')$$, '42501');
select pg_temp.fails('П5. Түс құқығы жоқ', $$select public.a782_update_guild_profile(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'Test4 F1', 'Сипат', '', '#112233')$$, '42501');
select pg_temp.ok('П6. Ештеңе өзгермесе сақтау құқық сұрамайды', $$select public.a782_update_guild_profile(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'Test4 F1', 'Сипат', '', '')$$);
select pg_temp.fails('П7. Логотип құқығы жоқ', $$select public.a782_set_guild_media(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'logo', null)$$, '42501');
select pg_temp.fails('П8. Баннер құқығы жоқ', $$select public.a782_set_guild_media(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'banner', null)$$, '42501');
select pg_temp.fails('П9. Өтінім қабылдау құқығы жоқ', $$select public.a782_decide_application(pg_temp.acc(201), 'guild_leader', pg_temp.app(205, 'test4-f1'), true)$$, '42501');
select pg_temp.fails('П10. Орынбасар тағайындау құқығы жоқ', $$select public.a782_manage_member(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), pg_temp.acc(204), 'promote', '')$$, '42501');
select pg_temp.fails('П11. Мүшені шығару құқығы жоқ', $$select public.a782_manage_member(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), pg_temp.acc(204), 'remove', 'тест')$$, '42501');
select pg_temp.ok('П12. Owner-ге шектеу әсер етпейді (өтінімді қабылдайды)', $$select public.a782_decide_application(null, 'owner', pg_temp.app(205, 'test4-f1'), true)$$);
select pg_temp.fails('П13. Белгісіз құқық атауы', $$select public.a782_admin_set_leader_perms(null, pg_temp.gid('test4-f1'), array['add_rating_points'])$$, '22023');
select pg_temp.is_true('П14. Басшы басқа гильдияда ешқандай құқыққа ие емес', $$not public.a782_leader_can(pg_temp.gid('test4-f2'), pg_temp.acc(201), 'tournaments')$$);
select pg_temp.is_true('П15. Құқық өзгерісі журналда', $$exists (select 1 from public.audit_log where action = 'guild.leader_permissions' and entity_id = pg_temp.gid('test4-f1')::text)$$);
select pg_temp.denied('П16. authenticated құқық өзгерте алмайды', 'authenticated', $$select public.a782_admin_set_leader_perms(null, null, '{}')$$);

-- Н. Owner басшы тағайындайды (тек расталған тұрақты ID)
select pg_temp.ok('Н0. Telegram-сыз (расталмаған) аккаунт', $$insert into public.accounts (legacy_site_id, display_name) values ('abcdef0123456789', 'Site only')$$);
select pg_temp.fails('Н1. Расталмаған аккаунт басшы болмайды', $$select public.a782_admin_assign_leader(null, pg_temp.gid('test4-f1'), (select id from public.accounts where legacy_site_id = 'abcdef0123456789'), array['tournaments'], 'тест')$$, 'P0001');
select pg_temp.ok('Н2. 204 F1 басшысы болады (барлық құқық)', $$select public.a782_admin_assign_leader(null, pg_temp.gid('test4-f1'), pg_temp.acc(204), public.a782_perm_keys(), 'Тест ауыстыру')$$);
select pg_temp.is_true('Н3. Бұрынғы басшы 201 құқығынан бірден айырылды, құқық жазбасы өшті', $$not public.a782_leader_can(pg_temp.gid('test4-f1'), pg_temp.acc(201), 'tournaments')
  and not exists (select 1 from public.guild_leader_permissions where account_id = pg_temp.acc(201))
  and public.a782_leader_can(pg_temp.gid('test4-f1'), pg_temp.acc(204), 'edit_logo')$$);
select pg_temp.fails('Н4. Ескі басшы (ескі сессиямен) өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'Test4 F1', 'Ескі', '', '')$$, '42501');
select pg_temp.ok('Н5. 206 (жаңа, расталған) F2 басшысы — мүшелік автоматты', $$select public.a782_ensure_account(999999990000206, 'P206', null);
  select public.a782_admin_assign_leader(null, pg_temp.gid('test4-f2'), pg_temp.acc(206), public.a782_perm_keys(), 'Тест')$$);
select pg_temp.fails('Н6. Бір ойында екінші гильдияның басшысы бола алмайды', $$select public.a782_admin_assign_leader(null, pg_temp.gid('test4-f2'), pg_temp.acc(204), public.a782_perm_keys(), 'Тест')$$, '23505');
select pg_temp.is_true('Н7. Тағайындау хабары жаңа басшыларға кезекте', $$pg_temp.notes('leader.assigned') = 2$$);
select pg_temp.is_true('Н8. Telegram ID бойынша табу: гильдиялары көрінеді', $$(public.a782_admin_account_by_telegram(999999990000204)->'guilds'->0->>'role') = 'leader' and public.a782_admin_account_by_telegram(1) is null$$);

-- Т. Турнир торы, нәтиже есебі, уақыт өтінімі, Owner растауы
select pg_temp.ok('Т0. Турнир: тіркеу → F1, F2 қосылады → басталады', $$select public.a782_admin_save_tournament(null, null, 'test4-cup', 'Test4 Cup', 'test4-ff', '', 'Ойыншы саны: 4', '', 4, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-cup'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-cup'), pg_temp.gid('test4-f1')), public.a782_admin_add_guild(null, pg_temp.tid('test4-cup'), pg_temp.gid('test4-f2'));
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-cup'), 'ongoing')$$);
select pg_temp.fails('Т1. Басқа ойынның гильдиясымен матч құрылмайды', $$select public.a782_admin_create_fixture(null, pg_temp.tid('test4-cup'), pg_temp.gid('test4-f1'), pg_temp.gid('test4-s1'), 'x', now())$$, '23514');
select pg_temp.ok('Т2. Owner торға матч қосады', $$select public.a782_admin_create_fixture(null, pg_temp.tid('test4-cup'), pg_temp.gid('test4-f1'), pg_temp.gid('test4-f2'), '1-тур', now() + interval '3 hours')$$);
select pg_temp.is_true('Т3. Екі басшыға «жаңа қарсылас» хабары', $$pg_temp.notes('fixture.new') = 2 and exists (select 1 from public.a782_notifications where kind = 'fixture.new' and account_id = pg_temp.acc(206) and payload->>'opponent' = 'Test4 F1')$$);
select pg_temp.fails('Т4. Дәлел тек https сілтеме', $$select public.a782_submit_fixture_report(pg_temp.acc(204), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f1'), 2, 1, 'http://x.example/p.png', '')$$, '22023');
select pg_temp.ok('Т5. F1 басшысы нәтиже мен дәлел жібереді', $$select public.a782_submit_fixture_report(pg_temp.acc(204), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f1'), 2, 1, 'https://example.com/proof.png', 'Скрин')$$);
select pg_temp.fails('Т6. Қайталанған күтудегі есеп', $$select public.a782_submit_fixture_report(pg_temp.acc(204), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f1'), 3, 1, 'https://example.com/p2.png', '')$$, '23505');
select pg_temp.fails('Т7. Басқа гильдияның басшысы бөтен гильдия атынан жібере алмайды', $$select public.a782_submit_fixture_report(pg_temp.acc(203), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f2'), 0, 9, 'https://example.com/p.png', '')$$, '42501');
select pg_temp.fails('Т8. Матчқа қатыспайтын гильдия есеп жібере алмайды', $$select public.a782_submit_fixture_report(pg_temp.acc(203), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-s1'), 0, 9, 'https://example.com/p.png', '')$$, '42501');
select pg_temp.ok('Т9. Owner F2 басшысынан есеп құқығын алады', $$select public.a782_admin_set_leader_perms(null, pg_temp.gid('test4-f2'), array['reschedule'])$$);
select pg_temp.fails('Т10. Құқықсыз басшы есеп жібере алмайды', $$select public.a782_submit_fixture_report(pg_temp.acc(206), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f2'), 1, 2, 'https://example.com/p.png', '')$$, '42501');
select pg_temp.is_true('Т11. Басшының есебі нәтиже емес: матч та, ұпай да жоқ', $$not exists (select 1 from public.tournament_matches where tournament_id = pg_temp.tid('test4-cup')) and not exists (select 1 from public.rating_events where guild_id in (pg_temp.gid('test4-f1'), pg_temp.gid('test4-f2')))$$);
select pg_temp.fails('Т12. Өткен уақытқа өтінім берілмейді', $$select public.a782_request_fixture_time(pg_temp.acc(206), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f2'), now() - interval '1 hour', 'Себеп')$$, '22023');
select pg_temp.ok('Т13. F2 басшысы уақытты өзгертуге өтінім береді', $$select public.a782_request_fixture_time(pg_temp.acc(206), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f2'), now() + interval '5 hours', 'Ойыншы жоқ')$$);
select pg_temp.ok('Т14. Owner өтінімді қабылдайды', $$select public.a782_admin_decide_time_request(null, (select id from public.fixture_time_requests where status = 'pending'), true)$$);
select pg_temp.is_true('Т15. Уақыт жаңарды, екі басшыға хабар', $$(select scheduled_at > now() + interval '4 hours' from public.tournament_fixtures where id = pg_temp.fx('1-тур')) and pg_temp.notes('fixture.time') = 2
  and (select status from public.fixture_time_requests order by created_at desc limit 1) = 'approved'$$);
select pg_temp.denied('Т16. Басшы (authenticated) нәтижені растай алмайды', 'authenticated', $$select public.a782_admin_confirm_fixture(null, null, 1, 0)$$);
select pg_temp.ok('Т17. Owner нәтижені растайды 2:1', $$select public.a782_admin_confirm_fixture(null, pg_temp.fx('1-тур'), 2, 1)$$);
select pg_temp.is_true('Т18. Матч кестеге түсті, есеп қабылданды, нәтиже хабары', $$(select status from public.tournament_fixtures where id = pg_temp.fx('1-тур')) = 'confirmed'
  and (select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-cup') and score_a = 2 and score_b = 1) = 1
  and (select status from public.fixture_reports where fixture_id = pg_temp.fx('1-тур')) = 'accepted' and pg_temp.notes('fixture.result') = 2$$);
select pg_temp.fails('Т19. Қайта растау', $$select public.a782_admin_confirm_fixture(null, pg_temp.fx('1-тур'), 1, 1)$$, 'P0001');
select pg_temp.fails('Т20. Расталған матчқа есеп жіберілмейді', $$select public.a782_submit_fixture_report(pg_temp.acc(204), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f1'), 5, 0, 'https://example.com/p.png', '')$$, 'P0001');
select pg_temp.is_true('Т21. Жария торда есеп бар, дәлел сілтемесі жоқ', $$(public.a782_tournament_fixtures('test4-cup', null)->0->>'score_a') = '2' and position('example.com' in public.a782_tournament_fixtures('test4-cup', null)::text) = 0$$);
select pg_temp.is_true('Т22. Басшы торда өз матчын және өз есебін көреді', $$(public.a782_tournament_fixtures('test4-cup', pg_temp.acc(204))->0->>'mine') = pg_temp.gid('test4-f1')::text
  and (public.a782_tournament_fixtures('test4-cup', pg_temp.acc(204))->0->'my_report'->>'status') = 'accepted'$$);
select pg_temp.is_true('Т23. Owner көрінісінде дәлел сілтемесі бар', $$position('example.com/proof.png' in public.a782_admin_fixtures(pg_temp.tid('test4-cup'))::text) > 0$$);
select pg_temp.ok('Т24. Екінші матч 10 минуттан кейін', $$select public.a782_admin_create_fixture(null, pg_temp.tid('test4-cup'), pg_temp.gid('test4-f2'), pg_temp.gid('test4-f1'), '2-тур', now() + interval '10 minutes')$$);
select pg_temp.is_true('Т25. Алдағы матч ескертуі бір рет қана', $$public.a782_enqueue_fixture_reminders(60) = 1$$);
select pg_temp.is_true('Т25а. Қайта шақыру ескертпейді', $$public.a782_enqueue_fixture_reminders(60) = 0 and pg_temp.notes('fixture.soon') = 2$$);
create temp table t_claim as select public.a782_notifications_claim(100) as v;
select pg_temp.is_true('Т26. Бот хабарларды алады (Telegram ID бар, кілт жоқ)', $$jsonb_array_length((select v from t_claim)) >= 10 and position('IBX' in (select v from t_claim)::text) = 0$$);
select pg_temp.ok('Т27. Ескі талпыныс нөмірімен нәтиже еленбейді', $$select public.a782_notifications_result(((select v from t_claim)->0->>'id')::bigint, 99, true, null)$$);
select pg_temp.is_true('Т28. Хабар әлі pending', $$(select state from public.a782_notifications where id = ((select v from t_claim)->0->>'id')::bigint) = 'pending'$$);
select pg_temp.ok('Т29. Дұрыс талпыныс → sent', $$select public.a782_notifications_result(((select v from t_claim)->0->>'id')::bigint, ((select v from t_claim)->0->>'attempt')::int, true, null)$$);
select pg_temp.is_true('Т30. Жіберілген хабар қайта алынбайды', $$(select state from public.a782_notifications where id = ((select v from t_claim)->0->>'id')::bigint) = 'sent' and jsonb_array_length(public.a782_notifications_claim(100)) = 0$$);
select pg_temp.ok('Т31. Owner екінші матчты болдырмайды', $$select public.a782_admin_cancel_fixture(null, pg_temp.fx('2-тур'))$$);
select pg_temp.is_true('Т32. Болдырылмаған матч жария торда жоқ', $$jsonb_array_length(public.a782_tournament_fixtures('test4-cup', null)) = 1$$);
select pg_temp.is_true('Т33. Әрекеттер тарихы: тағайындау, құқық, тор', $$jsonb_array_length(public.a782_admin_audit_recent(50, null)) >= 6 and position('guild.leader_permissions' in public.a782_admin_audit_recent(50, null)::text) > 0$$);
select pg_temp.denied('Т34. anon торды Owner көрінісімен оқи алмайды', 'anon', $$select public.a782_admin_fixtures(null)$$);
select pg_temp.denied('Т35. authenticated хабар кезегін оқи алмайды', 'authenticated', $$select * from public.a782_notifications$$);

-- Б. Плей-офф торы (Single Elimination): құру, тең нәтиже жоқ, жеңімпаз келесі турға өтеді
create function pg_temp.bfx(r int, s int) returns uuid language sql as $f$ select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-po') and bracket_round = r and bracket_slot = s and status <> 'cancelled' $f$;
select pg_temp.ok('Б0. 4 гильдия, турнир басталды', $$select public.a782_create_guild(null, 'test4-b' || i, 'Test4 B' || i, 'Test4 FF', '', '', '', 999999990000206 + i, 'L' || i, '') from generate_series(1, 4) i;
  select public.a782_admin_save_tournament(null, null, 'test4-po', 'Test4 PO', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-po'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-po'), pg_temp.gid('test4-b' || i)) from generate_series(1, 4) i;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-po'), 'ongoing')$$);
select pg_temp.fails('Б1. 3 гильдиямен тор құрылмайды', $$select public.a782_admin_create_bracket(null, pg_temp.tid('test4-po'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3')], now(), 60)$$, '22023');
select pg_temp.fails('Б2. Қайталанған гильдия', $$select public.a782_admin_create_bracket(null, pg_temp.tid('test4-po'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b1'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], now(), 60)$$, '22023');
select pg_temp.fails('Б3. Турнирге қабылданбаған гильдия', $$select public.a782_admin_create_bracket(null, pg_temp.tid('test4-po'), array[pg_temp.gid('test4-f1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], now(), 60)$$, '23514');
select pg_temp.ok('Б4. Owner 4 гильдиялық тор құрады', $$select public.a782_admin_create_bracket(null, pg_temp.tid('test4-po'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], now() + interval '1 day', 60)$$);
select pg_temp.is_true('Б5. 1-тур: 2 матч, жартылай финал, 60 минут аралық', $$(select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-po') and bracket_round = 1 and round = '1/2 финал') = 2
  and (select scheduled_at from public.tournament_fixtures where id = pg_temp.bfx(1, 1)) - (select scheduled_at from public.tournament_fixtures where id = pg_temp.bfx(1, 0)) = interval '60 minutes'$$);
select pg_temp.fails('Б6. Екінші тор құрылмайды', $$select public.a782_admin_create_bracket(null, pg_temp.tid('test4-po'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], now(), 60)$$, '23505');
select pg_temp.fails('Б7. Тордағы матч болдырылмайды', $$select public.a782_admin_cancel_fixture(null, pg_temp.bfx(1, 0))$$, 'P0001');
select pg_temp.fails('Б8. Плей-оффта тең нәтиже жоқ', $$select public.a782_admin_confirm_fixture(null, pg_temp.bfx(1, 0), 1, 1)$$, '22023');
select pg_temp.ok('Б9. 1-матч: B1 жеңді', $$select public.a782_admin_confirm_fixture(null, pg_temp.bfx(1, 0), 2, 1)$$);
select pg_temp.is_true('Б10. Көрші матч расталмаған: финал әлі жоқ', $$pg_temp.bfx(2, 0) is null$$);
select pg_temp.ok('Б11. 2-матч: B4 жеңді', $$select public.a782_admin_confirm_fixture(null, pg_temp.bfx(1, 1), 0, 3)$$);
select pg_temp.is_true('Б12. Финал: B1 — B4, уақыты белгіленбеген', $$(select guild_a = pg_temp.gid('test4-b1') and guild_b = pg_temp.gid('test4-b4') and round = 'Финал' and scheduled_at is null from public.tournament_fixtures where id = pg_temp.bfx(2, 0))$$);
select pg_temp.is_true('Б13. Жария торда тор өлшемі және орын бар', $$(select bool_and((x->>'bracket_size')::int = 4 and x ? 'br') from jsonb_array_elements(public.a782_tournament_fixtures('test4-po', null)) x)$$);
select pg_temp.ok('Б14. Финал расталды', $$select public.a782_admin_confirm_fixture(null, pg_temp.bfx(2, 0), 1, 0)$$);
select pg_temp.is_true('Б15. Финалдан кейін жаңа матч құрылмайды; үшінші орын матчы (B2–B3) жартылай финалдан кейін құрылған', $$(select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-po')) = 4
  and (select guild_a = pg_temp.gid('test4-b2') and guild_b = pg_temp.gid('test4-b3') and round = 'Үшінші орын' and not require_video and status = 'scheduled' from public.tournament_fixtures where id = pg_temp.bfx(2, 1))$$);
select pg_temp.denied('Б16. anon тор құра алмайды', 'anon', $$select public.a782_admin_create_bracket(null, null, null, null, 0)$$);

-- К. Расталған нәтижені түзету (тек Owner, себеп міндетті, плей-оффта келесі тур ойналмаса ғана жеңімпаз ауысады)
select pg_temp.fails('К1. Себепсіз түзетілмейді', $$select public.a782_admin_correct_fixture(null, pg_temp.bfx(2, 0), 0, 1, '')$$, '22023');
select pg_temp.fails('К2. Өзгеріссіз нәтиже', $$select public.a782_admin_correct_fixture(null, pg_temp.bfx(2, 0), 1, 0, 'қате')$$, '22023');
select pg_temp.fails('К3. Плей-оффта тең нәтижеге түзетілмейді', $$select public.a782_admin_correct_fixture(null, pg_temp.bfx(2, 0), 1, 1, 'қате')$$, '22023');
select pg_temp.fails('К4. Финал расталған: жартылай финалдың жеңімпазы ауыспайды', $$select public.a782_admin_correct_fixture(null, pg_temp.bfx(1, 0), 1, 2, 'қате енгізілді')$$, 'P0001');
select pg_temp.ok('К5. Жеңімпаз ауыспаса жартылай финал есебі түзетіледі', $$select public.a782_admin_correct_fixture(null, pg_temp.bfx(1, 0), 3, 1, 'есеп қате енгізілді')$$);
select pg_temp.ok('К6. Финал нәтижесі түзетілді (B4 жеңді)', $$select public.a782_admin_correct_fixture(null, pg_temp.bfx(2, 0), 0, 2, 'скриншот бойынша')$$);
select pg_temp.is_true('К7. Ескі матч жазбасы өшті, матч саны өзгермеді, жаңа есеп', $$(select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-po')) = 3
  and (select m.score_a || ':' || m.score_b from public.tournament_fixtures f join public.tournament_matches m on m.id = f.match_id where f.id = pg_temp.bfx(2, 0)) = '0:2'
  and (select m.score_a || ':' || m.score_b from public.tournament_fixtures f join public.tournament_matches m on m.id = f.match_id where f.id = pg_temp.bfx(1, 0)) = '3:1'$$);
select pg_temp.is_true('К8. Түзету журналда (ескі/жаңа есеп, себеп)', $$(select count(*) from public.audit_log where action = 'tournament.fixture_corrected' and details->>'old' = '1:0' and details->>'new' = '0:2' and details->>'reason' = 'скриншот бойынша') = 1$$);
select pg_temp.ok('К9. Екінші тор: жартылай финалдар расталды, финал әлі ойналмаған', $$
  select public.a782_admin_save_tournament(null, null, 'test4-pq', 'Test4 PQ', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-pq'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-pq'), pg_temp.gid('test4-b' || i)) from generate_series(1, 4) i;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-pq'), 'ongoing');
  select public.a782_admin_create_bracket(null, pg_temp.tid('test4-pq'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], null, 0);
  select public.a782_admin_confirm_fixture(null, id, 2, 0) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and bracket_round = 1 order by bracket_slot$$);
select pg_temp.ok('К10. 2-жартылай финалдың жеңімпазы ауысты (B4 жеңді)', $$select public.a782_admin_correct_fixture(null, (select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and bracket_round = 1 and bracket_slot = 1), 0, 2, 'қате гильдия жазылды')$$);
select pg_temp.is_true('К11. Финалда B3 орнына B4 тұр', $$(select guild_a = pg_temp.gid('test4-b1') and guild_b = pg_temp.gid('test4-b4') from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and status <> 'cancelled' and bracket_round = 2 and bracket_slot = 0)$$);
select pg_temp.fails('К12. Расталмаған матч түзетілмейді', $$select public.a782_admin_correct_fixture(null, (select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and status <> 'cancelled' and bracket_round = 2 and bracket_slot = 0), 1, 0, 'қате')$$, 'P0001');
select pg_temp.denied('К13. anon түзете алмайды', 'anon', $$select public.a782_admin_correct_fixture(null, null, 0, 0, 'x')$$);

-- Ш. Басшы шектеуі басшылық ауысқанда сақталады (Codex #1: балама аккаунт арқылы айналып өту жоқ)
select pg_temp.ok('Ш1. F2-ге жаңа мүше 299 (F2 басшысы 206 тек reschedule құқығымен)', $$select public.a782_ensure_account(999999990000299, 'P299', null);
  insert into public.guild_members (guild_id, account_id, role) values (pg_temp.gid('test4-f2'), pg_temp.acc(299), 'member')$$);
select pg_temp.ok('Ш2. Шектелген басшы басшылықты 299-ға өзі береді', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test4-f2'), pg_temp.acc(299), pg_temp.acc(206), 'guild_leader', 'балама аккаунт')$$);
select pg_temp.is_true('Ш3. Жаңа басшыда да сол шектеу: логотип жоқ, reschedule бар; ескі басшыда ешнәрсе жоқ', $$not public.a782_leader_can(pg_temp.gid('test4-f2'), pg_temp.acc(299), 'edit_logo')
  and public.a782_leader_can(pg_temp.gid('test4-f2'), pg_temp.acc(299), 'reschedule')
  and not public.a782_leader_can(pg_temp.gid('test4-f2'), pg_temp.acc(206), 'reschedule')
  and (public.a782_leader_permissions(pg_temp.gid('test4-f2'))->>'custom')::boolean
  and (select count(*) from public.guild_leader_permissions where guild_id = pg_temp.gid('test4-f2')) = 1$$);
select pg_temp.fails('Ш4. Жаңа басшы шектелген құқықты қолдана алмайды', $$select public.a782_set_guild_media(pg_temp.acc(299), 'guild_leader', pg_temp.gid('test4-f2'), 'logo', null)$$, '42501');

-- М. Матч пен уақыт тек жүріп жатқан турнирде (Codex #8, #9)
select pg_temp.ok('М1. test4-pr турнирі тіркеу кезеңінде, F1 және F2 қабылданған', $$
  select public.a782_admin_save_tournament(null, null, 'test4-pr', 'Test4 PR', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-pr'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-pr'), pg_temp.gid(x)) from unnest(array['test4-f1', 'test4-f2']) x$$);
select pg_temp.fails('М2. Тіркеу кезеңінде матч құрылмайды', $$select public.a782_admin_create_fixture(null, pg_temp.tid('test4-pr'), pg_temp.gid('test4-f1'), pg_temp.gid('test4-f2'), '1-тур', now() + interval '2 day')$$, 'P0001');
select pg_temp.ok('М3. Жүріп жатқанда матч құрылады, сосын турнир тоқтатылады', $$
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-pr'), 'ongoing');
  select public.a782_admin_create_fixture(null, pg_temp.tid('test4-pr'), pg_temp.gid('test4-f1'), pg_temp.gid('test4-f2'), 'PR-тур', now() + interval '2 day');
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-pr'), 'cancelled')$$);
select pg_temp.fails('М4. Тоқтатылған турнирде Owner уақытты өзгерте алмайды', $$select public.a782_admin_reschedule_fixture(null, (select id from public.tournament_fixtures where round = 'PR-тур'), now() + interval '3 day')$$, 'P0001');
select pg_temp.fails('М5. Тоқтатылған турнирде басшы уақыт өтінімін жібере алмайды', $$select public.a782_request_fixture_time(pg_temp.acc(299), 'guild_leader', (select id from public.tournament_fixtures where round = 'PR-тур'), pg_temp.gid('test4-f2'), now() + interval '3 day', 'кешігеміз')$$, 'P0001');

-- Ж. Жоба турнир гильдия профилінде көрінбейді (Codex #6)
select pg_temp.ok('Ж1. Owner F1-ді жоба турнирге қосады', $$select public.a782_admin_save_tournament(null, null, 'test4-secret', 'Құпия жоба', 'test4-ff', '', '', '', 8, 1, 5, 0, null, null, now() + interval '9 day', null);
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-secret'), pg_temp.gid('test4-f1'))$$);
select pg_temp.is_true('Ж2. Гильдия профилінде жоба турнир жоқ', $$not exists (select 1 from jsonb_array_elements(public.a782_guild_profile('test4-f1')->'tournaments') x where x->>'slug' = 'test4-secret')
  and exists (select 1 from public.tournament_registrations where tournament_id = pg_temp.tid('test4-secret') and status = 'approved')$$);
select pg_temp.is_true('К14. Жұп ауысқанда финалдағы қарсылас та жаңа хабар алады, еске салу қайта қосылады', $$(select count(*) from public.a782_notifications where kind = 'fixture.new' and payload->>'opponent' = 'Test4 B4' and payload->>'tournament' = 'Test4 PQ') = 3
  and (select guild_a = pg_temp.gid('test4-b2') and guild_b = pg_temp.gid('test4-b3') from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and status <> 'cancelled' and bracket_round = 2 and bracket_slot = 1)
  and (select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and status = 'cancelled' and bracket_round = 2 and bracket_slot = 1) = 1
  and (select reminded_at is null from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and status <> 'cancelled' and bracket_round = 2 and bracket_slot = 0)$$);

-- Д. Жалған нәтижеден қорғау: екі басшының тәуелсіз есебі, дау, дәлел, Owner шешімі, жаза (B1..B4 басшылары: 207..210)
select pg_temp.ok('Д1. Даулы тор: test4-dz, 4 гильдия (жартылай финал: B1–B2, B3–B4)', $$
  select public.a782_admin_save_tournament(null, null, 'test4-dz', 'Test4 DZ', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-dz'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-dz'), pg_temp.gid('test4-b' || i)) from generate_series(1, 4) i;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-dz'), 'ongoing');
  select public.a782_admin_create_bracket(null, pg_temp.tid('test4-dz'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], now() + interval '1 hour', 60)$$);
create function pg_temp.dz(r int, sl int) returns uuid language sql as $f$ select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-dz') and bracket_round = r and bracket_slot = sl and status <> 'cancelled' $f$;
select pg_temp.ok('Д2. B1 басшысы өз есебін жібереді (скриншот)', $$select public.a782_submit_fixture_report(pg_temp.acc(207), 'guild_leader', pg_temp.dz(1, 0), pg_temp.gid('test4-b1'), 2, 0, 'https://example.com/b1.png', '', 'screenshot')$$);
select pg_temp.is_true('Д3. Бір есеп — әлі open (екінші тарап күтілуде)', $$(select review from public.tournament_fixtures where id = pg_temp.dz(1, 0)) = 'open'$$);
select pg_temp.ok('Д4. B2 басшысы тәуелсіз, сол есепті жібереді', $$select public.a782_submit_fixture_report(pg_temp.acc(208), 'guild_leader', pg_temp.dz(1, 0), pg_temp.gid('test4-b2'), 2, 0, 'https://example.com/b2.png', '', 'screenshot')$$);
select pg_temp.is_true('Д5. Есептер сәйкес → Owner растауын күтеді', $$(select review from public.tournament_fixtures where id = pg_temp.dz(1, 0)) = 'awaiting_owner'$$);
select pg_temp.ok('Д6. Owner сәйкес есепті бекітеді', $$select public.a782_admin_resolve_fixture(null, pg_temp.dz(1, 0), 'approve', 2, 0, '')$$);
select pg_temp.ok('Д7. B3 мен B4 басшылары әртүрлі есеп жібереді', $$
  select public.a782_submit_fixture_report(pg_temp.acc(209), 'guild_leader', pg_temp.dz(1, 1), pg_temp.gid('test4-b3'), 2, 1, 'https://example.com/b3.png', '', 'screenshot');
  select public.a782_submit_fixture_report(pg_temp.acc(210), 'guild_leader', pg_temp.dz(1, 1), pg_temp.gid('test4-b4'), 1, 2, 'https://example.com/b4.mp4', '', 'video')$$);
select pg_temp.is_true('Д8. Сәйкес емес → DISPUTED, екі басшыға хабар', $$(select review from public.tournament_fixtures where id = pg_temp.dz(1, 1)) = 'disputed'
  and (select count(*) from public.a782_notifications where kind = 'fixture.disputed' and payload->>'tournament' = 'Test4 DZ') = 2$$);
select pg_temp.is_true('Д9. Owner кезегінде даулы матч бірінші', $$(public.a782_admin_review_queue()->0->>'id')::uuid = pg_temp.dz(1, 1) and public.a782_admin_review_queue()->0->>'review' = 'disputed'
  and jsonb_array_length(public.a782_admin_review_queue()->0->'reports') = 2$$);
select pg_temp.fails('Д10. Даулы матч тікелей расталмайды', $$select public.a782_admin_confirm_fixture(null, pg_temp.dz(1, 1), 2, 1)$$, 'P0001');
select pg_temp.fails('Д11. Даулы матчты себепсіз бекітуге болмайды', $$select public.a782_admin_resolve_fixture(null, pg_temp.dz(1, 1), 'approve', 2, 1, '')$$, '22023');
select pg_temp.is_true('Д12. Дау шешілмейінше жеңімпаз финалға өтпейді, матч кестеге түспейді', $$pg_temp.dz(2, 0) is null
  and (select count(*) from public.tournament_matches m join public.tournament_fixtures f on f.match_id = m.id where f.id = pg_temp.dz(1, 1)) = 0$$);
select pg_temp.ok('Д13. Owner қосымша дәлел сұрайды', $$select public.a782_admin_resolve_fixture(null, pg_temp.dz(1, 1), 'request_evidence', null, null, 'Соңғы раундтың толық видеосын жіберіңіз')$$);
select pg_temp.is_true('Д14. Күйі evidence_requested, басшыларға себебімен хабар', $$(select review from public.tournament_fixtures where id = pg_temp.dz(1, 1)) = 'evidence_requested'
  and (select count(*) from public.a782_notifications where kind = 'fixture.review' and payload->>'decision' = 'request_evidence') = 2$$);
select pg_temp.ok('Д15. B4 басшысы қосымша видео дәлел қосады', $$select public.a782_submit_fixture_evidence(pg_temp.acc(210), 'guild_leader', pg_temp.dz(1, 1), pg_temp.gid('test4-b4'), 'https://example.com/b4-full.mp4', 'video', 'толық раунд')$$);
select pg_temp.fails('Д16. Бөтен матчқа дәлел жіберілмейді', $$select public.a782_submit_fixture_evidence(pg_temp.acc(207), 'guild_leader', pg_temp.dz(1, 1), pg_temp.gid('test4-b1'), 'https://example.com/x.png', 'screenshot', '')$$, '42501');
select pg_temp.fails('Д17. Дәлел сілтемесін өзгертуге болмайды', $$update public.fixture_evidence set url = 'https://example.com/fake.mp4'$$, '42501');
select pg_temp.fails('Д18. Дәлелді өшіруге болмайды', $$delete from public.fixture_evidence$$, '42501');
select pg_temp.fails('Д19. Жіберілген есептің санын өзгертуге болмайды', $$update public.fixture_reports set score_a = 9 where fixture_id = pg_temp.dz(1, 1)$$, '42501');
select pg_temp.fails('Д20. Жіберілген есептің дәлелін ауыстыруға болмайды', $$update public.fixture_reports set proof_url = 'https://example.com/other.png' where fixture_id = pg_temp.dz(1, 1)$$, '42501');
select pg_temp.fails('Д21. Есепті өшіруге болмайды', $$delete from public.fixture_reports where fixture_id = pg_temp.dz(1, 1)$$, '42501');
select pg_temp.fails('Д22. Басшы сол матчқа екінші есеп жібере алмайды', $$select public.a782_submit_fixture_report(pg_temp.acc(209), 'guild_leader', pg_temp.dz(1, 1), pg_temp.gid('test4-b3'), 1, 2, 'https://example.com/b3b.png', '', 'screenshot')$$, '23505');
select pg_temp.ok('Д23. Owner дәлел бойынша B4 жеңісін бекітеді (себебімен)', $$select public.a782_admin_resolve_fixture(null, pg_temp.dz(1, 1), 'approve', 1, 2, 'B4 видеосы B4 жеңісін көрсетеді')$$);
select pg_temp.is_true('Д24. Финал құрылды (B1–B4), видео міндетті; есептер шешілді; шешім журналда', $$(select guild_a = pg_temp.gid('test4-b1') and guild_b = pg_temp.gid('test4-b4') and require_video from public.tournament_fixtures where id = pg_temp.dz(2, 0))
  and (select array_agg(status order by status) from public.fixture_reports where fixture_id = pg_temp.dz(1, 1)) = array['accepted', 'rejected']
  and (select count(*) from public.audit_log where action = 'fixture.review' and details->>'decision' = 'approve' and details->>'review_before' = 'evidence_requested' and details->>'reason' like 'B4 видеосы%') = 1$$);
select pg_temp.fails('Д25. Финалға скриншот жеткіліксіз (видео/стрим міндетті)', $$select public.a782_submit_fixture_report(pg_temp.acc(207), 'guild_leader', pg_temp.dz(2, 0), pg_temp.gid('test4-b1'), 3, 0, 'https://example.com/f.png', '', 'screenshot')$$, '22023');
select pg_temp.ok('Д26. Финалға стрим жазбасы қабылданады', $$select public.a782_submit_fixture_report(pg_temp.acc(207), 'guild_leader', pg_temp.dz(2, 0), pg_temp.gid('test4-b1'), 3, 0, 'https://example.com/stream', '', 'stream')$$);
select pg_temp.ok('Д27. Owner B3-ке жалған есеп үшін ескерту береді', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-dz'), pg_temp.gid('test4-b3'), 'warning', 'Жалған есеп жіберді (2:1)', pg_temp.dz(1, 1))$$);
select pg_temp.fails('Д28. Себепсіз жаза жоқ', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-dz'), pg_temp.gid('test4-b4'), 'disqualify', 'x', null)$$, '22023');
select pg_temp.ok('Д29. Owner B4-ті турнирден шеттетеді', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-dz'), pg_temp.gid('test4-b4'), 'disqualify', 'Финалда жалған дәлел жіберді', null)$$);
select pg_temp.is_true('Д29а. B4-тің финалы 0:3 техникалық жеңіліс (B1 жеңді)', $$(select m.score_a || ':' || m.score_b from public.tournament_fixtures f join public.tournament_matches m on m.id = f.match_id where f.id = pg_temp.dz(2, 0)) = '3:0'$$);
select pg_temp.is_true('Д29б. B4 тіркеуі алынды', $$(select status from public.tournament_registrations where tournament_id = pg_temp.tid('test4-dz') and guild_id = pg_temp.gid('test4-b4') order by created_at desc limit 1) = 'withdrawn'$$);
select pg_temp.fails('Д30. Шеттетілген гильдия қайта шеттетілмейді / орын ала алмайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-dz'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test4-b4'), 'place', 1)))$$, '23514');
select pg_temp.fails('Д31. Жаза жазбасын өзгертуге болмайды', $$update public.guild_sanctions set reason = 'өшірілді'$$, '42501');
select pg_temp.is_true('Д32. Жазалар журналда, басшыларға хабар кетті', $$(select count(*) from public.audit_log where action = 'tournament.sanction') = 2
  and (select count(*) from public.a782_notifications where kind = 'guild.sanction') = 2
  and jsonb_array_length(public.a782_admin_sanctions(pg_temp.tid('test4-dz'))) = 2$$);
select pg_temp.ok('Д33. Owner кез келген матчқа видео талабын қояды', $$select public.a782_admin_set_fixture_video(null, (select id from public.tournament_fixtures where status = 'scheduled' order by created_at limit 1), true)$$);
select pg_temp.denied('Д34. authenticated шешім қабылдай алмайды', 'authenticated', $$select public.a782_admin_resolve_fixture(null, null, 'approve', 0, 0, 'x')$$);
select pg_temp.denied('Д35. anon дәлел жібере алмайды', 'anon', $$select public.a782_submit_fixture_evidence(null, 'guild_leader', null, null, 'https://example.com/a.png', 'video', '')$$);
-- Codex тексеруінен кейінгі түзетулер
select pg_temp.ok('Д36. Екінші даулы тор: test4-dz2 (B1–B2, B3–B4)', $$
  select public.a782_admin_save_tournament(null, null, 'test4-dz2', 'Test4 DZ2', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-dz2'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-dz2'), pg_temp.gid('test4-b' || i)) from generate_series(1, 4) i;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-dz2'), 'ongoing');
  select public.a782_admin_create_bracket(null, pg_temp.tid('test4-dz2'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], now() + interval '1 hour', 60);
  select public.a782_submit_fixture_report(pg_temp.acc(207), 'guild_leader', f.id, pg_temp.gid('test4-b1'), 2, 0, 'https://example.com/z1.png', '', 'screenshot'),
         public.a782_submit_fixture_report(pg_temp.acc(208), 'guild_leader', f.id, pg_temp.gid('test4-b2'), 2, 0, 'https://example.com/z2.png', '', 'screenshot')
    from public.tournament_fixtures f where f.tournament_id = pg_temp.tid('test4-dz2') and f.bracket_round = 1 and f.bracket_slot = 0$$);
create function pg_temp.dz2(r int, sl int) returns uuid language sql as $f$ select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-dz2') and bracket_round = r and bracket_slot = sl and status <> 'cancelled' $f$;
select pg_temp.fails('Д37. Сәйкес есептерге қарсы нәтижені тікелей растауға болмайды', $$select public.a782_admin_confirm_fixture(null, pg_temp.dz2(1, 0), 0, 2)$$, 'P0001');
select pg_temp.ok('Д38. Owner видео талабын қосады (есептер тек скриншот)', $$select public.a782_admin_set_fixture_video(null, pg_temp.dz2(1, 0), true)$$);
select pg_temp.is_true('Д38а. Матч видео дәлелін күтеді, басшыларға хабар', $$(select review from public.tournament_fixtures where id = pg_temp.dz2(1, 0)) = 'evidence_requested'
  and (select count(*) from public.a782_notifications where kind = 'fixture.review' and payload->>'tournament' = 'Test4 DZ2') = 2$$);
select pg_temp.fails('Д38б. Видеосыз тікелей растау жоқ', $$select public.a782_admin_confirm_fixture(null, pg_temp.dz2(1, 0), 2, 0)$$, 'P0001');
select pg_temp.ok('Д39. Видео келді, Owner себебімен бекітеді (B1 жеңді)', $$
  select public.a782_submit_fixture_evidence(pg_temp.acc(207), 'guild_leader', pg_temp.dz2(1, 0), pg_temp.gid('test4-b1'), 'https://example.com/z1.mp4', 'video', '');
  select public.a782_admin_resolve_fixture(null, pg_temp.dz2(1, 0), 'approve', 2, 0, 'Видео 2:0 көрсетеді')$$);
select pg_temp.fails('Д40. Келесі турды күтіп тұрған B1-ді шеттету тоқтатылады', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-dz2'), pg_temp.gid('test4-b1'), 'disqualify', 'Жалған видео жіберді', null)$$, 'P0001');
select pg_temp.ok('Д41. B3 есепсіз қосымша дәлел жібереді', $$select public.a782_submit_fixture_evidence(pg_temp.acc(209), 'guild_leader', pg_temp.dz2(1, 1), pg_temp.gid('test4-b3'), 'https://example.com/z3.mp4', 'video', 'алдын ала')$$);
select pg_temp.is_true('Д41а. Есепсіз дәлел де Owner кезегінде', $$exists (select 1 from jsonb_array_elements(public.a782_admin_review_queue()) q where (q->>'id')::uuid = pg_temp.dz2(1, 1))$$);
select pg_temp.ok('Д42. Қатар матч расталды → финал құрылды → енді B1 шеттетіледі', $$
  select public.a782_admin_confirm_fixture(null, pg_temp.dz2(1, 1), 1, 0);
  select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-dz2'), pg_temp.gid('test4-b1'), 'disqualify', 'Жалған видео жіберді', null)$$);
select pg_temp.is_true('Д42а. Финал B1 үшін 0:3 техникалық жеңіліс', $$(select case when f.guild_a = pg_temp.gid('test4-b1') then m.score_a || ':' || m.score_b else m.score_b || ':' || m.score_a end
  from public.tournament_fixtures f join public.tournament_matches m on m.id = f.match_id where f.id = pg_temp.dz2(2, 0)) = '0:3'$$);select pg_temp.is_true('Д43. Даулы матч пен жаңа дәлел Owner хабар кезегінде, бір-ақ рет', $$(select count(*) from jsonb_array_elements(public.a782_owner_alerts_claim(50)) x where (x->>'id')::uuid = pg_temp.dz(2, 0)) = 0
  and (select count(*) from public.tournament_fixtures where owner_alert and status = 'scheduled') = 0$$);
select pg_temp.ok('Д43а. Жаңа дау Owner кезегіне түседі', $$
  select public.a782_admin_save_tournament(null, null, 'test4-dz3', 'Test4 DZ3', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-dz3'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-dz3'), pg_temp.gid('test4-b' || i)) from generate_series(2, 3) i;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-dz3'), 'ongoing');
  select public.a782_admin_create_fixture(null, pg_temp.tid('test4-dz3'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), '1-тур', now() + interval '2 hour');
  select public.a782_submit_fixture_report(pg_temp.acc(208), 'guild_leader', f.id, pg_temp.gid('test4-b2'), 2, 0, 'https://example.com/y2.png', '', 'screenshot'),
         public.a782_submit_fixture_report(pg_temp.acc(209), 'guild_leader', f.id, pg_temp.gid('test4-b3'), 0, 2, 'https://example.com/y3.png', '', 'screenshot')
    from public.tournament_fixtures f where f.tournament_id = pg_temp.tid('test4-dz3')$$);
select pg_temp.ok('Д43б. Бот Owner кезегін алады', $$select public.a782_owner_alerts_claim(50)$$);
select pg_temp.is_true('Д43в. Кезек босады (қайта жіберілмейді)', $$public.a782_owner_alerts_claim(50) = '[]'::jsonb
  and (select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-dz3') and review = 'disputed' and not owner_alert) = 1$$);
select pg_temp.is_true('Д44. Гильдия рейтинг тарихы ашық тізім ретінде қайтады', $$jsonb_typeof(public.a782_guild_rating_history('test4-b1')) = 'array'
  and public.a782_guild_rating_history('zz-joq') = '[]'::jsonb$$);
select pg_temp.denied('Д45. anon Owner хабар кезегін ала алмайды', 'anon', $$select public.a782_owner_alerts_claim(5)$$);
-- Codex қауіпсіздік аудитінен кейінгі түзетулер
select pg_temp.fails('Д46. Дау шешілмей турнир аяқталмайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-dz3'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test4-b2'), 'place', 1)))$$, 'P0001');
select pg_temp.ok('Д47. Екі басшы бірдей 1:0 жібереді', $$
  select public.a782_admin_create_fixture(null, pg_temp.tid('test4-dz3'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), '2-тур', now() + interval '3 hour');
  select public.a782_submit_fixture_report(pg_temp.acc(208), 'guild_leader', f.id, pg_temp.gid('test4-b2'), 1, 0, 'https://example.com/w2.png', '', 'screenshot'),
         public.a782_submit_fixture_report(pg_temp.acc(209), 'guild_leader', f.id, pg_temp.gid('test4-b3'), 1, 0, 'https://example.com/w3.png', '', 'screenshot')
    from public.tournament_fixtures f where f.tournament_id = pg_temp.tid('test4-dz3') and f.round = '2-тур'$$);
select pg_temp.fails('Д47а. Сәйкес есептерге қарсы шешім себепсіз болмайды', $$select public.a782_admin_resolve_fixture(null, (select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-dz3') and round = '2-тур'), 'approve', 0, 1, '')$$, '22023');
select pg_temp.fails('Д48. Түзетуден кейін ескі финал ID-і расталмайды (ескі бот батырмасы)', $$select public.a782_admin_confirm_fixture(null, (select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and status = 'cancelled' and bracket_round = 2 and bracket_slot = 0), 1, 0)$$, 'P0001');
select pg_temp.ok('Д49. Басшылықтан кеткен адамға арналған кезектегі хабар', $$insert into public.a782_notifications (account_id, telegram_id, kind, payload)
  values (pg_temp.acc(207), (select telegram_id from public.accounts where id = pg_temp.acc(207)), 'fixture.review', jsonb_build_object('guild', 'Бұрынғы гильдия'))$$);
select pg_temp.ok('Д49а. Бот кезекті алады', $$select public.a782_notifications_claim(100)$$);
select pg_temp.is_true('Д49б. Ол жіберілмейді (not_leader)', $$(select state || ':' || last_error from public.a782_notifications where payload->>'guild' = 'Бұрынғы гильдия') = 'failed:not_leader'$$);-- 32 және 64 гильдиялық тордың логикасы: соңына дейін ойнатылады
select pg_temp.ok('ТР1. 64 тест гильдиясы', $$select public.a782_create_guild(null, 'test4-x' || i, 'Test4 X' || i, 'Test4 FF', '', '', '', 999999990001000 + i, 'LX' || i, '') from generate_series(1, 64) i$$);
create function pg_temp.play_out(p_t uuid) returns int language plpgsql as $f$
declare n int := 0; fx record;
begin
  loop
    select id into fx from public.tournament_fixtures where tournament_id = p_t and status = 'scheduled' and bracket_round is not null order by bracket_round, bracket_slot limit 1;
    exit when not found;
    perform public.a782_admin_confirm_fixture(null, fx.id, 2, 0);
    n := n + 1;
  end loop;
  return n;
end $f$;
create function pg_temp.make_bracket(p_slug text, p_n int) returns void language plpgsql as $f$
begin
  perform public.a782_admin_save_tournament(null, null, p_slug, 'Test4 ' || p_n, 'test4-ff', '', '', '', 64, 1, 5, 2, null, null, now() + interval '1 day', null);
  perform public.a782_admin_set_tournament_status(null, pg_temp.tid(p_slug), 'registration');
  perform public.a782_admin_add_guild(null, pg_temp.tid(p_slug), pg_temp.gid('test4-x' || i)) from generate_series(1, p_n) i;
  perform public.a782_admin_set_tournament_status(null, pg_temp.tid(p_slug), 'ongoing');
  perform public.a782_admin_create_bracket(null, pg_temp.tid(p_slug), (select array_agg(pg_temp.gid('test4-x' || i) order by i) from generate_series(1, p_n) i), now() + interval '1 hour', 30);
end $f$;
select pg_temp.ok('ТР2. 32 гильдиялық тор құрылды', $$select pg_temp.make_bracket('test4-t32', 32)$$);
select pg_temp.is_true('ТР3. 32: бірінші турда 16 матч', $$(select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-t32') and bracket_round = 1) = 16$$);
select pg_temp.is_true('ТР4. 32: соңына дейін 32 матч (үшінші орынмен) расталды', $$pg_temp.play_out(pg_temp.tid('test4-t32')) = 32$$);
select pg_temp.is_true('ТР5. 32: турлар 16/8/4/2/2 (финал + үшінші орын), финал видеомен, чемпион — X1', $$(select array_agg(c order by r) from (select bracket_round r, count(*) c from public.tournament_fixtures
     where tournament_id = pg_temp.tid('test4-t32') and status = 'confirmed' group by 1) q) = array[16, 8, 4, 2, 2]::bigint[]
  and (select require_video and guild_a = pg_temp.gid('test4-x1') from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-t32') and bracket_round = 5 and bracket_slot = 0)
  and (select count(*) from public.tournament_matches m join public.tournament_fixtures f on f.match_id = m.id where f.tournament_id = pg_temp.tid('test4-t32')) = 32$$);
select pg_temp.ok('ТР6. 64 гильдиялық тор құрылды', $$select pg_temp.make_bracket('test4-t64', 64)$$);
select pg_temp.is_true('ТР7. 64: соңына дейін 64 матч (үшінші орынмен) расталды', $$pg_temp.play_out(pg_temp.tid('test4-t64')) = 64$$);
select pg_temp.is_true('ТР8. 64: турлар 32/16/8/4/2/2, жалғыз финал, әр гильдия бір-ақ рет жеңіледі', $$(select array_agg(c order by r) from (select bracket_round r, count(*) c from public.tournament_fixtures
     where tournament_id = pg_temp.tid('test4-t64') and status = 'confirmed' group by 1) q) = array[32, 16, 8, 4, 2, 2]::bigint[]
  and (select count(distinct case when m.score_a > m.score_b then f.guild_b else f.guild_a end) from public.tournament_fixtures f join public.tournament_matches m on m.id = f.match_id
        where f.tournament_id = pg_temp.tid('test4-t64')) = 63$$);



-- ===================== Ф. Соңғы сынақ: 8 гильдиялық турнир басынан аяғына дейін (рейтинг v1) =====================
create function pg_temp.ff(p_slug text, r int, s int) returns uuid language sql as $f$ select id from public.tournament_fixtures where tournament_id = pg_temp.tid(p_slug) and bracket_round = r and bracket_slot = s and status <> 'cancelled' $f$;
create function pg_temp.pts(p_slug text, p_guild text, p_kind text default null) returns bigint language sql as $f$
  select coalesce(sum(points), 0) from public.rating_events where tournament_id = pg_temp.tid(p_slug) and guild_id = pg_temp.gid(p_guild) and (p_kind is null or kind = p_kind) $f$;
select pg_temp.ok('Ф1. Рейтинг формуласы v1 сақталып, Owner бекітті: жеңіс +30, орын 100/60/30, қатысу 0', $$
  select public.a782_admin_save_rating_formula(null, 'test4-ff', '{"type":"placement_table","places":[100,60,30],"participation":0,"min_guilds":4,"match_win":30}', 'v1');
  select public.a782_admin_approve_rating_formula(null, (select max(id) from public.rating_formulas where game = 'Test4 FF'))$$);
select pg_temp.ok('Ф2. 8 гильдиялық турнир, жеребе: X1–X2, X3–X4, X5–X6, X7–X8', $$select pg_temp.make_bracket('test4-f8', 8)$$);
select pg_temp.is_true('Ф3. 1/4 финал: 4 матч, BYE жоқ, мерзімдер әдепкі 15/60', $$(select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-f8') and bracket_round = 1) = 4
  and public.a782_tournament_meta('test4-f8') = '{"byes": [], "late_wait_minutes": 15, "report_deadline_minutes": 60}'::jsonb$$);
select pg_temp.ok('Ф4. 1/4 (X1–X2): екі басшы бірдей 2:1 жіберді', $$
  select public.a782_submit_fixture_report(pg_temp.acc(1001), 'guild_leader', pg_temp.ff('test4-f8', 1, 0), pg_temp.gid('test4-x1'), 2, 1, 'https://example.com/f1.png', '', 'screenshot');
  select public.a782_submit_fixture_report(pg_temp.acc(1002), 'guild_leader', pg_temp.ff('test4-f8', 1, 0), pg_temp.gid('test4-x2'), 2, 1, 'https://example.com/f2.png', '', 'screenshot')$$);
select pg_temp.ok('Ф5. Owner растады', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 1, 0), 2, 1)$$);
select pg_temp.ok('Ф6. Жалған нәтиже: X4 басшысы өзін жеңімпаз деп жіберді (X3 2:0 деп)', $$
  select public.a782_submit_fixture_report(pg_temp.acc(1003), 'guild_leader', pg_temp.ff('test4-f8', 1, 1), pg_temp.gid('test4-x3'), 2, 0, 'https://example.com/f3.png', '', 'screenshot');
  select public.a782_submit_fixture_report(pg_temp.acc(1004), 'guild_leader', pg_temp.ff('test4-f8', 1, 1), pg_temp.gid('test4-x4'), 0, 2, 'https://example.com/f4.png', '', 'screenshot')$$);
select pg_temp.is_true('Ф7. Дау: DISPUTED, Owner-ге хабар белгісі, тікелей растау тыйым', $$(select review = 'disputed' and owner_alert from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 1, 1))$$);
select pg_temp.fails('Ф8. Даулы матч тікелей расталмайды', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 1, 1), 2, 0)$$, 'P0001');
select pg_temp.ok('Ф9. Owner дәлел бойынша X3 жеңісін себебімен бекітті', $$select public.a782_admin_resolve_fixture(null, pg_temp.ff('test4-f8', 1, 1), 'approve', 2, 0, 'Видео бойынша X3 жеңді, X4 есебі жалған')$$);
select pg_temp.ok('Ф10. X5–X6 2:0, X7–X8 0:2 (қате енгізілді)', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 1, 2), 2, 0);
  select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 1, 3), 0, 2)$$);
select pg_temp.is_true('Ф11. Жартылай финалдар: X1–X3, X5–X8', $$(select guild_a = pg_temp.gid('test4-x1') and guild_b = pg_temp.gid('test4-x3') from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 2, 0))
  and (select guild_a = pg_temp.gid('test4-x5') and guild_b = pg_temp.gid('test4-x8') from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 2, 1))$$);
select pg_temp.ok('Ф12. Қауіпсіз түзету: X7–X8 нәтижесі 2:0 болып түзетілді (себебімен)', $$select public.a782_admin_correct_fixture(null, pg_temp.ff('test4-f8', 1, 3), 2, 0, 'Скриншотта X7 жеңгені анық')$$);
select pg_temp.is_true('Ф13. Жартылай финал жаңа ID-мен X5–X7; ескі X8 жеңісі өшті', $$(select guild_a = pg_temp.gid('test4-x5') and guild_b = pg_temp.gid('test4-x7') from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 2, 1))
  and (select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-f8') and bracket_round = 2 and bracket_slot = 1 and status = 'cancelled') = 1
  and not exists (select 1 from public.tournament_matches where tournament_id = pg_temp.tid('test4-f8') and score_b = 2 and guild_b = pg_temp.gid('test4-x8'))$$);
select pg_temp.fails('Ф14. Тор аяқталмай нәтиже енгізілмейді', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-f8'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test4-x1'), 'place', 1)))$$, 'P0001');
select pg_temp.ok('Ф15. Жартылай финалдар: X1 2:1 X3, X7 2:0 X5', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 2, 0), 2, 1);
  select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 2, 1), 0, 2)$$);
select pg_temp.is_true('Ф16. Финал X1–X7 (видео міндетті) және үшінші орын X3–X5 құрылды', $$(select guild_a = pg_temp.gid('test4-x1') and guild_b = pg_temp.gid('test4-x7') and round = 'Финал' and require_video from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 3, 0))
  and (select guild_a = pg_temp.gid('test4-x3') and guild_b = pg_temp.gid('test4-x5') and round = 'Үшінші орын' from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 3, 1))$$);
select pg_temp.ok('Ф17. Финал (BO5, бір матч) X1 3:2; үшінші орын X5 2:1', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 3, 0), 3, 2);
  select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 3, 1), 1, 2)$$);
select pg_temp.fails('Ф18. Қайталанған растау (екінші басу) өтпейді', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 3, 0), 3, 2)$$, 'P0001');
select pg_temp.fails('Ф19. Бір матч ID екі матч кестесіне жазылмайды (бірегей)', $$update public.tournament_fixtures set match_id = (select match_id from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 3, 0)) where id = pg_temp.ff('test4-f8', 3, 1)$$, '23505');
select pg_temp.is_true('Ф20. Чемпион X1; 8 матч, үшінші орын соңынан', $$public.a782_bracket_winner(pg_temp.tid('test4-f8'), 3, 0) = pg_temp.gid('test4-x1')
  and (select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-f8') and status = 'confirmed') = 8
  and (select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-f8')) = 8$$);
select pg_temp.fails('Ф21. Орындар торға сәйкес болмаса нәтиже қабылданбайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-f8'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test4-x7'), 'place', 1), jsonb_build_object('guild_id', pg_temp.gid('test4-x1'), 'place', 2)))$$, '23514');
select pg_temp.fails('Ф21а. Чемпионсыз нәтиже (тек 5-орын) қабылданбайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-f8'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test4-x1'), 'place', 5)))$$, '23514');
select pg_temp.fails('Ф21б. Үшінші орын ойналса 3–4 орын міндетті', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-f8'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test4-x1'), 'place', 1), jsonb_build_object('guild_id', pg_temp.gid('test4-x7'), 'place', 2)))$$, '23514');
select pg_temp.fails('Ф21в. Торы бар турнирге қолмен матч енгізілмейді (бір матч екі рет саналмайды)', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-f8'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 2, 0, 'қосымша', 'a7820000-0000-4000-8000-00000000c0f8')$$, 'P0001');
select pg_temp.ok('Ф22. Нәтиже: 1 X1, 2 X7, 3 X5, 4 X3, 5–8 X2/X4/X6/X8', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-f8'), (select jsonb_agg(jsonb_build_object('guild_id', pg_temp.gid('test4-x' || g), 'place', p))
  from unnest(array[1, 7, 5, 3, 2, 4, 6, 8], array[1, 2, 3, 4, 5, 6, 7, 8]) u(g, p)))$$);
select pg_temp.is_true('Ф23. Ұпай берілді: 3 орын бонусы + 4 гильдияның матч жеңістері = 7 оқиға', $$public.a782_admin_award_tournament_rating(null, pg_temp.tid('test4-f8')) = 7$$);
select pg_temp.is_true('Ф24. X1 = 3×30 + 100 = 190; X7 = 2×30 + 60 = 120; X5 = 2×30 + 30 = 90; X3 = 30; X2/X4/X6/X8 = 0', $$
  pg_temp.pts('test4-f8', 'test4-x1') = 190 and pg_temp.pts('test4-f8', 'test4-x1', 'verified_activity') = 90 and pg_temp.pts('test4-f8', 'test4-x1', 'tournament_place') = 100
  and pg_temp.pts('test4-f8', 'test4-x7') = 120 and pg_temp.pts('test4-f8', 'test4-x7', 'verified_activity') = 60
  and pg_temp.pts('test4-f8', 'test4-x5') = 90 and pg_temp.pts('test4-f8', 'test4-x5', 'tournament_place') = 30
  and pg_temp.pts('test4-f8', 'test4-x3') = 30 and pg_temp.pts('test4-f8', 'test4-x3', 'tournament_place') = 0
  and pg_temp.pts('test4-f8', 'test4-x2') + pg_temp.pts('test4-f8', 'test4-x4') + pg_temp.pts('test4-f8', 'test4-x6') + pg_temp.pts('test4-f8', 'test4-x8') = 0
  and (select sum(points) from public.rating_events where tournament_id = pg_temp.tid('test4-f8')) = 430$$);
select pg_temp.is_true('Ф25. Тарих: матч жеңісі мен турнир бонусы бөлек жазба, формула нұсқасы сақталған', $$
  (select count(*) from jsonb_array_elements(public.a782_guild_rating_history('test4-x1')) h where h->>'tournament_slug' = 'test4-f8') = 2
  and (select reason from public.rating_events where tournament_id = pg_temp.tid('test4-f8') and guild_id = pg_temp.gid('test4-x1') and kind = 'verified_activity') like 'Матч жеңістері: 3 × 30 —%(формула v%)'
  and (select count(distinct formula_id) from public.rating_events where tournament_id = pg_temp.tid('test4-f8')) = 1
  and (select formula_id from public.tournament_awards where tournament_id = pg_temp.tid('test4-f8')) = (select id from public.rating_formulas where game = 'Test4 FF' and status = 'approved')$$);
select pg_temp.fails('Ф26. Ұпай екінші рет берілмейді', $$select public.a782_admin_award_tournament_rating(null, pg_temp.tid('test4-f8'))$$, 'P0001');
select pg_temp.ok('Ф27. Жаңа формула v2 (жеңіс +50) бекітілді', $$
  select public.a782_admin_save_rating_formula(null, 'test4-ff', '{"type":"placement_table","places":[100,60,30],"participation":0,"min_guilds":4,"match_win":50}', 'v2');
  select public.a782_admin_approve_rating_formula(null, (select max(id) from public.rating_formulas where game = 'Test4 FF'))$$);
select pg_temp.is_true('Ф28. Өткен турнир қайта есептелмейді (X1 бәрібір 190)', $$pg_temp.pts('test4-f8', 'test4-x1') = 190 and (select sum(points) from public.rating_events where tournament_id = pg_temp.tid('test4-f8')) = 430$$);
select pg_temp.fails('Ф29. Аяқталған турнирде себепсіз шеттету жоқ', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-f8'), pg_temp.gid('test4-x7'), 'disqualify', 'жоқ', null)$$, '22023');
select pg_temp.fails('Ф30. Аяқталған турнирде ескерту берілмейді', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-f8'), pg_temp.gid('test4-x7'), 'warning', 'Кеш келді деген шағым', null)$$, 'P0001');
select pg_temp.is_true('Ф31. Кейін дәлелденген алаяқтық: X7 шеттетілді', $$public.a782_admin_sanction_guild(null, pg_temp.tid('test4-f8'), pg_temp.gid('test4-x7'), 'disqualify', 'Жартылай финалда бөгде ойыншы ойнағаны дәлелденді', null) = 0$$);
select pg_temp.is_true('Ф32. X7-нің 120 ұпайы аудиттелетін түзетумен қайтарылды; басқаларға тимейді; себеп сақталған', $$pg_temp.pts('test4-f8', 'test4-x7') = 0
  and (select points from public.rating_events where tournament_id = pg_temp.tid('test4-f8') and guild_id = pg_temp.gid('test4-x7') and kind = 'manual_adjustment') = -120
  and (select reason from public.rating_events where tournament_id = pg_temp.tid('test4-f8') and guild_id = pg_temp.gid('test4-x7') and kind = 'manual_adjustment') = 'Турнирден шеттетілді, ұпай қайтарылды: Test4 8'
  and pg_temp.pts('test4-f8', 'test4-x1') = 190 and pg_temp.pts('test4-f8', 'test4-x5') = 90
  and exists (select 1 from public.guild_sanctions where tournament_id = pg_temp.tid('test4-f8') and guild_id = pg_temp.gid('test4-x7') and kind = 'disqualify' and reason like '%бөгде%')
  and exists (select 1 from public.audit_log where action = 'tournament.sanction' and entity_id = pg_temp.tid('test4-f8')::text and (details->>'revoked_points')::int = 120)$$);
select pg_temp.fails('Ф33. Қайта шеттету (екі рет қайтару) жоқ', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-f8'), pg_temp.gid('test4-x7'), 'disqualify', 'Тағы бір рет шеттету', null)$$, 'P0001');
select pg_temp.fails('Ф34. Аяқталған турнир мерзімі өзгермейді', $$select public.a782_admin_set_tournament_timing(null, pg_temp.tid('test4-f8'), 10, 30, 'себеп жазылды')$$, 'P0001');

-- ФБ. 6 гильдия: BYE, жүріп жатқанда шеттету, мерзім
select pg_temp.ok('ФБ1. 6 гильдиялық тор (X11–X16)', $$
  select public.a782_admin_save_tournament(null, null, 'test4-b6', 'Test4 B6', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-b6'), 'registration');
  select public.a782_admin_set_tournament_timing(null, pg_temp.tid('test4-b6'), 20, 90, '');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-b6'), pg_temp.gid('test4-x' || i)) from generate_series(11, 16) i;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-b6'), 'ongoing');
  select public.a782_admin_create_bracket(null, pg_temp.tid('test4-b6'), (select array_agg(pg_temp.gid('test4-x' || i) order by i) from generate_series(11, 16) i), now() + interval '1 hour', 30)$$);
select pg_temp.is_true('ФБ2. Өлшемі 8, 2 BYE екі жартыда (X11 — 0-орын, X14 — 2-орын), 2 матч, BYE үшін матч жазылмайды', $$(select size from public.tournament_brackets where tournament_id = pg_temp.tid('test4-b6')) = 8
  and (select jsonb_agg(jsonb_build_array(b->'slot', b->'guild'->>'name')) from jsonb_array_elements(public.a782_tournament_meta('test4-b6')->'byes') b) = '[[0, "Test4 X11"], [2, "Test4 X14"]]'::jsonb
  and (select array_agg(bracket_slot order by bracket_slot) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-b6')) = array[1, 3]::smallint[]
  and not exists (select 1 from public.tournament_matches where tournament_id = pg_temp.tid('test4-b6'))
  and (public.a782_tournament_meta('test4-b6')->>'late_wait_minutes')::int = 20 and (public.a782_tournament_meta('test4-b6')->>'report_deadline_minutes')::int = 90$$);
select pg_temp.fails('ФБ3. Басталған турнирде мерзім себепсіз өзгермейді', $$select public.a782_admin_set_tournament_timing(null, pg_temp.tid('test4-b6'), 15, 60, '')$$, '22023');
select pg_temp.fails('ФБ4. Мерзім шектен тыс (5 минут) болмайды', $$select public.a782_admin_set_tournament_timing(null, pg_temp.tid('test4-b6'), 15, 5, 'себеп жазылды')$$, '22023');
select pg_temp.ok('ФБ5. Себебімен өзгертілді (60 мин), аудитке жазылды', $$select public.a782_admin_set_tournament_timing(null, pg_temp.tid('test4-b6'), 15, 60, 'Лидерлер келісімімен қайтарылды')$$);
select pg_temp.is_true('ФБ6. Аудитте ескі/жаңа мән мен себеп', $$exists (select 1 from public.audit_log where action = 'tournament.timing' and entity_id = pg_temp.tid('test4-b6')::text and details->>'deadline_from' = '90' and details->>'deadline_to' = '60' and details->>'reason' like 'Лидерлер%')$$);
select pg_temp.fails('ФБ7. BYE алған X14 келесі қарсыласын күтіп тұр: шеттету кейінге қалады', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-b6'), pg_temp.gid('test4-x14'), 'disqualify', 'тексеру үшін шеттету', null)$$, 'P0001');
select pg_temp.ok('ФБ8. Матч 2 сағат бұрын басталған; X16 есебі 61 минут бұрын жіберілген (мерзім 60)', $$select public.a782_admin_reschedule_fixture(null, pg_temp.ff('test4-b6', 1, 3), now() - interval '2 hours');
  insert into public.fixture_reports (fixture_id, guild_id, score_a, score_b, proof_url, proof_kind, note, submitted_by, created_at)
  values (pg_temp.ff('test4-b6', 1, 3), pg_temp.gid('test4-x16'), 0, 2, 'https://example.com/x16.png', 'screenshot', '', pg_temp.acc(1016), now() - interval '61 minutes')$$);
select pg_temp.fails('ФБ9. Мерзім өткен соң X15 есебі қабылданбайды (Owner шешеді)', $$select public.a782_submit_fixture_report(pg_temp.acc(1015), 'guild_leader', pg_temp.ff('test4-b6', 1, 3), pg_temp.gid('test4-x15'), 2, 0, 'https://example.com/x15.png', '', 'screenshot')$$, 'P0001');
select pg_temp.is_true('ФБ10. Owner кезегінде мерзімі өткені белгіленген', $$(select (q->>'overdue')::boolean and (q->>'late_wait_minutes')::int = 15 from jsonb_array_elements(public.a782_admin_review_queue()) q where q->>'id' = pg_temp.ff('test4-b6', 1, 3)::text)$$);
select pg_temp.ok('ФБ10а. X12–X13 матчы ертеңге ауыстырылды; X13 алдын ала есеп жіберді', $$select public.a782_admin_reschedule_fixture(null, pg_temp.ff('test4-b6', 1, 1), now() + interval '1 day');
  insert into public.fixture_reports (fixture_id, guild_id, score_a, score_b, proof_url, proof_kind, note, submitted_by, created_at)
  values (pg_temp.ff('test4-b6', 1, 1), pg_temp.gid('test4-x13'), 2, 0, 'https://example.com/x13.png', 'screenshot', '', pg_temp.acc(1013), now() - interval '3 hours')$$);
select pg_temp.ok('ФБ10б. Матч басталмағандықтан мерзім әлі санала бастаған жоқ: X12 есебі қабылданады', $$select public.a782_submit_fixture_report(pg_temp.acc(1012), 'guild_leader', pg_temp.ff('test4-b6', 1, 1), pg_temp.gid('test4-x12'), 2, 0, 'https://example.com/x12.png', '', 'screenshot')$$);
select pg_temp.ok('ФБ11. Owner дәлел бойынша X15 2:0; X12 2:0 X13', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-b6', 1, 3), 2, 0);
  select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-b6', 1, 1), 2, 0)$$);
select pg_temp.is_true('ФБ12. Жартылай финалдар: X11 (BYE) – X12, X14 (BYE) – X15', $$(select guild_a = pg_temp.gid('test4-x11') and guild_b = pg_temp.gid('test4-x12') from public.tournament_fixtures where id = pg_temp.ff('test4-b6', 2, 0))
  and (select guild_a = pg_temp.gid('test4-x14') and guild_b = pg_temp.gid('test4-x15') from public.tournament_fixtures where id = pg_temp.ff('test4-b6', 2, 1))$$);
select pg_temp.is_true('ФБ13. Жүріп жатқанда X12 шеттетілді (алаяқтық): жартылай финалы техникалық жеңіліс', $$public.a782_admin_sanction_guild(null, pg_temp.tid('test4-b6'), pg_temp.gid('test4-x12'), 'disqualify', 'Есептегі скриншот жасанды екені дәлелденді', null) = 1$$);
select pg_temp.is_true('ФБ14. Техникалық нәтиже белгіленген, X11 финалда', $$(select technical from public.tournament_matches m join public.tournament_fixtures f on f.match_id = m.id where f.id = pg_temp.ff('test4-b6', 2, 0))
  and public.a782_bracket_winner(pg_temp.tid('test4-b6'), 2, 0) = pg_temp.gid('test4-x11')$$);
select pg_temp.ok('ФБ15. Жартылай финал: X14 2:1 X15', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-b6', 2, 1), 2, 1)$$);
select pg_temp.is_true('ФБ16. Финал X11–X14; үшінші орын матчы жоқ (X12 шеттетілген), аудитте белгі', $$(select guild_a = pg_temp.gid('test4-x11') and guild_b = pg_temp.gid('test4-x14') from public.tournament_fixtures where id = pg_temp.ff('test4-b6', 3, 0))
  and pg_temp.ff('test4-b6', 3, 1) is null
  and exists (select 1 from public.audit_log where action = 'tournament.third_place_walkover' and entity_id = pg_temp.tid('test4-b6')::text)$$);
select pg_temp.ok('ФБ16а. Финал X14 2:0', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-b6', 3, 0), 0, 2)$$);
select pg_temp.fails('ФБ16б. Үшінші орын матчсыз: 3-орын басқа гильдияға (X13) берілмейді', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-b6'), (select jsonb_agg(jsonb_build_object('guild_id', pg_temp.gid('test4-x' || g), 'place', p))
    from unnest(array[14, 11, 13, 15], array[1, 2, 3, 4]) u(g, p)))$$, '23514');
select pg_temp.fails('ФБ16в. 4-орын шеттетілген X12-нікі: оны X13 алмайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-b6'), (select jsonb_agg(jsonb_build_object('guild_id', pg_temp.gid('test4-x' || g), 'place', p))
    from unnest(array[14, 11, 15, 13], array[1, 2, 3, 4]) u(g, p)))$$, '23514');
select pg_temp.ok('ФБ17. Нәтиже: 1 X14, 2 X11, 3 X15, 4-орын бос, 5 X13, 6 X16', $$
  select public.a782_admin_record_results(null, pg_temp.tid('test4-b6'), (select jsonb_agg(jsonb_build_object('guild_id', pg_temp.gid('test4-x' || g), 'place', p))
    from unnest(array[14, 11, 15, 13, 16], array[1, 2, 3, 5, 6]) u(g, p)))$$);
select pg_temp.is_true('ФБ18. v2 бойынша (жеңіс +50) берілді: 3 бонус + X14, X15 жеңістері = 5 оқиға', $$public.a782_admin_award_tournament_rating(null, pg_temp.tid('test4-b6')) = 5$$);
select pg_temp.is_true('ФБ19. X14 = 2×50 + 100 = 200 (BYE 0); X11 = 60 (техникалық жеңіс 0); X15 = 50 + 30 = 80 (адал жеңіс сақталды); X12 = 0 (шеттетілген); X13 = X16 = 0', $$
  pg_temp.pts('test4-b6', 'test4-x14') = 200 and pg_temp.pts('test4-b6', 'test4-x11') = 60 and pg_temp.pts('test4-b6', 'test4-x15') = 80
  and pg_temp.pts('test4-b6', 'test4-x12') = 0 and pg_temp.pts('test4-b6', 'test4-x13') = 0 and pg_temp.pts('test4-b6', 'test4-x16') = 0
  and (select details->'excluded' from public.audit_log where action = 'rating.awarded' and entity_id = pg_temp.tid('test4-b6')::text) = jsonb_build_array(pg_temp.gid('test4-x12'))$$);

-- ФИ. Owner қолмен енгізетін матч: қайталанатын сұраныстан қорғау
select pg_temp.ok('ФИ1. test4-m1 турнирі (X1, X2) жүріп жатыр', $$
  select public.a782_admin_save_tournament(null, null, 'test4-m1', 'Test4 M1', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-m1'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-m1'), pg_temp.gid(x)) from unnest(array['test4-x1', 'test4-x2']) x;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-m1'), 'ongoing')$$);
select pg_temp.ok('ФИ2. Матч енгізілді (кілт K1)', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 2, 1, 'BO3', 'a7820000-0000-4000-8000-00000000c001')$$);
select pg_temp.is_true('ФИ3. Сол сұраныс қайта жіберілді: сол матч қайтарылады, жаңасы жазылмайды', $$(public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 2, 1, 'BO3', 'a7820000-0000-4000-8000-00000000c001')->>'replayed')::boolean
  and (select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-m1')) = 1$$);
select pg_temp.fails('ФИ4. Сол кілт басқа есеппен — қате', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 1, 2, 'BO3', 'a7820000-0000-4000-8000-00000000c001')$$, '23505');
select pg_temp.fails('ФИ5. Кілтсіз енгізу жоқ', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 2, 1, 'BO3', null)$$, '22023');
select pg_temp.fails('ФИ6. Дерекқор деңгейінде де бір кілт — бір матч (бірегей индекс)', $$insert into public.tournament_matches (tournament_id, game, guild_a, guild_b, score_a, score_b, request_id)
  values (pg_temp.tid('test4-m1'), 'Test4 FF', pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 2, 1, 'a7820000-0000-4000-8000-00000000c001')$$, '23505');
select pg_temp.fails('ФИ6а. Бетті жаңартып (жаңа кілт) сол жұпты басқа тур атауымен қайта енгізу — қате, ұпай екі еселенбейді', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x2'), pg_temp.gid('test4-x1'), 1, 2, 'Қайта ойын', 'a7820000-0000-4000-8000-00000000c009')$$, '23505');
select pg_temp.fails('ФИ6б. Қайта ойын себепсіз жазылмайды', $$select public.a782_admin_record_replay(null, (select id from public.tournament_matches where request_id = 'a7820000-0000-4000-8000-00000000c001'), 0, 2, '  ', 'a7820000-0000-4000-8000-00000000c002')$$, '22023');
select set_config('a782.fi_orig', (select id::text from public.tournament_matches where request_id = 'a7820000-0000-4000-8000-00000000c001'), false);
select pg_temp.ok('ФИ7. «Қайта ойын» әрекеті себебімен орындалды', $$select public.a782_admin_record_replay(null, current_setting('a782.fi_orig')::uuid, 0, 2, 'Сервер үзілді, екі лидер келісіп қайта ойнады', 'a7820000-0000-4000-8000-00000000c002')$$);
select pg_temp.is_true('ФИ7а0. Жаңа матч бастапқыға байланды, бастапқысы тізімнен алынды (жұпта 1 матч, есеп 0:2, тур сол)', $$(select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-m1')) = 1
  and (select replay_of from public.tournament_matches where request_id = 'a7820000-0000-4000-8000-00000000c002') = current_setting('a782.fi_orig')::uuid
  and (select (score_a, score_b, round) from public.tournament_matches where request_id = 'a7820000-0000-4000-8000-00000000c002') = (0, 2, 'BO3'::text)$$);
select pg_temp.is_true('ФИ7в. Аудитте бастапқы матчтың толық жолы, жаңа матч пен себеп сақталды', $$exists (select 1 from public.audit_log where action = 'tournament.match_replay' and entity_id = pg_temp.tid('test4-m1')::text
  and (details->'original'->>'id')::uuid = current_setting('a782.fi_orig')::uuid and (details->'original'->>'score_a')::int = 2 and details->>'reason' like 'Сервер үзілді%')$$);
select pg_temp.is_true('ФИ7г. Сол сұраныс қайта жіберілді — сол қайта ойын қайтарылады, жаңасы жазылмайды', $$(public.a782_admin_record_replay(null, current_setting('a782.fi_orig')::uuid, 0, 2, 'Сервер үзілді, екі лидер келісіп қайта ойнады', 'a7820000-0000-4000-8000-00000000c002')->>'replayed')::boolean
  and (select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-m1')) = 1$$);
select pg_temp.fails('ФИ7д. Алынған бастапқы матчты екінші рет қайта ойнау — жоқ', $$select public.a782_admin_record_replay(null, current_setting('a782.fi_orig')::uuid, 1, 0, 'Тағы бір рет', 'a7820000-0000-4000-8000-00000000c003')$$, 'P0002');
select pg_temp.fails('ФИ7е. Қолмен енгізу кілтін қайта ойынға қолдану — қате', $$select public.a782_admin_record_replay(null, (select id from public.tournament_matches where request_id = 'a7820000-0000-4000-8000-00000000c002'), 1, 0, 'Кілт басқа', 'a7820000-0000-4000-8000-00000000c002')$$, '23505');
select pg_temp.ok('ФИ7а. X1–X2 үшін матч кестесі құрылды', $$select public.a782_admin_create_fixture(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x2'), pg_temp.gid('test4-x1'), 'M1-кесте', now() + interval '1 day')$$);
select pg_temp.fails('ФИ7б. Жоспарланған матчы бар жұпқа қолмен матч енгізілмейді', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 1, 0, 'BO3', 'a7820000-0000-4000-8000-00000000c003')$$, 'P0001');
select pg_temp.is_true('ФИ8. Барлығы 1 матч (қайта ойын бастапқыны алмастырды)', $$(select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-m1')) = 1$$);
select pg_temp.denied('ФИ9а. anon қайта ойын жаза алмайды', 'anon', $$select public.a782_admin_record_replay(null, null, 0, 0, '', null)$$);
select pg_temp.denied('ФИ9. anon қолмен матч енгізе алмайды', 'anon', $$select public.a782_admin_record_match_once(null, null, null, null, 0, 0, '', null)$$);
select pg_temp.denied('ФИ10. authenticated мерзімді өзгерте алмайды', 'authenticated', $$select public.a782_admin_set_tournament_timing(null, null, 15, 60, 'x')$$);

-- ФК. Codex қайта тексерісі: финалшы шеттетілсе 2-орын бос қалады; бірінші есепке мерзім жоқ
select pg_temp.ok('ФК1. 4 гильдиялық тор (X1–X4), бірінші жартылай финал 3 сағат бұрын басталған', $$select pg_temp.make_bracket('test4-q4', 4);
  select public.a782_admin_reschedule_fixture(null, pg_temp.ff('test4-q4', 1, 0), now() - interval '3 hours')$$);
select pg_temp.ok('ФК2. Қарсылас есебі жоқ: матч уақыты көптен өтсе де бірінші есеп қабылданады', $$select public.a782_submit_fixture_report(pg_temp.acc(1001), 'guild_leader', pg_temp.ff('test4-q4', 1, 0), pg_temp.gid('test4-x1'), 2, 0, 'https://example.com/q1.png', '', 'screenshot')$$);
select pg_temp.ok('ФК3. Жартылай финалдар: X1 2:0 X2, X3 2:0 X4', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-q4', 1, 0), 2, 0);
  select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-q4', 1, 1), 2, 0)$$);
select pg_temp.is_true('ФК4. Финалист X3 шеттетілді: финал техникалық жеңіліс', $$public.a782_admin_sanction_guild(null, pg_temp.tid('test4-q4'), pg_temp.gid('test4-x3'), 'disqualify', 'Финалда бөгде аккаунт ойнады', null) = 1$$);
select pg_temp.ok('ФК5. Үшінші орын X2 2:1 X4', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-q4', 2, 1), 2, 1)$$);
select pg_temp.fails('ФК6. 2-орынды басқа гильдияға (X2) беруге болмайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-q4'), (select jsonb_agg(jsonb_build_object('guild_id', pg_temp.gid('test4-x' || g), 'place', p))
    from unnest(array[1, 2, 4], array[1, 2, 3]) u(g, p)))$$, '23514');
select pg_temp.ok('ФК7. Нәтиже: 1 X1, 2-орын бос, 3 X2, 4 X4', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-q4'), (select jsonb_agg(jsonb_build_object('guild_id', pg_temp.gid('test4-x' || g), 'place', p))
    from unnest(array[1, 2, 4], array[1, 3, 4]) u(g, p)))$$);
select pg_temp.ok('ФК8. min_guilds: шеттетілген де бастапқы құрамда саналады (4) — ұпай беріледі', $$select public.a782_admin_award_tournament_rating(null, pg_temp.tid('test4-q4'))$$);
select pg_temp.is_true('ФК9. X3 ұпай алмайды; X1 = 50 (жартылай финал) + 0 (техникалық финал) + 100', $$pg_temp.pts('test4-q4', 'test4-x3') = 0 and pg_temp.pts('test4-q4', 'test4-x1') = 50 + 100$$);

-- ФД. Codex 3-тексерісі (1ea9816)
select pg_temp.fails('ФД1. Бұрынғы кілт, есеп NULL — replay емес, қате', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), null, 2, 'BO3', 'a7820000-0000-4000-8000-00000000c002')$$, '23505');
select pg_temp.fails('ФД2. Нәтиже тізімі NULL — турнир аяқталмайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-m1'), null)$$, '22023');
select pg_temp.is_true('ФД3. test4-m1 әлі жүріп жатыр', $$(select status from public.tournaments where id = pg_temp.tid('test4-m1')) = 'ongoing'$$);
select pg_temp.ok('ФД4. Есепсіз матчқа X1 қосымша дәлел жіберді', $$select public.a782_submit_fixture_evidence(pg_temp.acc(1001), 'guild_leader', (select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-m1') and status = 'scheduled'), pg_temp.gid('test4-x1'), 'https://example.com/m1.mp4', 'video', '')$$);
select pg_temp.is_true('ФД5. Кезекте есеп жоқ матчтың мерзімі жоқ (deadline_at = null, overdue = false)', $$exists (select 1 from jsonb_array_elements(public.a782_admin_review_queue()) q
  where q->>'id' = (select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-m1') and status = 'scheduled')::text and q->'deadline_at' = 'null'::jsonb and not (q->>'overdue')::boolean)$$);
select pg_temp.is_true('ФД6. Аяқталған турнирде жеңімпаз X1 кейін шеттетілді', $$public.a782_admin_sanction_guild(null, pg_temp.tid('test4-q4'), pg_temp.gid('test4-x1'), 'disqualify', 'Кейін дәлелденген алаяқтық', null) = 0$$);
select pg_temp.is_true('ФД7. X1-дің 1-орны босады (басқаға ауыспады), ұпайы қайтарылды', $$not exists (select 1 from public.tournament_results where tournament_id = pg_temp.tid('test4-q4') and guild_id = pg_temp.gid('test4-x1'))
  and not exists (select 1 from public.tournament_results where tournament_id = pg_temp.tid('test4-q4') and place = 1)
  and pg_temp.pts('test4-q4', 'test4-x1') = 0$$);select pg_temp.is_true('ФД8. Аудитте босатылған орын (1) жазылды', $$exists (select 1 from public.audit_log where action = 'tournament.sanction' and entity_id = pg_temp.tid('test4-q4')::text
  and (details->>'vacated_place')::int = 1 and details->>'guild' = pg_temp.gid('test4-x1')::text)$$);

-- ФШ. 10 000-нан асатын ұпайды шеттетуде қайтару (бір жазба шегі ±10000)
select pg_temp.ok('ФШ1. X2-нің осы турнирдегі ұпайы 14 000-нан асты (тест үшін тікелей түзету жазбалары)', $$
  insert into public.rating_events (guild_id, game, kind, points, tournament_id, reason) values
    (pg_temp.gid('test4-x2'), 'Test4 FF', 'manual_adjustment', 9000, pg_temp.tid('test4-q4'), 'тест: үлкен ұпай 1'),
    (pg_temp.gid('test4-x2'), 'Test4 FF', 'manual_adjustment', 5000, pg_temp.tid('test4-q4'), 'тест: үлкен ұпай 2')$$);
select pg_temp.is_true('ФШ2. Аяқталған турнирде X2 шеттетілді (қате жоқ)', $$public.a782_admin_sanction_guild(null, pg_temp.tid('test4-q4'), pg_temp.gid('test4-x2'), 'disqualify', 'Кейін дәлелденген алаяқтық (үлкен ұпай)', null) = 0$$);
select pg_temp.is_true('ФШ3. Ұпай толық қайтарылды (жиыны 0), әр түзету ±10000 шегінде', $$pg_temp.pts('test4-q4', 'test4-x2') = 0
  and not exists (select 1 from public.rating_events where tournament_id = pg_temp.tid('test4-q4') and guild_id = pg_temp.gid('test4-x2') and abs(points) > 10000)$$);

-- ФС. Storage-тегі иесіз файлдар
select pg_temp.ok('ФС1. Storage: X1 логотипі (қолданыста, URL соңында ?v=2, ескі), иесіз ескі файл, иесіз жаңа файл, кезектегі файл, бөтен bucket, басқа пішім', $$
  insert into storage.buckets (id, name, public) values ('guild-media', 'guild-media', true) on conflict do nothing;
  insert into storage.buckets (id, name, public) values ('other', 'other', true) on conflict do nothing;
  update public.guilds set logo_url = 'https://abcdefghij0123456789.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test4-x1') || '/logo-' || repeat('a', 32) || '.png?v=2' where id = pg_temp.gid('test4-x1');
  insert into storage.objects (bucket_id, name, created_at) values
    ('guild-media', 'guilds/' || pg_temp.gid('test4-x1') || '/logo-' || repeat('a', 32) || '.png', now() - interval '3 days'),
    ('guild-media', 'guilds/' || pg_temp.gid('test4-x1') || '/banner-' || repeat('b', 32) || '.jpg', now() - interval '2 hours'),
    ('guild-media', 'guilds/' || pg_temp.gid('test4-x1') || '/banner-' || repeat('c', 32) || '.jpg', now() - interval '20 minutes'),
    ('guild-media', 'guilds/' || pg_temp.gid('test4-x1') || '/logo-' || repeat('d', 32) || '.png', now() - interval '5 hours'),
    ('other', 'guilds/' || pg_temp.gid('test4-x1') || '/logo-' || repeat('e', 32) || '.png', now() - interval '5 hours'),
    ('guild-media', 'readme.txt', now() - interval '5 hours');
  insert into public.guild_media_cleanup (object_path, reason, next_attempt_at, state) values ('guilds/' || pg_temp.gid('test4-x1') || '/logo-' || repeat('d', 32) || '.png', 'rejected', now() + interval '1 hour', 'failed')$$);
select pg_temp.fails('ФС2. 60 минуттан жас шек берілмейді (жүктеліп жатқан файл қорғалады)', $$select public.a782_media_orphans_enqueue(30)$$, '22023');
select pg_temp.is_true('ФС3. Тек иесіз ескі файл кезекке түсті (1); қолданыстағы, жаңа, кезектегі, бөтен bucket, басқа пішім — жоқ', $$public.a782_media_orphans_enqueue(60) = 1$$);
select pg_temp.is_true('ФС4. Кезекте дәл сол файл; қолданыстағы логотип кезекте жоқ', $$exists (select 1 from public.guild_media_cleanup where object_path = 'guilds/' || pg_temp.gid('test4-x1') || '/banner-' || repeat('b', 32) || '.jpg' and state = 'pending')
  and not exists (select 1 from public.guild_media_cleanup where object_path like '%logo-' || repeat('a', 32) || '%')
  and not exists (select 1 from public.guild_media_cleanup where object_path like '%' || repeat('c', 32) || '%')$$);
select pg_temp.is_true('ФС5. Қайта шақыру қауіпсіз: жаңа жазба жоқ', $$public.a782_media_orphans_enqueue(60) = 0$$);
select pg_temp.is_true('ФС6. Жұмысшы кезектен алғанда қолданыстағы файл бермейді, иесізін береді', $$(select jsonb_agg(j->>'path') from jsonb_array_elements(public.a782_media_cleanup_claim(100)) j) = jsonb_build_array('guilds/' || pg_temp.gid('test4-x1') || '/banner-' || repeat('b', 32) || '.jpg')$$);
select pg_temp.denied('ФС7. anon шақыра алмайды', 'anon', $$select public.a782_media_orphans_enqueue(60)$$);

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
