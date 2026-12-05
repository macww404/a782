-- =====================================================================
-- A782 DIGITAL — 2-кезең: гильдия жүйесі (SQL)
-- ---------------------------------------------------------------------
-- * Жаңа: games кестесі, guild-media Storage bucket, гильдия басқару функциялары.
-- * 1-кезеңнің кестелеріне тек екі сыртқы кілт қосылады (guilds.game, tournaments.game → games.name).
-- * Бұрынғы 5 кестеге тимейді. Бірде-бір гильдия немесе ойын жазылмайды.
-- * Барлық функция: search_path бекітілген, тек service_role (сервер) шақыра алады.
-- * Әр басқару әрекеті — бір функция = бір транзакция, әрекет audit_log-қа жазылады.
-- =====================================================================

begin;

-- ---------- 1. Ойындардың бірыңғай тізімі ----------
create table public.games (
  slug        text primary key check (slug ~ '^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$'),
  name        text not null unique check (length(name) between 1 and 60 and name = btrim(name)),
  status      text not null default 'active' check (status in ('active', 'archived')),
  sort_order  integer not null default 100 check (sort_order between 0 and 10000),
  created_at  timestamptz not null default now()
);
create unique index games_name_lower_key on public.games (lower(name));

-- Әр ойынның жеке бөлімі. Ең кіші sort_order — әдепкі бөлім (Free Fire). Жаңа ойынды иесі админ панельден қосады.
insert into public.games (slug, name, sort_order) values
  ('free-fire', 'Free Fire', 10), ('brawl-stars', 'Brawl Stars', 20), ('roblox', 'Roblox', 30),
  ('minecraft', 'Minecraft', 40), ('clash-of-clans', 'Clash of Clans', 50), ('standoff-2', 'Standoff 2', 60);

-- Базада гильдия/турнир бұрыннан болса, FK құлатпауы үшін олардың ойындары тізімге алдымен енгізіледі.
-- Атаулар әріп өлшемі бойынша қайталанса, миграция тоқтайды (қолмен біріздендіру керек).
do $$
begin
  if exists (select 1 from public.guilds where game <> btrim(game)) or exists (select 1 from public.tournaments where game <> btrim(game)) then
    raise exception 'Ойын атауында артық бос орын бар: алдымен біріздендіріңіз' using errcode = '23514';
  end if;
  -- «free fire» сияқты әріп өлшемі басқа нұсқа негізгі ойынмен араласпауы керек
  if exists (select 1 from (select game from public.guilds union select game from public.tournaments) g
             join public.games x on lower(x.name) = lower(g.game) and x.name <> g.game) then
    raise exception 'Ойын атауы негізгі тізіммен әріп өлшемі бойынша сәйкес емес (мыс. «free fire» → «Free Fire»): алдымен біріздендіріңіз' using errcode = '23514';
  end if;
end $$;
insert into public.games (slug, name)
select coalesce(nullif(btrim(left(regexp_replace(lower(g.game), '[^a-z0-9]+', '-', 'g'), 30), '-'), ''), 'game')
         || '-' || substr(md5(g.game), 1, 6), g.game
  from (select game from public.guilds union select game from public.tournaments) g
 where not exists (select 1 from public.games x where x.name = g.game);

alter table public.guilds
  add constraint guilds_game_registry_fkey foreign key (game) references public.games (name) on update cascade on delete restrict;
alter table public.tournaments
  add constraint tournaments_game_registry_fkey foreign key (game) references public.games (name) on update cascade on delete restrict;

-- ---------- 2. Суреттер қоймасы: оқу ашық, жазу тек сервер арқылы ----------
-- Бұрыннан бар bucket үнсіз қабылданбайды: оның баптаулары мен иесі белгісіз (UNDO оны өшіріп жібермеуі үшін де).
do $$
begin
  if exists (select 1 from storage.buckets where id = 'guild-media' or name = 'guild-media') then
    raise exception 'guild-media bucket бұрыннан бар. Тексеріп, қолмен шешіңіз: миграция тоқтатылды' using errcode = '42710';
  end if;
end $$;
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('guild-media', 'guild-media', true, 3145728, array['image/png', 'image/jpeg', 'image/webp']);

-- ---------- 3. Құқық тексерісі: иесі немесе осы гильдияның басшысы ----------
create or replace function public.a782_require_manager(p_guild uuid, p_actor uuid, p_actor_kind text, p_op text)
returns void
language plpgsql
set search_path = ''
as $$
-- p_op: view (тек көру), reduce (шығару, төмендету, өтінімнен бас тарту), grow (қабылдау, орынбасар ету), edit (профиль, сурет).
-- Архив: тек view. Тоқтатылған: басшыға тек view және reduce; иесіне бәрі.
declare
  v_status text;
begin
  if p_op is null or p_op not in ('view', 'reduce', 'grow', 'edit') then
    raise exception 'Әрекет түрі дұрыс емес' using errcode = '22023';
  end if;
  if p_actor_kind is null or p_actor_kind not in ('owner', 'guild_leader') then
    raise exception 'Рұқсат жоқ: тек осы гильдияның басшысы' using errcode = '42501';
  end if;
  -- Тұрақты рет: алдымен гильдия жолы, содан кейін аккаунт. Өзгертетін әрекеттер гильдия жолын FOR UPDATE ұстайды,
  -- сондықтан басшылық ауыстыру, тоқтату, одақтан шығару осы әрекетпен қатар жүре алмайды.
  if p_op = 'view' then
    select g.status into v_status from public.guilds g where g.id = p_guild;  -- тек оқу: құлыпсыз (read-only RPC)
  else
    select g.status into v_status from public.guilds g where g.id = p_guild for update;
  end if;
  if not found then
    raise exception 'Гильдия табылмады' using errcode = 'P0002';
  end if;
  if p_actor_kind = 'guild_leader' then
    -- Аккаунт жолы FOR SHARE: бұғаттау (UPDATE accounts) осы транзакция біткенше күтеді. view-де құлыпсыз.
    if p_op = 'view' then
      perform 1 from public.accounts a where a.id = p_actor and a.status = 'active';
    else
      perform 1 from public.accounts a where a.id = p_actor and a.status = 'active' for share;
    end if;
    if p_actor is null or not found or not exists (
      select 1 from public.guild_members m
       where m.guild_id = p_guild and m.account_id = p_actor and m.role = 'leader' and m.left_at is null
    ) then
      raise exception 'Рұқсат жоқ: тек осы гильдияның белсенді басшысы' using errcode = '42501';
    end if;
  end if;
  if v_status = 'archived' and p_op <> 'view' then
    raise exception 'Гильдия архивте: өзгертуге болмайды' using errcode = 'P0001';
  end if;
  if v_status = 'suspended' and p_actor_kind = 'guild_leader' and p_op not in ('view', 'reduce') then
    raise exception 'Гильдия тоқтатылған: басшы тек мүшені шығара, төмендете және өтінімнен бас тарта алады' using errcode = 'P0001';
  end if;
end;
$$;

-- ---------- 4. Telegram ID бойынша аккаунт (бар болса — сол) ----------
create or replace function public.a782_ensure_account(p_telegram_id bigint, p_display_name text, p_legacy_site_id text default null)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  v_id uuid;
  v_status text;
begin
  if p_telegram_id is null or p_telegram_id <= 0 then
    raise exception 'Telegram ID дұрыс емес' using errcode = '22023';
  end if;
  insert into public.accounts (telegram_id, display_name, legacy_site_id)
  values (p_telegram_id, left(coalesce(nullif(btrim(p_display_name), ''), 'Player'), 40), p_legacy_site_id)
  on conflict (telegram_id) do update
     set display_name   = excluded.display_name,
         legacy_site_id = coalesce(public.accounts.legacy_site_id, excluded.legacy_site_id)
  returning id, status into v_id, v_status;
  if v_status <> 'active' then
    raise exception 'Аккаунт бұғатталған' using errcode = '42501';
  end if;
  return v_id;
end;
$$;

-- ---------- 5. Иесі: гильдия + басшы + одаққа қабылдау (бір транзакция) ----------
create or replace function public.a782_create_guild(
  p_actor uuid, p_slug text, p_name text, p_game text, p_description text, p_telegram_url text,
  p_accent_color text, p_leader_telegram_id bigint, p_leader_name text, p_note text
)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  v_guild uuid;
  v_leader uuid;
begin
  perform 1 from public.games g where g.name = p_game and g.status = 'active' for share;
  if not found then
    raise exception 'Ойын тізімде жоқ' using errcode = '23503';
  end if;
  v_leader := public.a782_ensure_account(p_leader_telegram_id, p_leader_name, null);
  insert into public.guilds (slug, name, game, description, telegram_url, accent_color, created_by)
  values (p_slug, btrim(p_name), p_game, coalesce(p_description, ''), nullif(btrim(p_telegram_url), ''),
          nullif(btrim(p_accent_color), ''), p_actor)
  returning id into v_guild;
  insert into public.guild_alliance_memberships (guild_id, join_note, recorded_by)
  values (v_guild, coalesce(btrim(p_note), ''), p_actor);
  insert into public.guild_members (guild_id, account_id, role) values (v_guild, v_leader, 'leader');
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'guild.created', 'guild', v_guild::text,
          jsonb_build_object('name', btrim(p_name), 'game', p_game, 'leader', v_leader));
  return v_guild;
end;
$$;

-- ---------- 6. Иесі: Telegram ID бойынша басшы тағайындау/ауыстыру ----------
create or replace function public.a782_admin_set_leader(p_actor uuid, p_guild uuid, p_telegram_id bigint, p_name text, p_reason text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  v_account uuid;
begin
  -- Құлып реті: алдымен гильдия жолы, содан кейін аккаунт (deadlock болмауы үшін)
  perform 1 from public.guilds g where g.id = p_guild for update;
  if not found then raise exception 'Гильдия табылмады' using errcode = 'P0002'; end if;
  -- Архивтегі гильдияға мүше қосылмайды (басшылық ауыстыру да тоқтатылады)
  if exists (select 1 from public.guilds g where g.id = p_guild and g.status = 'archived') then
    raise exception 'Гильдия архивте: басшы тағайындауға болмайды' using errcode = 'P0001';
  end if;
  v_account := public.a782_ensure_account(p_telegram_id, p_name, null);
  if not exists (select 1 from public.guild_members m
                  where m.guild_id = p_guild and m.account_id = v_account and m.left_at is null) then
    insert into public.guild_members (guild_id, account_id, role) values (p_guild, v_account, 'member');
  end if;
  perform public.a782_transfer_guild_leadership(p_guild, v_account, p_actor, 'owner', p_reason);
  return v_account;
end;
$$;

-- ---------- 7. Иесі: мәртебе (белсенді / тоқтатылған / жасырын / мұрағат) ----------
create or replace function public.a782_set_guild_status(p_actor uuid, p_guild uuid, p_status text, p_reason text, p_until timestamptz)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if p_status is null or p_status not in ('active', 'suspended', 'hidden', 'archived') then
    raise exception 'Мәртебе дұрыс емес' using errcode = '22023';
  end if;
  update public.guilds
     set status = p_status,
         suspended_reason = case when p_status = 'suspended' then nullif(btrim(p_reason), '') end,
         suspended_until  = case when p_status = 'suspended' then p_until end
   where id = p_guild;
  if not found then
    raise exception 'Гильдия табылмады' using errcode = 'P0002';
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'guild.status_changed', 'guild', p_guild::text,
          jsonb_build_object('status', p_status, 'reason', nullif(btrim(p_reason), ''), 'until', p_until));
end;
$$;

-- ---------- 8. Иесі: одаққа қабылдау / одақтан шығару (тарих сақталады) ----------
create or replace function public.a782_set_alliance(p_actor uuid, p_guild uuid, p_member boolean, p_reason text)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_status text;
begin
  if p_member is null then
    raise exception 'Әрекет көрсетілмеген' using errcode = '22023';
  end if;
  select status into v_status from public.guilds where id = p_guild for update;
  if not found then
    raise exception 'Гильдия табылмады' using errcode = 'P0002';
  end if;
  if v_status = 'archived' then
    raise exception 'Гильдия архивте: одақ мүшелігі өзгермейді' using errcode = 'P0001';
  end if;
  if p_member then
    insert into public.guild_alliance_memberships (guild_id, join_note, recorded_by)
    values (p_guild, coalesce(btrim(p_reason), ''), p_actor);
  else
    update public.guild_alliance_memberships
       set left_at = now(), leave_reason = nullif(btrim(p_reason), '')
     where guild_id = p_guild and left_at is null;
    if not found then
      raise exception 'Гильдия одақта жоқ' using errcode = 'P0002';
    end if;
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', case when p_member then 'guild.alliance_joined' else 'guild.alliance_left' end,
          'guild', p_guild::text, jsonb_build_object('reason', nullif(btrim(p_reason), '')));
end;
$$;

-- ---------- 9. Басшы/иесі: профильді өзгерту ----------
create or replace function public.a782_update_guild_profile(
  p_actor uuid, p_actor_kind text, p_guild uuid, p_name text, p_description text,
  p_telegram_url text, p_accent_color text
)
returns void
language plpgsql
set search_path = ''
as $$
begin
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit');
  update public.guilds
     set name = btrim(p_name),
         description = coalesce(p_description, ''),
         telegram_url = nullif(btrim(p_telegram_url), ''),
         accent_color = nullif(btrim(p_accent_color), '')
   where id = p_guild and status <> 'archived';
  if not found then
    raise exception 'Гильдия табылмады' using errcode = 'P0002';
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'guild.profile_updated', 'guild', p_guild::text, jsonb_build_object('name', btrim(p_name)));
end;
$$;

-- ---------- 10. Storage мекенжайы және медиа тазалау кезегі ----------
-- Нақты Supabase жобасының мекенжайы (мыс. https://abcdefghijklmnopqrst.supabase.co). Бапталмаса, сурет орнатылмайды.
create table if not exists public.a782_settings (
  key text primary key check (key in ('storage_origin')),
  value text not null,
  updated_at timestamptz not null default now(),
  constraint a782_settings_storage_origin check (key <> 'storage_origin' or value ~ '^https://[a-z0-9]{20}\.supabase\.co$')
);

-- Өшірілуі керек файлдар: сурет ауыстырылғанда/алынғанда ескі файл осы транзакцияда кезекке түседі (жоғалмайды)
create table if not exists public.guild_media_cleanup (
  id bigint generated always as identity primary key,
  object_path text not null unique check (object_path ~ '^guilds/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/(logo|banner)-[a-f0-9]{16,64}\.(png|jpg|webp)$'),
  reason text not null check (reason in ('replaced', 'removed', 'rejected', 'uncertain')),
  attempts int not null default 0 check (attempts >= 0),
  next_attempt_at timestamptz not null default now(),
  state text not null default 'pending' check (state in ('pending', 'failed')),
  last_error text,
  created_at timestamptz not null default now()
);
create index if not exists guild_media_cleanup_due on public.guild_media_cleanup (next_attempt_at) where state = 'pending';

-- Бекітілген мекенжай + guild-media bucket префиксі (бапталмаса NULL)
create or replace function public.a782_media_prefix()
returns text
language sql
stable
set search_path = ''
as $$
  select value || '/storage/v1/object/public/guild-media/' from public.a782_settings where key = 'storage_origin'
$$;

-- Сервер: жаңа файл SQL-де қабылданбаса (rejected) не нәтижесі белгісіз болса (uncertain) кезекке қояды
create or replace function public.a782_media_cleanup_enqueue(p_path text, p_reason text, p_delay_seconds int)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if p_reason is null or p_reason not in ('rejected', 'uncertain') then
    raise exception 'Себеп дұрыс емес' using errcode = '22023';
  end if;
  if p_delay_seconds is null or p_delay_seconds < 0 or p_delay_seconds > 86400 then
    raise exception 'Кідіріс 0–86400 секунд' using errcode = '22023';
  end if;
  insert into public.guild_media_cleanup (object_path, reason, next_attempt_at)
  values (p_path, p_reason, now() + make_interval(secs => p_delay_seconds))
  on conflict (object_path) do nothing;
end;
$$;

-- Жұмысшы: мерзімі жеткен жазбаларды алады (бірнеше сервер бір жазбаны қатар алмайды; 10 минуттық жалға)
-- Қазір қолданыстағы файл ешқашан өшірілмейді: ондай жазба кезектен алынып тасталады.
create or replace function public.a782_media_cleanup_claim(p_limit int)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v jsonb;
begin
  if p_limit is null or p_limit < 1 or p_limit > 100 then
    raise exception 'Шек 1–100' using errcode = '22023';
  end if;
  delete from public.guild_media_cleanup c
  where c.state = 'pending'
    and exists (select 1 from public.guilds g
                where right(g.logo_url, length(c.object_path) + 1) = '/' || c.object_path
                   or right(g.banner_url, length(c.object_path) + 1) = '/' || c.object_path);
  update public.guild_media_cleanup c set state = 'failed', last_error = coalesce(c.last_error, 'lease expired')
   where c.state = 'pending' and c.attempts >= 12 and c.next_attempt_at <= now();
  with due as (
    select c.id from public.guild_media_cleanup c
    where c.state = 'pending' and c.next_attempt_at <= now()
    order by c.next_attempt_at
    limit p_limit
    for update skip locked
  ), upd as (
    update public.guild_media_cleanup c
    set attempts = c.attempts + 1, next_attempt_at = now() + interval '10 minutes'
    from due where c.id = due.id
    returning c.id, c.object_path
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'path', object_path) order by id), '[]'::jsonb) into v from upd;
  return v;
end;
$$;

-- Жұмысшы: нәтиже. Сәтті → жазба өшеді. Сәтсіз → кідіріс екі есе өседі (ең көбі 24 сағ), 12 сәтсіздіктен кейін 'failed'.
create or replace function public.a782_media_cleanup_result(p_id bigint, p_ok boolean, p_error text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if p_id is null or p_ok is null then
    raise exception 'Дерек жетіспейді' using errcode = '22023';
  end if;
  if p_ok then
    delete from public.guild_media_cleanup where id = p_id;
  else
    update public.guild_media_cleanup
    set last_error = left(coalesce(p_error, 'unknown'), 300),
        next_attempt_at = now() + least(make_interval(mins => power(2, least(attempts, 11))::int), interval '24 hours'),
        state = case when attempts >= 12 then 'failed' else 'pending' end
    where id = p_id and state = 'pending' and next_attempt_at > now();
  end if;
end;
$$;

-- ---------- 10а. Басшы/иесі: логотип не баннер (бұрынғы файл өшіру кезегіне түседі) ----------
create or replace function public.a782_set_guild_media(p_actor uuid, p_actor_kind text, p_guild uuid, p_kind text, p_url text)
returns text
language plpgsql
set search_path = ''
as $$
declare
  v_old text;
  v_prefix text;
begin
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit');
  if p_kind is null or p_kind not in ('logo', 'banner') then
    raise exception 'Сурет түрі дұрыс емес' using errcode = '22023';
  end if;
  v_prefix := public.a782_media_prefix();
  -- Тек біздің жобаның Storage хосты + guild-media bucket + осы гильдияның UUID папкасы + тиісті түр + кездейсоқ атау
  if p_url is not null then
    if v_prefix is null then
      raise exception 'Storage мекенжайы бапталмаған (a782_settings.storage_origin)' using errcode = '55000';
    end if;
    if left(p_url, length(v_prefix)) <> v_prefix
       or substr(p_url, length(v_prefix) + 1) !~ ('^guilds/' || p_guild::text || '/' || p_kind || '-[a-f0-9]{16,64}\.(png|jpg|webp)$') then
      raise exception 'Сурет сілтемесі тек осы гильдияның Storage папкасынан болуы керек' using errcode = '23514';
    end if;
    if exists (select 1 from public.guild_media_cleanup c where right(p_url, length(c.object_path) + 1) = '/' || c.object_path) then
      raise exception 'Бұл файл өшіру кезегінде, жаңасын жүктеңіз' using errcode = '23514';
    end if;
  end if;
  if p_kind = 'logo' then
    select logo_url into v_old from public.guilds where id = p_guild and status <> 'archived' for update;
    if not found then raise exception 'Гильдия табылмады' using errcode = 'P0002'; end if;
    update public.guilds set logo_url = p_url where id = p_guild;
  elsif p_kind = 'banner' then
    select banner_url into v_old from public.guilds where id = p_guild and status <> 'archived' for update;
    if not found then raise exception 'Гильдия табылмады' using errcode = 'P0002'; end if;
    update public.guilds set banner_url = p_url where id = p_guild;
  else
    raise exception 'Сурет түрі дұрыс емес' using errcode = '22023';
  end if;
  -- Ескі файл осы транзакцияда кезекке түседі (тек біздің bucket-тағы, осы гильдияның жолы болса)
  if v_old is not null and v_old is distinct from p_url and v_prefix is not null and left(v_old, length(v_prefix)) = v_prefix
     and substr(v_old, length(v_prefix) + 1) ~ ('^guilds/' || p_guild::text || '/(logo|banner)-[a-f0-9]{16,64}\.(png|jpg|webp)$') then
    insert into public.guild_media_cleanup (object_path, reason)
    values (substr(v_old, length(v_prefix) + 1), case when p_url is null then 'removed' else 'replaced' end)
    on conflict (object_path) do nothing;
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'guild.media_updated', 'guild', p_guild::text, jsonb_build_object('kind', p_kind));
  return v_old;
end;
$$;

-- ---------- 11. Пайдаланушы: гильдияға өтінім беру / қайтарып алу ----------
create or replace function public.a782_apply_to_guild(p_account uuid, p_guild uuid, p_message text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  v_game text;
  v_id uuid;
begin
  -- Құлып реті: гильдия → аккаунт (басқару әрекеттерімен бірдей)
  select g.game into v_game
    from public.guilds g
   where g.id = p_guild and g.status = 'active'
     and exists (select 1 from public.guild_alliance_memberships a where a.guild_id = g.id and a.left_at is null)
     for share of g;
  if v_game is not null then
    perform 1 from public.accounts a where a.id = p_account and a.status = 'active' for share;
    if not found then
      raise exception 'Аккаунт табылмады немесе бұғатталған' using errcode = '42501';
    end if;
  elsif not exists (select 1 from public.accounts a where a.id = p_account and a.status = 'active') then
    raise exception 'Аккаунт табылмады немесе бұғатталған' using errcode = '42501';
  end if;
  if v_game is null then
    raise exception 'Гильдия қазір өтінім қабылдамайды' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.guild_members m
              where m.account_id = p_account and m.left_at is null and lower(btrim(m.game)) = lower(btrim(v_game))) then
    raise exception 'Сіз бұл ойында гильдияның мүшесісіз' using errcode = '23505';
  end if;
  insert into public.guild_applications (guild_id, account_id, message)
  values (p_guild, p_account, left(coalesce(btrim(p_message), ''), 500))
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.a782_withdraw_application(p_account uuid, p_application uuid)
returns void
language plpgsql
set search_path = ''
as $$
begin
  update public.guild_applications
     set status = 'withdrawn', decided_at = now(), decided_by = p_account
   where id = p_application and account_id = p_account and status = 'pending';
  if not found then
    raise exception 'Өтінім табылмады' using errcode = 'P0002';
  end if;
end;
$$;

-- ---------- 12. Басшы/иесі: өтінімді қабылдау не қабылдамау ----------
create or replace function public.a782_decide_application(p_actor uuid, p_actor_kind text, p_application uuid, p_approve boolean)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_guild uuid;
  v_account uuid;
  v_status text;
begin
  if p_approve is null then
    raise exception 'Шешім көрсетілмеген' using errcode = '22023';
  end if;
  select guild_id, account_id, status into v_guild, v_account, v_status
    from public.guild_applications where id = p_application for update;
  if not found or v_status <> 'pending' then
    raise exception 'Өтінім табылмады немесе бұрын қаралған' using errcode = 'P0002';
  end if;
  perform public.a782_require_manager(v_guild, p_actor, p_actor_kind,
    case when p_approve then 'grow' else 'reduce' end);
  if p_approve then
    -- Қабылдау сәтінде қайта тексеру: адам белсенді, гильдия белсенді және одақта
    perform 1 from public.accounts a where a.id = v_account and a.status = 'active' for share;
    if not found then
      raise exception 'Аккаунт бұғатталған' using errcode = '42501';
    end if;
    if not exists (select 1 from public.guilds g where g.id = v_guild and g.status = 'active')
       or not exists (select 1 from public.guild_alliance_memberships am where am.guild_id = v_guild and am.left_at is null) then
      raise exception 'Гильдия белсенді емес немесе одақта жоқ' using errcode = 'P0001';
    end if;
  end if;
  if p_approve then
    insert into public.guild_members (guild_id, account_id, role) values (v_guild, v_account, 'member');
  end if;
  update public.guild_applications
     set status = case when p_approve then 'approved' else 'rejected' end,
         decided_at = now(), decided_by = p_actor
   where id = p_application;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, case when p_approve then 'guild.application_approved' else 'guild.application_rejected' end,
          'guild', v_guild::text, jsonb_build_object('account', v_account));
end;
$$;

-- ---------- 13. Басшы/иесі: орынбасар тағайындау/алу, мүшені шығару ----------
create or replace function public.a782_manage_member(
  p_actor uuid, p_actor_kind text, p_guild uuid, p_target uuid, p_action text, p_reason text
)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_role text;
begin
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind,
    case when p_action = 'promote' then 'grow' else 'reduce' end);
  select role into v_role from public.guild_members
   where guild_id = p_guild and account_id = p_target and left_at is null for update;
  if v_role is null then
    raise exception 'Мүше табылмады' using errcode = 'P0002';
  end if;
  if v_role = 'leader' then
    raise exception 'Басшыны бұл әрекетпен өзгертуге болмайды: басшылықты беріңіз' using errcode = 'P0001';
  end if;
  if p_action = 'promote' and v_role = 'member' then
    update public.guild_members set role = 'deputy' where guild_id = p_guild and account_id = p_target and left_at is null;
  elsif p_action = 'demote' and v_role = 'deputy' then
    update public.guild_members set role = 'member' where guild_id = p_guild and account_id = p_target and left_at is null;
  elsif p_action = 'remove' then
    update public.guild_members set left_at = now() where guild_id = p_guild and account_id = p_target and left_at is null;
  else
    raise exception 'Әрекет дұрыс емес' using errcode = '22023';
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'guild.member_' || p_action, 'guild', p_guild::text,
          jsonb_build_object('account', p_target, 'reason', nullif(btrim(p_reason), '')));
end;
$$;

-- ---------- 14. Оқу: ашық каталог ----------
create or replace function public.a782_guild_catalog()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x.points desc, x.name), '[]'::jsonb)
  from (
    select g.id, g.slug, g.name, g.game, g.logo_url, g.banner_url, g.accent_color, g.status,
           (select count(*) from public.guild_members m where m.guild_id = g.id and m.left_at is null) as member_count,
           (select coalesce(sum(e.points), 0) from public.rating_events e where e.guild_id = g.id) as points
      from public.guilds g
     where g.status in ('active', 'suspended')
       and exists (select 1 from public.guild_alliance_memberships a where a.guild_id = g.id and a.left_at is null)
  ) x;
$$;

-- ---------- 15. Оқу: ашық профиль (Telegram ID көрсетілмейді) ----------
create or replace function public.a782_guild_profile(p_slug text, p_viewer uuid default null)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'id', g.id, 'slug', g.slug, 'name', g.name, 'game', g.game, 'description', g.description,
    'logo_url', g.logo_url, 'banner_url', g.banner_url, 'accent_color', g.accent_color,
    'telegram_url', g.telegram_url, 'status', g.status,
    'suspended_reason', g.suspended_reason, 'suspended_until', g.suspended_until,
    'in_alliance', exists (select 1 from public.guild_alliance_memberships a where a.guild_id = g.id and a.left_at is null),
    'joined_alliance_at', (select min(a.joined_at) from public.guild_alliance_memberships a where a.guild_id = g.id),
    'points', (select coalesce(sum(e.points), 0) from public.rating_events e where e.guild_id = g.id),
    'members', coalesce((
      select jsonb_agg(jsonb_build_object('name', acc.display_name, 'role', m.role, 'joined_at', m.joined_at)
                       order by case m.role when 'leader' then 0 when 'deputy' then 1 else 2 end, m.joined_at)
        from public.guild_members m join public.accounts acc on acc.id = m.account_id
       where m.guild_id = g.id and m.left_at is null), '[]'::jsonb),
    'tournaments', coalesce((
      select jsonb_agg(jsonb_build_object('title', t.title, 'slug', t.slug, 'starts_at', t.starts_at,
                                          'status', t.status, 'place', res.place) order by t.starts_at desc)
        from public.tournament_registrations r
        join public.tournaments t on t.id = r.tournament_id
        left join public.tournament_results res on res.tournament_id = r.tournament_id and res.guild_id = r.guild_id
       where r.guild_id = g.id and r.status = 'approved' and t.status <> 'draft'), '[]'::jsonb),  -- жоба турнир жария емес
    'viewer', case when p_viewer is null then null else jsonb_build_object(
      'role', (select m.role from public.guild_members m
                where m.guild_id = g.id and m.account_id = p_viewer and m.left_at is null),
      'pending_application', (select a.id from public.guild_applications a
                               where a.guild_id = g.id and a.account_id = p_viewer and a.status = 'pending'),
      'in_other_guild_same_game', exists (select 1 from public.guild_members m
                                           where m.account_id = p_viewer and m.left_at is null and m.guild_id <> g.id
                                             and lower(btrim(m.game)) = lower(btrim(g.game)))) end
  )
  from public.guilds g
  where g.slug = p_slug and g.status in ('active', 'suspended');
$$;

-- ---------- 16. Оқу: басқару деректері (тек басшы/иесі) ----------
create or replace function public.a782_guild_manage_view(p_actor uuid, p_actor_kind text, p_guild uuid)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
begin
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'view');
  return jsonb_build_object(
    'members', coalesce((
      select jsonb_agg(jsonb_build_object('account_id', m.account_id, 'name', acc.display_name, 'role', m.role, 'joined_at', m.joined_at)
                       order by case m.role when 'leader' then 0 when 'deputy' then 1 else 2 end, m.joined_at)
        from public.guild_members m join public.accounts acc on acc.id = m.account_id
       where m.guild_id = p_guild and m.left_at is null), '[]'::jsonb),
    'applications', coalesce((
      select jsonb_agg(jsonb_build_object('id', a.id, 'name', acc.display_name, 'message', a.message, 'created_at', a.created_at)
                       order by a.created_at)
        from public.guild_applications a join public.accounts acc on acc.id = a.account_id
       where a.guild_id = p_guild and a.status = 'pending'), '[]'::jsonb)
  );
end;
$$;

-- ---------- 17. Оқу: иесінің тізімі (барлық гильдия, басшының Telegram ID-імен) ----------
create or replace function public.a782_admin_guild_list()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb)
  from (
    select g.id, g.slug, g.name, g.game, g.status, g.suspended_reason, g.suspended_until, g.created_at,
           exists (select 1 from public.guild_alliance_memberships a where a.guild_id = g.id and a.left_at is null) as in_alliance,
           (select count(*) from public.guild_members m where m.guild_id = g.id and m.left_at is null) as member_count,
           (select coalesce(sum(e.points), 0) from public.rating_events e where e.guild_id = g.id) as points,
           (select jsonb_build_object('name', acc.display_name, 'telegram_id', acc.telegram_id::text)
              from public.guild_members m join public.accounts acc on acc.id = m.account_id
             where m.guild_id = g.id and m.role = 'leader' and m.left_at is null) as leader
      from public.guilds g
  ) x;
$$;

-- ---------- 18. 1-кезеңдегі басшылық ауыстыруды қатайту ----------
-- Бұрынғы логика сақталады; қосылғаны: архив/тоқтатылған гильдия, бұғатталған басшы және жаңа басшы тексерісі.
-- Қолтаңба өзгермейді, сондықтан құқықтар (тек service_role) сақталады. UNDO 1-кезеңдегі нұсқасын қайтарады.
create or replace function public.a782_transfer_guild_leadership(
  p_guild_id uuid, p_new_leader uuid, p_actor uuid, p_actor_kind text, p_reason text
)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_old uuid;
  v_status text;
begin
  if p_actor_kind not in ('owner', 'guild_leader') then raise exception 'Рұқсат жоқ' using errcode = '42501'; end if;
  if p_reason is null or length(btrim(p_reason)) < 3 then raise exception 'Себебін жазыңыз'; end if;
  -- Бір гильдияда екі ауыстыру қатар жүрмеуі үшін гильдия жолын бұғаттаймыз
  select status into v_status from public.guilds where id = p_guild_id for update;
  if not found then raise exception 'Гильдия табылмады'; end if;
  if v_status = 'archived' then raise exception 'Гильдия архивте: басшылықты ауыстыруға болмайды'; end if;
  if v_status = 'suspended' and p_actor_kind = 'guild_leader' then
    raise exception 'Гильдия тоқтатылған: басшылықты тек иесі ауыстырады';
  end if;
  -- Гильдиядан кейін екі аккаунт тұрақты (UUID) ретпен құлыпталады: бұғаттау осы ауыстырумен қатар жүрмейді
  perform 1 from public.accounts a where a.id in (p_actor, p_new_leader) order by a.id for share;
  if p_actor_kind = 'guild_leader' and not exists (
    select 1 from public.accounts a where a.id = p_actor and a.status = 'active') then
    raise exception 'Бұғатталған басшы басшылықты ауыстыра алмайды' using errcode = '42501';
  end if;
  if not exists (select 1 from public.accounts a where a.id = p_new_leader and a.status = 'active') then
    raise exception 'Бұғатталған адамға басшылық берілмейді' using errcode = '42501';
  end if;
  select account_id into v_old from public.guild_members
   where guild_id = p_guild_id and role = 'leader' and left_at is null;
  if p_actor_kind = 'guild_leader' and v_old is distinct from p_actor then
    raise exception 'Басшылықты тек қазіргі басшы бере алады' using errcode = '42501';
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

-- ---------- Қауіпсіздік ----------
alter table public.games enable row level security;
revoke all on table public.games from anon, authenticated, service_role;
grant select, insert, update, delete on table public.games to service_role;
alter table public.a782_settings enable row level security;
revoke all on table public.a782_settings from anon, authenticated, service_role;
grant select, insert, update on table public.a782_settings to service_role;
alter table public.guild_media_cleanup enable row level security;
revoke all on table public.guild_media_cleanup from anon, authenticated, service_role;
grant select, insert, update, delete on table public.guild_media_cleanup to service_role;

do $$
declare f text;
begin
  foreach f in array array[
    'public.a782_require_manager(uuid, uuid, text, text)',
    'public.a782_ensure_account(bigint, text, text)',
    'public.a782_create_guild(uuid, text, text, text, text, text, text, bigint, text, text)',
    'public.a782_admin_set_leader(uuid, uuid, bigint, text, text)',
    'public.a782_set_guild_status(uuid, uuid, text, text, timestamptz)',
    'public.a782_set_alliance(uuid, uuid, boolean, text)',
    'public.a782_update_guild_profile(uuid, text, uuid, text, text, text, text)',
    'public.a782_set_guild_media(uuid, text, uuid, text, text)',
    'public.a782_media_prefix()',
    'public.a782_media_cleanup_enqueue(text, text, int)',
    'public.a782_media_cleanup_claim(int)',
    'public.a782_media_cleanup_result(bigint, boolean, text)',
    'public.a782_apply_to_guild(uuid, uuid, text)',
    'public.a782_withdraw_application(uuid, uuid)',
    'public.a782_decide_application(uuid, text, uuid, boolean)',
    'public.a782_manage_member(uuid, text, uuid, uuid, text, text)',
    'public.a782_guild_catalog()',
    'public.a782_guild_profile(text, uuid)',
    'public.a782_guild_manage_view(uuid, text, uuid)',
    'public.a782_admin_guild_list()',
    'public.a782_transfer_guild_leadership(uuid, uuid, uuid, text, text)'
  ] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;

commit;
