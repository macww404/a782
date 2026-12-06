-- R8 тексерісі: әр жол «атауы | күтілген | нақты | ok»
select x.name, x.expected, x.actual, (x.expected = x.actual) as ok from (
  select 'rating_events.match_id бар' as name, 'true' as expected,
         exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'rating_events' and column_name = 'match_id')::text as actual
  union all select 'Триггерлер (матч, шеттету, автоаяқтау)', '3',
         (select count(*)::text from pg_trigger where not tgisinternal and tgname in ('tournament_matches_rating', 'guild_sanctions_rating', 'tournament_fixtures_auto_finish'))
  union all select 'Бір матчқа бір рет (unique index)', '2',
         (select count(*)::text from pg_indexes where schemaname = 'public' and indexname in ('rating_events_match_win_once', 'rating_events_match_win_revoke_once'))
  union all select 'v1 формула бекітілген ойындар', '6',
         (select count(*)::text from public.rating_formulas where status = 'approved'
            and config = '{"type":"placement_table","places":[100,60,30],"participation":0,"min_guilds":4,"match_win":30}'::jsonb)
  union all select 'Ішкі функциялар anon/authenticated-ке жабық', '0',
         (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'a782_match_win%' and (has_function_privilege('anon', p.oid, 'EXECUTE') or has_function_privilege('authenticated', p.oid, 'EXECUTE')))
) x;
