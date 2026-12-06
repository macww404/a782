-- R8 кері қайтару: триггерлер мен жаңа функцияларды алады, award функциясын бұрынғы (stage4) нұсқаға қайтарады.
-- Рейтинг тарихы (rating_events) ӨШІРІЛМЕЙДІ: append-only. match_id бағаны мен match_win жазбалары сақталады.
-- Формулалар өзгермейді (қажет болса Owner панелінен жаңа нұсқа бекітіледі).
begin;
drop trigger if exists tournament_fixtures_auto_finish on public.tournament_fixtures;
drop trigger if exists guild_sanctions_rating on public.guild_sanctions;
drop trigger if exists tournament_matches_rating on public.tournament_matches;
drop function if exists public.a782_bracket_auto_finish_trigger();
drop function if exists public.a782_match_win_sanction_trigger();
drop function if exists public.a782_match_win_trigger();
drop function if exists public.a782_match_win_revoke(uuid, text, uuid);
drop function if exists public.a782_match_win_grant(uuid);
drop function if exists public.a782_match_win_points(uuid);
-- award: бұрынғы (stage4) нұсқа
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
begin
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status <> 'finished' then raise exception 'Ұпай тек аяқталған турнирге беріледі' using errcode = 'P0001'; end if;
  select * into f from public.rating_formulas where game = t.game and status = 'approved';
  if not found then raise exception 'Бұл ойынның рейтинг формуласы әлі бекітілмеген' using errcode = 'P0001'; end if;
  if exists (select 1 from public.tournament_awards where tournament_id = p_tournament)
     or exists (select 1 from public.rating_events where tournament_id = p_tournament) then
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
  if coalesce((f.config->>'match_win')::int, 0) > 0 then
    insert into public.rating_events (guild_id, game, kind, points, tournament_id, formula_id, reason, created_by)
    select w.g, t.game, 'verified_activity', w.n * (f.config->>'match_win')::int, p_tournament, f.id,
           'Матч жеңістері: ' || w.n || ' × ' || (f.config->>'match_win') || ' — ' || left(t.title, 200) || ' (формула v' || f.version || ')', p_actor
      from (select case when score_a > score_b then guild_a else guild_b end as g, count(*) as n
              from public.tournament_matches where tournament_id = p_tournament and score_a <> score_b and not technical group by 1) w
     where not exists (select 1 from public.guild_sanctions s where s.tournament_id = p_tournament and s.guild_id = w.g and s.kind = 'disqualify');
    get diagnostics v_k = row_count; v_n := v_n + v_k;
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'rating.awarded', 'tournament', p_tournament::text, jsonb_build_object('events', v_n, 'formula', f.id, 'formula_version', f.version,
            'excluded', (select coalesce(jsonb_agg(s.guild_id), '[]'::jsonb) from public.guild_sanctions s where s.tournament_id = p_tournament and s.kind = 'disqualify')));
  insert into public.tournament_awards (tournament_id, game, formula_id, events, awarded_by) values (p_tournament, t.game, f.id, v_n, p_actor);
  return v_n;
end;
$$;

insert into public.audit_log (actor_kind, action, entity_type, entity_id) values ('system', 'migration.rating_v1_undo', 'rating_formula', 'auto');
commit;
