-- A782: 2-кезеңді кері қайтару. Тек 2-кезеңнің нысандарын өшіреді.
-- Гильдия, ойын немесе сурет бар болса — ештеңе өшірмей тоқтайды. 1-кезеңнің кестелеріне тимейді.
begin;
do $$
declare n bigint;
begin
  select count(*) into n from public.guilds;
  if n > 0 then raise exception 'Гильдиялар бар (%). Кері қайтару тоқтатылды.', n; end if;
  if to_regclass('public.games') is not null then
    execute 'select count(*) from public.games' into n;
    if n > 0 then raise exception 'Ойындар тізімі бос емес (%). Кері қайтару тоқтатылды.', n; end if;
  end if;
  select count(*) into n from storage.objects where bucket_id = 'guild-media';
  if n > 0 then raise exception 'guild-media ішінде % файл бар. Кері қайтару тоқтатылды.', n; end if;
end $$;
drop function if exists public.a782_admin_guild_list();
drop function if exists public.a782_guild_manage_view(uuid, text, uuid);
drop function if exists public.a782_guild_profile(text, uuid);
drop function if exists public.a782_guild_catalog();
drop function if exists public.a782_manage_member(uuid, text, uuid, uuid, text, text);
drop function if exists public.a782_decide_application(uuid, text, uuid, boolean);
drop function if exists public.a782_withdraw_application(uuid, uuid);
drop function if exists public.a782_apply_to_guild(uuid, uuid, text);
drop function if exists public.a782_set_guild_media(uuid, text, uuid, text, text);
drop function if exists public.a782_update_guild_profile(uuid, text, uuid, text, text, text, text);
drop function if exists public.a782_set_alliance(uuid, uuid, boolean, text);
drop function if exists public.a782_set_guild_status(uuid, uuid, text, text, timestamptz);
drop function if exists public.a782_admin_set_leader(uuid, uuid, bigint, text, text);
drop function if exists public.a782_create_guild(uuid, text, text, text, text, text, text, bigint, text, text);
drop function if exists public.a782_ensure_account(bigint, text, text);
drop function if exists public.a782_require_manager(uuid, uuid, text);
alter table public.tournaments drop constraint if exists tournaments_game_registry_fkey;
alter table public.guilds drop constraint if exists guilds_game_registry_fkey;
drop table if exists public.games;
-- Бос bucket-ті өшіру. Supabase тікелей өшіруге рұқсат бермесе, Dashboard → Storage арқылы өшіріңіз.
do $$
begin
  delete from storage.buckets where id = 'guild-media';
exception when others then
  raise notice 'guild-media bucket-ті Dashboard арқылы өшіріңіз: %', sqlerrm;
end $$;
commit;
