-- =====================================================================
-- A782 DIGITAL — 2-кезең: СЫНАУ НҰСҚАСЫ (тесттер + ROLLBACK: ештеңе сақталмайды)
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

-- =====================================================================
-- A782 — 2-кезең: ТЕСТТЕР (тек DRY_RUN ішінде; соңында әдейі қате — ештеңе сақталмайды)
-- Тест Telegram ID-лері: 999999990000001…009. Басында базада жоқ екені тексеріледі.
-- =====================================================================
create temp table t_results (n serial, name text, ok boolean, detail text) on commit drop;
insert into public.a782_settings (key, value) values ('storage_origin', 'https://abcdefghijklmnopqrst.supabase.co') on conflict (key) do update set value = excluded.value;

-- Орындалуы керек әрекет
create function pg_temp.ok(p_name text, p_sql text) returns void language plpgsql as $f$
begin
  begin
    execute p_sql;
  exception when others then
    insert into t_results (name, ok, detail) values (p_name, false, sqlstate || ' ' || sqlerrm);
    return;
  end;
  insert into t_results (name, ok) values (p_name, true);
end $f$;

-- Тоқтатылуы керек әрекет (күтілген қате коды)
create function pg_temp.fails(p_name text, p_sql text, p_state text) returns void language plpgsql as $f$
begin
  begin
    execute p_sql;
  exception when others then
    insert into t_results (name, ok, detail) values (p_name, sqlstate = p_state,
      case when sqlstate = p_state then null else 'күтілген ' || p_state || ', келді ' || sqlstate || ' ' || sqlerrm end);
    return;
  end;
  insert into t_results (name, ok, detail) values (p_name, false, 'тоқтатылмады — шектеу жұмыс істемеді');
end $f$;

-- Шарт ақиқат болуы керек
create function pg_temp.is_true(p_name text, p_condition text) returns void language plpgsql as $f$
declare v boolean;
begin
  execute 'select (' || p_condition || ')' into v;
  insert into t_results (name, ok, detail) values (p_name, coalesce(v, false), case when coalesce(v, false) then null else 'шарт орындалмады' end);
end $f$;

-- Рұқсатсыз рөл бұл әрекетті орындай алмауы керек
create function pg_temp.denied(p_name text, p_role text, p_sql text) returns void language plpgsql as $f$
declare v_ok boolean; v_detail text;
begin
  begin
    begin
      perform set_config('role', p_role, true);
    exception when others then
      raise exception using errcode = 'A7821', message = 'рөлге ауыса алмады: ' || sqlerrm;
    end;
    execute p_sql;
    raise exception using errcode = 'A7820', message = 'рұқсатсыз орындалды';
  exception
    when insufficient_privilege then v_ok := true;
    when sqlstate 'A7820' then v_ok := false; v_detail := sqlerrm;
    when sqlstate 'A7821' then v_ok := false; v_detail := sqlerrm;
    when others then v_ok := false; v_detail := sqlstate || ' ' || sqlerrm;
  end;
  insert into t_results (name, ok, detail) values (p_name, v_ok, v_detail);
end $f$;

-- Транзакция соңындағы (commit) тексерістерді дәл қазір іске қосу
create function pg_temp.ok_now(p_name text, p_sql text) returns void language plpgsql as $f$
begin
  begin
    execute p_sql;
    set constraints all immediate;
    set constraints all deferred;
  exception when others then
    insert into t_results (name, ok, detail) values (p_name, false, sqlstate || ' ' || sqlerrm);
    return;
  end;
  insert into t_results (name, ok) values (p_name, true);
end $f$;

create function pg_temp.fails_now(p_name text, p_sql text, p_state text) returns void language plpgsql as $f$
begin
  begin
    execute p_sql;
    set constraints all immediate;
  exception when others then
    set constraints all deferred;
    insert into t_results (name, ok, detail) values (p_name, sqlstate = p_state,
      case when sqlstate = p_state then null else 'күтілген ' || p_state || ', келді ' || sqlstate || ' ' || sqlerrm end);
    return;
  end;
  set constraints all deferred;
  insert into t_results (name, ok, detail) values (p_name, false, 'тоқтатылмады — шектеу жұмыс істемеді');
end $f$;

-- Рұқсаты бар рөл әрекетті орындай алуы керек (нәтиже кері қайтарылады)
create function pg_temp.as_role(p_name text, p_role text, p_sql text) returns void language plpgsql as $f$
declare v_ok boolean; v_detail text;
begin
  begin
    begin
      perform set_config('role', p_role, true);
    exception when others then
      raise exception using errcode = 'A7821', message = 'рөлге ауыса алмады: ' || sqlerrm;
    end;
    execute p_sql;
    raise exception using errcode = 'A7822', message = 'ok';
  exception
    when sqlstate 'A7822' then v_ok := true;
    when others then v_ok := false; v_detail := sqlstate || ' ' || sqlerrm;
  end;
  insert into t_results (name, ok, detail) values (p_name, v_ok, v_detail);
end $f$;

-- Бір рөлдің атынан бірнеше қадам + commit сәтіндегі тексерістер; күтілген нәтиже: ok немесе қате коды
create function pg_temp.as_role_steps(p_name text, p_role text, p_steps text[], p_expect text default 'ok') returns void language plpgsql as $f$
declare v_state text; v_msg text; q text;
begin
  begin
    begin
      perform set_config('role', p_role, true);
    exception when others then
      raise exception using errcode = 'A7821', message = 'рөлге ауыса алмады: ' || sqlerrm;
    end;
    foreach q in array p_steps loop execute q; end loop;
    set constraints all immediate;
    raise exception using errcode = 'A7822', message = 'ok';
  exception when others then
    v_state := sqlstate; v_msg := sqlerrm;
  end;
  set constraints all deferred;
  insert into t_results (name, ok, detail) values (p_name,
    (p_expect = 'ok' and v_state = 'A7822') or (p_expect <> 'ok' and v_state = p_expect),
    case when (p_expect = 'ok' and v_state = 'A7822') or (p_expect <> 'ok' and v_state = p_expect) then null
         else 'күтілген ' || p_expect || ', келді ' || v_state || ' ' || v_msg end);
end $f$;

-- Қысқа көмекшілер
create function pg_temp.acc(n int) returns uuid language sql as $f$ select id from public.accounts where telegram_id = 999999990000000 + n $f$;
create function pg_temp.gid(p text) returns uuid language sql as $f$ select id from public.guilds where slug = p $f$;
create function pg_temp.app(n int, p text) returns uuid language sql as $f$
  select a.id from public.guild_applications a where a.account_id = pg_temp.acc(n) and a.guild_id = pg_temp.gid(p) order by (a.status = 'pending') desc, a.created_at desc, a.id limit 1 $f$;  -- бір транзакцияда now() бірдей: алдымен қаралмағаны

select pg_temp.is_true('0. Тест Telegram ID-лері базада жоқ', $$not exists (select 1 from public.accounts where telegram_id between 999999990000001 and 999999990000009)$$);
select pg_temp.ok('0. Тест ойындары', $$insert into public.games (slug, name) values ('test-ff', 'Test FF'), ('test-so', 'Test SO')$$);
select pg_temp.fails('0. Бір ойын екі рет (үлкен-кіші әріп) қосылмайды', $$insert into public.games (slug, name) values ('test-ff2', 'test ff')$$, '23505');

-- 1. Атомарлық құру
select pg_temp.fails('1а. Тізімде жоқ ойынмен гильдия құрылмайды', $$select public.a782_create_guild(null, 'test-x', 'Test X', 'Unknown', '', '', '', 999999990000001, 'Leader One', '')$$, '23503');
select pg_temp.is_true('1б. Сәтсіз құрудан кейін ештеңе қалмады (аккаунт та)', $$not exists (select 1 from public.guilds where slug = 'test-x') and pg_temp.acc(1) is null$$);
select pg_temp.ok('1в. Гильдия + басшы + одақ + тарих бір транзакцияда', $$select public.a782_create_guild(null, 'test-g1', 'Test G1', 'Test FF', 'Сипаттама', 'https://t.me/test_g1', '#E11D48', 999999990000001, 'Leader One', 'Тест')$$);
select pg_temp.is_true('1г. Құрылғаны: одақта, басшы бар, тарихқа жазылды', $$
  exists (select 1 from public.guild_alliance_memberships where guild_id = pg_temp.gid('test-g1') and left_at is null)
  and (select role from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(1) and left_at is null) = 'leader'
  and exists (select 1 from public.audit_log where action = 'guild.created' and entity_id = pg_temp.gid('test-g1')::text)$$);
select pg_temp.ok_now('1д. Commit тексерісі өтеді', $$select 1$$);
select pg_temp.ok('1е. G2 (Test FF) және G3 (Test SO)', $$select public.a782_create_guild(null, 'test-g2', 'Test G2', 'Test FF', '', '', '', 999999990000002, 'Leader Two', ''),
  public.a782_create_guild(null, 'test-g3', 'Test G3', 'Test SO', '', '', '', 999999990000003, 'Leader Three', '')$$);
select pg_temp.fails('1ж. Бір ойында екі гильдияға басшы болуға болмайды', $$select public.a782_create_guild(null, 'test-g4', 'Test G4', 'Test FF', '', '', '', 999999990000001, 'Leader One', '')$$, '23505');
select pg_temp.is_true('1з. Сәтсіз құрудан G4 қалмады', $$not exists (select 1 from public.guilds where slug = 'test-g4')$$);
select pg_temp.fails('1и. Қате slug', $$select public.a782_create_guild(null, 'Bad Slug!', 'Test Bad', 'Test FF', '', '', '', 999999990000008, 'X', '')$$, '23514');
select pg_temp.fails('1к. Теріс Telegram ID қабылданбайды', $$select public.a782_ensure_account(-5, 'X', null)$$, '22023');

-- 2. Профиль және сурет
select pg_temp.ok('2а. Басшы өз гильдиясын өзгертеді', $$select public.a782_update_guild_profile(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'Test G1 Pro', 'Жаңа', 'https://t.me/test_g1', '#0EA5E9')$$);
select pg_temp.fails('2б. Басқа гильдияның басшысы өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(2), 'guild_leader', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('2в. Белгісіз рөл өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(1), 'bot', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('2г. Түс тек #RRGGBB', $$select public.a782_update_guild_profile(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'Test G1 Pro', '', '', 'red')$$, '23514');
select pg_temp.ok('2д. Иесі кез келген гильдияны өзгертеді', $$select public.a782_update_guild_profile(null, 'owner', pg_temp.gid('test-g2'), 'Test G2 Pro', '', '', '#22C55E')$$);
select pg_temp.ok('2е. Басшы логотип орнатады', $$select public.a782_set_guild_media(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-aaaaaaaaaaaaaaaa.png')$$);
select pg_temp.is_true('2ж. Ауыстырғанда бұрынғы сілтеме қайтарылады (ескі файлды өшіру үшін)', $$(select public.a782_set_guild_media(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-bbbbbbbbbbbbbbbb.png')) like '%/logo-aaaaaaaaaaaaaaaa.png'$$);
select pg_temp.fails('2з. Басқа басшы суретті өзгерте алмайды', $$select public.a782_set_guild_media(pg_temp.acc(2), 'guild_leader', pg_temp.gid('test-g1'), 'banner', 'https://example.com/b.png')$$, '42501');
select pg_temp.fails('2и. http сілтеме қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'banner', 'http://example.com/b.png')$$, '23514');
select pg_temp.fails('2к. Белгісіз сурет түрі', $$select public.a782_set_guild_media(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'avatar', 'https://example.com/b.png')$$, '22023');

-- 3. Өтінімдер
select pg_temp.ok('3. Ойыншылар (4, 5, 7)', $$select public.a782_ensure_account(999999990000004, 'Player Four', null), public.a782_ensure_account(999999990000005, 'Player Five', null), public.a782_ensure_account(999999990000007, 'Player Seven', null)$$);
select pg_temp.ok('3а. Өтінім жіберу', $$select public.a782_apply_to_guild(pg_temp.acc(4), pg_temp.gid('test-g1'), 'Сәлем')$$);
select pg_temp.fails('3б. Қайталанған өтінім', $$select public.a782_apply_to_guild(pg_temp.acc(4), pg_temp.gid('test-g1'), 'Тағы')$$, '23505');
select pg_temp.fails('3в. Басқа гильдияның басшысы өтінімді қарай алмайды', $$select public.a782_decide_application(pg_temp.acc(2), 'guild_leader', pg_temp.app(4, 'test-g1'), true)$$, '42501');
select pg_temp.ok('3г. Басшы қабылдады', $$select public.a782_decide_application(pg_temp.acc(1), 'guild_leader', pg_temp.app(4, 'test-g1'), true)$$);
select pg_temp.is_true('3д. Мүше болды, өтінім approved', $$exists (select 1 from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(4) and role = 'member' and left_at is null)
  and (select status from public.guild_applications where id = pg_temp.app(4, 'test-g1')) = 'approved'$$);
select pg_temp.fails('3е. Қаралған өтінімді қайта қарауға болмайды', $$select public.a782_decide_application(pg_temp.acc(1), 'guild_leader', pg_temp.app(4, 'test-g1'), false)$$, 'P0002');
select pg_temp.fails('3ж. Бір ойында екінші гильдияға өтінім берілмейді', $$select public.a782_apply_to_guild(pg_temp.acc(4), pg_temp.gid('test-g2'), '')$$, '23505');
select pg_temp.ok('3з. Басқа ойындағы гильдияға өтінім', $$select public.a782_apply_to_guild(pg_temp.acc(4), pg_temp.gid('test-g3'), '')$$);
select pg_temp.fails('3и. Бөтен адам өтінімді қайтарып ала алмайды', $$select public.a782_withdraw_application(pg_temp.acc(5), pg_temp.app(4, 'test-g3'))$$, 'P0002');
select pg_temp.ok('3к. Өзі қайтарып алады', $$select public.a782_withdraw_application(pg_temp.acc(4), pg_temp.app(4, 'test-g3'))$$);
select pg_temp.ok('3л. 5 өтінім берді', $$select public.a782_apply_to_guild(pg_temp.acc(5), pg_temp.gid('test-g1'), '')$$);
select pg_temp.ok('3л2. Басшы қабылдамады', $$select public.a782_decide_application(pg_temp.acc(1), 'guild_leader', pg_temp.app(5, 'test-g1'), false)$$);
select pg_temp.is_true('3м. Қабылданбаған адам мүше болмады', $$not exists (select 1 from public.guild_members where account_id = pg_temp.acc(5))$$);
select pg_temp.ok('3н. Бұғатталған аккаунт', $$update public.accounts set status = 'blocked' where id = pg_temp.acc(7)$$);
select pg_temp.fails('3о. Бұғатталған аккаунт өтінім бере алмайды', $$select public.a782_apply_to_guild(pg_temp.acc(7), pg_temp.gid('test-g1'), '')$$, '42501');

-- 4. Мүшелерді басқару
select pg_temp.ok('4а. Орынбасар тағайындау', $$select public.a782_manage_member(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(4), 'promote', 'Тест')$$);
select pg_temp.fails('4б. Орынбасар профильді өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(4), 'guild_leader', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('4в. Орынбасар мүшелерді басқара алмайды', $$select public.a782_manage_member(pg_temp.acc(4), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(4), 'demote', '')$$, '42501');
select pg_temp.fails('4г. Басшыны шығаруға болмайды', $$select public.a782_manage_member(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(1), 'remove', '')$$, 'P0001');
select pg_temp.fails('4д. Басқа гильдияның басшысы мүшені шығара алмайды', $$select public.a782_manage_member(pg_temp.acc(2), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(4), 'remove', '')$$, '42501');
select pg_temp.fails('4е. Мүше емес адамды басқаруға болмайды', $$select public.a782_manage_member(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(5), 'promote', '')$$, 'P0002');
select pg_temp.ok('4ж. Орынбасарды қайта мүше ету', $$select public.a782_manage_member(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(4), 'demote', '')$$);
select pg_temp.ok('4з. Мүшені шығару', $$select public.a782_manage_member(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), pg_temp.acc(4), 'remove', 'Тест')$$);
select pg_temp.is_true('4и. Шыққан мүше тарихта қалды', $$exists (select 1 from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(4) and left_at is not null)$$);

-- 5. Басшылық
select pg_temp.ok('5а. 5 қайта өтінім берді', $$select public.a782_apply_to_guild(pg_temp.acc(5), pg_temp.gid('test-g1'), '')$$);
select pg_temp.ok('5а2. Басшы қабылдады', $$select public.a782_decide_application(pg_temp.acc(1), 'guild_leader', pg_temp.app(5, 'test-g1'), true)$$);
select pg_temp.ok('5б. Басшы басшылықты мүшеге береді', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test-g1'), pg_temp.acc(5), pg_temp.acc(1), 'guild_leader', 'Тест: ауыстыру')$$);
select pg_temp.is_true('5в. Жаңа басшы 5, бұрынғы басшы орынбасар', $$(select role from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(5) and left_at is null) = 'leader'
  and (select role from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(1) and left_at is null) = 'deputy'$$);
select pg_temp.fails('5г. Бұрынғы басшы енді профильді өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(1), 'guild_leader', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.ok('5д. Иесі Telegram ID арқылы мүше емес адамды басшы етеді', $$select public.a782_admin_set_leader(null, pg_temp.gid('test-g1'), 999999990000006, 'Leader Six', 'Тест: иесі')$$);
select pg_temp.is_true('5е. 6 — басшы, 5 — орынбасар, басшы біреу', $$(select role from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(6) and left_at is null) = 'leader'
  and (select role from public.guild_members where guild_id = pg_temp.gid('test-g1') and account_id = pg_temp.acc(5) and left_at is null) = 'deputy'
  and (select count(*) from public.guild_members where guild_id = pg_temp.gid('test-g1') and role = 'leader' and left_at is null) = 1$$);
select pg_temp.ok_now('5ж. Commit тексерісі өтеді', $$select 1$$);
select pg_temp.fails('5з. Басқа ойын гильдиясының басшысын бұл ойында басшы етуге болмайды (бір ойын — бір гильдия)', $$select public.a782_admin_set_leader(null, pg_temp.gid('test-g2'), 999999990000006, 'Leader Six', 'Тест')$$, '23505');

-- 6. Мәртебе және одақ
select pg_temp.fails('6а. Себепсіз тоқтату', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g2'), 'suspended', '', null)$$, '23514');
select pg_temp.fails('6б. Белгісіз мәртебе', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g2'), 'deleted', 'x', null)$$, '22023');
select pg_temp.ok('6в. Тоқтату (себеп, мерзім)', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g2'), 'suspended', 'Тест себеп', now() + interval '7 days')$$);
select pg_temp.ok('6г. Жасыру', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g3'), 'hidden', '', null)$$);
select pg_temp.fails('6д. Тоқтатылған гильдияға өтінім берілмейді', $$select public.a782_apply_to_guild(pg_temp.acc(4), pg_temp.gid('test-g2'), '')$$, 'P0001');
select pg_temp.is_true('6е. Каталогта G1 мен тоқтатылған G2 бар, жасырын G3 жоқ', $$(select array_agg(x->>'slug' order by x->>'slug') from jsonb_array_elements(public.a782_guild_catalog()) x where x->>'slug' like 'test-%') = array['test-g1', 'test-g2']$$);
select pg_temp.is_true('6ж. Жасырын гильдияның профилі ашылмайды', $$public.a782_guild_profile('test-g3') is null$$);
select pg_temp.is_true('6з. Профильде мүшелер, басшы, viewer бар', $$(select jsonb_array_length(p->'members') = 3 and p->'members'->0->>'role' = 'leader' and p->'viewer'->>'role' = 'deputy'
  from (select public.a782_guild_profile('test-g1', pg_temp.acc(5)) p) s)$$);
select pg_temp.is_true('6и. Ашық профиль мен каталогта Telegram ID жоқ', $$position('99999999000000' in public.a782_guild_profile('test-g1')::text) = 0
  and position('99999999000000' in public.a782_guild_catalog()::text) = 0$$);
select pg_temp.is_true('6к. Иесінің тізімінде басшының Telegram ID-і бар', $$position('999999990000006' in public.a782_admin_guild_list()::text) > 0$$);
select pg_temp.fails('6л. Себепсіз одақтан шығару', $$select public.a782_set_alliance(null, pg_temp.gid('test-g1'), false, '')$$, '23514');
select pg_temp.ok('6м. Одақтан шығару', $$select public.a782_set_alliance(null, pg_temp.gid('test-g1'), false, 'Тест шығу')$$);
select pg_temp.is_true('6н. Шыққан гильдия каталогта жоқ', $$not exists (select 1 from jsonb_array_elements(public.a782_guild_catalog()) x where x->>'slug' = 'test-g1')$$);
select pg_temp.fails('6о. Одақтан тыс гильдияға өтінім берілмейді', $$select public.a782_apply_to_guild(pg_temp.acc(4), pg_temp.gid('test-g1'), '')$$, 'P0001');
select pg_temp.ok('6п. Қайта қабылдау', $$select public.a782_set_alliance(null, pg_temp.gid('test-g1'), true, 'Қайта')$$);
select pg_temp.fails('6р. Екі рет қабылдауға болмайды', $$select public.a782_set_alliance(null, pg_temp.gid('test-g1'), true, '')$$, '23505');
select pg_temp.is_true('6с. Одақ тарихында 2 жазба', $$(select count(*) from public.guild_alliance_memberships where guild_id = pg_temp.gid('test-g1')) = 2$$);
select pg_temp.fails_now('6т. Иесі де басшыны жай шығара алмайды (алдымен ауыстыру керек)', $$select public.a782_manage_member(null, 'owner', pg_temp.gid('test-g2'), pg_temp.acc(2), 'remove', '')$$, 'P0001');

-- 7. Басқару деректері және тарих
select pg_temp.fails('7а. Басқа басшы басқару деректерін көре алмайды', $$select public.a782_guild_manage_view(pg_temp.acc(2), 'guild_leader', pg_temp.gid('test-g1'))$$, '42501');
select pg_temp.is_true('7б. Басшы мүшелер мен өтінімдерді көреді', $$(select jsonb_array_length(v->'members') = 3 and v ? 'applications' from (select public.a782_guild_manage_view(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1')) v) s)$$);
select pg_temp.is_true('7в. Әрекеттер тарихы толық жазылды', $$(select count(distinct action) from public.audit_log where entity_id in (pg_temp.gid('test-g1')::text, pg_temp.gid('test-g2')::text, pg_temp.gid('test-g3')::text)) >= 10$$);

-- 8. Рұқсатсыз кіру және сервер құқығы
select pg_temp.denied('8а. anon ойындарды оқи алмайды', 'anon', $$select count(*) from public.games$$);
select pg_temp.denied('8б. anon гильдия құра алмайды', 'anon', $$select public.a782_create_guild(null, 'h', 'Hack', 'Test FF', '', '', '', 1, 'h', '')$$);
select pg_temp.denied('8в. authenticated каталогты шақыра алмайды', 'authenticated', $$select public.a782_guild_catalog()$$);
select pg_temp.denied('8г. authenticated өтінім бере алмайды', 'authenticated', $$select public.a782_apply_to_guild(null, null, '')$$);
select pg_temp.denied('8д. anon басқару деректерін ала алмайды', 'anon', $$select public.a782_guild_manage_view(null, 'owner', null)$$);
select pg_temp.denied('8е. anon иесінің тізімін ала алмайды', 'anon', $$select public.a782_admin_guild_list()$$);
select pg_temp.as_role('8ж. service_role каталогты оқиды', 'service_role', $$select public.a782_guild_catalog()$$);
select pg_temp.as_role('8з. service_role гильдия құрады', 'service_role', $$select public.a782_create_guild(null, 'test-g9', 'Test G9', 'Test SO', '', '', '', 999999990000009, 'Leader Nine', '')$$);
select pg_temp.as_role('8и. service_role ойын қосады', 'service_role', $$insert into public.games (slug, name) values ('test-x2', 'Test X2')$$);
select pg_temp.is_true('8к. games кестесінде RLS қосулы', $$(select relrowsecurity from pg_class where oid = 'public.games'::regclass)$$);
select pg_temp.is_true('8л. guild-media: ашық, 3 МБ, тек PNG/JPEG/WebP', $$exists (select 1 from storage.buckets where id = 'guild-media' and public and file_size_limit = 3145728
  and allowed_mime_types @> array['image/png', 'image/jpeg', 'image/webp'] and cardinality(allowed_mime_types) = 3)$$);
select pg_temp.denied('8м. anon Storage-қа файл жаза алмайды', 'anon', $$insert into storage.objects (bucket_id, name) values ('guild-media', 'guilds/hack/logo.png')$$);
select pg_temp.denied('8н. authenticated Storage-қа файл жаза алмайды', 'authenticated', $$insert into storage.objects (bucket_id, name) values ('guild-media', 'guilds/hack/banner.png')$$);

-- 9. Қауіпсіздік түзетулері: бұғатталған басшы, қабылдау сәтіндегі тексеріс, архив/тоқтатылған, Storage жолы, рөл
select pg_temp.is_true('9.0. Тест Telegram ID-лері (10–15) базада жоқ', $$not exists (select 1 from public.accounts where telegram_id between 999999990000010 and 999999990000015)$$);
select pg_temp.ok('9.1. G5 (Test SO), басшы 10, ойыншылар 12–15', $$select public.a782_create_guild(null, 'test-g5', 'Test G5', 'Test SO', '', '', '', 999999990000010, 'Leader Ten', ''),
  public.a782_ensure_account(999999990000012, 'P12', null), public.a782_ensure_account(999999990000013, 'P13', null),
  public.a782_ensure_account(999999990000014, 'P14', null), public.a782_ensure_account(999999990000015, 'P15', null)$$);
select pg_temp.ok('9.2. 12–15 өтінім берді', $$select public.a782_apply_to_guild(pg_temp.acc(12), pg_temp.gid('test-g5'), ''), public.a782_apply_to_guild(pg_temp.acc(13), pg_temp.gid('test-g5'), ''),
  public.a782_apply_to_guild(pg_temp.acc(14), pg_temp.gid('test-g5'), ''), public.a782_apply_to_guild(pg_temp.acc(15), pg_temp.gid('test-g5'), '')$$);
select pg_temp.ok('9.3. Басшы 12-ні қабылдады', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(12, 'test-g5'), true)$$);
-- 9а. Бұғатталған басшы (1, 3-мәселе)
select pg_temp.ok('9а. Басшы 10 бұғатталды', $$update public.accounts set status = 'blocked' where id = pg_temp.acc(10)$$);
select pg_temp.fails('9а1. Бұғатталған басшы профильді өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('9а2. Бұғатталған басшы суретті өзгерте алмайды', $$select public.a782_set_guild_media(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g5') || '/logo-cccccccccccccccc.png')$$, '42501');
select pg_temp.fails('9а3. Бұғатталған басшы мүшені шығара алмайды', $$select public.a782_manage_member(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), pg_temp.acc(12), 'remove', '')$$, '42501');
select pg_temp.fails('9а4. Бұғатталған басшы өтінімді қарай алмайды', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(13, 'test-g5'), true)$$, '42501');
select pg_temp.fails('9а5. Бұғатталған басшы басқару деректерін көре алмайды', $$select public.a782_guild_manage_view(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'))$$, '42501');
select pg_temp.fails('9а6. Бұғатталған басшы басшылықты ауыстыра алмайды', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test-g5'), pg_temp.acc(12), pg_temp.acc(10), 'guild_leader', 'Тест')$$, '42501');
select pg_temp.ok('9а7. Басшы 10 бұғаттан шықты', $$update public.accounts set status = 'active' where id = pg_temp.acc(10)$$);
select pg_temp.ok('9а8. Мүше 12 бұғатталды', $$update public.accounts set status = 'blocked' where id = pg_temp.acc(12)$$);
select pg_temp.fails('9а9. Басшы бұғатталған мүшеге басшылық бере алмайды', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test-g5'), pg_temp.acc(12), pg_temp.acc(10), 'guild_leader', 'Тест')$$, '42501');
select pg_temp.fails('9а10. Иесі де бұғатталған адамға басшылық бере алмайды', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test-g5'), pg_temp.acc(12), null, 'owner', 'Тест')$$, '42501');
select pg_temp.fails('9а11. Иесі Telegram ID арқылы да бұғатталған адамды басшы ете алмайды', $$select public.a782_admin_set_leader(null, pg_temp.gid('test-g5'), 999999990000012, 'P12', 'Тест')$$, '42501');
select pg_temp.ok('9а12. Мүше 12 бұғаттан шықты', $$update public.accounts set status = 'active' where id = pg_temp.acc(12)$$);
-- 9б. Қабылдау сәтінде қайта тексеру (2-мәселе)
select pg_temp.ok('9б. Өтінім берген 13 кейін бұғатталды', $$update public.accounts set status = 'blocked' where id = pg_temp.acc(13)$$);
select pg_temp.fails('9б1. Бұғатталған адамның өтінімі қабылданбайды', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(13, 'test-g5'), true)$$, '42501');
select pg_temp.is_true('9б2. 13 мүше болмады, өтінім әлі pending', $$not exists (select 1 from public.guild_members where account_id = pg_temp.acc(13))
  and (select status from public.guild_applications where id = pg_temp.app(13, 'test-g5')) = 'pending'$$);
select pg_temp.ok('9б3. Бұғатталған адамның өтінімінен бас тартуға болады', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(13, 'test-g5'), false)$$);
-- 9в. Тоқтатылған гильдия (4-мәселе): басшыға тек көру, шығару/төмендету, бас тарту
select pg_temp.ok('9в. G5 тоқтатылды', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g5'), 'suspended', 'Тест', null)$$);
select pg_temp.fails('9в1. Басшы өтінімді қабылдай алмайды', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(14, 'test-g5'), true)$$, 'P0001');
select pg_temp.fails('9в2. Иесі де тоқтатылған гильдияға мүше қабылдамайды', $$select public.a782_decide_application(null, 'owner', pg_temp.app(14, 'test-g5'), true)$$, 'P0001');
select pg_temp.fails('9в3. Басшы орынбасар тағайындай алмайды', $$select public.a782_manage_member(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), pg_temp.acc(12), 'promote', '')$$, 'P0001');
select pg_temp.fails('9в4. Басшы профильді өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), 'Test G5 X', '', '', '')$$, 'P0001');
select pg_temp.fails('9в5. Басшы суретті өзгерте алмайды', $$select public.a782_set_guild_media(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g5') || '/logo-cccccccccccccccc.png')$$, 'P0001');
select pg_temp.fails('9в6. Басшы басшылықты ауыстыра алмайды', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test-g5'), pg_temp.acc(12), pg_temp.acc(10), 'guild_leader', 'Тест')$$, 'P0001');
select pg_temp.ok('9в7. Басшы өтінімнен бас тартады', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(15, 'test-g5'), false)$$);
select pg_temp.ok('9в8. Басшы басқару деректерін көреді', $$select public.a782_guild_manage_view(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'))$$);
select pg_temp.ok('9в9. Иесі профильді өзгертеді', $$select public.a782_update_guild_profile(null, 'owner', pg_temp.gid('test-g5'), 'Test G5', '', '', '')$$);
-- 9г. Одақтан шыққан гильдия (2-мәселе)
select pg_temp.ok('9г. G5 белсенді, бірақ одақтан шықты', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g5'), 'active', '', null), public.a782_set_alliance(null, pg_temp.gid('test-g5'), false, 'Тест')$$);
select pg_temp.fails('9г1. Одақтан тыс гильдия мүше қабылдамайды (басшы)', $$select public.a782_decide_application(pg_temp.acc(10), 'guild_leader', pg_temp.app(14, 'test-g5'), true)$$, 'P0001');
select pg_temp.fails('9г2. Одақтан тыс гильдия мүше қабылдамайды (иесі)', $$select public.a782_decide_application(null, 'owner', pg_temp.app(14, 'test-g5'), true)$$, 'P0001');
select pg_temp.ok('9г3. Одаққа қайта қабылданды', $$select public.a782_set_alliance(null, pg_temp.gid('test-g5'), true, 'Қайта')$$);
-- 9д. Архив (4-мәселе): ешкім өзгерте алмайды, тек көру
select pg_temp.ok('9д. G5 архивке жіберілді', $$select public.a782_set_guild_status(null, pg_temp.gid('test-g5'), 'archived', '', null)$$);
select pg_temp.fails('9д1. Басшы мүшені шығара алмайды', $$select public.a782_manage_member(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'), pg_temp.acc(12), 'remove', '')$$, 'P0001');
select pg_temp.fails('9д2. Иесі де мүшені шығара алмайды', $$select public.a782_manage_member(null, 'owner', pg_temp.gid('test-g5'), pg_temp.acc(12), 'remove', '')$$, 'P0001');
select pg_temp.fails('9д3. Иесі орынбасар тағайындай алмайды', $$select public.a782_manage_member(null, 'owner', pg_temp.gid('test-g5'), pg_temp.acc(12), 'promote', '')$$, 'P0001');
select pg_temp.fails('9д4. Өтінімді қарауға болмайды', $$select public.a782_decide_application(null, 'owner', pg_temp.app(14, 'test-g5'), false)$$, 'P0001');
select pg_temp.fails('9д5. Профильді өзгертуге болмайды', $$select public.a782_update_guild_profile(null, 'owner', pg_temp.gid('test-g5'), 'X', '', '', '')$$, 'P0001');
select pg_temp.fails('9д6. Суретті өзгертуге болмайды', $$select public.a782_set_guild_media(null, 'owner', pg_temp.gid('test-g5'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g5') || '/logo-cccccccccccccccc.png')$$, 'P0001');
select pg_temp.fails('9д7. Басшылықты ауыстыруға болмайды', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test-g5'), pg_temp.acc(12), null, 'owner', 'Тест')$$, 'P0001');
select pg_temp.fails('9д8. Telegram ID арқылы да басшы тағайындалмайды', $$select public.a782_admin_set_leader(null, pg_temp.gid('test-g5'), 999999990000014, 'P14', 'Тест')$$, 'P0001');
select pg_temp.ok('9д9. Басқару деректерін көруге болады', $$select public.a782_guild_manage_view(pg_temp.acc(10), 'guild_leader', pg_temp.gid('test-g5'))$$);
select pg_temp.is_true('9д10. Архивтегі құрам өзгермеді, 14 мүше болмады', $$(select count(*) from public.guild_members where guild_id = pg_temp.gid('test-g5') and left_at is null) = 2
  and not exists (select 1 from public.guild_members where account_id = pg_temp.acc(14))$$);
-- 9е. Storage жолы (5-мәселе): тек осы гильдияның UUID папкасы, еркін URL жоқ
select pg_temp.fails('9е1. Басқа гильдияның папкасы қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g2') || '/logo-dddddddddddddddd.png')$$, '23514');
select pg_temp.fails('9е2. Бөтен сайттың сілтемесі қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://evil.example.com/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-dddddddddddddddd.png')$$, '23514');
select pg_temp.fails('9е3. ../ арқылы басқа папкаға өту қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/../' || pg_temp.gid('test-g2') || '/logo-dddddddddddddddd.png')$$, '23514');
select pg_temp.fails('9е4. Логотип орнына баннер файлы қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/banner-dddddddddddddddd.png')$$, '23514');
select pg_temp.fails('9е5. SVG/басқа кеңейтім қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-dddddddddddddddd.svg')$$, '23514');
select pg_temp.fails('9е6. Басқа гильдияның басшысы дұрыс жолмен де өзгерте алмайды', $$select public.a782_set_guild_media(pg_temp.acc(2), 'guild_leader', pg_temp.gid('test-g1'), 'banner', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/banner-dddddddddddddddd.png')$$, '42501');
select pg_temp.ok('9е7. Дұрыс жол қабылданады (баннер)', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'banner', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/banner-dddddddddddddddd.webp')$$);
select pg_temp.is_true('9е8. Суретті алып тастау бұрынғы сілтемені қайтарады', $$(select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'banner', null)) like '%/banner-dddddddddddddddd.webp'$$);
select pg_temp.is_true('9е8б. Баннер өшірілді (келесі сұраныста тексеріледі)', $$(select banner_url from public.guilds where id = pg_temp.gid('test-g1')) is null$$);
-- 9ж. Рөл тек белгілі мәндерден (6-мәселенің SQL бөлігі; иесін сессиядан анықтау — бэкенд тесттерінде)
select pg_temp.fails('9ж1. Белгісіз рөл «admin»', $$select public.a782_update_guild_profile(pg_temp.acc(6), 'admin', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('9ж2. Үлкен әріппен «OWNER» өтпейді', $$select public.a782_update_guild_profile(pg_temp.acc(6), 'OWNER', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('9ж3. Актор жоқ басшы рөлі өтпейді', $$select public.a782_update_guild_profile(null, 'guild_leader', pg_temp.gid('test-g1'), 'Hack', '', '', '')$$, '42501');
select pg_temp.fails('9ж4. Белгісіз әрекет түрі', $$select public.a782_require_manager(pg_temp.gid('test-g1'), null, 'owner', 'delete')$$, '22023');

-- 10. Codex аудитінен кейінгі түзетулер
select pg_temp.fails('10а. Шешімсіз (NULL) өтінім қаралмайды', $$select public.a782_decide_application(null, 'owner', pg_temp.app(14, 'test-g5'), null)$$, '22023');
select pg_temp.fails('10б. NULL одақ әрекеті тыйылған', $$select public.a782_set_alliance(null, pg_temp.gid('test-g1'), null, 'x')$$, '22023');
select pg_temp.fails('10в. Архивтегі гильдия одақтан шығарылмайды', $$select public.a782_set_alliance(null, pg_temp.gid('test-g5'), false, 'Тест')$$, 'P0001');
select pg_temp.is_true('10г. Архивтегі гильдияның одақ тарихы өзгермеді', $$(select count(*) from public.guild_alliance_memberships where guild_id = pg_temp.gid('test-g5') and left_at is null) = 1$$);

-- ---------- 11. Storage хостын бекіту және медиа тазалау кезегі ----------
select pg_temp.fails('11а. Баптауға http мекенжай жазылмайды', $$update public.a782_settings set value = 'http://abcdefghijklmnopqrst.supabase.co' where key = 'storage_origin'$$, '23514');
select pg_temp.fails('11б. Баптауға бөтен домен жазылмайды', $$update public.a782_settings set value = 'https://abcdefghijklmnopqrst.supabase.co.evil.com' where key = 'storage_origin'$$, '23514');
select pg_temp.fails('11в. Басқа Supabase жобасының хосты қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://zzzzzzzzzzzzzzzzzzzz.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-eeeeeeeeeeeeeeee.png')$$, '23514');
select pg_temp.fails('11г. Басқа bucket қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/avatars/guilds/' || pg_temp.gid('test-g1') || '/logo-eeeeeeeeeeeeeeee.png')$$, '23514');
select pg_temp.fails('11д. Жеке (signed) жол қабылданбайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/sign/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-eeeeeeeeeeeeeeee.png')$$, '23514');
select pg_temp.is_true('11е. Ауыстырылған логотип тазалау кезегінде (replaced)', $$exists (select 1 from public.guild_media_cleanup where object_path = 'guilds/' || pg_temp.gid('test-g1') || '/logo-aaaaaaaaaaaaaaaa.png' and reason = 'replaced' and state = 'pending')$$);
select pg_temp.is_true('11ж. Алынған баннер тазалау кезегінде (removed)', $$exists (select 1 from public.guild_media_cleanup where object_path = 'guilds/' || pg_temp.gid('test-g1') || '/banner-dddddddddddddddd.webp' and reason = 'removed')$$);
select pg_temp.fails('11з. Кезекке ../ жолы қойылмайды', $$select public.a782_media_cleanup_enqueue('guilds/' || pg_temp.gid('test-g1') || '/../x/logo-ffffffffffffffff.png', 'rejected', 0)$$, '23514');
select pg_temp.fails('11и. Кезекке рұқсатсыз себеп қойылмайды', $$select public.a782_media_cleanup_enqueue('guilds/' || pg_temp.gid('test-g1') || '/logo-ffffffffffffffff.png', 'replaced', 0)$$, '22023');
select pg_temp.ok('11к. Қабылданбаған жаңа файл кезекке қойылады', $$select public.a782_media_cleanup_enqueue('guilds/' || pg_temp.gid('test-g1') || '/logo-ffffffffffffffff.png', 'rejected', 0)$$);
select pg_temp.ok('11л. Қолданыстағы логотип кезекке түсті (белгісіз нәтиже сценарийі)', $$select public.a782_media_cleanup_enqueue(substr((select logo_url from public.guilds where id = pg_temp.gid('test-g1')), length(public.a782_media_prefix()) + 1), 'uncertain', 0)$$);
create temp table t_claim on commit drop as select public.a782_media_cleanup_claim(100) as v;
select pg_temp.is_true('11м. Қолданыстағы файл өшіруге берілмейді және кезектен алынады', $$not exists (select 1 from public.guild_media_cleanup c join public.guilds g on g.id = pg_temp.gid('test-g1') where g.logo_url like '%/' || c.object_path) and position((select substr(logo_url, length(public.a782_media_prefix()) + 1) from public.guilds where id = pg_temp.gid('test-g1')) in (select v::text from t_claim)) = 0$$);
select pg_temp.is_true('11н. Мерзімі жеткен файлдар беріледі, жалға алынады', $$jsonb_array_length((select v from t_claim)) >= 3 and not exists (select 1 from public.guild_media_cleanup where state = 'pending' and attempts = 0 and next_attempt_at <= now())$$);
select pg_temp.is_true('11о. Жалға алынғандар қайта берілмейді', $$jsonb_array_length(public.a782_media_cleanup_claim(100)) = 0$$);
select pg_temp.ok('11п. Сәтсіз өшіру тіркеледі', $$select public.a782_media_cleanup_result(((select v from t_claim)->0->>'id')::bigint, false, 'storage 500')$$);
select pg_temp.is_true('11р. Сәтсіздіктен кейін кідіріс және қате мәтіні', $$exists (select 1 from public.guild_media_cleanup where id = ((select v from t_claim)->0->>'id')::bigint and state = 'pending' and last_error = 'storage 500' and next_attempt_at > now())$$);
select pg_temp.ok('11с. Сәтті өшіру', $$select public.a782_media_cleanup_result(((select v from t_claim)->1->>'id')::bigint, true, null)$$);
select pg_temp.is_true('11т. Сәтті өшірілген жазба кезектен шықты', $$not exists (select 1 from public.guild_media_cleanup where id = ((select v from t_claim)->1->>'id')::bigint)$$);
update public.guild_media_cleanup set attempts = 12 where id = ((select v from t_claim)->2->>'id')::bigint;
select pg_temp.ok('11у. 12-сәтсіздік тіркеледі', $$select public.a782_media_cleanup_result(((select v from t_claim)->2->>'id')::bigint, false, 'x')$$);
select pg_temp.is_true('11ф. 12 сәтсіздіктен кейін failed (шексіз қайталанбайды)', $$(select state from public.guild_media_cleanup where id = ((select v from t_claim)->2->>'id')::bigint) = 'failed'$$);
select pg_temp.fails('11ф1. Өшіру кезегіндегі файлды қайта тіркеуге болмайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/' || (select object_path from public.guild_media_cleanup where id = ((select v from t_claim)->0->>'id')::bigint))$$, '23514');
update public.guild_media_cleanup set attempts = 12, next_attempt_at = now() - interval '1 minute' where id = ((select v from t_claim)->0->>'id')::bigint;
select pg_temp.ok('11ф2а. Claim', $$select public.a782_media_cleanup_claim(100)$$);
select pg_temp.is_true('11ф2. Жұмысшы құласа да 12 талпыныстан кейін failed (claim кезінде)', $$(select state from public.guild_media_cleanup where id = ((select v from t_claim)->0->>'id')::bigint) = 'failed'$$);
select pg_temp.ok('11ф3. Мерзімі өткен жұмысшының нәтижесі еленбейді', $$select public.a782_media_cleanup_result(((select v from t_claim)->0->>'id')::bigint, false, 'кеш')$$);
select pg_temp.is_true('11ф4. Ескі нәтиже жазбаны өзгертпеді', $$(select last_error from public.guild_media_cleanup where id = ((select v from t_claim)->0->>'id')::bigint) <> 'кеш'$$);
select pg_temp.fails('11х. Шек 100-ден аспайды', $$select public.a782_media_cleanup_claim(1000)$$, '22023');
select pg_temp.denied('11ц. anon кезекті оқи алмайды', 'anon', $$select * from public.guild_media_cleanup$$);
select pg_temp.denied('11ч. authenticated баптауды оқи алмайды', 'authenticated', $$select * from public.a782_settings$$);
select pg_temp.denied('11ш. anon кезек функциясын шақыра алмайды', 'anon', $$select public.a782_media_cleanup_claim(1)$$);
select pg_temp.ok('11щ. Баптауды алып тастау (тест)', $$delete from public.a782_settings where key = 'storage_origin'$$);
select pg_temp.fails('11ы. Storage мекенжайы бапталмаса сурет орнатылмайды', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', 'https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test-g1') || '/logo-eeeeeeeeeeeeeeee.png')$$, '55000');
select pg_temp.ok('11і. Суретті алып тастау баптаусыз да жұмыс істейді', $$select public.a782_set_guild_media(pg_temp.acc(6), 'guild_leader', pg_temp.gid('test-g1'), 'logo', null)$$);

select pg_temp.is_true('12а. 6 негізгі ойын бар, әдепкі бөлім — Free Fire', $$(select string_agg(slug, ',' order by sort_order, name) from public.games where slug in ('free-fire','brawl-stars','roblox','minecraft','clash-of-clans','standoff-2')) = 'free-fire,brawl-stars,roblox,minecraft,clash-of-clans,standoff-2' and (select slug from public.games where status = 'active' order by sort_order, name limit 1) = 'free-fire'$$);

-- Нәтиже: әдейі қате ретінде көрсетіледі, сондықтан ештеңе сақталмайды
do $$
declare v_total int; v_passed int; v_failed text;
begin
  select count(*), count(*) filter (where ok) into v_total, v_passed from t_results;
  select string_agg(name || ' → ' || coalesce(detail, ''), ' | ' order by n) into v_failed from t_results where not ok;
  if v_passed = v_total then
    raise exception 'DRY_RUN НӘТИЖЕСІ: ✅ %/% тест өтті. Ештеңе сақталмады — бұл хабар әдейі шығарылады.', v_passed, v_total;
  else
    raise exception 'DRY_RUN НӘТИЖЕСІ: ❌ %/% өтті. Өтпегендері: %', v_passed, v_total, v_failed;
  end if;
end $$;

-- Қосымша сақтандыру
rollback;
