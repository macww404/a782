-- A782 DIGITAL — 5-кезең: СЫНАУ НҰСҚАСЫ (тесттер + ROLLBACK: ештеңе сақталмайды) — сайт деректері JSONBin-нен Supabase-ке.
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

-- =====================================================================
-- A782 — 5-кезең: ТЕСТТЕР (тек DRY_RUN ішінде; соңында әдейі қате — ештеңе сақталмайды)
-- Деректер ойдан шығарылған. Тест Telegram ID-лері: 999999990000501…512. Басында базада жоқ екені тексеріледі.
-- Жазу/импорт тесттері service_role атынан орындалады (нақты сервердегідей).
-- =====================================================================
create temp table t_results (n serial, name text, ok boolean, detail text) on commit drop;
grant all on t_results to service_role;
grant usage on sequence t_results_n_seq to service_role;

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

create function pg_temp.is_true(p_name text, p_condition text) returns void language plpgsql as $f$
declare v boolean;
begin
  begin
    execute 'select (' || p_condition || ')' into v;
  exception when others then
    insert into t_results (name, ok, detail) values (p_name, false, sqlstate || ' ' || sqlerrm);
    return;
  end;
  insert into t_results (name, ok, detail) values (p_name, coalesce(v, false), case when coalesce(v, false) then null else 'шарт орындалмады' end);
end $f$;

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

-- Алдын ала: тест ID-лері бос
select pg_temp.is_true('А0. Тест Telegram ID-лері мен legacy id-лері базада жоқ',
  $$not exists (select 1 from public.accounts where telegram_id between 999999990000501 and 999999990000512 or legacy_site_id like 'a5a5%')$$);

-- Бот арқылы бұрын құрылған аккаунттар (сайт аккаунтынсыз) — 504 сайт аккаунтымен байланысуы керек; 505 басқа сайт id-сіне байланған
insert into public.accounts (telegram_id, display_name) values (999999990000504, 'BotUser4');
insert into public.accounts (telegram_id, legacy_site_id, display_name) values (999999990000505, 'a5a5ffffffffffff', 'Other5');

-- Ойдан шығарылған JSONBin құжаты
create temp table t_fx (name text primary key, doc jsonb) on commit drop;
grant select on t_fx to service_role;
insert into t_fx values ('main', $j${
  "owner": {"name": "A782", "telegram": "https://t.me/test", "bio": {"kk": "Сәлем", "ru": "Привет", "en": "Hi"}},
  "appearance": {"accent": "#7c3aed", "copy": {"heroTitle": "Тест"}},
  "prizes": [{"id": "p1", "label": "10 токен", "kind": "tokens", "val": 10, "chanceBps": 7000, "rarity": "Common"},
             {"id": "p2", "label": "Купон", "kind": "coupon", "val": 15, "chanceBps": 3000, "rarity": "Rare"}],
  "games": [{"id": "mc", "name": "Minecraft", "icon": "cube", "status": "live", "link": "https://t.me/x", "desc": {"kk": "a", "ru": "b", "en": "c"}}],
  "vipPlans": [{"id": "vip-free", "tier": "VIP-FREE", "name": "VIP-FREE", "price": 0, "durationDays": 7, "active": true}],
  "vipDesigns": {"VIP-FREE": {"color": "#fff"}},
  "coupons": {"SALE10": {"pct": 10, "uses": 3}},
  "products": [], "modpacks": [{"id": "m1", "title": "Pack"}], "stream": {"title": {"kk": "Эфир"}, "schedule": []}, "server": {"ip": "play.test"},
  "wheelRevision": 3, "wheelCost": 1, "gameChatLinksMigrated": true, "blackRussiaChatAdded": true,
  "users": [
    {"id": "a5a5000000000001", "email": "Real.One@Example.com", "nick": "One", "salt": "s1", "pass": "11111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111", "tickets": 5, "tokens": 120.5, "diamonds": 0,
     "wins": [{"id": "w1", "title": "10 токен", "prizeId": "p1", "requestId": "rq-aaaaaaaaaaaaaaaa", "code": "", "date": "01/12/2026"}],
     "codes": {"CP-AAAAAA": 15}, "vip": {"tier": "VIP-PLUS", "until": 1893456000000}, "library": [{"kind": "modpack", "id": "m1"}],
     "avatar": "https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/site-media/u/1.webp", "banner": "", "bio": "data: not an image", "lastSpinAt": 1764950000000},
    {"id": "a5a5000000000002", "email": "tg999999990000502@telegram.invalid", "nick": "Two", "salt": "s2", "pass": "22222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222222", "tickets": 0, "tokens": 0, "diamonds": 3,
     "telegramId": 999999990000502, "tg": "@two", "wins": [], "codes": {}},
    {"id": "a5a5000000000003", "email": "three@example.com", "nick": "Three", "salt": "s3", "pass": "33333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333333", "tickets": 1, "tokens": 0, "diamonds": 0,
     "telegramId": "999999990000503", "vipTrialUsed": true, "unknownExtra": {"keep": [1, 2, 3]}},
    {"id": "a5a5000000000004", "email": "tg999999990000504@telegram.invalid", "nick": "", "salt": "s4", "pass": "44444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444444", "tickets": 2, "tokens": 0, "diamonds": 0,
     "telegramId": 999999990000504}
  ],
  "orders": [
    {"id": "ORD-3", "type": "vip", "userId": "a5a5000000000003", "total": 0, "status": "pending", "date": "2026-12-03T10:00:00.000Z"},
    {"id": "TRIAL-ABC", "type": "vip-trial", "userId": "a5a5000000000003", "planId": "vip-free", "total": 0, "status": "paid", "date": "2026-12-02T10:00:00.000Z"},
    {"id": "ORD-1", "type": "product", "userId": "a5a5000000000001", "total": 500, "status": "paid", "date": "2026-12-01T10:00:00.000Z"}
  ],
  "giveaways": [
    {"id": "gw-new", "title": "Жаңа", "participants": ["a5a5000000000001", "a5a5000000000002"], "status": "open"},
    {"id": "gw-old", "title": "Ескі", "participants": ["a5a5000000000003"], "winner": "a5a5000000000003", "status": "done"}
  ],
  "spinReceipts": {
    "a5a5000000000001:rq-aaaaaaaaaaaaaaaa": {"index": 0, "prize": {"id": "p1", "kind": "tokens", "val": 10}, "code": null, "winId": "w1", "requestId": "rq-aaaaaaaaaaaaaaaa", "revision": 3},
    "a5a5000000000002:rq-bbbbbbbbbbbbbbbb": {"index": 1, "prize": {"id": "p2", "kind": "coupon", "val": 15}, "code": "CP-BBBBBB", "winId": "w2", "requestId": "rq-bbbbbbbbbbbbbbbb", "revision": 3}
  },
  "sessions": {
    "h:1111111111111111111111111111111111111111111111111111111111111111": {"uid": "a5a5000000000001", "exp": 4102444800000},
    "h:2222222222222222222222222222222222222222222222222222222222222222": {"uid": "a5a5000000000002", "exp": 4102444800000}
  }
}$j$);
-- Қате құжаттар (импорт тоқтауы керек)
insert into t_fx select 'tg_conflict', jsonb_set(doc, '{users,3,telegramId}', '999999990000505') from t_fx where name = 'main';
insert into t_fx select 'img', jsonb_set(doc, '{users,0,avatar}', '"data:image/png;base64,AAAA"') from t_fx where name = 'main';
insert into t_fx select 'neg', jsonb_set(doc, '{users,1,tickets}', '-1') from t_fx where name = 'main';
insert into t_fx select 'dup_email', jsonb_set(doc, '{users,2,email}', '"REAL.ONE@example.com"') from t_fx where name = 'main';
insert into t_fx values ('not_a782', '{"users": []}');

set role service_role;

-- ---------- И. Импорт ----------
select pg_temp.fails('И1. Импорттан бұрын жазу тоқтатылады', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"x","rev":0,"value":1}]}')$$, '55000');
select pg_temp.fails('И2. A782 емес құжат тоқтатылады', $$select public.a782_site_import((select doc from t_fx where name = 'not_a782'), repeat('a', 64))$$, '22023');
select pg_temp.fails('И3. SHA-256 жоқ/қате болса тоқтатылады', $$select public.a782_site_import((select doc from t_fx where name = 'main'), 'abc')$$, '22023');
select pg_temp.fails('И4. Telegram басқа сайт аккаунтына байланған → 23505, ештеңе жазылмайды', $$select public.a782_site_import((select doc from t_fx where name = 'tg_conflict'), repeat('b', 64))$$, '23505');
select pg_temp.fails('И5. data:image сурет дерекқорға түспейді', $$select public.a782_site_import((select doc from t_fx where name = 'img'), repeat('b', 64))$$, '23514');
select pg_temp.fails('И6. Теріс баланс тоқтатылады', $$select public.a782_site_import((select doc from t_fx where name = 'neg'), repeat('b', 64))$$, '23514');
select pg_temp.fails('И7. Бірдей email (регистрсіз) тоқтатылады', $$select public.a782_site_import((select doc from t_fx where name = 'dup_email'), repeat('b', 64))$$, '23505');
select pg_temp.is_true('И8. Сәтсіз импорттардан кейін ештеңе қалмады (accounts та өзгермеді)',
  $$not exists (select 1 from public.site_users) and not exists (select 1 from public.site_import_manifest)
    and (select count(*) from public.accounts where legacy_site_id like 'a5a5%') = 1
    and (select legacy_site_id from public.accounts where telegram_id = 999999990000504) is null$$);
select pg_temp.ok('И9. Импорт сәтті', $$select public.a782_site_import((select doc from t_fx where name = 'main'), repeat('c', 64))$$);
select pg_temp.is_true('И10. Сандар: 4 пайдаланушы, 3 Telegram, 3 тапсырыс, 2 конкурс, 2 түбіртек, 2 сессия көшірілмеді',
  $$(select counts from public.site_import_manifest) @> '{"users":4,"telegram_links":3,"orders":3,"giveaways":2,"spin_receipts":2,"sessions_skipped":2}'$$);
select pg_temp.is_true('И11. Экспорт бастапқы құжатпен дәл бірдей (сессиясыз; массив реті де)',
  $$public.a782_site_export(false) = ((select doc from t_fx where name = 'main') || '{"sessions":{}}')$$);
select pg_temp.is_true('И12. Ескі сессиялар көшірілмеді', $$not exists (select 1 from public.site_sessions)$$);
select pg_temp.is_true('И13. Құпия сөз хэштері (salt+pass) өзгеріссіз',
  $$(select bool_and(s.doc -> 'salt' = u -> 'salt' and s.doc -> 'pass' = u -> 'pass') from public.site_users s
      join jsonb_array_elements((select doc from t_fx where name = 'main') -> 'users') u on u ->> 'id' = s.legacy_id) and (select count(*) from public.site_users) = 4$$);
select pg_temp.is_true('И14. Бот аккаунты (504) сайт аккаунтымен байланды — жаңа аккаунт құрылмады',
  $$(select count(*) from public.accounts where telegram_id = 999999990000504) = 1
    and (select a.legacy_site_id from public.accounts a where a.telegram_id = 999999990000504) = 'a5a5000000000004'
    and (select s.account_id from public.site_users s where s.legacy_id = 'a5a5000000000004') = (select id from public.accounts where telegram_id = 999999990000504)$$);
select pg_temp.is_true('И15. Telegram байланыстары: 502 (сан), 503 (жол) дұрыс аккаунтта; email-аккаунтта Telegram жоқ',
  $$(select a.telegram_id from public.site_users s join public.accounts a on a.id = s.account_id where s.legacy_id = 'a5a5000000000002') = 999999990000502
    and (select a.telegram_id from public.site_users s join public.accounts a on a.id = s.account_id where s.legacy_id = 'a5a5000000000003') = 999999990000503
    and (select a.telegram_id from public.site_users s join public.accounts a on a.id = s.account_id where s.legacy_id = 'a5a5000000000001') is null$$);
select pg_temp.is_true('И16. accounts.email тек нақты email (telegram.invalid жазылмайды)',
  $$(select count(*) from public.accounts where email like '%telegram.invalid') = 0
    and (select a.email from public.site_users s join public.accounts a on a.id = s.account_id where s.legacy_id = 'a5a5000000000001') = 'real.one@example.com'$$);
select pg_temp.is_true('И17. Бос ник → "Player" (accounts.display_name), doc-тағы ник өзгермейді',
  $$(select a.display_name from public.accounts a where a.telegram_id = 999999990000504) = 'Player'
    and (select s.doc ->> 'nick' from public.site_users s where s.legacy_id = 'a5a5000000000004') = ''$$);
select pg_temp.is_true('И18. Сол SHA қайта берілсе — өзгеріссіз (already_imported)',
  $$public.a782_site_import((select doc from t_fx where name = 'main'), repeat('c', 64)) ->> 'status' = 'already_imported' and (select count(*) from public.site_users) = 4$$);
select pg_temp.fails('И19. Басқа SHA қайта импорт тоқтатылады', $$select public.a782_site_import((select doc from t_fx where name = 'main'), repeat('d', 64))$$, '55000');

-- ---------- Ж. Жазу (тек өзгерген жолдар) ----------
select pg_temp.is_true('Ж1. Жүктеу: құжат + revision (бәрі 1)',
  $$(public.a782_site_load() -> 'revs' -> 'users' ->> 'a5a5000000000001')::int = 1 and jsonb_array_length(public.a782_site_load() -> 'doc' -> 'users') = 4
    and public.a782_site_load() -> 'imported' = 'true'$$);
create temp table t_ids (k text primary key, id uuid) on commit drop;
grant all on t_ids to service_role;
insert into t_ids values ('c1', gen_random_uuid()), ('c2', gen_random_uuid()), ('c3', gen_random_uuid());
select pg_temp.ok('Ж2. Пайдаланушы жаңартылды (rev 1 → 2)',
  $$select public.a782_site_commit((select id from t_ids where k = 'c1'),
     jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000001', 'rev', 1,
       'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000001') || '{"tickets": 4}'))))$$);
select pg_temp.is_true('Ж3. Тек сол жол өзгерді: revision 2, басқалары 1',
  $$(select revision from public.site_users where legacy_id = 'a5a5000000000001') = 2 and (select max(revision) from public.site_users where legacy_id <> 'a5a5000000000001') = 1
    and (select (doc ->> 'tickets')::int from public.site_users where legacy_id = 'a5a5000000000001') = 4$$);
select pg_temp.is_true('Ж4. Сол commit_id қайталанса — duplicate, екінші рет қолданылмайды',
  $$public.a782_site_commit((select id from t_ids where k = 'c1'),
     jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000001', 'rev', 1,
       'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000001') || '{"tickets": 4}')))) ->> 'status' = 'duplicate'
    and (select revision from public.site_users where legacy_id = 'a5a5000000000001') = 2$$);
select pg_temp.fails('Ж5. Ескі revision → 40001 (басқа жазудың үстінен баспайды)',
  $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object(
     'orders', jsonb_build_array(jsonb_build_object('id', 'ORD-NEW', 'rev', 0, 'doc', '{"id":"ORD-NEW","userId":"a5a5000000000001","total":1}'::jsonb)),
     'users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000001', 'rev', 1, 'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000001')))))$$, '40001');
select pg_temp.is_true('Ж6. Сәтсіз жазу толық кері қайтты (бірге жіберілген тапсырыс жоқ)', $$not exists (select 1 from public.site_orders where id = 'ORD-NEW')$$);
select pg_temp.ok('Ж7. Жаңа тіркелу (rev 0) + Telegram',
  $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000006","rev":0,"doc":{"id":"a5a5000000000006","email":"tg999999990000506@telegram.invalid","nick":"Six","salt":"s6","pass": "66666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666666","tickets":0,"tokens":0,"diamonds":0,"telegramId":999999990000506}}]}')$$);
select pg_temp.is_true('Ж8. Жаңа аккаунт accounts-та (Telegram 506, legacy id)',
  $$exists (select 1 from public.accounts a join public.site_users s on s.account_id = a.id where a.telegram_id = 999999990000506 and a.legacy_site_id = 'a5a5000000000006')$$);
select pg_temp.fails('Ж9. Бар пайдаланушыны rev 0-мен "жаңа" деп жазу → 40001',
  $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000006","rev":0,"doc":{"id":"a5a5000000000006","email":"x6@example.com","salt":"s","pass":"00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000"}}]}')$$, '40001');
select pg_temp.fails('Ж10. Басқа сайт аккаунтының Telegram-ымен тіркелу → 23505',
  $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000007","rev":0,"doc":{"id":"a5a5000000000007","email":"seven@example.com","salt":"s","pass":"00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000","telegramId":999999990000502}}]}')$$, '23505');
select pg_temp.fails('Ж11. Пайдаланушыны өшіру мүмкін емес (doc null)',
  $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000006","rev":1,"doc":null}]}')$$, '22023');
select pg_temp.fails('Ж12. data:image аватар жазылмайды',
  $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000006', 'rev', 1,
     'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000006') || '{"avatar":"data:image/webp;base64,AAAA"}'))))$$, '23514');
select pg_temp.fails('Ж13. Теріс билет саны жазылмайды',
  $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000006', 'rev', 1,
     'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000006') || '{"tickets":-5}'))))$$, '23514');
select pg_temp.fails('Ж14. Бірдей email (регистрсіз) жаңа тіркелуде тоқтатылады',
  $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000008","rev":0,"doc":{"id":"a5a5000000000008","email":"THREE@example.com","salt":"s","pass":"00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000"}}]}')$$, '23505');
-- Telegram байланыстыру / ажырату
select pg_temp.ok('Ж15. Email аккаунтына жаңа Telegram байланды',
  $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000001', 'rev', 2,
     'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000001') || '{"telegramId": 999999990000501}'))))$$);
select pg_temp.is_true('Ж16. accounts.telegram_id жаңартылды', $$(select a.telegram_id from public.accounts a join public.site_users s on s.account_id = a.id where s.legacy_id = 'a5a5000000000001') = 999999990000501$$);
select pg_temp.fails('Ж17. Басқа аккаунттың Telegram-ын байлау → 23505 (біріктіру жоқ)',
  $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000001', 'rev', 3,
     'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000001') || '{"telegramId": 999999990000503}'))))$$, '23505');
select pg_temp.ok('Ж18. Telegram ажыратылды',
  $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000001', 'rev', 3,
     'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000001') - 'telegramId'))))$$);
select pg_temp.is_true('Ж19. Ажыратылғаннан кейін accounts.telegram_id бос, аккаунт сақталды',
  $$(select a.telegram_id from public.accounts a join public.site_users s on s.account_id = a.id where s.legacy_id = 'a5a5000000000001') is null$$);
-- Тапсырыс / конкурс / баптау / түбіртек / сессия
select pg_temp.ok('Ж20. Жаңа тапсырыс және конкурс',
  $$select public.a782_site_commit(gen_random_uuid(), '{"orders":[{"id":"ORD-4","rev":0,"doc":{"id":"ORD-4","userId":"a5a5000000000002","total":7}}],"giveaways":[{"id":"gw-3","rev":0,"doc":{"id":"gw-3","title":"Үш","participants":[]}}]}')$$);
select pg_temp.is_true('Ж21. Жаңалары массив басында (unshift реті сақталады)',
  $$public.a782_site_export() -> 'orders' -> 0 ->> 'id' = 'ORD-4' and public.a782_site_export() -> 'giveaways' -> 0 ->> 'id' = 'gw-3'
    and public.a782_site_export() -> 'orders' -> 3 ->> 'id' = 'ORD-1'$$);
select pg_temp.ok('Ж22. Конкурсқа қатысу (тек сол конкурс жолы)',
  $$select public.a782_site_commit(gen_random_uuid(), '{"giveaways":[{"id":"gw-new","rev":1,"doc":{"id":"gw-new","title":"Жаңа","participants":["a5a5000000000001","a5a5000000000002","a5a5000000000003"],"status":"open"}}]}')$$);
select pg_temp.ok('Ж23. Конкурс өшірілді (rev тексерілді)', $$select public.a782_site_commit(gen_random_uuid(), '{"giveaways":[{"id":"gw-3","rev":1,"doc":null}]}')$$);
select pg_temp.fails('Ж24. Ескі rev-пен баптау → 40001', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"wheelCost","rev":0,"value":2}]}')$$, '40001');
select pg_temp.ok('Ж25. Баптау жаңартылды және жаңа баптау қосылды', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"wheelCost","rev":1,"value":2},{"key":"newFlag","rev":0,"value":true}]}')$$);
select pg_temp.fails('Ж25а. rev жоқ/null → 22023 (қақтығыс тексерісі айналып өтілмейді)', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"wheelCost","value":3}]}')$$, '22023');
select pg_temp.fails('Ж25ә. rev null → 22023', $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000006","rev":null,"doc":{"id":"a5a5000000000006"}}]}')$$, '22023');
select pg_temp.fails('Ж25б. doc кілті жоқ → өшірілмейді (22023)', $$select public.a782_site_commit(gen_random_uuid(), '{"orders":[{"id":"ORD-1","rev":1}]}')$$, '22023');
select pg_temp.fails('Ж25в. value: null баптауды өшірмейді (тек delete: true)', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"newFlag","rev":1,"value":null}]}')$$, '22023');
select pg_temp.ok('Ж25г. delete: true баптауды өшіреді', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"newFlag","rev":1,"value":null,"delete":true}]}');
  select public.a782_site_commit(gen_random_uuid(), '{"settings":[{"key":"newFlag","rev":0,"value":true}]}')$$);
select pg_temp.fails('Ж25ғ. Құпия сөз хэші жоқ пайдаланушы жазылмайды', $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000009","rev":0,"doc":{"id":"a5a5000000000009","email":"nine@example.com","salt":"s"}}]}')$$, '23514');
reset role;
insert into public.accounts (telegram_id, legacy_site_id, display_name, email) values (999999990000510, 'a5a5000000000010', 'Ten', 'bot10@example.com');
set role service_role;
select pg_temp.fails('Ж25е. legacy id сәйкес аккаунттың басқа Telegram-ы ауыстырылмайды (23505)', $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000010","rev":0,"doc":{"id":"a5a5000000000010","email":"ten@example.com","salt":"s","pass":"00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000","telegramId":999999990000511}}]}')$$, '23505');
select pg_temp.ok('Ж25ж. legacy id сәйкес, Telegram сәйкес — қабылданады; бар email басылмайды', $$select public.a782_site_commit(gen_random_uuid(), '{"users":[{"id":"a5a5000000000010","rev":0,"doc":{"id":"a5a5000000000010","email":"ten@example.com","salt":"s","pass":"00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000","telegramId":999999990000510}}]}')$$);
select pg_temp.is_true('Ж25з. accounts.email өзгермеді', $$(select email from public.accounts where telegram_id = 999999990000510) = 'bot10@example.com'$$);
select pg_temp.fails('Ж25д. DATA:IMAGE (бас әріп) те тыйым салынған', $$select public.a782_site_commit(gen_random_uuid(), jsonb_build_object('users', jsonb_build_array(jsonb_build_object('id', 'a5a5000000000006', 'rev', 1,
     'doc', (select doc from public.site_users where legacy_id = 'a5a5000000000006') || '{"avatar":"DATA:IMAGE/png;base64,AAAA"}'))))$$, '23514');
select pg_temp.is_true('Ж26. Экспортта баптаулар жаңа', $$public.a782_site_export() -> 'wheelCost' = '2' and public.a782_site_export() -> 'newFlag' = 'true'$$);
select pg_temp.ok('Ж27. Жаңа түбіртек; сол түбіртек қайта (басқа commit) — қауіпсіз',
  $$select public.a782_site_commit(gen_random_uuid(), '{"spin_receipts":[{"key":"a5a5000000000003:rq-cccccccccccccccc","doc":{"index":0,"winId":"w3"}}]}');
    select public.a782_site_commit(gen_random_uuid(), '{"spin_receipts":[{"key":"a5a5000000000003:rq-cccccccccccccccc","doc":{"index":0,"winId":"w3"}}]}')$$);
select pg_temp.fails('Ж28. Түбіртекті өзгерту → 40001', $$select public.a782_site_commit(gen_random_uuid(), '{"spin_receipts":[{"key":"a5a5000000000003:rq-cccccccccccccccc","doc":{"index":1,"winId":"w9"}}]}')$$, '40001');
select pg_temp.ok('Ж29. Жаңа сессия жазылды, мерзімі өткені де',
  $$select public.a782_site_commit(gen_random_uuid(), '{"sessions":[{"key":"h:3333333333333333333333333333333333333333333333333333333333333333","doc":{"uid":"a5a5000000000003","exp":4102444800000}},{"key":"h:4444444444444444444444444444444444444444444444444444444444444444","doc":{"uid":"a5a5000000000003","exp":1000}}]}')$$);
select pg_temp.is_true('Ж30. Жүктеуде тек мерзімі өтпеген сессия; exp дәл қайтады',
  $$public.a782_site_load() -> 'doc' -> 'sessions' = '{"h:3333333333333333333333333333333333333333333333333333333333333333":{"uid":"a5a5000000000003","exp":4102444800000}}'$$);
select pg_temp.ok('Ж31. Сессия өшірілді (шығу)', $$select public.a782_site_commit(gen_random_uuid(), '{"sessions":[{"key":"h:3333333333333333333333333333333333333333333333333333333333333333","doc":null}]}')$$);
select pg_temp.is_true('Ж32. Шыққаннан кейін сессия жоқ', $$public.a782_site_load() -> 'doc' -> 'sessions' = '{}'$$);
insert into t_ids values ('f1', gen_random_uuid());
select pg_temp.is_true('Ж32а. Жетпеген жазуды жабу → cancelled; кейін жеткен сол жазу қолданылмайды',
  $$public.a782_site_commit_fence((select id from t_ids where k = 'f1')) = 'cancelled'
    and public.a782_site_commit((select id from t_ids where k = 'f1'), '{"settings":[{"key":"fenced","rev":0,"value":1}]}') ->> 'status' = 'duplicate'
    and not exists (select 1 from public.site_settings where key = 'fenced')$$);
select pg_temp.is_true('Ж32ә. Бұрын қолданылған жазуды жабу → applied (өзгеріссіз)', $$public.a782_site_commit_fence((select id from t_ids where k = 'c1')) = 'applied'
    and (select revision from public.site_users where legacy_id = 'a5a5000000000001') >= 2$$);
select pg_temp.fails('Ж33. Белгісіз өзгеріс түрі', $$select public.a782_site_commit(gen_random_uuid(), '{"everything":[]}')$$, '22023');
select pg_temp.fails('Ж34. Бос жазу', $$select public.a782_site_commit(gen_random_uuid(), '{}')$$, '22023');
select pg_temp.fails('Ж35. Қате сессия кілті (ашық токен) жазылмайды', $$select public.a782_site_commit(gen_random_uuid(), '{"sessions":[{"key":"plain-token","doc":{"uid":"a5a5000000000003","exp":4102444800000}}]}')$$, '23514');
select pg_temp.is_true('Ж36. Бұрынғы деректер жоғалмады: ұтыс, купон, VIP, кітапхана, белгісіз өріс',
  $$(select doc -> 'wins' -> 0 ->> 'id' = 'w1' and doc -> 'codes' ? 'CP-AAAAAA' and doc -> 'vip' ->> 'tier' = 'VIP-PLUS' and jsonb_array_length(doc -> 'library') = 1
      from public.site_users where legacy_id = 'a5a5000000000001')
    and (select doc -> 'unknownExtra' = '{"keep":[1,2,3]}' from public.site_users where legacy_id = 'a5a5000000000003')$$);

reset role;

-- ---------- Қ. Қауіпсіздік ----------
select pg_temp.denied('Қ1. anon жаза алмайды', 'anon', $$select public.a782_site_commit(gen_random_uuid(), '{"settings":[]}')$$);
select pg_temp.denied('Қ2. authenticated жүктей алмайды', 'authenticated', $$select public.a782_site_load()$$);
select pg_temp.denied('Қ3. anon импорттай алмайды', 'anon', $$select public.a782_site_import('{}', repeat('a', 64))$$);
select pg_temp.denied('Қ4. anon site_users оқи алмайды', 'anon', $$select * from public.site_users$$);
select pg_temp.denied('Қ5. authenticated сессия кестесін оқи алмайды', 'authenticated', $$select * from public.site_sessions$$);
select pg_temp.denied('Қ6. service_role түбіртекті өзгерте алмайды', 'service_role', $$update public.site_spin_receipts set doc = '{}'$$);
select pg_temp.denied('Қ7. service_role пайдаланушыны өшіре алмайды', 'service_role', $$delete from public.site_users$$);
select pg_temp.denied('Қ8. service_role импорт манифесін өзгерте алмайды', 'service_role', $$delete from public.site_import_manifest$$);
select pg_temp.is_true('Қ10. site-media bucket: ашық оқу, 1 МБ, тек PNG/JPEG/WebP', $$exists (select 1 from storage.buckets where id = 'site-media' and public and file_size_limit = 1048576
  and allowed_mime_types @> array['image/png','image/jpeg','image/webp'] and cardinality(allowed_mime_types) = 3)$$);
select pg_temp.is_true('Қ9. 8 кестеде RLS қосулы', $$(select count(*) from pg_class where relrowsecurity and relname in
  ('site_users','site_orders','site_giveaways','site_spin_receipts','site_sessions','site_settings','site_commits','site_import_manifest') and relnamespace = 'public'::regnamespace) = 8$$);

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
