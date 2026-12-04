-- A782: 1-кезеңді кері қайтару. Тек 1-кезең жасаған БОС кестелерді өшіреді.
-- Кез келген жаңа кестеде дерек болса, ештеңе өшірмей тоқтайды.
begin;
do $$
declare t text; n bigint;
begin
  foreach t in array array['accounts','guilds','guild_alliance_memberships','guild_members','guild_applications',
    'tournaments','tournament_registrations','tournament_roster','tournament_results','rating_events','news',
    'complaints','audit_log'] loop
    if to_regclass('public.' || t) is not null then
      execute format('select count(*) from public.%I', t) into n;
      if n > 0 then raise exception 'Кесте % бос емес (% жазба). Кері қайтару тоқтатылды.', t, n; end if;
    end if;
  end loop;
end $$;
drop view  if exists public.guild_ratings;
drop table if exists public.audit_log, public.complaints, public.news, public.rating_events,
  public.tournament_results, public.tournament_roster, public.tournament_registrations, public.tournaments,
  public.guild_applications, public.guild_members, public.guild_alliance_memberships, public.guilds, public.accounts;
drop function if exists public.a782_transfer_guild_leadership(uuid, uuid, uuid, text, text);
drop function if exists public.a782_roster_check();
drop function if exists public.a782_guild_leader_check();
drop function if exists public.a782_registration_game();
drop function if exists public.a782_member_game();
drop function if exists public.a782_append_only();
drop function if exists public.a782_set_updated_at();
alter function public.claim_daily_cosmetic(bigint) reset search_path;
commit;
