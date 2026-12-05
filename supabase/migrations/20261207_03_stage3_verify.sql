-- A782 — 3-кезең: НАҚТЫ SQL-ден КЕЙІН тексеру. ТЕК ОҚИДЫ.
with fns(name) as (values
  ('a782_game_immutable'), ('a782_rating_config_valid'), ('a782_roster_member_left'), ('a782_game_name'),
  ('a782_admin_save_tournament'), ('a782_admin_set_tournament_status'), ('a782_register_guild'), ('a782_withdraw_registration'),
  ('a782_set_roster'), ('a782_admin_decide_registration'), ('a782_admin_record_results'), ('a782_admin_save_rating_formula'),
  ('a782_admin_approve_rating_formula'), ('a782_admin_award_tournament_rating'), ('a782_game_list'), ('a782_game_guilds'),
  ('a782_game_rating'), ('a782_tournament_list'), ('a782_tournament_detail'), ('a782_admin_tournaments'),
  ('a782_admin_add_guild'), ('a782_admin_record_match'), ('a782_admin_delete_match'), ('a782_guild_match_stats')
), procs as (
  select p.* from pg_proc p join pg_namespace n on n.oid = p.pronamespace join fns f on f.name = p.proname where n.nspname = 'public'
), checks (name, expected, actual) as (
  select '24 функцияның бәрі бар (әрқайсысы бір қолтаңбада)', '24', (select count(*)::text from procs)
  union all select 'SECURITY DEFINER жоқ', '0', (select count(*)::text from procs where prosecdef)
  union all select 'search_path дәл бос мән', '0', (select count(*)::text from procs where coalesce(array_to_string(proconfig, ','), '') <> 'search_path=""')
  union all select 'anon/authenticated/PUBLIC EXECUTE құқығы жоқ', '0', (select count(*)::text from procs p
      where has_function_privilege('anon', p.oid, 'EXECUTE') or has_function_privilege('authenticated', p.oid, 'EXECUTE')
         or exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0 and a.privilege_type = 'EXECUTE'))
  union all select 'service_role барлығын шақыра алады', '24', (select count(*)::text from procs p where has_function_privilege('service_role', p.oid, 'EXECUTE'))
  union all select 'rating_formulas: RLS қосулы', 'true', coalesce((select relrowsecurity::text from pg_class where oid = to_regclass('public.rating_formulas')), 'кесте жоқ')
  union all select 'tournament_awards: RLS қосулы', 'true', coalesce((select relrowsecurity::text from pg_class where oid = to_regclass('public.tournament_awards')), 'кесте жоқ')
  union all select 'tournament_matches: RLS қосулы', 'true', coalesce((select relrowsecurity::text from pg_class where oid = to_regclass('public.tournament_matches')), 'кесте жоқ')
  union all select 'tournament_matches: anon/authenticated құқығы жоқ', '-', (select coalesce(string_agg(r || ':' || p, ','), '-') from unnest(array['anon','authenticated']) r,
      unnest(array['SELECT','INSERT','UPDATE','DELETE']) p where has_table_privilege(r, 'public.tournament_matches', p))
  union all select 'Матч гильдиялары турнирмен бір ойында', '0', (select count(*)::text from public.tournament_matches m join public.guilds g on g.id in (m.guild_a, m.guild_b) where g.game <> m.game)
  union all select 'rating_formulas: anon/authenticated құқығы жоқ', '-', (select coalesce(string_agg(r || ':' || p, ','), '-') from unnest(array['anon','authenticated']) r,
      unnest(array['SELECT','INSERT','UPDATE','DELETE']) p where has_table_privilege(r, 'public.rating_formulas', p))
  union all select 'Ойын FK: нәтиже, рейтинг оқиғасы, формула (5)', '5', (select count(*)::text from pg_constraint where contype = 'f' and conname in
      ('tournament_results_tournament_game_fkey', 'tournament_results_guild_game_fkey', 'rating_events_guild_game_fkey', 'rating_events_tournament_game_fkey', 'rating_events_formula_game_fkey'))
  union all select 'Ойын өзгермейтін триггерлер және құрам триггері (3)', '3', (select count(*)::text from pg_trigger where not tgisinternal and tgname in
      ('guilds_game_immutable', 'tournaments_game_immutable', 'guild_members_left_roster'))
  union all select 'Бір ойында ең көбі бір бекітілген формула', '0', (select count(*)::text from (select game from public.rating_formulas where status = 'approved' group by game having count(*) > 1) x)
  union all select 'Рейтинг оқиғаларының ойыны гильдиясының ойынымен бірдей', '0', (select count(*)::text from public.rating_events e join public.guilds g on g.id = e.guild_id where g.game <> e.game)
  union all select 'Бекітілген формулалар (иесінің шешімі)', 'кез келген', (select coalesce(string_agg(game || ' v' || version, ', '), 'жоқ') from public.rating_formulas where status = 'approved')
), marked as (
  select name, expected, actual, case when expected = 'кез келген' or actual = expected then '✅' else '❌' end as ok from checks
)
select '— ҚОРЫТЫНДЫ —' as name, '' as expected, (select count(*) filter (where ok = '✅') || '/' || count(*) from marked) as actual,
       case when (select bool_and(ok = '✅') from marked) then '✅' else '❌' end as ok
union all select * from marked;
