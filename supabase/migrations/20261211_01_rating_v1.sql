-- R8: рейтинг v1 — автоматты есептеу.
-- 1) Матч жазылған сәтте (сайт та, бот та сол SQL функцияларын шақырады) жеңімпазға формуладағы match_win ұпайы.
--    Тең нәтиже, жеңіліс, BYE (матч жазылмайды), техникалық (ойналмаған) жеңіс, шеттетілген гильдия — 0.
--    Бір матчқа бір рет (unique index). Матч өшірілсе/түзетілсе — ұпай қайтару жазбасы (append-only тарих).
-- 2) Плей-офф торында финал мен үшінші орын матчы расталғанда: орындар тордан жазылады, турнир аяқталады,
--    орын ұпайы бар a782_admin_award_tournament_rating арқылы беріледі. Сәтсіз болса — растау тоқтамайды, аудитке жазылады.
-- Тек бекітілген формуласы бар ойында жұмыс істейді. Бұрынғы кестелер мен функциялар өшірілмейді.
-- Кері қайтару: 20261211_99_rating_v1_undo.sql
begin;

do $$
begin
  if to_regprocedure('public.a782_admin_award_tournament_rating(uuid, uuid)') is null
     or to_regprocedure('public.a782_bracket_try_advance(uuid, uuid, integer, integer)') is null then
    raise exception 'ТОҚТАДЫ: stage4 миграциясы жоқ';
  end if;
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'rating_events' and column_name = 'match_id') then
    raise exception 'ТОҚТАДЫ: бұл миграция бұрын орындалған';
  end if;
end $$;

-- ---------- 1. rating_events: match_win түрі және матч сілтемесі ----------
do $$
declare c text;
begin
  select conname into c from pg_constraint
   where conrelid = 'public.rating_events'::regclass and contype = 'c' and pg_get_constraintdef(oid) like '%verified_activity%' and pg_get_constraintdef(oid) like '%kind%';
  if c is null then raise exception 'ТОҚТАДЫ: rating_events kind шектеуі табылмады'; end if;
  execute format('alter table public.rating_events drop constraint %I', c);
end $$;
alter table public.rating_events add column match_id uuid; -- FK жоқ: түзетілген/өшірілген матчтың тарихы сақталуы керек
alter table public.rating_events
  add constraint rating_events_kind_check check (kind in ('tournament_place', 'participation', 'verified_activity', 'manual_adjustment', 'match_win')),
  add constraint rating_events_match_win_ref check ((kind = 'match_win') = (match_id is not null) and (kind <> 'match_win' or tournament_id is not null));
-- Бір матчқа ең көбі бір беру және бір қайтару
create unique index rating_events_match_win_once on public.rating_events (match_id) where kind = 'match_win' and points > 0;
create unique index rating_events_match_win_revoke_once on public.rating_events (match_id) where kind = 'match_win' and points < 0;

-- ---------- 2. Матч жеңісі: ұпай алуға жарамды ма ----------
-- Техникалық: technical белгісі, не жеңілген гильдия осы транзакцияда шеттетілген (шеттету циклі матчты технікалық деп кейін белгілейді).
create function public.a782_match_win_points(p_match uuid)
returns table (guild_id uuid, points integer, formula_id bigint, formula_version integer)
language sql
stable
set search_path = ''
as $$
  select case when m.score_a > m.score_b then m.guild_a else m.guild_b end,
         (f.config->>'match_win')::int, f.id, f.version
    from public.tournament_matches m
    join public.rating_formulas f on f.game = m.game and f.status = 'approved'
   where m.id = p_match and not m.technical and m.score_a <> m.score_b
     and coalesce((f.config->>'match_win')::int, 0) > 0
     and not exists (select 1 from public.guild_sanctions s where s.tournament_id = m.tournament_id and s.kind = 'disqualify'
                      and (s.guild_id = case when m.score_a > m.score_b then m.guild_a else m.guild_b end
                           or (s.guild_id = case when m.score_a > m.score_b then m.guild_b else m.guild_a end and s.created_at = now())))
     and (select count(distinct r.guild_id) from public.tournament_registrations r where r.tournament_id = m.tournament_id and (r.status = 'approved'
            or exists (select 1 from public.guild_sanctions s where s.tournament_id = m.tournament_id and s.guild_id = r.guild_id and s.kind = 'disqualify')))
         >= (f.config->>'min_guilds')::int
$$;

create function public.a782_match_win_grant(p_match uuid)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  m record;
  w record;
begin
  select * into w from public.a782_match_win_points(p_match);
  if not found then return 0; end if;
  if exists (select 1 from public.rating_events e where e.match_id = p_match and e.kind = 'match_win') then return 0; end if;
  select x.*, t.title into m from public.tournament_matches x join public.tournaments t on t.id = x.tournament_id where x.id = p_match;
  insert into public.rating_events (guild_id, game, kind, points, tournament_id, formula_id, reason, created_by, match_id)
  values (w.guild_id, m.game, 'match_win', w.points, m.tournament_id, w.formula_id,
          left('Матч жеңісі ' || m.score_a || ':' || m.score_b || coalesce(nullif(' · ' || m.round, ' · '), '') || ' — ' || m.title || ' (формула v' || w.formula_version || ')', 300),
          m.recorded_by, p_match);
  return 1;
end;
$$;

-- Берілген, бірақ әлі қайтарылмаған ұпайды қайтару (матч өшірілді/түзетілді/техникалық болды, гильдия шеттетілді)
create function public.a782_match_win_revoke(p_match uuid, p_reason text, p_actor uuid)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  g record;
begin
  select * into g from public.rating_events e where e.match_id = p_match and e.kind = 'match_win' and e.points > 0;
  if not found or exists (select 1 from public.rating_events e where e.match_id = p_match and e.kind = 'match_win' and e.points < 0) then return 0; end if;
  insert into public.rating_events (guild_id, game, kind, points, tournament_id, formula_id, reason, created_by, match_id)
  values (g.guild_id, g.game, 'match_win', -g.points, g.tournament_id, g.formula_id, left(p_reason, 300), p_actor, p_match);
  return 1;
end;
$$;

create function public.a782_match_win_trigger()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    perform public.a782_match_win_grant(new.id);
  elsif tg_op = 'DELETE' then
    perform public.a782_match_win_revoke(old.id, 'Матч нәтижесі түзетілді/өшірілді — ұпай қайтарылды', null);
  elsif new.technical and not old.technical then
    perform public.a782_match_win_revoke(new.id, 'Техникалық (ойналмаған) нәтиже — ұпай берілмейді', null);
  end if;
  return null;
end;
$$;
create trigger tournament_matches_rating after insert or delete or update of technical on public.tournament_matches
  for each row execute function public.a782_match_win_trigger();

-- Шеттету: турнир ұпайы әлі есептелмеген болса, гильдияның осы турнирдегі матч ұпайлары қайтарылады.
-- (Есептелгеннен кейінгі шеттетуді a782_admin_sanction_guild өзі қайтарады — екі рет қайтарылмайды.)
create function public.a782_match_win_sanction_trigger()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.kind = 'disqualify' and not exists (select 1 from public.tournament_awards a where a.tournament_id = new.tournament_id) then
    perform public.a782_match_win_revoke(e.match_id, left('Турнирден шеттетілді — матч ұпайы қайтарылды: ' || new.reason, 300), new.created_by)
       from public.rating_events e
      where e.tournament_id = new.tournament_id and e.guild_id = new.guild_id and e.kind = 'match_win' and e.points > 0;
  end if;
  return null;
end;
$$;
create trigger guild_sanctions_rating after insert on public.guild_sanctions
  for each row execute function public.a782_match_win_sanction_trigger();

-- ---------- 3. Турнир ұпайы: матч ұпайы бұрын берілгенін ескереді ----------
-- Өзгеріс: «бұрын берілген» тексерісі тек орын/қатысу ұпайына; матч жеңісі бір матчқа бір рет (жетіспегені ғана қосылады).
create or replace function public.a782_admin_award_tournament_rating(p_actor uuid, p_tournament uuid)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  t record;
  f record;
  v_places jsonb;
  v_n int := 0;
  v_k int;
  x record;
begin
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status <> 'finished' then raise exception 'Ұпай тек аяқталған турнирге беріледі' using errcode = 'P0001'; end if;
  select * into f from public.rating_formulas where game = t.game and status = 'approved';
  if not found then raise exception 'Бұл ойынның рейтинг формуласы әлі бекітілмеген' using errcode = 'P0001'; end if;
  if exists (select 1 from public.tournament_awards where tournament_id = p_tournament)
     or exists (select 1 from public.rating_events where tournament_id = p_tournament and kind <> 'match_win') then
    raise exception 'Бұл турнирдің ұпайы бұрын берілген' using errcode = 'P0001';
  end if;
  if (select count(distinct r.guild_id) from public.tournament_registrations r where r.tournament_id = p_tournament and (r.status = 'approved'
        or exists (select 1 from public.guild_sanctions s where s.tournament_id = p_tournament and s.guild_id = r.guild_id and s.kind = 'disqualify'))) < (f.config->>'min_guilds')::int then
    raise exception 'Қатысушы гильдиялар саны формуладағы ең аз саннан аз' using errcode = 'P0001';
  end if;
  v_places := f.config->'places';
  insert into public.rating_events (guild_id, game, kind, points, tournament_id, formula_id, reason, created_by)
  select r.guild_id, t.game, 'tournament_place', (v_places->>(r.place - 1))::int, p_tournament, f.id,
         'Турнир: ' || left(t.title, 200) || ' — ' || r.place || '-орын (формула v' || f.version || ')', p_actor
    from public.tournament_results r
   where r.tournament_id = p_tournament and r.place <= jsonb_array_length(v_places) and (v_places->>(r.place - 1))::int > 0
     and not exists (select 1 from public.guild_sanctions s where s.tournament_id = p_tournament and s.guild_id = r.guild_id and s.kind = 'disqualify');
  get diagnostics v_k = row_count; v_n := v_n + v_k;
  if (f.config->>'participation')::int > 0 then
    insert into public.rating_events (guild_id, game, kind, points, tournament_id, formula_id, reason, created_by)
    select r.guild_id, t.game, 'participation', (f.config->>'participation')::int, p_tournament, f.id,
           'Турнирге қатысу: ' || left(t.title, 200) || ' (формула v' || f.version || ')', p_actor
      from public.tournament_registrations r where r.tournament_id = p_tournament and r.status = 'approved'
       and not exists (select 1 from public.guild_sanctions s where s.tournament_id = p_tournament and s.guild_id = r.guild_id and s.kind = 'disqualify');
    get diagnostics v_k = row_count; v_n := v_n + v_k;
  end if;
  -- Формула бекітілгенге дейін расталған матчтар: жетіспеген матч ұпайы (әр матчқа бір рет)
  for x in select m.id from public.tournament_matches m where m.tournament_id = p_tournament order by m.recorded_at loop
    v_n := v_n + public.a782_match_win_grant(x.id);
  end loop;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'rating.awarded', 'tournament', p_tournament::text, jsonb_build_object('events', v_n, 'formula', f.id, 'formula_version', f.version,
            'excluded', (select coalesce(jsonb_agg(s.guild_id), '[]'::jsonb) from public.guild_sanctions s where s.tournament_id = p_tournament and s.kind = 'disqualify')));
  insert into public.tournament_awards (tournament_id, game, formula_id, events, awarded_by) values (p_tournament, t.game, f.id, v_n, p_actor);
  return v_n;
end;
$$;

-- ---------- 4. Тор аяқталса — орындар, турнир аяқталуы, орын ұпайы автоматты ----------
create function public.a782_bracket_auto_finish_trigger()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_size int;
  v_last int;
  v_res jsonb;
begin
  if new.status <> 'confirmed' or old.status = 'confirmed' or new.bracket_round is null then return null; end if;
  select size into v_size from public.tournament_brackets where tournament_id = new.tournament_id;
  if v_size is null then return null; end if;
  v_last := public.a782_bracket_rounds(v_size);
  if new.bracket_round <> v_last then return null; end if;
  if not exists (select 1 from public.tournaments t join public.rating_formulas f on f.game = t.game and f.status = 'approved'
                  where t.id = new.tournament_id and t.status = 'ongoing') then return null; end if;
  if exists (select 1 from public.tournament_fixtures x where x.tournament_id = new.tournament_id and x.status = 'scheduled') then return null; end if;
  -- 1–4 орын тордан (a782_admin_record_results-тегі ережемен бірдей; шеттетілгеннің орны бос)
  with exp as (
    select 1 as place, public.a782_bracket_winner(new.tournament_id, v_last, 0) as g
    union all select 2, public.a782_bracket_loser(new.tournament_id, v_last, 0)
    union all select 3, coalesce(public.a782_bracket_winner(new.tournament_id, v_last, 1),
               (select y.g from (select public.a782_bracket_loser(new.tournament_id, v_last - 1, 0) g union all select public.a782_bracket_loser(new.tournament_id, v_last - 1, 1)) y
                 where y.g is not null and not exists (select 1 from public.guild_sanctions s where s.tournament_id = new.tournament_id and s.guild_id = y.g and s.kind = 'disqualify')
                 limit 1))
    union all select 4, public.a782_bracket_loser(new.tournament_id, v_last, 1)
  )
  select jsonb_agg(jsonb_build_object('guild_id', g, 'place', place) order by place) into v_res
    from exp where g is not null
     and not exists (select 1 from public.guild_sanctions s where s.tournament_id = new.tournament_id and s.guild_id = exp.g and s.kind = 'disqualify');
  if v_res is null then return null; end if;
  begin
    perform public.a782_admin_record_results(null, new.tournament_id, v_res);
    perform public.a782_admin_award_tournament_rating(null, new.tournament_id);
  exception when others then
    -- Растау тоқтамайды: Owner нәтижені бұрынғыдай қолмен бекітеді
    insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
    values (null, 'system', 'tournament.auto_finish_failed', 'tournament', new.tournament_id::text, jsonb_build_object('error', left(sqlerrm, 300)));
  end;
  return null;
end;
$$;
create trigger tournament_fixtures_auto_finish after update of status on public.tournament_fixtures
  for each row execute function public.a782_bracket_auto_finish_trigger();

-- ---------- 5. Қауіпсіздік: ішкі функциялар тек service_role ----------
do $$
declare fn text;
begin
  foreach fn in array array['public.a782_match_win_points(uuid)', 'public.a782_match_win_grant(uuid)', 'public.a782_match_win_revoke(uuid, text, uuid)',
                            'public.a782_match_win_trigger()', 'public.a782_match_win_sanction_trigger()', 'public.a782_bracket_auto_finish_trigger()'] loop
    execute format('revoke all on function %s from public, anon, authenticated', fn);
    execute format('grant execute on function %s to service_role', fn);
  end loop;
end $$;

insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
values (null, 'system', 'migration.rating_v1', 'rating_formula', 'auto', jsonb_build_object('match_win', 'live', 'auto_finish', true));

commit;
