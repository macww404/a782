-- A782 DIGITAL — 5-кезең: сайт деректері JSONBin-нен Supabase PostgreSQL-ге (бір дерекқор: сайт + бот).
-- * Бір пайдаланушының әрекеті тек өз жолдарын жазады (a782_site_commit): бүкіл база қайта жазылмайды.
-- * Әр жазу — бір транзакция; commit_id арқылы идемпотентті (жауап жоғалса, қайталау қауіпсіз).
-- * Әр жолда revision: ескі күйден жазу 40001-мен тоқтайды (басқа жазуды үстінен баспайды).
-- * Ескі сессиялар көшірілмейді (Owner шешімі): пайдаланушылар қайта кіреді; аккаунт, құпия сөз хэші, Telegram байланысы сақталады.
-- * Суреттер дерекқорда сақталмайды (data:image тыйым салынған) — тек Supabase Storage сілтемесі.
-- * Импорт (a782_site_import) бір рет: сол SHA-256 қайта берілсе — өзгеріссіз; басқа дерек болса — тоқтайды.
--   Импорт соңында экспорт бастапқы құжатпен дәл салыстырылады (сессиялардан басқа); айырма болса — бәрі кері қайтады.
-- * Тек 1-кезеңдегі accounts кестесіне тәуелді; гильдия/турнир кестелеріне тимейді.
begin;

do $$
begin
  if to_regclass('public.accounts') is null then
    raise exception '1-кезең қолданылмаған (accounts жоқ)';
  end if;
  if to_regclass('public.site_users') is not null then
    raise exception '5-кезең бұрын қолданылған';
  end if;
end $$;

-- ---------- 1. Кестелер ----------
-- Сайт пайдаланушысы: сайттағы объект толығымен doc-та (өрістер жоғалмайды), негізгі белгілер бағанда.
create table public.site_users (
  account_id  uuid primary key references public.accounts (id) on delete restrict,
  legacy_id   text not null unique check (legacy_id ~ '^[a-f0-9]{8,64}$'),
  email       text not null check (length(email) between 3 and 160),
  seq         bigint generated always as identity,
  doc         jsonb not null,
  revision    bigint not null default 1 check (revision > 0),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  check (coalesce(jsonb_typeof(doc) = 'object', false)),
  check (coalesce(doc ->> 'id' = legacy_id, false)),
  check (coalesce(lower(doc ->> 'email') = lower(email), false)),
  check (coalesce(jsonb_typeof(doc -> 'salt') = 'string' and length(doc ->> 'salt') > 0
                  and doc ->> 'pass' ~ '^[0-9a-f]{128}$', false)),
  check (case when jsonb_typeof(doc -> 'tickets')  = 'number' then (doc ->> 'tickets')::numeric  >= 0 else not (doc ? 'tickets')  or doc -> 'tickets'  = 'null' end),
  check (case when jsonb_typeof(doc -> 'tokens')   = 'number' then (doc ->> 'tokens')::numeric   >= 0 else not (doc ? 'tokens')   or doc -> 'tokens'   = 'null' end),
  check (case when jsonb_typeof(doc -> 'diamonds') = 'number' then (doc ->> 'diamonds')::numeric >= 0 else not (doc ? 'diamonds') or doc -> 'diamonds' = 'null' end),
  check (doc::text !~* '"data:[a-z]+/'),
  check (length(doc::text) <= 262144)
);
create unique index site_users_email_lower_key on public.site_users (lower(email));
create unique index site_users_seq_key on public.site_users (seq);

create table public.site_orders (
  id          text primary key check (id ~ '^[A-Za-z0-9_-]{1,80}$'),
  user_id     text check (user_id is null or user_id ~ '^[a-f0-9]{8,64}$'),
  seq         bigint generated always as identity,
  doc         jsonb not null,
  revision    bigint not null default 1 check (revision > 0),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  check (coalesce(jsonb_typeof(doc) = 'object' and doc ->> 'id' = id, false)),
  check (user_id is not distinct from (doc ->> 'userId')),
  check (doc::text !~* '"data:[a-z]+/'),
  check (length(doc::text) <= 32768)
);
create unique index site_orders_seq_key on public.site_orders (seq);
create index site_orders_user_idx on public.site_orders (user_id);

create table public.site_giveaways (
  id          text primary key check (id ~ '^[A-Za-z0-9_-]{1,80}$'),
  seq         bigint generated always as identity,
  doc         jsonb not null,
  revision    bigint not null default 1 check (revision > 0),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  check (coalesce(jsonb_typeof(doc) = 'object' and doc ->> 'id' = id, false)),
  check (doc::text !~* '"data:[a-z]+/'),
  check (length(doc::text) <= 131072)
);
create unique index site_giveaways_seq_key on public.site_giveaways (seq);

-- Дөңгелек түбіртегі: тек қосылады (бір сұраныс — бір нәтиже), өзгертілмейді.
create table public.site_spin_receipts (
  key         text primary key check (key ~ '^[a-f0-9]{8,64}:[A-Za-z0-9_-]{16,100}$'),
  doc         jsonb not null check (jsonb_typeof(doc) = 'object' and length(doc::text) <= 8192),
  created_at  timestamptz not null default now(),
  check (doc::text !~* '"data:[a-z]+/')
);

-- Жаңа сессиялар (кілт — токен хэші, ашық токен сақталмайды).
create table public.site_sessions (
  key         text primary key check (key ~ '^h:[A-Za-z0-9_+/=-]{16,128}$'),
  user_id     text not null check (user_id ~ '^[a-f0-9]{8,64}$'),
  expires_at  timestamptz not null,
  created_at  timestamptz not null default now()
);
create index site_sessions_user_idx on public.site_sessions (user_id);
create index site_sessions_expires_idx on public.site_sessions (expires_at);

-- Қалған сайт баптаулары (owner, appearance, prizes, games, vipPlans, coupons ...): бір кілт — бір жол.
create table public.site_settings (
  key         text primary key check (key ~ '^[A-Za-z][A-Za-z0-9_]{0,63}$' and key not in ('users', 'orders', 'giveaways', 'spinReceipts', 'sessions')),
  value       jsonb not null,
  revision    bigint not null default 1 check (revision > 0),
  updated_at  timestamptz not null default now(),
  check (value::text !~* '"data:[a-z]+/'),
  check (length(value::text) <= 262144)
);

-- Жазу журналы: commit_id идемпотенттілігі (сол жауап қайта беріледі).
create table public.site_commits (
  commit_id   uuid primary key,
  result      jsonb not null,
  created_at  timestamptz not null default now()
);
create index site_commits_created_idx on public.site_commits (created_at);

-- Импорт манифесі: бір ғана жол.
create table public.site_import_manifest (
  id           boolean primary key default true check (id),
  source_sha   text not null check (source_sha ~ '^[a-f0-9]{64}$'),
  counts       jsonb not null,
  imported_at  timestamptz not null default now()
);

-- Сайт суреттері (аватар, баннер, өнім суреті): оқу ашық, жазу тек сервер арқылы (service_role). 1 МБ, PNG/JPEG/WebP.
do $$
begin
  if exists (select 1 from storage.buckets where id = 'site-media' or name = 'site-media') then
    raise exception 'site-media bucket бұрыннан бар. Тексеріп, қолмен шешіңіз: миграция тоқтатылды' using errcode = '42710';
  end if;
end $$;
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('site-media', 'site-media', true, 1048576, array['image/png', 'image/jpeg', 'image/webp']);

-- ---------- 2. Көмекші функциялар ----------
-- Telegram ID: doc.telegramId (сан не сандық жол). Жоқ/null → NULL. Дұрыс емес → қате.
create function public.a782_site_tg(p_doc jsonb)
returns bigint
language plpgsql
immutable
set search_path = ''
as $$
declare v text;
begin
  if p_doc -> 'telegramId' is null or p_doc -> 'telegramId' = 'null'::jsonb or p_doc ->> 'telegramId' = '' then
    return null;
  end if;
  v := p_doc ->> 'telegramId';
  if jsonb_typeof(p_doc -> 'telegramId') not in ('number', 'string') or v !~ '^[1-9][0-9]{0,15}$' or v::numeric > 9007199254740991 then
    raise exception 'telegramId дұрыс емес' using errcode = '22023';
  end if;
  return v::bigint;
end;
$$;

-- Сайт пайдаланушысын accounts-пен байланыстыру. Біріктіру тек Telegram ID дәл сәйкес болса және
-- ол аккаунтта басқа сайт аккаунты болмаса ғана; әйтпесе 23505 (Owner қолмен шешеді).
create function public.a782_site_link_account(p_legacy text, p_doc jsonb, p_current uuid)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  v_tg     bigint := public.a782_site_tg(p_doc);
  v_email  text := lower(btrim(coalesce(p_doc ->> 'email', '')));
  v_name   text := left(coalesce(nullif(btrim(p_doc ->> 'nick'), ''), 'Player'), 40);
  v_real   text;
  v_id     uuid := p_current;
  v_other  public.accounts;
begin
  v_real := case when v_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' and v_email !~ '@telegram\.invalid$' and length(v_email) <= 120 then v_email end;

  if v_id is null then
    select a.id into v_id from public.accounts a where a.legacy_site_id = p_legacy for update;
    -- Жаңа жазу/импорт: бар аккаунттың басқа Telegram-ын ауыстырмайды
    if v_id is not null and v_tg is distinct from (select a.telegram_id from public.accounts a where a.id = v_id)
       and (select a.telegram_id from public.accounts a where a.id = v_id) is not null then
      raise exception 'Аккаунттың Telegram байланысы сәйкес емес (біріктіру Owner шешімімен ғана)' using errcode = '23505';
    end if;
  end if;

  if v_id is null and v_tg is not null then
    select a.* into v_other from public.accounts a where a.telegram_id = v_tg for update;
    if found then
      if v_other.legacy_site_id is not null and v_other.legacy_site_id <> p_legacy then
        raise exception 'Бұл Telegram басқа сайт аккаунтына байланған' using errcode = '23505';
      end if;
      if exists (select 1 from public.site_users s where s.account_id = v_other.id) then
        raise exception 'Бұл Telegram аккаунтында сайт профилі бар' using errcode = '23505';
      end if;
      -- Негіз: Telegram ID дәл сәйкес (бот аккаунты = сол адам). Бұрынғы бот деректері сақталады.
      update public.accounts set legacy_site_id = p_legacy where id = v_other.id;
      v_id := v_other.id;
    end if;
  end if;

  if v_id is null then
    insert into public.accounts (telegram_id, legacy_site_id, display_name)
    values (v_tg, p_legacy, v_name)
    returning id into v_id;
  else
    -- Telegram байланысы өзгерді ме?
    if v_tg is distinct from (select a.telegram_id from public.accounts a where a.id = v_id) then
      if v_tg is not null and exists (select 1 from public.accounts a where a.telegram_id = v_tg and a.id <> v_id) then
        raise exception 'Бұл Telegram басқа аккаунтқа байланған (біріктіру Owner шешімімен ғана)' using errcode = '23505';
      end if;
      update public.accounts set telegram_id = v_tg where id = v_id;
    end if;
    update public.accounts set display_name = v_name where id = v_id and display_name is distinct from v_name;
  end if;

  -- accounts.email: тек нақты email және бос болса (бот аккаунтының email-ін басып кетпейді)
  if v_real is not null and not exists (select 1 from public.accounts a where lower(a.email) = v_real and a.id <> v_id) then
    update public.accounts set email = v_real where id = v_id and email is null;
  end if;
  return v_id;
end;
$$;

-- Сессия жолын doc-тан ({uid, exp}) жазу
create function public.a782_site_put_session(p_key text, p_doc jsonb)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if p_doc is null or p_doc = 'null'::jsonb then
    delete from public.site_sessions where key = p_key;
    return;
  end if;
  if jsonb_typeof(p_doc -> 'uid') is distinct from 'string' or jsonb_typeof(p_doc -> 'exp') is distinct from 'number' then
    raise exception 'Сессия пішімі дұрыс емес' using errcode = '22023';
  end if;
  insert into public.site_sessions (key, user_id, expires_at)
  values (p_key, p_doc ->> 'uid', to_timestamp((p_doc ->> 'exp')::numeric / 1000))
  on conflict (key) do update set user_id = excluded.user_id, expires_at = excluded.expires_at;
end;
$$;

-- ---------- 3. Экспорт (кері қайтару үшін де) және жүктеу ----------
-- Сайттың JSON құжатын дәл қайта құрады. p_sessions = false → sessions: {} (резервтік көшірме форматындай).
create function public.a782_site_export(p_sessions boolean default false)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce((select jsonb_object_agg(s.key, s.value) from public.site_settings s), '{}'::jsonb)
    || jsonb_build_object(
         'users',        coalesce((select jsonb_agg(u.doc order by u.seq) from public.site_users u), '[]'::jsonb),
         'orders',       coalesce((select jsonb_agg(o.doc order by o.seq desc) from public.site_orders o), '[]'::jsonb),
         'giveaways',    coalesce((select jsonb_agg(g.doc order by g.seq desc) from public.site_giveaways g), '[]'::jsonb),
         'spinReceipts', coalesce((select jsonb_object_agg(r.key, r.doc) from public.site_spin_receipts r), '{}'::jsonb),
         'sessions',     case when p_sessions then
                           coalesce((select jsonb_object_agg(x.key, jsonb_build_object('uid', x.user_id, 'exp', (extract(epoch from x.expires_at) * 1000)::bigint))
                                       from public.site_sessions x where x.expires_at > now()), '{}'::jsonb)
                         else '{}'::jsonb end)
$$;

-- Сервер іске қосылғанда: құжат + әр жолдың revision-ы
create function public.a782_site_load()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'doc', public.a782_site_export(true),
    'imported', exists (select 1 from public.site_import_manifest),
    'source_sha', (select m.source_sha from public.site_import_manifest m),
    'revs', jsonb_build_object(
      'users',     coalesce((select jsonb_object_agg(u.legacy_id, u.revision) from public.site_users u), '{}'::jsonb),
      'orders',    coalesce((select jsonb_object_agg(o.id, o.revision) from public.site_orders o), '{}'::jsonb),
      'giveaways', coalesce((select jsonb_object_agg(g.id, g.revision) from public.site_giveaways g), '{}'::jsonb),
      'settings',  coalesce((select jsonb_object_agg(s.key, s.revision) from public.site_settings s), '{}'::jsonb)))
$$;

-- revision: міндетті, бүтін, теріс емес (NULL салыстыруды айналып өтпеуі үшін)
create function public.a782_site_rev(p jsonb)
returns bigint
language plpgsql
immutable
set search_path = ''
as $$
begin
  if jsonb_typeof(p -> 'rev') is distinct from 'number' or (p ->> 'rev') !~ '^[0-9]{1,18}$' then
    raise exception 'rev міндетті (бүтін сан)' using errcode = '22023';
  end if;
  return (p ->> 'rev')::bigint;
end;
$$;

-- ---------- 4. Жазу: тек өзгерген жолдар, бір транзакция, идемпотентті ----------
-- p_changes: {users:[{id,rev,doc}], orders:[{id,rev,doc|null}], giveaways:[{id,rev,doc|null}],
--             spin_receipts:[{key,doc}], sessions:[{key,doc|null}], settings:[{key,rev,value|null}]}
-- rev = сервер көрген revision (жаңа жол үшін 0). Сәйкес болмаса — 40001, ештеңе жазылмайды.
create function public.a782_site_commit(p_commit_id uuid, p_changes jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_prev   jsonb;
  e        jsonb;
  v_rev    bigint;
  v_cur    bigint;
  v_acc    uuid;
  v_users  jsonb := '{}';
  v_orders jsonb := '{}';
  v_gws    jsonb := '{}';
  v_sets   jsonb := '{}';
  v_n      int := 0;
  v_result jsonb;
begin
  if p_commit_id is null or jsonb_typeof(p_changes) is distinct from 'object' then
    raise exception 'commit_id мен өзгерістер міндетті' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_object_keys(p_changes) k where k not in ('users', 'orders', 'giveaways', 'spin_receipts', 'sessions', 'settings')) then
    raise exception 'Белгісіз өзгеріс түрі' using errcode = '22023';
  end if;
  if not exists (select 1 from public.site_import_manifest) then
    raise exception 'Сайт деректері әлі импортталмаған' using errcode = '55000';
  end if;

  -- Идемпотенттілік: сол commit_id бұрын орындалса — сол нәтиже
  perform pg_advisory_xact_lock(hashtextextended(p_commit_id::text, 0));
  select c.result into v_prev from public.site_commits c where c.commit_id = p_commit_id;
  if found then
    return v_prev || jsonb_build_object('status', 'duplicate');
  end if;

  -- Пайдаланушылар (өшіру жоқ: деректер жоғалмайды)
  for e in select * from jsonb_array_elements(coalesce(p_changes -> 'users', '[]')) loop
    v_rev := public.a782_site_rev(e);
    if jsonb_typeof(e -> 'doc') is distinct from 'object' or e ->> 'id' is distinct from e -> 'doc' ->> 'id' then
      raise exception 'Пайдаланушы жазбасы дұрыс емес (өшіруге рұқсат жоқ)' using errcode = '22023';
    end if;
    select s.revision, s.account_id into v_cur, v_acc from public.site_users s where s.legacy_id = e ->> 'id' for update;
    if coalesce(v_cur, 0) <> v_rev then
      raise exception 'Пайдаланушы деректері басқа жазумен өзгерген' using errcode = '40001';
    end if;
    v_acc := public.a782_site_link_account(e ->> 'id', e -> 'doc', case when v_cur is null then null else v_acc end);
    if v_cur is null then
      insert into public.site_users (account_id, legacy_id, email, doc) values (v_acc, e ->> 'id', e -> 'doc' ->> 'email', e -> 'doc');
      v_cur := 1;
    else
      update public.site_users set doc = e -> 'doc', email = e -> 'doc' ->> 'email', revision = revision + 1, updated_at = now()
       where legacy_id = e ->> 'id';
      v_cur := v_cur + 1;
    end if;
    v_users := v_users || jsonb_build_object(e ->> 'id', v_cur);
    v_n := v_n + 1;
  end loop;

  -- Тапсырыстар
  for e in select * from jsonb_array_elements(coalesce(p_changes -> 'orders', '[]')) loop
    v_rev := public.a782_site_rev(e);
    select o.revision into v_cur from public.site_orders o where o.id = e ->> 'id' for update;
    if coalesce(v_cur, 0) <> v_rev then
      raise exception 'Тапсырыс басқа жазумен өзгерген' using errcode = '40001';
    end if;
    if not (e ? 'doc') then
      raise exception 'doc міндетті (өшіру — doc: null)' using errcode = '22023';
    elsif e -> 'doc' = 'null'::jsonb then
      delete from public.site_orders where id = e ->> 'id';
      v_orders := v_orders || jsonb_build_object(e ->> 'id', null);
    elsif v_cur is null then
      insert into public.site_orders (id, user_id, doc) values (e ->> 'id', e -> 'doc' ->> 'userId', e -> 'doc');
      v_orders := v_orders || jsonb_build_object(e ->> 'id', 1);
    else
      update public.site_orders set doc = e -> 'doc', user_id = e -> 'doc' ->> 'userId', revision = revision + 1, updated_at = now() where id = e ->> 'id';
      v_orders := v_orders || jsonb_build_object(e ->> 'id', v_cur + 1);
    end if;
    v_n := v_n + 1;
  end loop;

  -- Конкурстар
  for e in select * from jsonb_array_elements(coalesce(p_changes -> 'giveaways', '[]')) loop
    v_rev := public.a782_site_rev(e);
    select g.revision into v_cur from public.site_giveaways g where g.id = e ->> 'id' for update;
    if coalesce(v_cur, 0) <> v_rev then
      raise exception 'Конкурс басқа жазумен өзгерген' using errcode = '40001';
    end if;
    if not (e ? 'doc') then
      raise exception 'doc міндетті (өшіру — doc: null)' using errcode = '22023';
    elsif e -> 'doc' = 'null'::jsonb then
      delete from public.site_giveaways where id = e ->> 'id';
      v_gws := v_gws || jsonb_build_object(e ->> 'id', null);
    elsif v_cur is null then
      insert into public.site_giveaways (id, doc) values (e ->> 'id', e -> 'doc');
      v_gws := v_gws || jsonb_build_object(e ->> 'id', 1);
    else
      update public.site_giveaways set doc = e -> 'doc', revision = revision + 1, updated_at = now() where id = e ->> 'id';
      v_gws := v_gws || jsonb_build_object(e ->> 'id', v_cur + 1);
    end if;
    v_n := v_n + 1;
  end loop;

  -- Дөңгелек түбіртектері: бірдей болса — қайталау, өзгеше болса — қате
  for e in select * from jsonb_array_elements(coalesce(p_changes -> 'spin_receipts', '[]')) loop
    insert into public.site_spin_receipts (key, doc) values (e ->> 'key', e -> 'doc')
    on conflict (key) do nothing;
    if not found and not exists (select 1 from public.site_spin_receipts r where r.key = e ->> 'key' and r.doc = e -> 'doc') then
      raise exception 'Дөңгелек түбіртегі өзгертілмейді' using errcode = '40001';
    end if;
    v_n := v_n + 1;
  end loop;

  -- Сессиялар
  for e in select * from jsonb_array_elements(coalesce(p_changes -> 'sessions', '[]')) loop
    perform public.a782_site_put_session(e ->> 'key', e -> 'doc');
    v_n := v_n + 1;
  end loop;

  -- Баптаулар
  for e in select * from jsonb_array_elements(coalesce(p_changes -> 'settings', '[]')) loop
    v_rev := public.a782_site_rev(e);
    select s.revision into v_cur from public.site_settings s where s.key = e ->> 'key' for update;
    if coalesce(v_cur, 0) <> v_rev then
      raise exception 'Баптау басқа жазумен өзгерген' using errcode = '40001';
    end if;
    if not (e ? 'value') or (e ? 'delete') and jsonb_typeof(e -> 'delete') <> 'boolean' then
      raise exception 'value міндетті' using errcode = '22023';
    elsif coalesce((e ->> 'delete')::boolean, false) then
      delete from public.site_settings where key = e ->> 'key';
      v_sets := v_sets || jsonb_build_object(e ->> 'key', null);
    elsif e -> 'value' = 'null'::jsonb then
      raise exception 'Баптауды өшіру тек delete: true арқылы' using errcode = '22023';
    elsif v_cur is null then
      insert into public.site_settings (key, value) values (e ->> 'key', e -> 'value');
      v_sets := v_sets || jsonb_build_object(e ->> 'key', 1);
    else
      update public.site_settings set value = e -> 'value', revision = revision + 1, updated_at = now() where key = e ->> 'key';
      v_sets := v_sets || jsonb_build_object(e ->> 'key', v_cur + 1);
    end if;
    v_n := v_n + 1;
  end loop;

  if v_n = 0 then
    raise exception 'Өзгеріс жоқ' using errcode = '22023';
  end if;
  if v_n > 5000 then
    raise exception 'Бір жазуда тым көп өзгеріс (%)', v_n using errcode = '54000';
  end if;

  v_result := jsonb_build_object('status', 'applied', 'count', v_n,
                'revs', jsonb_build_object('users', v_users, 'orders', v_orders, 'giveaways', v_gws, 'settings', v_sets));
  insert into public.site_commits (commit_id, result) values (p_commit_id, v_result);
  -- Ескі журнал мен мерзімі өткен сессияларды аз-аздан тазалау
  delete from public.site_commits where commit_id in (select c.commit_id from public.site_commits c where c.created_at < now() - interval '30 days' limit 100);
  delete from public.site_sessions where key in (select x.key from public.site_sessions x where x.expires_at < now() - interval '1 day' limit 100);
  return v_result;
end;
$$;

-- Нәтижесі белгісіз жазуды жабу: бұрын қолданылған болса — 'applied', әйтпесе commit_id белгіленеді ('cancelled')
-- және кейін жеткен сол жазу ешқашан қолданылмайды (duplicate). Клиентке 503 берілген әрекет кейін «өздігінен» орындалмайды.
create function public.a782_site_commit_fence(p_commit_id uuid)
returns text
language plpgsql
set search_path = ''
as $$
declare v jsonb;
begin
  if p_commit_id is null then
    raise exception 'commit_id міндетті' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_commit_id::text, 0));
  select c.result into v from public.site_commits c where c.commit_id = p_commit_id;
  if found then
    return coalesce(v ->> 'status', 'applied');
  end if;
  insert into public.site_commits (commit_id, result) values (p_commit_id, '{"status":"cancelled"}');
  return 'cancelled';
end;
$$;

-- ---------- 5. Бір реттік импорт (JSONBin құжаты) ----------
create function public.a782_site_import(p_doc jsonb, p_source_sha text)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_man     public.site_import_manifest;
  v_src     jsonb;
  v_counts  jsonb;
  u         jsonb;
  k         text;
  v_acc     uuid;
  i         int;
begin
  if p_source_sha is null or p_source_sha !~ '^[a-f0-9]{64}$' then
    raise exception 'source_sha (SHA-256 hex) міндетті' using errcode = '22023';
  end if;
  if jsonb_typeof(p_doc) is distinct from 'object' or jsonb_typeof(p_doc -> 'owner') is distinct from 'object' or jsonb_typeof(p_doc -> 'users') is distinct from 'array' then
    raise exception 'A782 құжаты емес (owner/users жоқ)' using errcode = '22023';
  end if;
  -- Бір уақытта бір импорт; жазу (commit) манифест көрінгенше жұмыс істемейді
  perform pg_advisory_xact_lock(hashtextextended('a782_site_import', 0));
  lock table public.site_users, public.site_orders, public.site_giveaways, public.site_sessions, public.site_settings in exclusive mode;

  select * into v_man from public.site_import_manifest;
  if found then
    if v_man.source_sha = p_source_sha then
      return jsonb_build_object('status', 'already_imported', 'counts', v_man.counts, 'imported_at', v_man.imported_at);
    end if;
    raise exception 'Басқа көшірме бұрын импортталған — қайта импорт тоқтатылды' using errcode = '55000';
  end if;
  if exists (select 1 from public.site_users) or exists (select 1 from public.site_orders) or exists (select 1 from public.site_giveaways)
     or exists (select 1 from public.site_spin_receipts) or exists (select 1 from public.site_settings) or exists (select 1 from public.site_sessions) then
    raise exception 'Сайт кестелерінде дерек бар — импорт тоқтатылды' using errcode = '55000';
  end if;

  -- Сессиялар әдейі көшірілмейді (Owner шешімі)
  v_src := p_doc || jsonb_build_object('sessions', '{}'::jsonb,
             'orders', coalesce(p_doc -> 'orders', '[]'), 'giveaways', coalesce(p_doc -> 'giveaways', '[]'), 'spinReceipts', coalesce(p_doc -> 'spinReceipts', '{}'));
  if jsonb_typeof(v_src -> 'orders') <> 'array' or jsonb_typeof(v_src -> 'giveaways') <> 'array' or jsonb_typeof(v_src -> 'spinReceipts') <> 'object' then
    raise exception 'orders/giveaways/spinReceipts пішімі дұрыс емес' using errcode = '22023';
  end if;

  for u in select * from jsonb_array_elements(v_src -> 'users') loop
    if jsonb_typeof(u) <> 'object' or coalesce(u ->> 'id', '') !~ '^[a-f0-9]{8,64}$' then
      raise exception 'Пайдаланушы id пішімі дұрыс емес' using errcode = '22023';
    end if;
    v_acc := public.a782_site_link_account(u ->> 'id', u, null);
    insert into public.site_users (account_id, legacy_id, email, doc) values (v_acc, u ->> 'id', u ->> 'email', u);
  end loop;
  -- orders/giveaways: массивте жаңасы басында → seq кері ретпен
  for i in reverse jsonb_array_length(v_src -> 'orders') - 1 .. 0 loop
    insert into public.site_orders (id, user_id, doc) values (v_src -> 'orders' -> i ->> 'id', v_src -> 'orders' -> i ->> 'userId', v_src -> 'orders' -> i);
  end loop;
  for i in reverse jsonb_array_length(v_src -> 'giveaways') - 1 .. 0 loop
    insert into public.site_giveaways (id, doc) values (v_src -> 'giveaways' -> i ->> 'id', v_src -> 'giveaways' -> i);
  end loop;
  insert into public.site_spin_receipts (key, doc) select r.key, r.value from jsonb_each(v_src -> 'spinReceipts') r;
  for k in select x from jsonb_object_keys(v_src) x where x not in ('users', 'orders', 'giveaways', 'spinReceipts', 'sessions') loop
    insert into public.site_settings (key, value) values (k, v_src -> k);
  end loop;

  -- Дәл салыстыру: дерекқордан қайта құрылған құжат = бастапқы (сессиясыз)
  if public.a782_site_export(false) <> v_src then
    raise exception 'Импорттан кейінгі салыстыру сәйкес емес — бәрі кері қайтарылды' using errcode = 'P0001';
  end if;

  v_counts := jsonb_build_object(
    'users', jsonb_array_length(v_src -> 'users'),
    'telegram_links', (select count(*) from public.site_users s join public.accounts a on a.id = s.account_id where a.telegram_id is not null),
    'orders', jsonb_array_length(v_src -> 'orders'),
    'giveaways', jsonb_array_length(v_src -> 'giveaways'),
    'spin_receipts', (select count(*) from jsonb_object_keys(v_src -> 'spinReceipts')),
    'settings', (select count(*) from public.site_settings),
    'sessions_skipped', (select count(*) from jsonb_object_keys(coalesce(p_doc -> 'sessions', '{}'))));
  insert into public.site_import_manifest (source_sha, counts) values (p_source_sha, v_counts);
  return jsonb_build_object('status', 'imported', 'counts', v_counts);
end;
$$;

-- ---------- 6. Қауіпсіздік: RLS, тек service_role ----------
do $$
declare t text;
begin
  foreach t in array array['site_users', 'site_orders', 'site_giveaways', 'site_spin_receipts', 'site_sessions', 'site_settings', 'site_commits', 'site_import_manifest'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from public, anon, authenticated, service_role', t);
  end loop;
end $$;
grant select, insert, update on table public.site_users to service_role;
grant select, insert, update, delete on table public.site_orders, public.site_giveaways, public.site_settings, public.site_sessions to service_role;
grant select, insert on table public.site_spin_receipts, public.site_import_manifest to service_role;
grant select, insert, delete on table public.site_commits to service_role;
-- Identity тізбектері: Supabase әдепкі құқықтары anon/authenticated-ке де береді — алып тастаймыз
revoke all on sequence public.site_users_seq_seq, public.site_orders_seq_seq, public.site_giveaways_seq_seq from public, anon, authenticated;

do $$
declare f text;
begin
  foreach f in array array[
    'public.a782_site_tg(jsonb)',
    'public.a782_site_rev(jsonb)',
    'public.a782_site_link_account(text, jsonb, uuid)',
    'public.a782_site_put_session(text, jsonb)',
    'public.a782_site_export(boolean)',
    'public.a782_site_load()',
    'public.a782_site_commit(uuid, jsonb)',
    'public.a782_site_commit_fence(uuid)',
    'public.a782_site_import(jsonb, text)'
  ] loop
    execute 'revoke all on function ' || f || ' from public, anon, authenticated';
    execute 'grant execute on function ' || f || ' to service_role';
  end loop;
end $$;

commit;
