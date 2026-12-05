-- A782 — 3-кезеңді кері қайтару. Формула не берілген ұпай болса — тоқтайды (деректер жоғалмайды).
begin;
lock table public.rating_formulas, public.tournaments in exclusive mode;
do $$
declare n bigint;
begin
  if to_regclass('public.rating_formulas') is null then
    raise exception '3-кезең қолданылмаған (rating_formulas жоқ). UNDO қажет емес';
  end if;
  select count(*) into n from public.rating_formulas;
  if n > 0 then raise exception 'Рейтинг формулалары бар (%). Кері қайтару тоқтатылды.', n; end if;
  lock table public.tournament_matches, public.tournament_awards in exclusive mode;
  select count(*) into n from public.tournament_awards;
  if n > 0 then raise exception 'Ұпай берілген турнирлер бар (%). Кері қайтару тоқтатылды.', n; end if;
  select count(*) into n from public.tournament_matches;
  if n > 0 then raise exception 'Матч нәтижелері бар (%). Кері қайтару тоқтатылды.', n; end if;
  select count(*) into n from public.tournaments where roster_min <> 1 or roster_max <> 5 or substitutes_max <> 2;
  if n > 0 then raise exception 'Құрам баптаулары өзгертілген турнирлер бар (%). Кері қайтару тоқтатылды.', n; end if;
end $$;

drop function if exists public.a782_admin_tournaments(text);
drop function if exists public.a782_tournament_detail(text, uuid);
drop function if exists public.a782_tournament_list(text);
drop function if exists public.a782_game_rating(text);
drop function if exists public.a782_game_guilds(text);
drop function if exists public.a782_game_list();
drop function if exists public.a782_admin_award_tournament_rating(uuid, uuid);
drop function if exists public.a782_admin_approve_rating_formula(uuid, bigint);
drop function if exists public.a782_admin_save_rating_formula(uuid, text, jsonb, text);
drop function if exists public.a782_admin_record_results(uuid, uuid, jsonb);
drop function if exists public.a782_admin_decide_registration(uuid, uuid, boolean);
drop function if exists public.a782_guild_match_stats(text);
drop function if exists public.a782_admin_delete_match(uuid, uuid);
drop function if exists public.a782_admin_record_match(uuid, uuid, uuid, uuid, integer, integer, text);
drop function if exists public.a782_admin_add_guild(uuid, uuid, uuid);
drop function if exists public.a782_set_roster(uuid, text, uuid, uuid[], uuid[]);
drop function if exists public.a782_withdraw_registration(uuid, text, uuid);
drop function if exists public.a782_register_guild(uuid, text, uuid, uuid);
drop function if exists public.a782_admin_set_tournament_status(uuid, uuid, text);
drop function if exists public.a782_admin_save_tournament(uuid, uuid, text, text, text, text, text, text, integer, integer, integer, integer, timestamptz, timestamptz, timestamptz, timestamptz);
drop function if exists public.a782_game_name(text);

drop trigger if exists guild_members_left_roster on public.guild_members;
drop trigger if exists tournaments_game_immutable on public.tournaments;
drop trigger if exists guilds_game_immutable on public.guilds;
drop function if exists public.a782_roster_member_left();
drop function if exists public.a782_game_immutable();

drop index if exists public.rating_events_game_idx;
alter table public.rating_events
  drop constraint if exists rating_events_formula_game_fkey,
  drop constraint if exists rating_events_tournament_game_fkey,
  drop constraint if exists rating_events_guild_game_fkey,
  drop column if exists formula_id,
  drop column if exists game;
drop index if exists public.tournament_results_place_key;
alter table public.tournament_results
  drop constraint if exists tournament_results_guild_game_fkey,
  drop constraint if exists tournament_results_tournament_game_fkey,
  drop column if exists game;
alter table public.tournaments
  drop constraint if exists tournaments_roster_range,
  drop column if exists substitutes_max,
  drop column if exists roster_max,
  drop column if exists roster_min;
drop table if exists public.tournament_matches;
drop table if exists public.tournament_awards;
drop table if exists public.rating_formulas;
drop function if exists public.a782_rating_config_valid(jsonb);
commit;
