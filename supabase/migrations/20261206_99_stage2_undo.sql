-- A782: 2-кезеңді кері қайтару. Тек 2-кезеңнің нысандарын өшіреді.
-- Гильдия, ойын немесе сурет бар болса — ештеңе өшірмей тоқтайды. 1-кезеңнің кестелеріне тимейді.
begin;
do $$
declare n bigint;
begin
  -- 2-кезең қолданылмаған болса (мысалы, миграция бар bucket-ке байланысты тоқтаған), UNDO ештеңеге тимейді
  if to_regclass('public.games') is null then
    raise exception '2-кезең қолданылмаған (games кестесі жоқ). UNDO қажет емес: ештеңе өзгертілмеді';
  end if;
  select count(*) into n from public.guilds;
  if n > 0 then raise exception 'Гильдиялар бар (%). Кері қайтару тоқтатылды.', n; end if;
  if to_regclass('public.games') is not null then
    -- 6 негізгі ойын миграциямен келді; иесі қосқан басқа ойын болса, тоқтаймыз
    execute $q$select count(*) from public.games where slug not in ('free-fire','brawl-stars','roblox','minecraft','clash-of-clans','standoff-2')$q$ into n;
    if n > 0 then raise exception 'Иесі қосқан ойындар бар (%). Кері қайтару тоқтатылды.', n; end if;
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
drop function if exists public.a782_media_cleanup_result(bigint, boolean, text);
drop function if exists public.a782_media_cleanup_claim(int);
drop function if exists public.a782_media_cleanup_enqueue(text, text, int);
drop function if exists public.a782_media_prefix();
drop table if exists public.guild_media_cleanup;
drop table if exists public.a782_settings;
drop function if exists public.a782_update_guild_profile(uuid, text, uuid, text, text, text, text);
drop function if exists public.a782_set_alliance(uuid, uuid, boolean, text);
drop function if exists public.a782_set_guild_status(uuid, uuid, text, text, timestamptz);
drop function if exists public.a782_admin_set_leader(uuid, uuid, bigint, text, text);
drop function if exists public.a782_create_guild(uuid, text, text, text, text, text, text, bigint, text, text);
drop function if exists public.a782_ensure_account(bigint, text, text);
-- 1-кезеңдегі басшылық ауыстыру функциясын бастапқы күйіне қайтару (қолтаңба мен құқықтар өзгермейді)
create or replace function public.a782_transfer_guild_leadership(
  p_guild_id uuid, p_new_leader uuid, p_actor uuid, p_actor_kind text, p_reason text
)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_old uuid;
begin
  if p_actor_kind not in ('owner', 'guild_leader') then raise exception 'Рұқсат жоқ'; end if;
  if p_reason is null or length(btrim(p_reason)) < 3 then raise exception 'Себебін жазыңыз'; end if;
  -- Бір гильдияда екі ауыстыру қатар жүрмеуі үшін гильдия жолын бұғаттаймыз
  perform 1 from public.guilds where id = p_guild_id for update;
  if not found then raise exception 'Гильдия табылмады'; end if;
  select account_id into v_old from public.guild_members
   where guild_id = p_guild_id and role = 'leader' and left_at is null;
  if p_actor_kind = 'guild_leader' and v_old is distinct from p_actor then
    raise exception 'Басшылықты тек қазіргі басшы бере алады';
  end if;
  if v_old = p_new_leader then raise exception 'Бұл адам қазірдің өзінде басшы'; end if;
  if not exists (select 1 from public.guild_members
                  where guild_id = p_guild_id and account_id = p_new_leader and left_at is null) then
    raise exception 'Жаңа басшы гильдияның белсенді мүшесі емес';
  end if;
  update public.guild_members set role = 'deputy'
   where guild_id = p_guild_id and role = 'leader' and left_at is null;
  update public.guild_members set role = 'leader'
   where guild_id = p_guild_id and account_id = p_new_leader and left_at is null;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'guild.leadership_transferred', 'guild', p_guild_id::text,
          jsonb_build_object('from', v_old, 'to', p_new_leader, 'reason', btrim(p_reason)));
end;
$$;
drop function if exists public.a782_require_manager(uuid, uuid, text, text);
alter table public.tournaments drop constraint if exists tournaments_game_registry_fkey;
alter table public.guilds drop constraint if exists guilds_game_registry_fkey;
drop table if exists public.games;
-- Бос bucket-ті өшіру. Supabase тікелей өшіруге рұқсат бермесе, Dashboard → Storage арқылы өшіріңіз.
-- Bucket-ті миграция ғана құрады (бұрыннан бар болса, миграция тоқтайды). Өшіру сәтсіз болса, бүкіл UNDO тоқтайды:
-- алдымен Dashboard → Storage арқылы guild-media-ны өшіріп, UNDO-ны қайта іске қосыңыз.
do $$
begin
  delete from storage.buckets where id = 'guild-media';
exception when others then
  raise exception 'guild-media bucket өшпеді (%). Dashboard → Storage арқылы өшіріп, UNDO-ны қайта іске қосыңыз', sqlerrm;
end $$;
commit;
