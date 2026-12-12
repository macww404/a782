-- R10: Tournament Admin Control. ЖАҢА КЕСТЕ ЖОҚ.
-- 0) tournaments.paused_at / pause_reason — турнирді уақытша тоқтату.
-- 1) Тоқтатылған турнирде басшылар есеп, дәлел, уақыт өтінімін жібере алмайды (INSERT триггері);
--    еске салу жіберілмейді. Owner түзетулері жұмыс істей береді.
-- 2) Жаңа Owner функциялары (бәрі: себеп міндетті, audit_log, тек ongoing турнир, тек service_role):
--    forfeit_fixture, replace_fixture_guild, swap_fixture_guilds, set_fixture_time, reopen_fixture, pause_tournament.
-- Бар функциялар өзгермейді; тек a782_enqueue_fixture_reminders-ке «тоқтатылмаған» шарты қосылды.
-- Кері қайтару: 20261212_19_tournament_admin_undo.sql
begin;

do $$
begin
  if to_regprocedure('public.a782_admin_create_fixture(uuid, uuid, uuid, uuid, text, timestamptz)') is null
     or to_regprocedure('public.a782_admin_confirm_fixture(uuid, uuid, integer, integer)') is null
     or to_regprocedure('public.a782_bracket_winner(uuid, integer, integer)') is null
     or to_regprocedure('public.a782_match_win_revoke(uuid, text, uuid)') is null then
    raise exception 'ТОҚТАДЫ: алдыңғы миграциялар (stage4, rating_v1) жоқ';
  end if;
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'tournaments' and column_name = 'paused_at') then
    raise exception 'ТОҚТАДЫ: бұл миграция бұрын орындалған';
  end if;
end $$;

-- ---------- 0. Тоқтату ----------
alter table public.tournaments
  add column paused_at timestamptz,
  add column pause_reason text,
  add constraint tournaments_pause_reason check ((paused_at is null) = (pause_reason is null)
    and (pause_reason is null or length(btrim(pause_reason)) between 3 and 300));

-- ---------- 1. Тоқтатылған турнирде басшы әрекеттері жабық ----------
create function public.a782_paused_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from public.tournament_fixtures f join public.tournaments t on t.id = f.tournament_id
              where f.id = new.fixture_id and t.paused_at is not null) then
    raise exception 'Турнир уақытша тоқтатылды: Owner жалғастырғанша күтіңіз' using errcode = 'P0001';
  end if;
  return new;
end;
$$;
create trigger fixture_reports_paused before insert on public.fixture_reports for each row execute function public.a782_paused_guard();
create trigger fixture_evidence_paused before insert on public.fixture_evidence for each row execute function public.a782_paused_guard();
create trigger fixture_time_requests_paused before insert on public.fixture_time_requests for each row execute function public.a782_paused_guard();

-- Еске салу: тоқтатылған турнир өткізіледі (жалғыз өзгеріс: «t.paused_at is null»)
create or replace function public.a782_enqueue_fixture_reminders(p_minutes integer)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  f record;
  n int := 0;
begin
  if p_minutes is null or p_minutes not between 5 and 1440 then raise exception 'Минут 5–1440' using errcode = '22023'; end if;
  for f in
    update public.tournament_fixtures fx set reminded_at = now()
      from public.tournaments t
     where t.id = fx.tournament_id and t.status = 'ongoing' and t.paused_at is null and fx.status = 'scheduled' and fx.reminded_at is null
       and fx.scheduled_at between now() and now() + make_interval(mins => p_minutes)
    returning fx.*, t.title
  loop
    perform public.a782_notify_leader(f.guild_a, 'fixture.soon', jsonb_build_object('tournament', f.title, 'opponent', (select name from public.guilds where id = f.guild_b), 'at', f.scheduled_at));
    perform public.a782_notify_leader(f.guild_b, 'fixture.soon', jsonb_build_object('tournament', f.title, 'opponent', (select name from public.guilds where id = f.guild_a), 'at', f.scheduled_at));
    n := n + 1;
  end loop;
  return n;
end;
$$;

-- ---------- 2. Ішкі көмекшілер (grant жоқ) ----------
-- Себеп: 3–300 таңба
create function public.a782_admin_reason(p_reason text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
begin
  if p_reason is null or length(btrim(p_reason)) not between 3 and 300 then
    raise exception 'Себебін жазыңыз (3–300 таңба)' using errcode = '22023';
  end if;
  return btrim(p_reason);
end;
$$;

-- Турнир (құлыппен) және жоспарланған/расталған матч (құлыппен); турнир тек ongoing
create function public.a782_admin_lock_fixture(p_fixture uuid)
returns public.tournament_fixtures
language plpgsql
set search_path = ''
as $$
declare
  f public.tournament_fixtures;
  v_status text;
begin
  select * into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  select status into v_status from public.tournaments where id = f.tournament_id for update;
  if v_status <> 'ongoing' then raise exception 'Тек жүріп жатқан турнирде' using errcode = 'P0001'; end if;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  return f;
end;
$$;

-- Жоспарланған матчты болдырмау (есептер қабылданбайды, уақыт өтінімдері жабылады)
create function public.a782_admin_drop_fixture(p_actor uuid, p_fixture uuid)
returns void
language plpgsql
set search_path = ''
as $$
begin
  update public.tournament_fixtures set status = 'cancelled' where id = p_fixture and status = 'scheduled';
  if not found then raise exception 'Матч жоспарланған күйде емес' using errcode = 'P0001'; end if;
  update public.fixture_reports set status = 'rejected', decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
  update public.fixture_time_requests set status = 'closed', decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
end;
$$;

-- Матчты жаңа жұппен қайта құру: ескісі болдырылмайды, сол тур/слот/уақыт/видео талабы сақталады.
-- Басшылар «жаңа қарсылас» хабарын алады (a782_admin_create_fixture).
create function public.a782_admin_recreate_fixture(p_actor uuid, p_fixture uuid, p_a uuid, p_b uuid)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f public.tournament_fixtures;
  v_id uuid;
begin
  select * into f from public.tournament_fixtures where id = p_fixture;
  perform public.a782_admin_drop_fixture(p_actor, p_fixture);
  v_id := public.a782_admin_create_fixture(p_actor, f.tournament_id, p_a, p_b, f.round, f.scheduled_at);
  update public.tournament_fixtures set bracket_round = f.bracket_round, bracket_slot = f.bracket_slot, require_video = f.require_video where id = v_id;
  return v_id;
end;
$$;

-- Гильдия торда әлі «тірі» ме: жоспарланған матчы бар, не жеңіп келесі матчын күтіп тұр
create function public.a782_bracket_guild_busy(p_tournament uuid, p_guild uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (select 1 from public.tournament_fixtures x where x.tournament_id = p_tournament and x.status = 'scheduled' and p_guild in (x.guild_a, x.guild_b))
      or exists (select 1 from public.tournament_brackets b
                   cross join lateral generate_series(1, public.a782_bracket_rounds(b.size) - 1) r
                   cross join lateral generate_series(0, (b.size >> r) - 1) sl
                  where b.tournament_id = p_tournament
                    and public.a782_bracket_winner(p_tournament, r, sl) = p_guild
                    and not exists (select 1 from public.tournament_fixtures y where y.tournament_id = p_tournament
                                     and y.bracket_round = r + 1 and y.bracket_slot = sl / 2 and y.status <> 'cancelled'))
$$;

-- ---------- 3. Owner: техникалық жеңіліс (бір матч) ----------
-- Жеңілген гильдияға 0:3, technical = true (ұпай берілмейді). Тор әрі қарай жүреді.
create function public.a782_admin_forfeit_fixture(p_actor uuid, p_fixture uuid, p_loser uuid, p_reason text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f public.tournament_fixtures;
  v_reason text := public.a782_admin_reason(p_reason);
  v_m uuid;
  a int;
  b int;
begin
  f := public.a782_admin_lock_fixture(p_fixture);
  if f.status <> 'scheduled' then raise exception 'Техникалық жеңіліс тек ойналмаған матчқа' using errcode = 'P0001'; end if;
  if p_loser is null or p_loser not in (f.guild_a, f.guild_b) then raise exception 'Гильдия бұл матчта жоқ' using errcode = '22023'; end if;
  a := case when p_loser = f.guild_a then 0 else 3 end;
  b := 3 - a;
  perform set_config('a782.resolving', 'on', true);
  v_m := public.a782_admin_confirm_fixture(p_actor, p_fixture, a, b);
  perform set_config('a782.resolving', '', true);
  update public.tournament_matches set technical = true where id = v_m;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.fixture_forfeit', 'tournament', f.tournament_id::text,
          jsonb_build_object('fixture', p_fixture, 'loser', p_loser, 'score', a || ':' || b, 'reason', v_reason));
  return v_m;
end;
$$;

-- ---------- 4. Owner: матчтағы гильдияны ауыстыру (қарсылас / келесі кезеңге өтетін) ----------
-- Жаңа гильдия: осы турнирге қабылданған; торда — басқа матчта «тірі» емес. Сол слот/уақытпен жаңа матч құрылады.
create function public.a782_admin_replace_fixture_guild(p_actor uuid, p_fixture uuid, p_old uuid, p_new uuid, p_reason text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f public.tournament_fixtures;
  v_reason text := public.a782_admin_reason(p_reason);
  v_id uuid;
begin
  f := public.a782_admin_lock_fixture(p_fixture);
  if f.status <> 'scheduled' then raise exception 'Тек ойналмаған матчта ауыстыруға болады' using errcode = 'P0001'; end if;
  if p_old is null or p_old not in (f.guild_a, f.guild_b) then raise exception 'Ауыстырылатын гильдия бұл матчта жоқ' using errcode = '22023'; end if;
  if p_new is null or p_new in (f.guild_a, f.guild_b) then raise exception 'Жаңа гильдия бұл матчта бұрыннан бар' using errcode = '22023'; end if;
  if not exists (select 1 from public.tournament_registrations r where r.tournament_id = f.tournament_id and r.guild_id = p_new and r.status = 'approved') then
    raise exception 'Жаңа гильдия бұл турнирге қабылданбаған' using errcode = '23514';
  end if;
  if f.bracket_round is not null and public.a782_bracket_guild_busy(f.tournament_id, p_new) then
    raise exception 'Жаңа гильдия торда басқа матчта қатысып жатыр: алдымен соны шешіңіз' using errcode = 'P0001';
  end if;
  v_id := public.a782_admin_recreate_fixture(p_actor, p_fixture,
            case when f.guild_a = p_old then p_new else f.guild_a end, case when f.guild_b = p_old then p_new else f.guild_b end);
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.fixture_guild_replaced', 'tournament', f.tournament_id::text,
          jsonb_build_object('fixture', p_fixture, 'new_fixture', v_id, 'old', p_old, 'new', p_new, 'reason', v_reason));
  return v_id;
end;
$$;

-- ---------- 5. Owner: екі матч арасында гильдия алмастыру (бір турда) ----------
create function public.a782_admin_swap_fixture_guilds(p_actor uuid, p_fixture1 uuid, p_guild1 uuid, p_fixture2 uuid, p_guild2 uuid, p_reason text)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  f1 public.tournament_fixtures;
  f2 public.tournament_fixtures;
  v_reason text := public.a782_admin_reason(p_reason);
  a1 uuid; b1 uuid; a2 uuid; b2 uuid;
  n1 uuid; n2 uuid;
begin
  if p_fixture1 is null or p_fixture2 is null or p_fixture1 = p_fixture2 then raise exception 'Екі түрлі матч керек' using errcode = '22023'; end if;
  -- Құлып реті тұрақты (id бойынша) — қарама-қарсы шақыруда тұйық болмайды
  if p_fixture1 < p_fixture2 then
    f1 := public.a782_admin_lock_fixture(p_fixture1); f2 := public.a782_admin_lock_fixture(p_fixture2);
  else
    f2 := public.a782_admin_lock_fixture(p_fixture2); f1 := public.a782_admin_lock_fixture(p_fixture1);
  end if;
  if f1.tournament_id <> f2.tournament_id then raise exception 'Матчтар бір турнирде болуы керек' using errcode = '22023'; end if;
  if f1.status <> 'scheduled' or f2.status <> 'scheduled' then raise exception 'Екі матч та ойналмаған болуы керек' using errcode = 'P0001'; end if;
  if f1.bracket_round is distinct from f2.bracket_round then raise exception 'Матчтар бір турда болуы керек' using errcode = '22023'; end if;
  if p_guild1 is null or p_guild1 not in (f1.guild_a, f1.guild_b) or p_guild2 is null or p_guild2 not in (f2.guild_a, f2.guild_b) then
    raise exception 'Гильдия көрсетілген матчта жоқ' using errcode = '22023';
  end if;
  a1 := case when f1.guild_a = p_guild1 then p_guild2 else f1.guild_a end; b1 := case when f1.guild_b = p_guild1 then p_guild2 else f1.guild_b end;
  a2 := case when f2.guild_a = p_guild2 then p_guild1 else f2.guild_a end; b2 := case when f2.guild_b = p_guild2 then p_guild1 else f2.guild_b end;
  if a1 = b1 or a2 = b2 then raise exception 'Алмастырудан кейін гильдия өзімен ойнап қалады' using errcode = '22023'; end if;
  -- Екі ескі матч алдымен болдырылмайды (тор слоттарының бірегейлігі), содан кейін екеуі қайта құрылады
  perform public.a782_admin_drop_fixture(p_actor, f1.id);
  perform public.a782_admin_drop_fixture(p_actor, f2.id);
  n1 := public.a782_admin_create_fixture(p_actor, f1.tournament_id, a1, b1, f1.round, f1.scheduled_at);
  update public.tournament_fixtures set bracket_round = f1.bracket_round, bracket_slot = f1.bracket_slot, require_video = f1.require_video where id = n1;
  n2 := public.a782_admin_create_fixture(p_actor, f2.tournament_id, a2, b2, f2.round, f2.scheduled_at);
  update public.tournament_fixtures set bracket_round = f2.bracket_round, bracket_slot = f2.bracket_slot, require_video = f2.require_video where id = n2;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.fixture_swap', 'tournament', f1.tournament_id::text,
          jsonb_build_object('fixtures', jsonb_build_array(f1.id, f2.id), 'new_fixtures', jsonb_build_array(n1, n2), 'guilds', jsonb_build_array(p_guild1, p_guild2), 'reason', v_reason));
  return jsonb_build_object('fixture1', n1, 'fixture2', n2);
end;
$$;

-- ---------- 6. Owner: матч уақыты (себебімен) ----------
create function public.a782_admin_set_fixture_time(p_actor uuid, p_fixture uuid, p_at timestamptz, p_reason text)
returns void
language plpgsql
set search_path = ''
as $$
declare
  f public.tournament_fixtures;
  v_reason text := public.a782_admin_reason(p_reason);
begin
  if p_at is null then raise exception 'Уақыт керек' using errcode = '22023'; end if;
  f := public.a782_admin_lock_fixture(p_fixture);
  if f.status <> 'scheduled' then raise exception 'Тек ойналмаған матчтың уақыты өзгереді' using errcode = 'P0001'; end if;
  if f.scheduled_at = p_at then raise exception 'Уақыт өзгермеген' using errcode = '22023'; end if;
  update public.tournament_fixtures set scheduled_at = p_at, reminded_at = null where id = p_fixture;
  update public.fixture_time_requests set status = 'closed', decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
  perform public.a782_notify_leader(g, 'fixture.time', jsonb_build_object('tournament', (select title from public.tournaments where id = f.tournament_id), 'from', f.scheduled_at, 'at', p_at, 'round', f.round))
     from unnest(array[f.guild_a, f.guild_b]) g;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.fixture_time', 'tournament', f.tournament_id::text,
          jsonb_build_object('fixture', p_fixture, 'from', f.scheduled_at, 'to', p_at, 'reason', v_reason));
end;
$$;

-- ---------- 7. Owner: қате расталған матчты қайта ашу ----------
-- Нәтиже өшеді (матч жеңісінің ұпайы триггермен қайтарылады), матч қайта «жоспарланған».
-- Торда: келесі тур (және 3-орын) матчы ойналмаған болса — болдырылмайды; расталған болса — алдымен соны ашу керек.
create function public.a782_admin_reopen_fixture(p_actor uuid, p_fixture uuid, p_reason text)
returns void
language plpgsql
set search_path = ''
as $$
declare
  f public.tournament_fixtures;
  v_reason text := public.a782_admin_reason(p_reason);
  m record;
  nx record;
  v_size int;
begin
  f := public.a782_admin_lock_fixture(p_fixture);
  if f.status <> 'confirmed' then raise exception 'Тек расталған матч қайта ашылады' using errcode = 'P0001'; end if;
  if (select count(*) from public.tournament_registrations r where r.tournament_id = f.tournament_id and r.status = 'approved' and r.guild_id in (f.guild_a, f.guild_b)) <> 2 then
    raise exception 'Гильдиялардың бірі турнирден шыққан: матчты қайта ашуға болмайды' using errcode = 'P0001';
  end if;
  select * into m from public.tournament_matches where id = f.match_id;
  if f.bracket_round is not null then
    select size into v_size from public.tournament_brackets where tournament_id = f.tournament_id;
    for nx in
      select x.* from public.tournament_fixtures x
       where x.tournament_id = f.tournament_id and x.status <> 'cancelled' and x.bracket_round = f.bracket_round + 1
         and (x.bracket_slot = f.bracket_slot / 2 and (f.guild_a in (x.guild_a, x.guild_b) or f.guild_b in (x.guild_a, x.guild_b))
              or (f.bracket_round = public.a782_bracket_rounds(v_size) - 1 and x.bracket_slot = 1))
       for update
    loop
      if nx.status = 'confirmed' then
        raise exception 'Келесі матч (%) расталған: алдымен соны қайта ашыңыз', nx.round using errcode = 'P0001';
      end if;
      perform public.a782_admin_drop_fixture(p_actor, nx.id);
    end loop;
  end if;
  update public.tournament_fixtures set status = 'scheduled', match_id = null, review = 'open', review_note = '', reminded_at = null where id = p_fixture;
  delete from public.tournament_matches where id = m.id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.fixture_reopened', 'tournament', f.tournament_id::text,
          jsonb_build_object('fixture', p_fixture, 'old', m.score_a || ':' || m.score_b, 'technical', m.technical, 'reason', v_reason));
end;
$$;

-- ---------- 8. Owner: турнирді тоқтату / жалғастыру ----------
create function public.a782_admin_pause_tournament(p_actor uuid, p_tournament uuid, p_pause boolean, p_reason text)
returns void
language plpgsql
set search_path = ''
as $$
declare
  t record;
  v_reason text := public.a782_admin_reason(p_reason);
begin
  if p_pause is null then raise exception 'pause: true не false' using errcode = '22023'; end if;
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status <> 'ongoing' then raise exception 'Тек жүріп жатқан турнир тоқтатылады' using errcode = 'P0001'; end if;
  if p_pause and t.paused_at is not null then raise exception 'Турнир бұрын тоқтатылған' using errcode = 'P0001'; end if;
  if not p_pause and t.paused_at is null then raise exception 'Турнир тоқтатылмаған' using errcode = 'P0001'; end if;
  update public.tournaments set paused_at = case when p_pause then now() end, pause_reason = case when p_pause then v_reason end, updated_at = now()
   where id = p_tournament;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', case when p_pause then 'tournament.paused' else 'tournament.resumed' end, 'tournament', p_tournament::text,
          jsonb_build_object('reason', v_reason) || case when p_pause then '{}'::jsonb else jsonb_build_object('paused_at', t.paused_at, 'pause_reason', t.pause_reason) end);
end;
$$;

-- ---------- 8а. Оқу: тоқтату күйі (a782_admin_tournaments өзгертілмейді) ----------
create function public.a782_admin_pause_state(p_ids uuid[])
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(t.id, jsonb_build_object('paused_at', t.paused_at, 'pause_reason', t.pause_reason)), '{}'::jsonb)
    from public.tournaments t where t.id = any(coalesce(p_ids, '{}'))
$$;

-- ---------- 9. Рұқсаттар ----------
do $$
declare fn text;
begin
  foreach fn in array array[
    'public.a782_paused_guard()', 'public.a782_admin_reason(text)', 'public.a782_admin_lock_fixture(uuid)',
    'public.a782_admin_drop_fixture(uuid, uuid)', 'public.a782_admin_recreate_fixture(uuid, uuid, uuid, uuid)',
    'public.a782_bracket_guild_busy(uuid, uuid)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', fn);
    execute format('grant execute on function %s to service_role', fn);  -- invoker: ішкі шақыру үшін керек
  end loop;
  foreach fn in array array[
    'public.a782_admin_forfeit_fixture(uuid, uuid, uuid, text)',
    'public.a782_admin_replace_fixture_guild(uuid, uuid, uuid, uuid, text)',
    'public.a782_admin_swap_fixture_guilds(uuid, uuid, uuid, uuid, uuid, text)',
    'public.a782_admin_set_fixture_time(uuid, uuid, timestamptz, text)',
    'public.a782_admin_reopen_fixture(uuid, uuid, text)',
    'public.a782_admin_pause_tournament(uuid, uuid, boolean, text)',
    'public.a782_admin_pause_state(uuid[])'] loop
    execute format('revoke all on function %s from public, anon, authenticated', fn);
    execute format('grant execute on function %s to service_role', fn);
  end loop;
end $$;

commit;
