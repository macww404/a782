-- R8: барлық 6 ойынға рейтинг формуласы v1 (Owner рұқсаты 2026-12-07).
-- Жеңіс +30; 1/2/3-орын +100/+60/+30; жеңіліс, қатысу, BYE, техникалық жеңіс — 0; ең аз 4 гильдия.
-- Бар функциялар арқылы: сақтау + бекіту (аудит журналына жазылады). Ойында бекітілген формула бұрыннан болса — ТОҚТАЙДЫ.
begin;
do $$
declare
  v_game text;
  v_id bigint;
  v_cfg jsonb := '{"type":"placement_table","places":[100,60,30],"participation":0,"min_guilds":4,"match_win":30}'::jsonb;
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'rating_events' and column_name = 'match_id') then
    raise exception 'ТОҚТАДЫ: алдымен 20261211_01_rating_v1.sql орындаңыз';
  end if;
  if exists (select 1 from public.rating_formulas where status = 'approved') then
    raise exception 'ТОҚТАДЫ: бекітілген формула бұрыннан бар — қолмен тексеріңіз';
  end if;
  foreach v_game in array array['free-fire', 'brawl-stars', 'roblox', 'minecraft', 'clash-of-clans', 'standoff-2'] loop
    v_id := public.a782_admin_save_rating_formula(null, v_game, v_cfg, 'R8 v1: жеңіс +30; 1/2/3-орын +100/+60/+30; басқасы 0; ең аз 4 гильдия');
    perform public.a782_admin_approve_rating_formula(null, v_id);
  end loop;
end $$;
commit;
