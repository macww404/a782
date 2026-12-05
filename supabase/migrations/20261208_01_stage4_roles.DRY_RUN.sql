-- A782 DIGITAL — 4-кезең: СЫНАУ НҰСҚАСЫ (тесттер + ROLLBACK: ештеңе сақталмайды) — басқару рөлдері, басшы құқықтары, матч кестесі (тор), нәтиже дәлелі, хабарландыру кезегі.
-- Рөлдер өзгермейді: Owner, Guild Leader, Guild Deputy, Member (1-кезең). Бөлек турнир әкімшісі жоқ.
-- Бар функциялар қайта жазылмайды: тек басшы құқығын тексеретін бір жол қосылады (генератормен, түпнұсқадан).
-- Құқық әр шақыруда дерекқордан тексеріледі: басшы ауысса, ескі сессиямен де басқару бірден тоқтайды.
begin;

do $$
begin
  if to_regclass('public.tournament_matches') is null then
    raise exception '3-кезең қолданылмаған (tournament_matches жоқ)';
  end if;
  if to_regclass('public.guild_leader_permissions') is not null then
    raise exception '4-кезең бұрын қолданылған';
  end if;
end $$;

-- ---------- 1. Басшы құқықтары (Owner жеке қосады/өшіреді) ----------
create function public.a782_perm_keys()
returns text[]
language sql
immutable
set search_path = ''
as $$
  select array['edit_logo', 'edit_banner', 'edit_description', 'edit_color', 'members', 'applications',
               'deputy', 'tournaments', 'withdraw', 'match_reports', 'reschedule']::text[]
$$;

create table public.guild_leader_permissions (
  guild_id    uuid not null references public.guilds (id) on delete cascade,
  account_id  uuid not null references public.accounts (id) on delete cascade,
  perms       text[] not null default '{}',
  updated_by  uuid references public.accounts (id) on delete set null,
  updated_at  timestamptz not null default now(),
  primary key (guild_id, account_id),
  check (perms <@ array['edit_logo', 'edit_banner', 'edit_description', 'edit_color', 'members', 'applications',
                        'deputy', 'tournaments', 'withdraw', 'match_reports', 'reschedule']::text[])
);

-- Жазба жоқ болса — барлық құқық (бұрынғы мінез-құлық сақталады). Басшы болмаса — ешқандай құқық жоқ.
create function public.a782_leader_can(p_guild uuid, p_actor uuid, p_perm text)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (select 1 from public.guild_members m join public.accounts a on a.id = m.account_id
                  where m.guild_id = p_guild and m.account_id = p_actor and m.role = 'leader' and m.left_at is null and a.status = 'active')
     and coalesce((select p_perm = any (lp.perms) from public.guild_leader_permissions lp where lp.guild_id = p_guild and lp.account_id = p_actor), true)
$$;

create function public.a782_require_perm(p_guild uuid, p_actor uuid, p_actor_kind text, p_perm text)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if p_perm is null or not (p_perm = any (public.a782_perm_keys())) then
    raise exception 'Құқық атауы дұрыс емес' using errcode = '22023';
  end if;
  if p_actor_kind = 'owner' then return; end if;
  if p_actor_kind <> 'guild_leader' or not public.a782_leader_can(p_guild, p_actor, p_perm) then
    raise exception 'Рұқсат жоқ: Owner бұл құқықты бермеген (%)', p_perm using errcode = '42501';
  end if;
end;
$$;

-- Басшы ауысқанда Owner шектеуі жаңа басшыға көшеді (шектеу гильдия басшылығына тиесілі; Owner кез келген уақытта өзгертеді)
create function public.a782_leader_perms_reset()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_src uuid;
begin
  -- Шектеу адамға емес, гильдия басшылығына тиесілі: басшылық ауысқанда жаңа басшыға көшеді
  -- (балама аккаунтқа беру арқылы Owner шектеуін айналып өтуге болмайды). Owner кейін өзгерте алады.
  -- Ескі басшының жазбасы оның басшы емес кезінде ешқандай құқық бермейді (a782_leader_can басшы рөлін тексереді).
  if new.role = 'leader' and new.left_at is null and (old.role <> 'leader' or old.left_at is not null) then
    select account_id into v_src from public.guild_leader_permissions
     where guild_id = new.guild_id order by updated_at desc, account_id limit 1;
    if v_src is not null then
      delete from public.guild_leader_permissions where guild_id = new.guild_id and account_id <> v_src;
      update public.guild_leader_permissions set account_id = new.account_id where guild_id = new.guild_id and account_id = v_src;
    end if;
  end if;
  return new;
end;
$$;
create trigger guild_members_leader_perms_reset after update of role, left_at on public.guild_members
  for each row execute function public.a782_leader_perms_reset();

create function public.a782_leader_permissions(p_guild uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'leader', (select m.account_id from public.guild_members m where m.guild_id = p_guild and m.role = 'leader' and m.left_at is null),
    'custom', exists (select 1 from public.guild_leader_permissions lp join public.guild_members m on m.guild_id = lp.guild_id and m.account_id = lp.account_id
                       where lp.guild_id = p_guild and m.role = 'leader' and m.left_at is null),
    'perms', coalesce((select to_jsonb(lp.perms) from public.guild_leader_permissions lp join public.guild_members m on m.guild_id = lp.guild_id and m.account_id = lp.account_id
                        where lp.guild_id = p_guild and m.role = 'leader' and m.left_at is null), to_jsonb(public.a782_perm_keys())),
    'all', to_jsonb(public.a782_perm_keys()))
$$;

create function public.a782_admin_set_leader_perms(p_actor uuid, p_guild uuid, p_perms text[])
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_leader uuid;
  v_old text[];
begin
  if p_perms is null or not (p_perms <@ public.a782_perm_keys()) then
    raise exception 'Белгісіз құқық' using errcode = '22023';
  end if;
  perform 1 from public.guilds where id = p_guild for update;
  if not found then raise exception 'Гильдия табылмады' using errcode = 'P0002'; end if;
  select account_id into v_leader from public.guild_members where guild_id = p_guild and role = 'leader' and left_at is null;
  if v_leader is null then raise exception 'Гильдияның басшысы жоқ' using errcode = 'P0001'; end if;
  select perms into v_old from public.guild_leader_permissions where guild_id = p_guild and account_id = v_leader;
  insert into public.guild_leader_permissions (guild_id, account_id, perms, updated_by, updated_at)
  values (p_guild, v_leader, (select coalesce(array_agg(distinct x order by x), '{}') from unnest(p_perms) x), p_actor, now())
  on conflict (guild_id, account_id) do update set perms = excluded.perms, updated_by = excluded.updated_by, updated_at = now();
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'guild.leader_permissions', 'guild', p_guild::text,
          jsonb_build_object('leader', v_leader, 'from', coalesce(to_jsonb(v_old), '"all"'::jsonb), 'to', to_jsonb(p_perms)));
end;
$$;

-- Owner: расталған (Telegram байланысқан, белсенді) аккаунтты басшы етеді және құқықтарын бірге сақтайды.
-- Username тек іздеу үшін; мұнда тек тұрақты account_id (оның telegram_id-і міндетті).
create function public.a782_admin_assign_leader(p_actor uuid, p_guild uuid, p_account uuid, p_perms text[], p_reason text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if p_perms is null or not (p_perms <@ public.a782_perm_keys()) then
    raise exception 'Белгісіз құқық' using errcode = '22023';
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Себеп керек' using errcode = '22023'; end if;
  perform 1 from public.guilds g where g.id = p_guild for update;
  if not found then raise exception 'Гильдия табылмады' using errcode = 'P0002'; end if;
  if exists (select 1 from public.guilds g where g.id = p_guild and g.status = 'archived') then
    raise exception 'Гильдия архивте' using errcode = 'P0001';
  end if;
  perform 1 from public.accounts a where a.id = p_account and a.status = 'active' and a.telegram_id is not null for share;
  if not found then
    raise exception 'Аккаунт расталмаған: адам алдымен ботта /login арқылы сайтқа кіруі керек' using errcode = 'P0001';
  end if;
  if not exists (select 1 from public.guild_members m where m.guild_id = p_guild and m.account_id = p_account and m.left_at is null) then
    insert into public.guild_members (guild_id, account_id, role) values (p_guild, p_account, 'member');
  end if;
  if not exists (select 1 from public.guild_members m where m.guild_id = p_guild and m.account_id = p_account and m.role = 'leader' and m.left_at is null) then
    perform public.a782_transfer_guild_leadership(p_guild, p_account, p_actor, 'owner', p_reason);
  end if;
  perform public.a782_admin_set_leader_perms(p_actor, p_guild, p_perms);
  perform public.a782_notify_leader(p_guild, 'leader.assigned', jsonb_build_object('perms', to_jsonb(p_perms)));
end;
$$;

-- Owner: аккаунтты тұрақты Telegram ID бойынша табу (бот username-ді өзі ID-ге айналдырады)
create function public.a782_admin_account_by_telegram(p_telegram_id bigint)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object('id', a.id, 'display_name', a.display_name, 'status', a.status,
           'guilds', coalesce((select jsonb_agg(jsonb_build_object('guild', g.name, 'slug', g.slug, 'game', g.game, 'role', m.role) order by g.game)
                                 from public.guild_members m join public.guilds g on g.id = m.guild_id where m.account_id = a.id and m.left_at is null), '[]'::jsonb))
    from public.accounts a where a.telegram_id = p_telegram_id
$$;

-- Owner: соңғы әрекеттер тарихы (гильдия / турнир / құқық)
create function public.a782_admin_audit_recent(p_limit integer, p_guild uuid default null)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(x order by x->>'at' desc), '[]'::jsonb) from (
    select jsonb_build_object('at', l.created_at, 'kind', l.actor_kind, 'action', l.action, 'entity', l.entity_type, 'id', l.entity_id,
             'actor', (select a.display_name from public.accounts a where a.id = l.actor_account_id), 'details', l.details) x
      from public.audit_log l
     where (l.entity_type in ('guild', 'tournament', 'rating_formula', 'fixture') or l.action like 'guild.%')
       and (p_guild is null or l.entity_id = p_guild::text)
     order by l.created_at desc, l.id desc
     limit least(greatest(coalesce(p_limit, 20), 1), 50)) s
$$;

-- ---------- 2. Хабарландыру кезегі (бот жібереді; сайт пен бот бір дерекқорда) ----------
create table public.a782_notifications (
  id           bigint generated always as identity primary key,
  account_id   uuid not null references public.accounts (id) on delete cascade,
  telegram_id  bigint not null,
  kind         text not null check (kind in ('fixture.new', 'fixture.time', 'fixture.soon', 'fixture.result', 'leader.assigned', 'leader.permissions',
                                             'fixture.disputed', 'fixture.review', 'guild.sanction')),
  payload      jsonb not null default '{}'::jsonb,
  created_at   timestamptz not null default now(),
  next_at      timestamptz not null default now(),
  attempts     integer not null default 0,
  sent_at      timestamptz,
  state        text not null default 'pending' check (state in ('pending', 'sent', 'failed')),
  last_error   text
);
create index a782_notifications_due_idx on public.a782_notifications (next_at) where state = 'pending';

-- Гильдияның қазіргі басшысына (Telegram байланысқан болса) хабар
create function public.a782_notify_leader(p_guild uuid, p_kind text, p_payload jsonb)
returns void
language sql
set search_path = ''
as $$
  insert into public.a782_notifications (account_id, telegram_id, kind, payload)
  select a.id, a.telegram_id, p_kind, coalesce(p_payload, '{}'::jsonb) || jsonb_build_object('guild', g.name)
    from public.guild_members m join public.accounts a on a.id = m.account_id join public.guilds g on g.id = m.guild_id
   where m.guild_id = p_guild and m.role = 'leader' and m.left_at is null and a.status = 'active' and a.telegram_id is not null
$$;

create function public.a782_notifications_claim(p_limit integer)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare v jsonb;
begin
  if p_limit is null or p_limit < 1 or p_limit > 100 then raise exception 'Шек 1–100' using errcode = '22023'; end if;
  update public.a782_notifications set state = 'failed', last_error = coalesce(last_error, 'lease expired')
   where state = 'pending' and attempts >= 5 and next_at <= now();
  update public.a782_notifications n set state = 'failed', last_error = 'not_leader'
   where n.state = 'pending' and n.next_at <= now()
     and not exists (select 1 from public.guild_members m join public.guilds g on g.id = m.guild_id join public.accounts a on a.id = m.account_id
                      where m.account_id = n.account_id and m.role = 'leader' and m.left_at is null and a.status = 'active' and a.telegram_id = n.telegram_id
                        and (n.payload->>'guild' is null or g.name = n.payload->>'guild'));
  with due as (
    select id from public.a782_notifications where state = 'pending' and next_at <= now()
     order by next_at limit p_limit for update skip locked
  ), upd as (
    update public.a782_notifications n set attempts = n.attempts + 1, next_at = now() + interval '5 minutes'
      from due where n.id = due.id
    returning n.id, n.telegram_id, n.kind, n.payload, n.attempts
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'telegram_id', telegram_id, 'kind', kind, 'payload', payload, 'attempt', attempts) order by id), '[]'::jsonb) into v from upd;
  return v;
end;
$$;

create function public.a782_notifications_result(p_id bigint, p_attempt integer, p_ok boolean, p_error text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if p_id is null or p_ok is null or p_attempt is null then raise exception 'Дерек жетіспейді' using errcode = '22023'; end if;
  -- Тек осы талпыныстың иесі нәтиже жаза алады (ескі жұмысшы жаңа талпынысты өзгертпейді)
  update public.a782_notifications
     set state = case when p_ok then 'sent' when attempts >= 5 then 'failed' else 'pending' end,
         sent_at = case when p_ok then now() end,
         last_error = case when p_ok then null else left(coalesce(p_error, 'unknown'), 300) end,
         next_at = case when p_ok then next_at else now() + make_interval(mins => power(2, least(attempts, 6))::int) end
   where id = p_id and attempts = p_attempt and state = 'pending';
end;
$$;

-- ---------- 3. Матч кестесі (турнир торы), нәтиже есебі мен дәлел, уақыт өзгерту өтінімі ----------
create table public.tournament_fixtures (
  id             uuid primary key default gen_random_uuid(),
  tournament_id  uuid not null,
  game           text not null,
  round          text not null default '' check (length(round) <= 60),
  guild_a        uuid not null,
  guild_b        uuid not null,
  scheduled_at   timestamptz,
  status         text not null default 'scheduled' check (status in ('scheduled', 'confirmed', 'cancelled')),
  match_id       uuid unique references public.tournament_matches (id) on delete restrict,
  reminded_at    timestamptz,
  created_by     uuid references public.accounts (id) on delete set null,
  created_at     timestamptz not null default now(),
  bracket_round  smallint check (bracket_round between 1 and 6),
  bracket_slot   smallint check (bracket_slot between 0 and 31),
  -- Екі басшы есебінің күйі: open (есеп жоқ/біреу), awaiting_owner (сәйкес), disputed (сәйкес емес), evidence_requested (Owner қосымша дәлел сұрады)
  review         text not null default 'open' check (review in ('open', 'awaiting_owner', 'disputed', 'evidence_requested')),
  review_note    text not null default '' check (length(review_note) <= 500),
  require_video  boolean not null default false,  -- финал сияқты маңызды матчта видео/стрим жазбасы міндетті
  owner_alert    boolean not null default false,  -- Owner-ге Telegram хабары кезекте (дау не жаңа дәлел)
  check (guild_a <> guild_b),
  check ((status = 'confirmed') = (match_id is not null)),
  check ((bracket_round is null) = (bracket_slot is null)),
  check (bracket_slot < greatest(2, 32 >> (bracket_round - 1))),  -- соңғы турда 1-слот = үшінші орын матчы
  foreign key (tournament_id, game) references public.tournaments (id, game) on update cascade on delete restrict,
  foreign key (guild_a, game) references public.guilds (id, game) on update cascade on delete restrict,
  foreign key (guild_b, game) references public.guilds (id, game) on update cascade on delete restrict
);
create index tournament_fixtures_t_idx on public.tournament_fixtures (tournament_id, scheduled_at);
create unique index tournament_fixtures_bracket_key on public.tournament_fixtures (tournament_id, bracket_round, bracket_slot)
  where bracket_round is not null and status <> 'cancelled';

-- Плей-офф торы (Single Elimination): турнирге біреу, өлшемі 4/8/16/32/64
create table public.tournament_brackets (
  tournament_id  uuid primary key references public.tournaments (id) on delete restrict,
  size           smallint not null check (size in (4, 8, 16, 32, 64)),
  byes           jsonb not null default '[]'::jsonb check (jsonb_typeof(byes) = 'array'),  -- [{slot, guild}]: 1-турда қарсыласы жоқ орын (ұпай берілмейді)
  created_by     uuid references public.accounts (id) on delete set null,
  created_at     timestamptz not null default now()
);

-- Турнир мерзімдері (Owner алдын ала өзгертеді; басталғаннан кейін тек себебімен). Автоматты техникалық жеңіс жоқ — шешімді Owner қабылдайды.
alter table public.tournaments
  add column late_wait_minutes integer not null default 15 check (late_wait_minutes between 0 and 120),
  add column report_deadline_minutes integer not null default 60 check (report_deadline_minutes between 10 and 1440);

-- Owner қолмен енгізген матч: бір сұраныс кілті — бір матч (қайта жіберу екі рет жазбайды).
-- technical: шеттетуден туған техникалық нәтиже (ойналмаған) — рейтинг ұпайы берілмейді.
alter table public.tournament_matches
  add column request_id uuid,
  add column technical boolean not null default false,
  -- Қайта ойын: бастапқы матч тізімнен алынады (толық жолы аудитте сақталады), жаңасы оған replay_of арқылы байланады.
  -- Сондықтан бір ойын рейтингте, статистикада және кестеде тек бір рет саналады.
  add column replay_of uuid,
  add column replay_reason text,
  add constraint tournament_matches_replay_reason check ((replay_of is null) = (replay_reason is null) and (replay_reason is null or length(btrim(replay_reason)) between 5 and 500));
create unique index tournament_matches_request_key on public.tournament_matches (request_id) where request_id is not null;
create unique index tournament_matches_replay_key on public.tournament_matches (replay_of) where replay_of is not null;

create table public.fixture_reports (
  id            uuid primary key default gen_random_uuid(),
  fixture_id    uuid not null references public.tournament_fixtures (id) on delete cascade,
  guild_id      uuid not null references public.guilds (id) on delete restrict,
  score_a       integer not null check (score_a between 0 and 999),
  score_b       integer not null check (score_b between 0 and 999),
  proof_url     text not null check (length(proof_url) between 12 and 500 and proof_url ~ '^https://[^\s<>"'']+$'),
  proof_kind    text not null default 'screenshot' check (proof_kind in ('screenshot', 'video', 'stream')),
  note          text not null default '' check (length(note) <= 500),
  status        text not null default 'pending' check (status in ('pending', 'accepted', 'rejected')),
  submitted_by  uuid not null references public.accounts (id) on delete restrict,
  created_at    timestamptz not null default now(),
  decided_at    timestamptz,
  decided_by    uuid references public.accounts (id) on delete set null
);
create unique index fixture_reports_one_pending on public.fixture_reports (fixture_id, guild_id) where status = 'pending';

-- Қосымша дәлел (Owner сұрағанда не басшы өзі қосады). Тек қосылады: өзгерту/өшіру жоқ.
create table public.fixture_evidence (
  id            uuid primary key default gen_random_uuid(),
  fixture_id    uuid not null references public.tournament_fixtures (id) on delete restrict,
  guild_id      uuid not null references public.guilds (id) on delete restrict,
  url           text not null check (length(url) between 12 and 500 and url ~ '^https://[^\s<>"'']+$'),
  kind          text not null check (kind in ('screenshot', 'video', 'stream')),
  note          text not null default '' check (length(note) <= 500),
  submitted_by  uuid not null references public.accounts (id) on delete restrict,
  created_at    timestamptz not null default now()
);
create index fixture_evidence_fx_idx on public.fixture_evidence (fixture_id, created_at);

-- Owner жазасы: ескерту не турнирден шеттету. Тек қосылады.
create table public.guild_sanctions (
  id             uuid primary key default gen_random_uuid(),
  tournament_id  uuid not null references public.tournaments (id) on delete restrict,
  guild_id       uuid not null references public.guilds (id) on delete restrict,
  fixture_id     uuid references public.tournament_fixtures (id) on delete restrict,
  kind           text not null check (kind in ('warning', 'disqualify')),
  reason         text not null check (length(btrim(reason)) between 5 and 500),
  created_by     uuid references public.accounts (id) on delete set null,
  created_at     timestamptz not null default now()
);
create index guild_sanctions_t_idx on public.guild_sanctions (tournament_id, guild_id);
create unique index guild_sanctions_one_dq on public.guild_sanctions (tournament_id, guild_id) where kind = 'disqualify';

-- Есеп пен дәлел жасырын өзгертілмейді және өшірілмейді (тек есеп күйін Owner шешімі өзгертеді)
create function public.a782_integrity_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'Есеп, дәлел және шешім өшірілмейді (%)', tg_table_name using errcode = '42501';
  end if;
  if tg_table_name <> 'fixture_reports' then
    raise exception 'Есеп, дәлел және шешім өзгертілмейді (%)', tg_table_name using errcode = '42501';
  end if;
  if (new.fixture_id, new.guild_id, new.score_a, new.score_b, new.proof_url, new.proof_kind, new.note, new.submitted_by, new.created_at)
         is not distinct from (old.fixture_id, old.guild_id, old.score_a, old.score_b, old.proof_url, old.proof_kind, old.note, old.submitted_by, old.created_at) then
    return new;
  end if;
  raise exception 'Есеп, дәлел және шешім өзгертілмейді (%)', tg_table_name using errcode = '42501';
end;
$$;
create trigger fixture_reports_immutable before update or delete on public.fixture_reports for each row execute function public.a782_integrity_guard();
create trigger fixture_evidence_immutable before update or delete on public.fixture_evidence for each row execute function public.a782_integrity_guard();
create trigger guild_sanctions_immutable before update or delete on public.guild_sanctions for each row execute function public.a782_integrity_guard();

create table public.fixture_time_requests (
  id            uuid primary key default gen_random_uuid(),
  fixture_id    uuid not null references public.tournament_fixtures (id) on delete cascade,
  guild_id      uuid not null references public.guilds (id) on delete restrict,
  proposed_at   timestamptz not null,
  reason        text not null check (length(btrim(reason)) between 3 and 300),
  status        text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'closed')),
  requested_by  uuid not null references public.accounts (id) on delete restrict,
  created_at    timestamptz not null default now(),
  decided_at    timestamptz,
  decided_by    uuid references public.accounts (id) on delete set null
);
create unique index fixture_time_requests_one_pending on public.fixture_time_requests (fixture_id, guild_id) where status = 'pending';

-- Owner: торға матч қосу (екі гильдия да осы турнирге қабылданған, бір ойын). Екі басшыға «жаңа қарсылас».
create function public.a782_admin_create_fixture(p_actor uuid, p_tournament uuid, p_guild_a uuid, p_guild_b uuid, p_round text, p_at timestamptz)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  t record;
  v_id uuid;
begin
  if p_guild_a is null or p_guild_b is null or p_guild_a = p_guild_b then raise exception 'Екі түрлі гильдия керек' using errcode = '22023'; end if;
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status <> 'ongoing' then raise exception 'Матчты тек жүріп жатқан турнирде құруға болады' using errcode = 'P0001'; end if;
  if (select count(*) from public.tournament_registrations r where r.tournament_id = p_tournament and r.status = 'approved' and r.guild_id in (p_guild_a, p_guild_b)) <> 2 then
    raise exception 'Екі гильдия да осы турнирге қабылданған болуы керек' using errcode = '23514';
  end if;
  insert into public.tournament_fixtures (tournament_id, game, round, guild_a, guild_b, scheduled_at, created_by)
  values (p_tournament, t.game, left(btrim(coalesce(p_round, '')), 60), p_guild_a, p_guild_b, p_at, p_actor) returning id into v_id;
  perform public.a782_notify_leader(p_guild_a, 'fixture.new', jsonb_build_object('tournament', t.title, 'opponent', (select name from public.guilds where id = p_guild_b), 'at', p_at, 'round', p_round));
  perform public.a782_notify_leader(p_guild_b, 'fixture.new', jsonb_build_object('tournament', t.title, 'opponent', (select name from public.guilds where id = p_guild_a), 'at', p_at, 'round', p_round));
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.fixture', 'tournament', p_tournament::text, jsonb_build_object('fixture', v_id, 'a', p_guild_a, 'b', p_guild_b, 'at', p_at));
  return v_id;
end;
$$;

-- Раунд атауы: соңынан санағанда Финал, 1/2, 1/4 ...
create function public.a782_bracket_round_name(p_size integer, p_round integer)
returns text
language sql
immutable
set search_path = ''
as $$
  select case (p_size >> p_round) when 1 then 'Финал' when 2 then '1/2 финал' when 4 then '1/4 финал' else '1/' || (p_size >> p_round) || ' финал' end
$$;

-- Тордағы тур саны: 4 → 2, 8 → 3, ..., 64 → 6
create function public.a782_bracket_rounds(p_size integer)
returns integer
language sql
immutable
set search_path = ''
as $$
  select case p_size when 4 then 2 when 8 then 3 when 16 then 4 when 32 then 5 when 64 then 6 end
$$;

-- Тор орнының жеңімпазы: расталған матч не 1-турдағы BYE
create function public.a782_bracket_winner(p_tournament uuid, p_round integer, p_slot integer)
returns uuid
language sql
stable
set search_path = ''
as $$
  select coalesce(
    (select (b.e->>'guild')::uuid from public.tournament_brackets tb cross join jsonb_array_elements(tb.byes) b(e)
      where p_round = 1 and tb.tournament_id = p_tournament and (b.e->>'slot')::int = p_slot),
    (select case when m.score_a > m.score_b then x.guild_a else x.guild_b end
       from public.tournament_fixtures x join public.tournament_matches m on m.id = x.match_id
      where x.tournament_id = p_tournament and x.bracket_round = p_round and x.bracket_slot = p_slot and x.status = 'confirmed'))
$$;

-- Тор орнының жеңілгені (BYE-де жоқ)
create function public.a782_bracket_loser(p_tournament uuid, p_round integer, p_slot integer)
returns uuid
language sql
stable
set search_path = ''
as $$
  select case when m.score_a > m.score_b then x.guild_b else x.guild_a end
    from public.tournament_fixtures x join public.tournament_matches m on m.id = x.match_id
   where x.tournament_id = p_tournament and x.bracket_round = p_round and x.bracket_slot = p_slot and x.status = 'confirmed'
$$;

-- Ішкі: қатар орын шешілсе келесі тур матчы құрылады; жартылай финалдар шешілсе — финал және үшінші орын матчы.
-- Бірнеше рет шақыруға болады: бар матч қайта құрылмайды.
create function public.a782_bracket_try_advance(p_actor uuid, p_tournament uuid, p_round integer, p_slot integer)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_size int;
  v_last int;
  w1 uuid;
  w2 uuid;
  v_id uuid;
begin
  select size into v_size from public.tournament_brackets where tournament_id = p_tournament;
  if v_size is null then return; end if;
  v_last := public.a782_bracket_rounds(v_size);
  if p_round >= v_last then return; end if;
  w1 := public.a782_bracket_winner(p_tournament, p_round, p_slot & ~1);
  w2 := public.a782_bracket_winner(p_tournament, p_round, p_slot | 1);
  if w1 is not null and w2 is not null and not exists (select 1 from public.tournament_fixtures x where x.tournament_id = p_tournament
        and x.bracket_round = p_round + 1 and x.bracket_slot = p_slot / 2 and x.status <> 'cancelled') then
    v_id := public.a782_admin_create_fixture(p_actor, p_tournament, w1, w2, public.a782_bracket_round_name(v_size, p_round + 1), null);
    -- Финал: толық экран видеосы не стрим жазбасы әдепкіде міндетті (Owner өзгерте алады)
    update public.tournament_fixtures set bracket_round = p_round + 1, bracket_slot = p_slot / 2, require_video = (p_round + 1 = v_last) where id = v_id;
  end if;
  if p_round = v_last - 1 then
    w1 := public.a782_bracket_loser(p_tournament, p_round, 0);
    w2 := public.a782_bracket_loser(p_tournament, p_round, 1);
    if w1 is not null and w2 is not null and not exists (select 1 from public.tournament_fixtures x where x.tournament_id = p_tournament
          and x.bracket_round = v_last and x.bracket_slot = 1 and x.status <> 'cancelled') then
      if (select count(*) from public.tournament_registrations r where r.tournament_id = p_tournament and r.status = 'approved' and r.guild_id in (w1, w2)) = 2 then
        v_id := public.a782_admin_create_fixture(p_actor, p_tournament, w1, w2, 'Үшінші орын', null);
        update public.tournament_fixtures set bracket_round = v_last, bracket_slot = 1 where id = v_id;
      else
        -- Жартылай финалда жеңілгеннің бірі шеттетілген: үшінші орын матчсыз (ұпайсыз) қалғанына беріледі, Owner нәтижеде көрсетеді
        insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
        values (p_actor, 'owner', 'tournament.third_place_walkover', 'tournament', p_tournament::text, jsonb_build_object('a', w1, 'b', w2));
      end if;
    end if;
  end if;
end;
$$;

-- Owner: плей-офф торын құру (4–64 гильдия). Тор өлшемі — келесі 2-нің дәрежесі; жетпеген орын BYE болады.
-- BYE орындары екі жартыға тең таратылады (bit-reversal), BYE үшін ұпай берілмейді (матч жазылмайды).
-- Гильдиялар реті: әр 1-тур орнына кезекпен (BYE орнына — бір гильдия, қалғанына — екі).
create function public.a782_admin_create_bracket(p_actor uuid, p_tournament uuid, p_guilds uuid[], p_first_at timestamptz, p_gap_minutes integer)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  t record;
  n int := coalesce(cardinality(p_guilds), 0);
  v_size int := 4;
  v_bits int;
  v_byes int[] := '{}';
  v_bye_json jsonb := '[]'::jsonb;
  i int;
  b int;
  x int;
  r int;
  j int := 1;
  m int := 0;
  v_id uuid;
begin
  if n not between 4 and 64 then raise exception 'Торда 4–64 гильдия болуы керек' using errcode = '22023'; end if;
  if (select count(distinct g) from unnest(p_guilds) g where g is not null) <> n then raise exception 'Гильдиялар қайталанбауы керек' using errcode = '22023'; end if;
  if p_gap_minutes is null or p_gap_minutes not between 0 and 10080 then raise exception 'Аралық 0–10080 минут' using errcode = '22023'; end if;
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status <> 'ongoing' then raise exception 'Торды турнир басталғанда ғана құруға болады' using errcode = 'P0001'; end if;
  if exists (select 1 from public.tournament_brackets where tournament_id = p_tournament) then raise exception 'Бұл турнирде тор бар' using errcode = '23505'; end if;
  if (select count(*) from public.tournament_registrations r where r.tournament_id = p_tournament and r.status = 'approved' and r.guild_id = any (p_guilds)) <> n then
    raise exception 'Барлық гильдия осы турнирге қабылданған болуы керек' using errcode = '23514';
  end if;
  while v_size < n loop v_size := v_size * 2; end loop;
  v_bits := public.a782_bracket_rounds(v_size) - 1;
  for i in 0 .. v_size - n - 1 loop
    r := 0; x := i;
    for b in 1 .. v_bits loop r := (r << 1) | (x & 1); x := x >> 1; end loop;
    v_byes := v_byes || r;
  end loop;
  insert into public.tournament_brackets (tournament_id, size, created_by) values (p_tournament, v_size, p_actor);
  for i in 0 .. v_size / 2 - 1 loop
    if i = any (v_byes) then
      v_bye_json := v_bye_json || jsonb_build_array(jsonb_build_object('slot', i, 'guild', p_guilds[j]));
      j := j + 1;
    else
      v_id := public.a782_admin_create_fixture(p_actor, p_tournament, p_guilds[j], p_guilds[j + 1], public.a782_bracket_round_name(v_size, 1),
                                               p_first_at + make_interval(mins => p_gap_minutes * m));
      update public.tournament_fixtures set bracket_round = 1, bracket_slot = i where id = v_id;
      j := j + 2; m := m + 1;
    end if;
  end loop;
  update public.tournament_brackets set byes = v_bye_json where tournament_id = p_tournament;
  -- Қатар екі BYE болса, 2-тур матчы бірден құрылады
  foreach i in array v_byes loop
    perform public.a782_bracket_try_advance(p_actor, p_tournament, 1, i);
  end loop;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.bracket', 'tournament', p_tournament::text, jsonb_build_object('size', v_size, 'guilds', to_jsonb(p_guilds), 'byes', v_bye_json));
  return n;
end;
$$;

-- Owner: турнир мерзімдері. Басталғанға дейін еркін; жүріп жатқанда — тек себебімен (аудитке жазылады); аяқталғанда — өзгермейді.
create function public.a782_admin_set_tournament_timing(p_actor uuid, p_tournament uuid, p_late integer, p_deadline integer, p_reason text)
returns void
language plpgsql
set search_path = ''
as $$
declare
  t record;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if p_late is null or p_late not between 0 and 120 then raise exception 'Кешіккен гильдияны күту: 0–120 минут' using errcode = '22023'; end if;
  if p_deadline is null or p_deadline not between 10 and 1440 then raise exception 'Нәтиже жіберу мерзімі: 10–1440 минут' using errcode = '22023'; end if;
  if length(v_reason) > 500 then raise exception 'Себеп 500 таңбадан аспасын' using errcode = '22023'; end if;
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status in ('finished', 'cancelled') then raise exception 'Аяқталған турнирдің мерзімдері өзгермейді' using errcode = 'P0001'; end if;
  if t.status = 'ongoing' and length(v_reason) < 5 then
    raise exception 'Турнир басталған: мерзімді өзгерту себебін жазыңыз (кемі 5 таңба)' using errcode = '22023';
  end if;
  if t.late_wait_minutes = p_late and t.report_deadline_minutes = p_deadline then return; end if;
  update public.tournaments set late_wait_minutes = p_late, report_deadline_minutes = p_deadline, updated_at = now() where id = p_tournament;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.timing', 'tournament', p_tournament::text,
          jsonb_build_object('late_from', t.late_wait_minutes, 'late_to', p_late, 'deadline_from', t.report_deadline_minutes, 'deadline_to', p_deadline,
                             'status', t.status, 'reason', v_reason));
end;
$$;

-- Оқу: турнир мерзімдері мен BYE орындары (жария: slug бойынша, жоба жасырын; Owner: id бойынша)
create function public.a782_tournament_meta(p_slug text, p_tournament uuid default null)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object('late_wait_minutes', t.late_wait_minutes, 'report_deadline_minutes', t.report_deadline_minutes,
           'byes', (select coalesce(jsonb_agg(jsonb_build_object('slot', (e->>'slot')::int,
                              'guild', jsonb_build_object('id', g.id, 'slug', g.slug, 'name', g.name, 'logo_url', g.logo_url)) order by (e->>'slot')::int), '[]'::jsonb)
                      from public.tournament_brackets b cross join jsonb_array_elements(b.byes) e join public.guilds g on g.id = (e->>'guild')::uuid
                     where b.tournament_id = t.id))
    from public.tournaments t
   where case when p_tournament is not null then t.id = p_tournament else t.slug = p_slug and t.status <> 'draft' end
   limit 1
$$;

-- Owner: матчты қолмен енгізу, қайталанатын сұраныстан қорғалған. Бір кілт = бір матч:
-- қайта жіберілсе бар матч қайтарылады; кілт басқа деректермен қолданылса — қате. Құлып + бірегей индекс.
create function public.a782_admin_record_match_once(p_actor uuid, p_tournament uuid, p_guild_a uuid, p_guild_b uuid, p_score_a integer, p_score_b integer, p_round text, p_request_id uuid)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  m record;
  v_id uuid;
begin
  if p_request_id is null then raise exception 'Сұраныс кілті (requestId) керек' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('a782.match:' || p_request_id::text, 0));
  select * into m from public.tournament_matches where request_id = p_request_id;
  if found then
    if m.tournament_id is distinct from p_tournament or m.guild_a is distinct from p_guild_a or m.guild_b is distinct from p_guild_b
       or m.score_a is distinct from p_score_a or m.score_b is distinct from p_score_b
       or m.round is distinct from left(btrim(coalesce(p_round, '')), 60) then
      raise exception 'Бұл сұраныс кілті басқа матчқа қолданылған' using errcode = '23505';
    end if;
    return jsonb_build_object('id', m.id, 'replayed', true);
  end if;
  -- Тор не матч кестесі қатар құрылып жатса да қайшылық болмасын: турнир алдымен құлыпталады
  perform 1 from public.tournaments where id = p_tournament for update;
  if exists (select 1 from public.tournament_brackets b where b.tournament_id = p_tournament) then
    raise exception 'Торы бар турнирде нәтиже тек матч кестесі арқылы расталады' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.tournament_fixtures x where x.tournament_id = p_tournament and x.status = 'scheduled'
              and ((x.guild_a = p_guild_a and x.guild_b = p_guild_b) or (x.guild_a = p_guild_b and x.guild_b = p_guild_a))) then
    raise exception 'Бұл жұптың жоспарланған матчы бар: нәтижені сол матч арқылы растаңыз' using errcode = 'P0001';
  end if;
  -- Бұл жұптың осы турнирде матчы бар болса, қолмен екінші рет жазылмайды (тур атауына қарамай).
  -- Заңды қайта ойын — тек «Қайта ойын» әрекеті (a782_admin_record_replay: себеп, бастапқы матчпен байланыс, аудит).
  -- Жаңа кездесу (мысалы, екі айналымды турнир) — матч кестесі арқылы.
  if exists (select 1 from public.tournament_matches x where x.tournament_id = p_tournament
              and ((x.guild_a = p_guild_a and x.guild_b = p_guild_b) or (x.guild_a = p_guild_b and x.guild_b = p_guild_a))) then
    raise exception 'Бұл жұптың матчы бұрын жазылған. Қайта ойын болса — «Қайта ойын» әрекеті (себебімен); жаңа кездесу болса — матч кестесі арқылы' using errcode = '23505';
  end if;
  v_id := public.a782_admin_record_match(p_actor, p_tournament, p_guild_a, p_guild_b, p_score_a, p_score_b, p_round);
  update public.tournament_matches set request_id = p_request_id where id = v_id;
  return jsonb_build_object('id', v_id, 'replayed', false);
end;
$$;

-- Owner: қолмен енгізілген матчтың қайта ойыны. Бастапқы матч тізімнен алынады (толық жолы аудитке жазылады),
-- жаңа матч replay_of арқылы оған байланады. Бір ойын рейтингте бір рет қана саналады.
create function public.a782_admin_record_replay(p_actor uuid, p_match uuid, p_score_a integer, p_score_b integer, p_reason text, p_request_id uuid)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  m record;
  v_t uuid;
  v_id uuid;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if p_request_id is null then raise exception 'Сұраныс кілті (requestId) керек' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('a782.match:' || p_request_id::text, 0));
  select * into m from public.tournament_matches where request_id = p_request_id;
  if found then
    if m.replay_of is distinct from p_match or m.score_a is distinct from p_score_a or m.score_b is distinct from p_score_b
       or m.replay_reason is distinct from v_reason then
      raise exception 'Бұл сұраныс кілті басқа матчқа қолданылған' using errcode = '23505';
    end if;
    return jsonb_build_object('id', m.id, 'replayed', true);
  end if;
  if length(v_reason) not between 5 and 500 then raise exception 'Қайта ойын себебін жазыңыз (5–500 таңба)' using errcode = '22023'; end if;
  select tournament_id into v_t from public.tournament_matches where id = p_match;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  perform 1 from public.tournaments where id = v_t and status = 'ongoing' for update;
  if not found then raise exception 'Қайта ойын тек жүріп жатқан турнирде' using errcode = 'P0001'; end if;
  select * into m from public.tournament_matches where id = p_match for update;
  if not found then raise exception 'Матч бұрын ауыстырылған не өшірілген: тізімді жаңартыңыз' using errcode = 'P0002'; end if;
  if m.technical then raise exception 'Техникалық нәтиже қайта ойналмайды' using errcode = 'P0001'; end if;
  if exists (select 1 from public.tournament_fixtures fx where fx.match_id = p_match) then
    raise exception 'Матч кестесі арқылы расталған нәтиже «Түзету» әрекетімен өзгертіледі' using errcode = 'P0001';
  end if;
  delete from public.tournament_matches where id = p_match;
  v_id := public.a782_admin_record_match(p_actor, m.tournament_id, m.guild_a, m.guild_b, p_score_a, p_score_b, m.round);
  update public.tournament_matches set request_id = p_request_id, replay_of = p_match, replay_reason = v_reason where id = v_id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.match_replay', 'tournament', m.tournament_id::text,
          jsonb_build_object('original', to_jsonb(m), 'replay', v_id, 'score_a', p_score_a, 'score_b', p_score_b, 'reason', v_reason));
  return jsonb_build_object('id', v_id, 'replayed', false);
end;
$$;

-- Жұмысшы (сағатына бір рет): Storage-тегі иесіз файлдарды тазалау кезегіне қосады.
-- Тек: guild-media bucket, гильдия файлының пішімі, кемінде p_min_age_minutes (≥ 60) бұрын жүктелген,
-- ешбір гильдияның логотипі/баннері емес, кезекте жоқ. Өшіруді жұмысшы жасайды; claim қолданыстағы файлды тағы тексереді.
-- Қайта шақыру қауіпсіз (кезекте бар файл қайта қосылмайды).
create function public.a782_media_orphans_enqueue(p_min_age_minutes integer)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  v_n integer;
begin
  if p_min_age_minutes is null or p_min_age_minutes < 60 or p_min_age_minutes > 10080 then
    raise exception 'Жас шегі 60–10080 минут' using errcode = '22023';
  end if;
  insert into public.guild_media_cleanup (object_path, reason, next_attempt_at)
  select o.name, 'uncertain', now()
    from storage.objects o
   where o.bucket_id = 'guild-media'
     and o.created_at < now() - make_interval(mins => p_min_age_minutes)
     and o.name ~ '^guilds/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/(logo|banner)-[a-f0-9]{16,64}\.(png|jpg|webp)$'
     and not exists (select 1 from public.guilds g
                      where right(split_part(split_part(g.logo_url, '#', 1), '?', 1), length(o.name) + 1) = '/' || o.name
                         or right(split_part(split_part(g.banner_url, '#', 1), '?', 1), length(o.name) + 1) = '/' || o.name
                         or position(o.name in coalesce(g.logo_url, '') || ' ' || coalesce(g.banner_url, '')) > 0)
     and not exists (select 1 from public.guild_media_cleanup c where c.object_path = o.name)
  on conflict (object_path) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;

-- Owner: матч уақытын өзгерту (екі басшыға хабар; күтіп тұрған уақыт өтінімдері жабылады)
create function public.a782_admin_reschedule_fixture(p_actor uuid, p_fixture uuid, p_at timestamptz)
returns void
language plpgsql
set search_path = ''
as $$
declare
  f record;
  v_title text;
  v_status text;
begin
  if p_at is null then raise exception 'Уақыт керек' using errcode = '22023'; end if;
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  select title, status into v_title, v_status from public.tournaments where id = f.tournament_id for update;
  if v_status <> 'ongoing' then raise exception 'Уақытты тек жүріп жатқан турнирде өзгертуге болады' using errcode = 'P0001'; end if;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if f.status <> 'scheduled' then raise exception 'Тек жоспарланған матчтың уақыты өзгереді' using errcode = 'P0001'; end if;
  update public.tournament_fixtures set scheduled_at = p_at, reminded_at = null where id = p_fixture;
  update public.fixture_time_requests set status = 'closed', decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
  perform public.a782_notify_leader(g, 'fixture.time', jsonb_build_object('tournament', v_title, 'from', f.scheduled_at, 'at', p_at, 'round', f.round))
     from unnest(array[f.guild_a, f.guild_b]) g;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.fixture_time', 'tournament', f.tournament_id::text, jsonb_build_object('fixture', p_fixture, 'from', f.scheduled_at, 'to', p_at));
end;
$$;

-- Ішкі: екі басшының күтудегі есебіне қарай review күйі. Owner қосымша дәлел сұраған болса, шешімге дейін сақталады.
create function public.a782_fixture_review_refresh(p_fixture uuid)
returns text
language plpgsql
set search_path = ''
as $$
declare
  v text;
begin
  update public.tournament_fixtures fx set review = case
      when fx.review = 'evidence_requested' then 'evidence_requested'
      when (select count(distinct r.guild_id) from public.fixture_reports r where r.fixture_id = fx.id and r.status = 'pending') < 2 then 'open'
      when (select count(distinct (r.score_a, r.score_b)) from public.fixture_reports r where r.fixture_id = fx.id and r.status = 'pending') = 1 then 'awaiting_owner'
      else 'disputed' end
   where fx.id = p_fixture
  returning fx.review into v;
  return v;
end;
$$;

-- Басшы: өз гильдиясының матч нәтижесі + дәлел (скриншот/видео сілтемесі). Түпкілікті растау — тек Owner.
create function public.a782_submit_fixture_report(p_actor uuid, p_actor_kind text, p_fixture uuid, p_guild uuid, p_score_a integer, p_score_b integer, p_proof_url text, p_note text,
                                                  p_proof_kind text default 'screenshot')
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f record;
  v_id uuid;
  v_review text;
  v_first timestamptz;
begin
  if p_actor_kind <> 'guild_leader' then raise exception 'Есепті тек гильдия басшысы жібереді' using errcode = '42501'; end if;
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit');
  perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, 'match_reports');
  -- Құлыптау реті растаумен бірдей: алдымен турнир, сосын матч (deadlock болмайды)
  perform 1 from public.tournaments t where t.id = (select x.tournament_id from public.tournament_fixtures x where x.id = p_fixture) for share;
  select fx.*, t.status as t_status into f from public.tournament_fixtures fx join public.tournaments t on t.id = fx.tournament_id where fx.id = p_fixture for update of fx for share of t;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  if p_guild not in (f.guild_a, f.guild_b) then raise exception 'Бұл матч сіздің гильдияңыздікі емес' using errcode = '42501'; end if;
  if f.status <> 'scheduled' or f.t_status <> 'ongoing' then raise exception 'Нәтиже тек жүріп жатқан турнирдің жоспарланған матчына жіберіледі' using errcode = 'P0001'; end if;
  if p_score_a is null or p_score_b is null or p_score_a not between 0 and 999 or p_score_b not between 0 and 999 then raise exception 'Есеп 0–999' using errcode = '22023'; end if;
  if p_proof_url is null or length(p_proof_url) not between 12 and 500 or p_proof_url !~ '^https://[^\s<>"'']+$' then raise exception 'Дәлел сілтемесі https:// болуы керек' using errcode = '22023'; end if;
  if coalesce(p_proof_kind, '') not in ('screenshot', 'video', 'stream') then raise exception 'Дәлел түрі: скриншот, видео не стрим' using errcode = '22023'; end if;
  if f.require_video and p_proof_kind = 'screenshot' then
    raise exception 'Бұл матчқа толық экран видеосы не стрим жазбасы міндетті' using errcode = '22023';
  end if;
  if not exists (select 1 from public.tournament_registrations r where r.tournament_id = f.tournament_id and r.guild_id = p_guild and r.status = 'approved') then
    raise exception 'Гильдия бұл турнирден шеттетілген' using errcode = '42501';
  end if;
  if exists (select 1 from public.fixture_reports r where r.fixture_id = p_fixture and r.status = 'pending' and r.submitted_by = p_actor and r.guild_id <> p_guild) then
    raise exception 'Бір адам матчқа екі тараптан есеп жібере алмайды' using errcode = '42501';
  end if;
  -- Нәтиже жіберу мерзімі: қарсылас алғашқы есебін жібергеннен бастап санайды. Мерзім өтсе — шешімді Owner қабылдайды (автоматты жеңіс жоқ).
  select r.created_at into v_first from public.fixture_reports r where r.fixture_id = p_fixture and r.status = 'pending' and r.guild_id <> p_guild order by r.created_at limit 1;
  if v_first is not null then v_first := greatest(v_first, f.scheduled_at); end if;  -- матч басталмай мерзім санала бастамайды
  if v_first is not null and now() > v_first + make_interval(mins => (select tt.report_deadline_minutes from public.tournaments tt where tt.id = f.tournament_id)) then
    raise exception 'Нәтиже жіберу мерзімі өтті: шешімді Owner қабылдайды (қосымша дәлел жіберуге болады)' using errcode = 'P0001';
  end if;
  insert into public.fixture_reports (fixture_id, guild_id, score_a, score_b, proof_url, proof_kind, note, submitted_by)
  values (p_fixture, p_guild, p_score_a, p_score_b, p_proof_url, p_proof_kind, left(coalesce(p_note, ''), 500), p_actor) returning id into v_id;
  v_review := public.a782_fixture_review_refresh(p_fixture);
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'fixture.report', 'tournament', f.tournament_id::text,
          jsonb_build_object('fixture', p_fixture, 'guild', p_guild, 'score', p_score_a || ':' || p_score_b, 'proof_kind', p_proof_kind, 'review', v_review));
  if v_review = 'disputed' and f.review <> 'disputed' then
    update public.tournament_fixtures set owner_alert = true where id = p_fixture;
    perform public.a782_notify_leader(g, 'fixture.disputed', jsonb_build_object('tournament', (select title from public.tournaments where id = f.tournament_id), 'round', f.round))
       from unnest(array[f.guild_a, f.guild_b]) g;
  end if;
  return v_id;
end;
$$;

-- Басшы: матч уақытын өзгертуге өтінім (Owner шешеді)
create function public.a782_request_fixture_time(p_actor uuid, p_actor_kind text, p_fixture uuid, p_guild uuid, p_at timestamptz, p_reason text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f record;
  v_id uuid;
begin
  if p_actor_kind <> 'guild_leader' then raise exception 'Өтінімді тек гильдия басшысы жібереді' using errcode = '42501'; end if;
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit');
  perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, 'reschedule');
  -- Құлыптау реті барлық жерде бірдей: турнир → матч → өтінім
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  if (select status from public.tournaments where id = f.tournament_id for update) <> 'ongoing' then
    raise exception 'Өтінім тек жүріп жатқан турнирде жіберіледі' using errcode = 'P0001';
  end if;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if p_guild not in (f.guild_a, f.guild_b) then raise exception 'Бұл матч сіздің гильдияңыздікі емес' using errcode = '42501'; end if;
  if f.status <> 'scheduled' then raise exception 'Тек жоспарланған матч' using errcode = 'P0001'; end if;
  if p_at is null or p_at <= now() then raise exception 'Болашақ уақыт керек' using errcode = '22023'; end if;
  insert into public.fixture_time_requests (fixture_id, guild_id, proposed_at, reason, requested_by)
  values (p_fixture, p_guild, p_at, btrim(coalesce(p_reason, '')), p_actor) returning id into v_id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'fixture.time_request', 'tournament', f.tournament_id::text, jsonb_build_object('fixture', p_fixture, 'guild', p_guild, 'at', p_at));
  return v_id;
end;
$$;

create function public.a782_admin_decide_time_request(p_actor uuid, p_request uuid, p_approve boolean)
returns void
language plpgsql
set search_path = ''
as $$
declare
  r record;
begin
  select * into r from public.fixture_time_requests where id = p_request;
  if not found then raise exception 'Өтінім табылмады не қаралған' using errcode = 'P0002'; end if;
  -- Құлыптау реті: турнир → матч → өтінім (қатар шешім/түзетумен тығырық болмайды), сосын күйі қайта тексеріледі
  perform 1 from public.tournaments where id = (select tournament_id from public.tournament_fixtures where id = r.fixture_id) for update;
  perform 1 from public.tournament_fixtures where id = r.fixture_id for update;
  select * into r from public.fixture_time_requests where id = p_request for update;
  if r.status <> 'pending' then raise exception 'Өтінім табылмады не қаралған' using errcode = 'P0002'; end if;
  if p_approve then
    perform public.a782_admin_reschedule_fixture(p_actor, r.fixture_id, r.proposed_at); -- басқа өтінімдер 'closed'
    update public.fixture_time_requests set status = 'approved', decided_at = now(), decided_by = p_actor where id = p_request;
  else
    update public.fixture_time_requests set status = 'rejected', decided_at = now(), decided_by = p_actor where id = p_request and status = 'pending';
    insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
    values (p_actor, 'owner', 'fixture.time_rejected', 'fixture', r.fixture_id::text, jsonb_build_object('request', p_request));
  end if;
end;
$$;

-- Owner: түпкілікті нәтиже. 3-кезеңнің a782_admin_record_match қайта қолданылады (статистика сол кестеден).
create function public.a782_admin_confirm_fixture(p_actor uuid, p_fixture uuid, p_score_a integer, p_score_b integer)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f record;
  v_match uuid;
  v_title text;
begin
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  select title into v_title from public.tournaments where id = f.tournament_id for update;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if f.status <> 'scheduled' then raise exception 'Матч бұрын расталған не болдырылмаған' using errcode = 'P0001'; end if;
  if f.bracket_round is not null and p_score_a is not distinct from p_score_b then raise exception 'Плей-офф матчында тең нәтиже болмайды' using errcode = '22023'; end if;
  -- Даулы не дәлел күтіп тұрған матч тікелей расталмайды: тек Owner шешімі (себебімен) арқылы
  if f.review in ('disputed', 'evidence_requested') and coalesce(current_setting('a782.resolving', true), '') <> 'on' then
    raise exception 'Матч даулы: нәтижені тек себебін жазып, шешім арқылы бекітуге болады' using errcode = 'P0001';
  end if;
  if f.review = 'awaiting_owner' and coalesce(current_setting('a782.resolving', true), '') <> 'on'
     and exists (select 1 from public.fixture_reports r where r.fixture_id = p_fixture and r.status = 'pending' and (r.score_a, r.score_b) <> (p_score_a, p_score_b)) then
    raise exception 'Есептер басқа нәтижені көрсетеді: өзгеше нәтижені тек себебін жазып, шешім арқылы бекітуге болады' using errcode = 'P0001';
  end if;
  v_match := public.a782_admin_record_match(p_actor, f.tournament_id, f.guild_a, f.guild_b, p_score_a, p_score_b, f.round);
  update public.tournament_fixtures set status = 'confirmed', match_id = v_match where id = p_fixture;
  update public.fixture_reports set status = case when score_a = p_score_a and score_b = p_score_b then 'accepted' else 'rejected' end,
         decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
  update public.fixture_time_requests set status = 'closed', decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
  perform public.a782_notify_leader(g, 'fixture.result', jsonb_build_object('tournament', v_title, 'score', p_score_a || ':' || p_score_b, 'round', f.round))
     from unnest(array[f.guild_a, f.guild_b]) g;
  if f.bracket_round is not null then
    perform public.a782_bracket_try_advance(p_actor, f.tournament_id, f.bracket_round, f.bracket_slot);
  end if;
  return v_match;
end;
$$;

-- Owner: расталған матч нәтижесін түзету. Жаңа матч жазылып, ескісі өшеді (W/D/L өздігінен қайта есептеледі).
-- Плей-оффта жеңімпаз ауысса: келесі тур матчы әлі ойналмаған болса ғана, сондағы орын жаңа жеңімпазға беріледі.
create function public.a782_admin_correct_fixture(p_actor uuid, p_fixture uuid, p_score_a integer, p_score_b integer, p_reason text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f record;
  m record;
  t record;
  v_size int;
  v_old_win uuid;
  v_new_win uuid;
  nx record;
  v_new uuid;
  v_nx uuid;
begin
  if p_reason is null or length(btrim(p_reason)) < 3 then raise exception 'Түзету себебін жазыңыз' using errcode = '22023'; end if;
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  select * into t from public.tournaments where id = f.tournament_id for update;
  if t.status <> 'ongoing' then raise exception 'Нәтижені тек жүріп жатқан турнирде түзетуге болады' using errcode = 'P0001'; end if;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if f.status <> 'confirmed' then raise exception 'Тек расталған матч түзетіледі' using errcode = 'P0001'; end if;
  select * into m from public.tournament_matches where id = f.match_id;
  if m.score_a = p_score_a and m.score_b = p_score_b then raise exception 'Нәтиже өзгермеген' using errcode = '22023'; end if;
  if f.bracket_round is not null then
    if p_score_a is not distinct from p_score_b then raise exception 'Плей-офф матчында тең нәтиже болмайды' using errcode = '22023'; end if;
    v_old_win := case when m.score_a > m.score_b then f.guild_a else f.guild_b end;
    v_new_win := case when p_score_a > p_score_b then f.guild_a else f.guild_b end;
    if v_old_win <> v_new_win then
      select size into v_size from public.tournament_brackets where tournament_id = f.tournament_id;
      select * into nx from public.tournament_fixtures
       where tournament_id = f.tournament_id and bracket_round = f.bracket_round + 1 and bracket_slot = f.bracket_slot / 2 and status <> 'cancelled' for update;
      if found then
        if nx.status = 'confirmed' then
          raise exception 'Келесі тур матчы расталған: алдымен соның нәтижесін түзетіңіз' using errcode = 'P0001';
        end if;
        -- Жұп өзгерді: ескі матч болдырылмайды, жаңа ID-мен қайта құрылады (ескі батырма/есеп/еске салу жарамсыз),
        -- екі гильдия да жаңадан хабар алады (a782_admin_create_fixture)
        update public.tournament_fixtures set status = 'cancelled' where id = nx.id;
        update public.fixture_reports set status = 'rejected', decided_at = now(), decided_by = p_actor where fixture_id = nx.id and status = 'pending';
        update public.fixture_time_requests set status = 'closed', decided_at = now(), decided_by = p_actor where fixture_id = nx.id and status = 'pending';
        v_nx := public.a782_admin_create_fixture(p_actor, f.tournament_id,
                  case when f.bracket_slot % 2 = 0 then v_new_win else nx.guild_a end, case when f.bracket_slot % 2 = 0 then nx.guild_b else v_new_win end,
                  nx.round, nx.scheduled_at);
        update public.tournament_fixtures set bracket_round = nx.bracket_round, bracket_slot = nx.bracket_slot, require_video = nx.require_video where id = v_nx;
      end if;
      -- Жартылай финал: жеңілген ауысты — үшінші орын матчы да жаңа ID-мен қайта құрылады
      if f.bracket_round = public.a782_bracket_rounds(v_size) - 1 then
        select * into nx from public.tournament_fixtures
         where tournament_id = f.tournament_id and bracket_round = f.bracket_round + 1 and bracket_slot = 1 and status <> 'cancelled' for update;
        if found then
          if nx.status = 'confirmed' then
            raise exception 'Үшінші орын матчы расталған: алдымен соның нәтижесін түзетіңіз' using errcode = 'P0001';
          end if;
          update public.tournament_fixtures set status = 'cancelled' where id = nx.id;
          update public.fixture_reports set status = 'rejected', decided_at = now(), decided_by = p_actor where fixture_id = nx.id and status = 'pending';
          update public.fixture_time_requests set status = 'closed', decided_at = now(), decided_by = p_actor where fixture_id = nx.id and status = 'pending';
          v_nx := public.a782_admin_create_fixture(p_actor, f.tournament_id,
                    case when f.bracket_slot = 0 then v_old_win else nx.guild_a end, case when f.bracket_slot = 0 then nx.guild_b else v_old_win end,
                    nx.round, nx.scheduled_at);
          update public.tournament_fixtures set bracket_round = nx.bracket_round, bracket_slot = nx.bracket_slot, require_video = nx.require_video where id = v_nx;
        end if;
      end if;
    end if;
  end if;
  v_new := public.a782_admin_record_match(p_actor, f.tournament_id, f.guild_a, f.guild_b, p_score_a, p_score_b, f.round);
  update public.tournament_fixtures set match_id = v_new where id = p_fixture;
  delete from public.tournament_matches where id = m.id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.fixture_corrected', 'tournament', f.tournament_id::text,
          jsonb_build_object('fixture', p_fixture, 'old', m.score_a || ':' || m.score_b, 'new', p_score_a || ':' || p_score_b, 'reason', btrim(p_reason)));
  perform public.a782_notify_leader(g, 'fixture.result', jsonb_build_object('tournament', t.title, 'score', p_score_a || ':' || p_score_b, 'round', f.round))
     from unnest(array[f.guild_a, f.guild_b]) g;
  return v_new;
end;
$$;

-- Басшы: қосымша дәлел (Owner сұрағанда не өз бастамасымен). Тек қосылады; бір гильдияға бір матчқа ең көбі 10.
create function public.a782_submit_fixture_evidence(p_actor uuid, p_actor_kind text, p_fixture uuid, p_guild uuid, p_url text, p_kind text, p_note text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f record;
  v_id uuid;
begin
  if p_actor_kind <> 'guild_leader' then raise exception 'Дәлелді тек гильдия басшысы жібереді' using errcode = '42501'; end if;
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit');
  perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, 'match_reports');
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  if (select status from public.tournaments where id = f.tournament_id for update) <> 'ongoing' then
    raise exception 'Дәлел тек жүріп жатқан турнирде жіберіледі' using errcode = 'P0001';
  end if;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if p_guild not in (f.guild_a, f.guild_b) then raise exception 'Бұл матч сіздің гильдияңыздікі емес' using errcode = '42501'; end if;
  if f.status <> 'scheduled' then raise exception 'Тек расталмаған матчқа дәлел қосылады' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.tournament_registrations r where r.tournament_id = f.tournament_id and r.guild_id = p_guild and r.status = 'approved') then
    raise exception 'Гильдия бұл турнирден шеттетілген' using errcode = '42501';
  end if;
  if p_url is null or length(p_url) not between 12 and 500 or p_url !~ '^https://[^\s<>"'']+$' then raise exception 'Дәлел сілтемесі https:// болуы керек' using errcode = '22023'; end if;
  if coalesce(p_kind, '') not in ('screenshot', 'video', 'stream') then raise exception 'Дәлел түрі: скриншот, видео не стрим' using errcode = '22023'; end if;
  if (select count(*) from public.fixture_evidence e where e.fixture_id = p_fixture and e.guild_id = p_guild) >= 10 then
    raise exception 'Бұл матчқа дәлел саны шегіне жетті (10)' using errcode = 'P0001';
  end if;
  insert into public.fixture_evidence (fixture_id, guild_id, url, kind, note, submitted_by)
  values (p_fixture, p_guild, p_url, p_kind, left(btrim(coalesce(p_note, '')), 500), p_actor) returning id into v_id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'fixture.evidence', 'tournament', f.tournament_id::text, jsonb_build_object('fixture', p_fixture, 'guild', p_guild, 'kind', p_kind, 'evidence', v_id));
  update public.tournament_fixtures set owner_alert = true where id = p_fixture;
  return v_id;
end;
$$;

-- Owner шешімі: approve (нәтижені бекіту), reject (есептерді қабылдамау — басшылар қайта жібереді), request_evidence.
-- Даулы/дәлел күткен матчта және approve-тан басқа шешімде себеп міндетті. Бәрі audit_log-та.
create function public.a782_admin_resolve_fixture(p_actor uuid, p_fixture uuid, p_decision text, p_score_a integer, p_score_b integer, p_reason text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  f record;
  t record;
  v_match uuid;
  v_reason text := left(btrim(coalesce(p_reason, '')), 500);
begin
  if coalesce(p_decision, '') not in ('approve', 'reject', 'request_evidence') then raise exception 'Шешім: approve, reject не request_evidence' using errcode = '22023'; end if;
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  select * into t from public.tournaments where id = f.tournament_id for update;
  if t.status <> 'ongoing' then raise exception 'Шешім тек жүріп жатқан турнирде' using errcode = 'P0001'; end if;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if f.status <> 'scheduled' then raise exception 'Матч бұрын расталған не болдырылмаған' using errcode = 'P0001'; end if;
  if (p_decision <> 'approve' or f.review in ('disputed', 'evidence_requested')
      or exists (select 1 from public.fixture_reports r where r.fixture_id = p_fixture and r.status = 'pending' and (r.score_a, r.score_b) is distinct from (p_score_a, p_score_b)))
     and length(v_reason) < 3 then
    raise exception 'Шешімнің себебін жазыңыз' using errcode = '22023';
  end if;
  if p_decision = 'approve' then
    perform set_config('a782.resolving', 'on', true);
    v_match := public.a782_admin_confirm_fixture(p_actor, p_fixture, p_score_a, p_score_b);
    perform set_config('a782.resolving', '', true);
  elsif p_decision = 'reject' then
    update public.fixture_reports set status = 'rejected', decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
    update public.tournament_fixtures set review = 'open', review_note = v_reason where id = p_fixture;
    perform public.a782_notify_leader(g, 'fixture.review', jsonb_build_object('tournament', t.title, 'round', f.round, 'decision', 'reject', 'reason', v_reason))
       from unnest(array[f.guild_a, f.guild_b]) g;
  else
    update public.tournament_fixtures set review = 'evidence_requested', review_note = v_reason where id = p_fixture;
    perform public.a782_notify_leader(g, 'fixture.review', jsonb_build_object('tournament', t.title, 'round', f.round, 'decision', 'request_evidence',
              'reason', v_reason, 'video', f.require_video))
       from unnest(array[f.guild_a, f.guild_b]) g;
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'fixture.review', 'tournament', f.tournament_id::text,
          jsonb_build_object('fixture', p_fixture, 'decision', p_decision, 'review_before', f.review, 'reason', v_reason,
                             'score', case when p_decision = 'approve' then p_score_a || ':' || p_score_b end,
                             'reports', (select coalesce(jsonb_agg(jsonb_build_object('guild', r.guild_id, 'score', r.score_a || ':' || r.score_b, 'status', r.status)), '[]'::jsonb)
                                           from public.fixture_reports r where r.fixture_id = p_fixture)));
  return v_match;
end;
$$;

-- Owner: матчқа толық экран видеосын / стрим жазбасын талап ету
create function public.a782_admin_set_fixture_video(p_actor uuid, p_fixture uuid, p_required boolean)
returns void
language plpgsql
set search_path = ''
as $$
declare
  f record;
begin
  if p_required is null then raise exception 'Мән керек' using errcode = '22023'; end if;
  select tournament_id into f from public.tournament_fixtures where id = p_fixture;
  if not found then raise exception 'Матч табылмады' using errcode = 'P0002'; end if;
  perform 1 from public.tournaments where id = f.tournament_id for update;
  select * into f from public.tournament_fixtures where id = p_fixture for update;
  if f.status <> 'scheduled' then raise exception 'Тек расталмаған матч' using errcode = 'P0001'; end if;
  update public.tournament_fixtures set require_video = p_required where id = p_fixture;
  if p_required and f.review <> 'evidence_requested'
     and exists (select 1 from public.fixture_reports r where r.fixture_id = p_fixture and r.status = 'pending')
     and not exists (select 1 from public.fixture_reports r where r.fixture_id = p_fixture and r.status = 'pending' and r.proof_kind in ('video', 'stream'))
     and not exists (select 1 from public.fixture_evidence e where e.fixture_id = p_fixture and e.kind in ('video', 'stream')) then
    update public.tournament_fixtures set review = 'evidence_requested', review_note = 'Толық экран видеосы не стрим жазбасы міндетті' where id = p_fixture;
    perform public.a782_notify_leader(g, 'fixture.review', jsonb_build_object('tournament', (select title from public.tournaments where id = f.tournament_id), 'round', f.round,
              'decision', 'request_evidence', 'reason', 'Толық экран видеосы не стрим жазбасы міндетті', 'video', true))
       from unnest(array[f.guild_a, f.guild_b]) g;
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'fixture.video_rule', 'tournament', f.tournament_id::text, jsonb_build_object('fixture', p_fixture, 'required', p_required));
end;
$$;

-- Owner: жалған нәтиже расталса — ескерту не турнирден шеттету.
-- Шеттетуде гильдияның қалған матчтары 0:3 техникалық жеңіліс ретінде расталады (плей-оффта қарсылас өтеді),
-- тіркеуі 'withdrawn' болады: жаңа матч, есеп, орын және рейтинг ұпайы оған берілмейді. Қайтарылмайды.
create function public.a782_admin_sanction_guild(p_actor uuid, p_tournament uuid, p_guild uuid, p_kind text, p_reason text, p_fixture uuid)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  t record;
  fx record;
  n int := 0;
  v_m uuid;
  v_sum int;
  v_place int;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if coalesce(p_kind, '') not in ('warning', 'disqualify') then raise exception 'Түрі: warning не disqualify' using errcode = '22023'; end if;
  if length(v_reason) not between 5 and 500 then raise exception 'Себебін толық жазыңыз (5–500 таңба)' using errcode = '22023'; end if;
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  -- Аяқталған турнир: алаяқтық/жалған нәтиже кейін дәлелденсе — шеттету және осы турнирдің барлық ұпайы аудиттелетін түзетумен қайтарылады
  if t.status = 'finished' then
    if p_kind <> 'disqualify' then raise exception 'Аяқталған турнирде тек шеттетуге болады (дәлелденген алаяқтық)' using errcode = 'P0001'; end if;
    if p_fixture is not null then raise exception 'Аяқталған турнирде матч көрсетілмейді' using errcode = '22023'; end if;
    if not exists (select 1 from public.tournament_registrations r where r.tournament_id = p_tournament and r.guild_id = p_guild and r.status = 'approved')
       and not exists (select 1 from public.tournament_matches x where x.tournament_id = p_tournament and p_guild in (x.guild_a, x.guild_b)) then
      raise exception 'Гильдия бұл турнирге қатыспаған' using errcode = 'P0001';
    end if;
    if exists (select 1 from public.guild_sanctions s where s.tournament_id = p_tournament and s.guild_id = p_guild and s.kind = 'disqualify') then
      raise exception 'Гильдия бұл турнирден бұрын шеттетілген' using errcode = 'P0001';
    end if;
    insert into public.guild_sanctions (tournament_id, guild_id, fixture_id, kind, reason, created_by) values (p_tournament, p_guild, null, 'disqualify', v_reason, p_actor);
    -- Шеттетілген гильдияның орны бос қалады (басқа гильдияға ауыспайды)
    delete from public.tournament_results where tournament_id = p_tournament and guild_id = p_guild returning place into v_place;
    v_sum := 0;
    if exists (select 1 from public.tournament_awards a where a.tournament_id = p_tournament) then
      select coalesce(sum(e.points), 0) into v_sum from public.rating_events e where e.tournament_id = p_tournament and e.guild_id = p_guild;
      if v_sum > 0 then
        -- Бір рейтинг жазбасы ±10000 шегінде: үлкен сома бірнеше түзетуге бөлінеді (жиыны дәл -v_sum)
        insert into public.rating_events (guild_id, game, kind, points, tournament_id, reason, created_by)
        select p_guild, t.game, 'manual_adjustment', -least(10000, v_sum - (k - 1) * 10000), p_tournament, left('Турнирден шеттетілді, ұпай қайтарылды: ' || t.title, 300), p_actor
          from generate_series(1, ceil(v_sum / 10000.0)::int) k;
      else
        v_sum := 0;
      end if;
    end if;
    insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
    values (p_actor, 'owner', 'tournament.sanction', 'tournament', p_tournament::text,
            jsonb_build_object('guild', p_guild, 'kind', 'disqualify', 'reason', v_reason, 'finished', true, 'revoked_points', v_sum, 'vacated_place', v_place));
    perform public.a782_notify_leader(p_guild, 'guild.sanction', jsonb_build_object('tournament', t.title, 'kind', p_kind, 'reason', v_reason));
    return 0;
  end if;
  if t.status <> 'ongoing' then raise exception 'Тек жүріп жатқан не аяқталған турнирде' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.tournament_registrations r where r.tournament_id = p_tournament and r.guild_id = p_guild and r.status = 'approved') then
    raise exception 'Гильдия бұл турнирде қатыспайды не бұрын шеттетілген' using errcode = 'P0001';
  end if;
  if p_fixture is not null and not exists (select 1 from public.tournament_fixtures x where x.id = p_fixture and x.tournament_id = p_tournament and p_guild in (x.guild_a, x.guild_b)) then
    raise exception 'Матч осы гильдияныкі емес' using errcode = '22023';
  end if;
  -- Жеңіп (не BYE алып) келесі турды күтіп тұрған гильдия: келесі матч құрылғанша шеттетілмейді (тор бұзылмасын)
  if p_kind = 'disqualify' and exists (
       select 1 from public.tournament_brackets b
         cross join lateral generate_series(1, public.a782_bracket_rounds(b.size) - 1) r
         cross join lateral generate_series(0, (b.size >> r) - 1) sl
        where b.tournament_id = p_tournament
          and public.a782_bracket_winner(p_tournament, r, sl) = p_guild
          and not exists (select 1 from public.tournament_fixtures y where y.tournament_id = p_tournament
                           and y.bracket_round = r + 1 and y.bracket_slot = sl / 2 and y.status <> 'cancelled')) then
    raise exception 'Гильдия келесі турды күтіп тұр: қатар матч расталып, келесі матч құрылғаннан кейін шеттетіңіз (әзірге ескерту беруге болады)' using errcode = 'P0001';
  end if;
  insert into public.guild_sanctions (tournament_id, guild_id, fixture_id, kind, reason, created_by) values (p_tournament, p_guild, p_fixture, p_kind, v_reason, p_actor);
  if p_kind = 'disqualify' then
    -- Барлық жоспарланған матчы техникалық жеңіліс (0:3). Цикл жаңадан құрылған матчты да (мысалы, үшінші орын) қамтиды.
    loop
      select x.id, x.guild_a into fx from public.tournament_fixtures x
       where x.tournament_id = p_tournament and x.status = 'scheduled' and p_guild in (x.guild_a, x.guild_b)
       order by x.bracket_round nulls last, x.created_at limit 1;
      exit when not found;
      perform set_config('a782.resolving', 'on', true);
      v_m := public.a782_admin_confirm_fixture(p_actor, fx.id, case when fx.guild_a = p_guild then 0 else 3 end, case when fx.guild_a = p_guild then 3 else 0 end);
      perform set_config('a782.resolving', '', true);
      update public.tournament_matches set technical = true where id = v_m;
      n := n + 1;
    end loop;
    update public.tournament_registrations set status = 'withdrawn', decided_at = now(), decided_by = p_actor
     where tournament_id = p_tournament and guild_id = p_guild and status = 'approved';
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.sanction', 'tournament', p_tournament::text,
          jsonb_build_object('guild', p_guild, 'kind', p_kind, 'reason', v_reason, 'fixture', p_fixture, 'technical_losses', n));
  perform public.a782_notify_leader(p_guild, 'guild.sanction', jsonb_build_object('tournament', t.title, 'kind', p_kind, 'reason', v_reason));
  return n;
end;
$$;

-- Owner-ге Telegram хабары: дау туындаса не жаңа дәлел келсе. Бот алады да белгіні өшіреді (бір рет жіберіледі).
create function public.a782_owner_alerts_claim(p_limit integer)
returns jsonb
language sql
set search_path = ''
as $$
  with c as (
    select fx.id from public.tournament_fixtures fx
     where fx.owner_alert and fx.status = 'scheduled'
     order by fx.scheduled_at nulls last limit greatest(1, least(coalesce(p_limit, 10), 50))
       for update skip locked
  ), u as (
    update public.tournament_fixtures fx set owner_alert = false from c where fx.id = c.id
    returning fx.id, fx.tournament_id, fx.round, fx.review, fx.guild_a, fx.guild_b
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'tournament', t.title, 'round', u.round, 'review', u.review, 'a', ga.name, 'b', gb.name,
           'evidence', (select count(*) from public.fixture_evidence e where e.fixture_id = u.id))), '[]'::jsonb)
    from u join public.tournaments t on t.id = u.tournament_id join public.guilds ga on ga.id = u.guild_a join public.guilds gb on gb.id = u.guild_b
$$;

-- Гильдияның рейтинг тарихы (ашық): әр ұпай қай турнирден, қандай себеппен қосылғаны
create function public.a782_guild_rating_history(p_guild_slug text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('at', e.created_at, 'kind', e.kind, 'points', e.points, 'reason', e.reason,
           'tournament', t.title, 'tournament_slug', t.slug, 'game', e.game) order by e.created_at desc, e.id desc), '[]'::jsonb)
    from public.rating_events e join public.guilds g on g.id = e.guild_id left join public.tournaments t on t.id = e.tournament_id
   where g.slug = p_guild_slug and g.status = 'active'
$$;

-- Owner: тексеруді күтетін матчтар (бот пен сайт панелі үшін): даулы → дәлел күтуде → сәйкес есеп → бір есеп
create function public.a782_admin_review_queue()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(q.x order by q.ord, q.at nulls last), '[]'::jsonb) from (
    select case fx.review when 'disputed' then 0 when 'evidence_requested' then 1 when 'awaiting_owner' then 2 else 3 end as ord, fx.scheduled_at as at,
      jsonb_build_object('id', fx.id, 'tournament', t.title, 'tournament_id', t.id, 'round', fx.round, 'at', fx.scheduled_at, 'br', fx.bracket_round,
        'a', ga.name, 'b', gb.name, 'a_id', ga.id, 'b_id', gb.id, 'review', fx.review, 'review_note', fx.review_note, 'require_video', fx.require_video,
        'late_wait_minutes', t.late_wait_minutes,
        'deadline_at', case when exists (select 1 from public.fixture_reports r where r.fixture_id = fx.id and r.status = 'pending')
          then greatest((select min(r.created_at) from public.fixture_reports r where r.fixture_id = fx.id and r.status = 'pending'), fx.scheduled_at) + make_interval(mins => t.report_deadline_minutes) end,
        'overdue', coalesce(greatest((select min(r.created_at) from public.fixture_reports r where r.fixture_id = fx.id and r.status = 'pending'), fx.scheduled_at) + make_interval(mins => t.report_deadline_minutes) < now()
                            and exists (select 1 from public.fixture_reports r where r.fixture_id = fx.id and r.status = 'pending'), false),
        'reports', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'guild', g.name, 'guild_id', r.guild_id, 'score_a', r.score_a, 'score_b', r.score_b,
                                   'proof_url', r.proof_url, 'proof_kind', r.proof_kind, 'note', r.note, 'at', r.created_at) order by r.created_at), '[]'::jsonb)
                      from public.fixture_reports r join public.guilds g on g.id = r.guild_id where r.fixture_id = fx.id and r.status = 'pending'),
        'evidence', (select coalesce(jsonb_agg(jsonb_build_object('guild', g.name, 'url', e.url, 'kind', e.kind, 'note', e.note, 'at', e.created_at) order by e.created_at), '[]'::jsonb)
                       from public.fixture_evidence e join public.guilds g on g.id = e.guild_id where e.fixture_id = fx.id)) as x
      from public.tournament_fixtures fx join public.tournaments t on t.id = fx.tournament_id
      join public.guilds ga on ga.id = fx.guild_a join public.guilds gb on gb.id = fx.guild_b
     where t.status = 'ongoing' and fx.status = 'scheduled'
       and (fx.review <> 'open' or exists (select 1 from public.fixture_reports r where r.fixture_id = fx.id and r.status = 'pending')
            or exists (select 1 from public.fixture_evidence e where e.fixture_id = fx.id))
  ) q
$$;

-- Owner: турнирдегі ескерту/шеттету тарихы
create function public.a782_admin_sanctions(p_tournament uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('guild', g.name, 'guild_id', s.guild_id, 'kind', s.kind, 'reason', s.reason, 'fixture', s.fixture_id, 'at', s.created_at)
                            order by s.created_at), '[]'::jsonb)
    from public.guild_sanctions s join public.guilds g on g.id = s.guild_id where s.tournament_id = p_tournament
$$;

create function public.a782_admin_cancel_fixture(p_actor uuid, p_fixture uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare f record;
begin
  if exists (select 1 from public.tournament_fixtures where id = p_fixture and bracket_round is not null) then
    raise exception 'Плей-офф торындағы матчты болдырмауға болмайды: уақытын өзгертіңіз не нәтижесін растаңыз' using errcode = 'P0001';
  end if;
  update public.tournament_fixtures set status = 'cancelled' where id = p_fixture and status = 'scheduled' returning * into f;
  if not found then raise exception 'Тек жоспарланған матч болдырылмайды' using errcode = 'P0001'; end if;
  update public.fixture_reports set status = 'rejected', decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
  update public.fixture_time_requests set status = 'closed', decided_at = now(), decided_by = p_actor where fixture_id = p_fixture and status = 'pending';
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.fixture_cancelled', 'tournament', f.tournament_id::text, jsonb_build_object('fixture', p_fixture));
end;
$$;

-- Жүйе: алдағы 60 минуттағы матчтар туралы бір рет ескерту (бот мерзімді шақырады)
create function public.a782_enqueue_fixture_reminders(p_minutes integer)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  f record;
  n int := 0;
begin
  if p_minutes is null or p_minutes not between 5 and 1440 then raise exception 'Минут 5–1440' using errcode = '22023'; end if;
  for f in
    update public.tournament_fixtures fx set reminded_at = now()
      from public.tournaments t
     where t.id = fx.tournament_id and t.status = 'ongoing' and fx.status = 'scheduled' and fx.reminded_at is null
       and fx.scheduled_at between now() and now() + make_interval(mins => p_minutes)
    returning fx.*, t.title
  loop
    perform public.a782_notify_leader(f.guild_a, 'fixture.soon', jsonb_build_object('tournament', f.title, 'opponent', (select name from public.guilds where id = f.guild_b), 'at', f.scheduled_at));
    perform public.a782_notify_leader(f.guild_b, 'fixture.soon', jsonb_build_object('tournament', f.title, 'opponent', (select name from public.guilds where id = f.guild_a), 'at', f.scheduled_at));
    n := n + 1;
  end loop;
  return n;
end;
$$;

-- Оқу: турнир торы (жария; дәлел сілтемелері мен Telegram ID жоқ) және иесінің көрінісі
create function public.a782_tournament_fixtures(p_slug text, p_viewer uuid default null)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', fx.id, 'round', fx.round, 'at', fx.scheduled_at, 'status', fx.status, 'br', fx.bracket_round, 'bs', fx.bracket_slot,
           'bracket_size', (select b.size from public.tournament_brackets b where b.tournament_id = fx.tournament_id),
           'a', jsonb_build_object('id', ga.id, 'slug', ga.slug, 'name', ga.name, 'logo_url', ga.logo_url),
           'b', jsonb_build_object('id', gb.id, 'slug', gb.slug, 'name', gb.name, 'logo_url', gb.logo_url),
           'score_a', m.score_a, 'score_b', m.score_b,
           'mine', (select m2.guild_id from public.guild_members m2 where m2.account_id = p_viewer and m2.role = 'leader' and m2.left_at is null and m2.guild_id in (fx.guild_a, fx.guild_b)),
           'review', fx.review, 'require_video', fx.require_video,
           'review_note', case when exists (select 1 from public.guild_members m5 where m5.account_id = p_viewer and m5.role = 'leader' and m5.left_at is null
                                            and m5.guild_id in (fx.guild_a, fx.guild_b)) then nullif(fx.review_note, '') end,
           'my_report', (select jsonb_build_object('status', r.status, 'score_a', r.score_a, 'score_b', r.score_b, 'proof_kind', r.proof_kind) from public.fixture_reports r
                          join public.guild_members m3 on m3.guild_id = r.guild_id and m3.account_id = p_viewer and m3.role = 'leader' and m3.left_at is null
                          where r.fixture_id = fx.id order by r.created_at desc limit 1)
         ) order by fx.scheduled_at nulls last, fx.created_at), '[]'::jsonb)
    from public.tournaments t join public.tournament_fixtures fx on fx.tournament_id = t.id and fx.status <> 'cancelled'
    join public.guilds ga on ga.id = fx.guild_a join public.guilds gb on gb.id = fx.guild_b
    left join public.tournament_matches m on m.id = fx.match_id
   where t.slug = p_slug and t.status <> 'draft'
$$;

create function public.a782_admin_fixtures(p_tournament uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', fx.id, 'round', fx.round, 'at', fx.scheduled_at, 'status', fx.status, 'br', fx.bracket_round, 'bs', fx.bracket_slot,
           'bracket_size', (select b.size from public.tournament_brackets b where b.tournament_id = fx.tournament_id), 'a', ga.name, 'b', gb.name, 'a_id', ga.id, 'b_id', gb.id,
           'score_a', m.score_a, 'score_b', m.score_b,
           'review', fx.review, 'review_note', fx.review_note, 'require_video', fx.require_video,
           'reports', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'guild', g.name, 'guild_id', r.guild_id, 'score_a', r.score_a, 'score_b', r.score_b, 'proof_url', r.proof_url,
                                   'proof_kind', r.proof_kind, 'note', r.note, 'status', r.status) order by r.created_at), '[]'::jsonb)
                         from public.fixture_reports r join public.guilds g on g.id = r.guild_id where r.fixture_id = fx.id),
           'evidence', (select coalesce(jsonb_agg(jsonb_build_object('guild', g.name, 'url', e.url, 'kind', e.kind, 'note', e.note, 'at', e.created_at) order by e.created_at), '[]'::jsonb)
                         from public.fixture_evidence e join public.guilds g on g.id = e.guild_id where e.fixture_id = fx.id),
           'time_requests', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'guild', g.name, 'at', q.proposed_at, 'reason', q.reason, 'status', q.status) order by q.created_at), '[]'::jsonb)
                         from public.fixture_time_requests q join public.guilds g on g.id = q.guild_id where q.fixture_id = fx.id)
         ) order by fx.scheduled_at nulls last, fx.created_at), '[]'::jsonb)
    from public.tournament_fixtures fx join public.guilds ga on ga.id = fx.guild_a join public.guilds gb on gb.id = fx.guild_b
    left join public.tournament_matches m on m.id = fx.match_id
   where fx.tournament_id = p_tournament
$$;

-- ---------- 4. Бар функцияларға басшы құқығының тексерісі (түпнұсқа + бір жол) ----------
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
  if p_actor_kind = 'guild_leader' then
    if exists (select 1 from public.guilds g where g.id = p_guild and (g.name is distinct from btrim(p_name)
               or g.description is distinct from coalesce(p_description, '') or g.telegram_url is distinct from nullif(btrim(p_telegram_url), ''))) then
      perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, 'edit_description');
    end if;
    if exists (select 1 from public.guilds g where g.id = p_guild and g.accent_color is distinct from nullif(btrim(p_accent_color), '')) then
      perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, 'edit_color');
    end if;
  end if;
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
  perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, case when p_kind = 'banner' then 'edit_banner' else 'edit_logo' end);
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
    delete from public.guild_media_cleanup c
     where right(p_url, length(c.object_path) + 1) = '/' || c.object_path
       and c.state = 'pending' and c.attempts = 0 and c.reason = 'uncertain' and c.next_attempt_at > now();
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
  perform public.a782_require_perm(v_guild, p_actor, p_actor_kind, 'applications');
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
  perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, case when p_action in ('promote', 'demote') then 'deputy' else 'members' end);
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

create or replace function public.a782_register_guild(p_actor uuid, p_actor_kind text, p_tournament uuid, p_guild uuid)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  t record;
  v_game text;
  v_id uuid;
begin
  perform public.a782_require_manager(p_guild, p_actor, p_actor_kind, 'edit');
  perform public.a782_require_perm(p_guild, p_actor, p_actor_kind, 'tournaments'); -- гильдия құлыпталады (бірінші)
  select g.game into v_game from public.guilds g where g.id = p_guild and g.status = 'active';
  if not found then raise exception 'Тек белсенді гильдия тіркеле алады' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.guild_alliance_memberships a where a.guild_id = p_guild and a.left_at is null) then
    raise exception 'Гильдия A782 одағында емес' using errcode = 'P0001';
  end if;
  select * into t from public.tournaments where id = p_tournament for share;
  if not found or t.status = 'draft' then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.game <> v_game then
    raise exception 'Гильдия мен турнирдің ойыны әртүрлі' using errcode = '23514';
  end if;
  if t.status <> 'registration'
     or (t.registration_opens_at is not null and now() < t.registration_opens_at)
     or (t.registration_closes_at is not null and now() >= t.registration_closes_at) then
    raise exception 'Тіркеу ашық емес' using errcode = 'P0001';
  end if;
  insert into public.tournament_registrations (tournament_id, guild_id, game, registered_by)
  values (p_tournament, p_guild, v_game, coalesce(p_actor, (select m.account_id from public.guild_members m where m.guild_id = p_guild and m.role = 'leader' and m.left_at is null)))
  returning id into v_id;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'tournament.registered', 'tournament', p_tournament::text, jsonb_build_object('guild', p_guild, 'registration', v_id));
  return v_id;
end;
$$;

create or replace function public.a782_withdraw_registration(p_actor uuid, p_actor_kind text, p_registration uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_guild uuid;
  v_tournament uuid;
begin
  select guild_id into v_guild from public.tournament_registrations where id = p_registration;
  if not found then raise exception 'Тіркеу табылмады' using errcode = 'P0002'; end if;
  perform public.a782_require_manager(v_guild, p_actor, p_actor_kind, 'reduce');
  perform public.a782_require_perm(v_guild, p_actor, p_actor_kind, 'withdraw');
  perform 1 from public.tournaments t join public.tournament_registrations r on r.tournament_id = t.id where r.id = p_registration for update of t;
  select r.tournament_id into v_tournament from public.tournament_registrations r join public.tournaments t on t.id = r.tournament_id
   where r.id = p_registration and r.status in ('pending', 'approved') and t.status = 'registration' for update of r;
  if not found then raise exception 'Тіркеуді қазір қайтарып алуға болмайды' using errcode = 'P0001'; end if;
  update public.tournament_registrations set status = 'withdrawn', decided_at = now(), decided_by = p_actor where id = p_registration;
  update public.tournament_roster set removed_at = now() where registration_id = p_registration and removed_at is null;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'tournament.withdrawn', 'tournament', v_tournament::text, jsonb_build_object('registration', p_registration));
end;
$$;

create or replace function public.a782_set_roster(p_actor uuid, p_actor_kind text, p_registration uuid, p_main uuid[], p_subs uuid[])
returns void
language plpgsql
set search_path = ''
as $$
declare
  r record;
  t record;
  v_all uuid[];
  v_main int := coalesce(cardinality(p_main), 0);
  v_subs int := coalesce(cardinality(p_subs), 0);
  v_ok int;
begin
  select guild_id into r from public.tournament_registrations where id = p_registration;
  if not found then raise exception 'Тіркеу табылмады' using errcode = 'P0002'; end if;
  perform public.a782_require_manager(r.guild_id, p_actor, p_actor_kind, 'edit');
  perform public.a782_require_perm(r.guild_id, p_actor, p_actor_kind, 'tournaments');
  select * into t from public.tournaments where id = (select tournament_id from public.tournament_registrations where id = p_registration) for update;
  select * into r from public.tournament_registrations where id = p_registration for update;
  if r.status not in ('pending', 'approved') or t.status <> 'registration' then
    raise exception 'Құрамды тек тіркеу кезінде өзгертуге болады' using errcode = 'P0001';
  end if;
  if v_main < t.roster_min or v_main > t.roster_max or v_subs > t.substitutes_max then
    raise exception 'Құрам: негізгі % – %, қосалқы ең көбі %', t.roster_min, t.roster_max, t.substitutes_max using errcode = '22023';
  end if;
  v_all := coalesce(p_main, '{}') || coalesce(p_subs, '{}');
  if array_position(v_all, null) is not null or (select count(distinct x) from unnest(v_all) x) <> cardinality(v_all) then
    raise exception 'Құрамда бос не қайталанған ойыншы бар' using errcode = '22023';
  end if;
  -- Аккаунттар UUID ретімен құлыпталады; әрқайсысы осы гильдияның (демек осы ойынның) белсенді мүшесі, бұғатталмаған
  select count(*) into v_ok from (
    select a.id from public.accounts a
     where a.id = any (v_all) and a.status = 'active'
       and exists (select 1 from public.guild_members m where m.guild_id = r.guild_id and m.account_id = a.id and m.left_at is null and m.game = t.game)
     order by a.id for share of a) x;
  if v_ok <> cardinality(v_all) then
    raise exception 'Құрамда гильдияның белсенді мүшесі емес не бұғатталған ойыншы бар' using errcode = '23514';
  end if;
  update public.tournament_roster set removed_at = now() where registration_id = p_registration and removed_at is null;
  insert into public.tournament_roster (registration_id, tournament_id, guild_id, account_id, slot, added_by)
  select p_registration, r.tournament_id, r.guild_id, x, 'main', p_actor from unnest(coalesce(p_main, '{}')) x
  union all
  select p_registration, r.tournament_id, r.guild_id, x, 'substitute', p_actor from unnest(coalesce(p_subs, '{}')) x;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, p_actor_kind, 'tournament.roster', 'tournament', r.tournament_id::text,
          jsonb_build_object('registration', p_registration, 'main', v_main, 'subs', v_subs));
end;
$$;

create or replace function public.a782_admin_record_results(p_actor uuid, p_tournament uuid, p_results jsonb)
returns void
language plpgsql
set search_path = ''
as $$
declare
  t record;
  v_n int;
begin
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status <> 'ongoing' then raise exception 'Нәтиже тек жүріп жатқан турнирге енгізіледі' using errcode = 'P0001'; end if;
  if exists (select 1 from public.tournament_fixtures fx where fx.tournament_id = p_tournament and fx.status = 'scheduled'
               and (fx.review <> 'open' or exists (select 1 from public.fixture_reports r where r.fixture_id = fx.id and r.status = 'pending'))) then
    raise exception 'Турнирде шешілмеген есеп не дау бар: алдымен оларды шешіңіз' using errcode = 'P0001';
  end if;
  if p_results is null or jsonb_typeof(p_results) <> 'array' or jsonb_array_length(p_results) < 1 or jsonb_array_length(p_results) > 256 then
    raise exception 'Нәтиже тізімі керек' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(p_results) e
              where jsonb_typeof(e) <> 'object' or jsonb_typeof(e->'place') <> 'number' or jsonb_typeof(e->'guild_id') <> 'string'
                 or (e->>'guild_id') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                 or (e->>'place')::numeric <> floor((e->>'place')::numeric) or (e->>'place')::numeric not between 1 and 256) then
    raise exception 'Нәтиже пішімі дұрыс емес' using errcode = '22023';
  end if;
  select count(*) into v_n from jsonb_array_elements(p_results);
  if (select count(distinct e->>'guild_id') from jsonb_array_elements(p_results) e) <> v_n
     or (select count(distinct (e->>'place')::int) from jsonb_array_elements(p_results) e) <> v_n then
    raise exception 'Гильдия не орын қайталанады' using errcode = '22023';
  end if;
  -- Әр гильдия осы турнирге қабылданған болуы керек (демек осы ойынның гильдиясы)
  if exists (select 1 from jsonb_array_elements(p_results) e
              where not exists (select 1 from public.tournament_registrations r
                                 where r.tournament_id = p_tournament and r.guild_id = (e->>'guild_id')::uuid and r.status = 'approved')) then
    raise exception 'Нәтижеде турнирге қабылданбаған гильдия бар' using errcode = '23514';
  end if;
  if exists (select 1 from public.tournament_brackets b where b.tournament_id = p_tournament) then
    if exists (select 1 from public.tournament_fixtures fx where fx.tournament_id = p_tournament and fx.status = 'scheduled' and fx.bracket_round is not null) then
      raise exception 'Тордағы матчтар аяқталмаған (финал мен үшінші орын матчы міндетті)' using errcode = 'P0001';
    end if;
    if not exists (select 1 from public.tournament_brackets b join public.tournament_fixtures fx on fx.tournament_id = b.tournament_id
                    where b.tournament_id = p_tournament and fx.bracket_round = public.a782_bracket_rounds(b.size) and fx.bracket_slot = 0 and fx.status = 'confirmed') then
      raise exception 'Финал әлі расталмаған' using errcode = 'P0001';
    end if;
    -- 1–4 орынның күтілетін иесі тордан алынады. Шеттетілген гильдияның орны бос қалады (оны басқа гильдия алмайды).
    -- Шеттетілмеген күтілетін иесі нәтижеде міндетті; 1–4 орындағы кез келген басқа гильдия қабылданбайды.
    if exists (
      with b as (select public.a782_bracket_rounds(size) as r from public.tournament_brackets where tournament_id = p_tournament),
      exp as (
        select 1 as place, public.a782_bracket_winner(p_tournament, b.r, 0) as g from b
        union all select 2, public.a782_bracket_loser(p_tournament, b.r, 0) from b
        union all select 3, coalesce(public.a782_bracket_winner(p_tournament, b.r, 1),
                   (select x.g from (select public.a782_bracket_loser(p_tournament, b.r - 1, 0) g union all select public.a782_bracket_loser(p_tournament, b.r - 1, 1)) x
                     where x.g is not null and not exists (select 1 from public.guild_sanctions s where s.tournament_id = p_tournament and s.guild_id = x.g and s.kind = 'disqualify')
                     limit 1)) from b
        union all select 4, public.a782_bracket_loser(p_tournament, b.r, 1) from b
      ), ok as (
        select place, g from exp where g is not null
           and not exists (select 1 from public.guild_sanctions s where s.tournament_id = p_tournament and s.guild_id = exp.g and s.kind = 'disqualify')
      )
      select 1 from jsonb_array_elements(p_results) e
       where (e->>'place')::int between 1 and 4
         and not exists (select 1 from ok where ok.place = (e->>'place')::int and ok.g = (e->>'guild_id')::uuid)
      union all
      select 1 from ok
       where not exists (select 1 from jsonb_array_elements(p_results) e where (e->>'place')::int = ok.place and (e->>'guild_id')::uuid = ok.g)) then
      raise exception 'Орындар тор нәтижесіне сәйкес емес: 1–4 орын тордан алынады, шеттетілген гильдияның орны бос қалады' using errcode = '23514';
    end if;
  end if;
  insert into public.tournament_results (tournament_id, guild_id, game, place, recorded_by)
  select p_tournament, (e->>'guild_id')::uuid, t.game, (e->>'place')::int, p_actor from jsonb_array_elements(p_results) e;
  update public.tournaments set status = 'finished', ends_at = coalesce(ends_at, greatest(now(), starts_at)), updated_at = now() where id = p_tournament;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'tournament.results', 'tournament', p_tournament::text, jsonb_build_object('count', v_n));
end;
$$;

create or replace function public.a782_admin_award_tournament_rating(p_actor uuid, p_tournament uuid)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  t record;
  f record;
  v_places jsonb;
  v_n int := 0;
  v_k int;
begin
  select * into t from public.tournaments where id = p_tournament for update;
  if not found then raise exception 'Турнир табылмады' using errcode = 'P0002'; end if;
  if t.status <> 'finished' then raise exception 'Ұпай тек аяқталған турнирге беріледі' using errcode = 'P0001'; end if;
  select * into f from public.rating_formulas where game = t.game and status = 'approved';
  if not found then raise exception 'Бұл ойынның рейтинг формуласы әлі бекітілмеген' using errcode = 'P0001'; end if;
  if exists (select 1 from public.tournament_awards where tournament_id = p_tournament)
     or exists (select 1 from public.rating_events where tournament_id = p_tournament) then
    raise exception 'Бұл турнирдің ұпайы бұрын берілген' using errcode = 'P0001';
  end if;
  if (select count(distinct r.guild_id) from public.tournament_registrations r where r.tournament_id = p_tournament and (r.status = 'approved'
        or exists (select 1 from public.guild_sanctions s where s.tournament_id = p_tournament and s.guild_id = r.guild_id and s.kind = 'disqualify'))) < (f.config->>'min_guilds')::int then
    raise exception 'Қатысушы гильдиялар саны формуладағы ең аз саннан аз' using errcode = 'P0001';
  end if;
  v_places := f.config->'places';
  insert into public.rating_events (guild_id, game, kind, points, tournament_id, formula_id, reason, created_by)
  select r.guild_id, t.game, 'tournament_place', (v_places->>(r.place - 1))::int, p_tournament, f.id,
         'Турнир: ' || left(t.title, 200) || ' — ' || r.place || '-орын (формула v' || f.version || ')', p_actor
    from public.tournament_results r
   where r.tournament_id = p_tournament and r.place <= jsonb_array_length(v_places) and (v_places->>(r.place - 1))::int > 0
     and not exists (select 1 from public.guild_sanctions s where s.tournament_id = p_tournament and s.guild_id = r.guild_id and s.kind = 'disqualify');
  get diagnostics v_k = row_count; v_n := v_n + v_k;
  if (f.config->>'participation')::int > 0 then
    insert into public.rating_events (guild_id, game, kind, points, tournament_id, formula_id, reason, created_by)
    select r.guild_id, t.game, 'participation', (f.config->>'participation')::int, p_tournament, f.id,
           'Турнирге қатысу: ' || left(t.title, 200) || ' (формула v' || f.version || ')', p_actor
      from public.tournament_registrations r where r.tournament_id = p_tournament and r.status = 'approved'
       and not exists (select 1 from public.guild_sanctions s where s.tournament_id = p_tournament and s.guild_id = r.guild_id and s.kind = 'disqualify');
    get diagnostics v_k = row_count; v_n := v_n + v_k;
  end if;
  if coalesce((f.config->>'match_win')::int, 0) > 0 then
    insert into public.rating_events (guild_id, game, kind, points, tournament_id, formula_id, reason, created_by)
    select w.g, t.game, 'verified_activity', w.n * (f.config->>'match_win')::int, p_tournament, f.id,
           'Матч жеңістері: ' || w.n || ' × ' || (f.config->>'match_win') || ' — ' || left(t.title, 200) || ' (формула v' || f.version || ')', p_actor
      from (select case when score_a > score_b then guild_a else guild_b end as g, count(*) as n
              from public.tournament_matches where tournament_id = p_tournament and score_a <> score_b and not technical group by 1) w
     where not exists (select 1 from public.guild_sanctions s where s.tournament_id = p_tournament and s.guild_id = w.g and s.kind = 'disqualify');
    get diagnostics v_k = row_count; v_n := v_n + v_k;
  end if;
  insert into public.audit_log (actor_account_id, actor_kind, action, entity_type, entity_id, details)
  values (p_actor, 'owner', 'rating.awarded', 'tournament', p_tournament::text, jsonb_build_object('events', v_n, 'formula', f.id, 'formula_version', f.version,
            'excluded', (select coalesce(jsonb_agg(s.guild_id), '[]'::jsonb) from public.guild_sanctions s where s.tournament_id = p_tournament and s.kind = 'disqualify')));
  insert into public.tournament_awards (tournament_id, game, formula_id, events, awarded_by) values (p_tournament, t.game, f.id, v_n, p_actor);
  return v_n;
end;
$$;


-- ---------- 5. Қауіпсіздік: RLS, тек service_role ----------
do $$
declare t text;
begin
  foreach t in array array['guild_leader_permissions', 'a782_notifications', 'tournament_fixtures', 'fixture_reports', 'fixture_time_requests', 'tournament_brackets',
                           'fixture_evidence', 'guild_sanctions'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated, service_role', t);
    execute format('grant select, insert, update on table public.%I to service_role', t);
  end loop;
end $$;
-- Дәлел мен жаза тек қосылады; есепте тек шешім бағандары өзгереді (триггер де тексереді)
revoke update on table public.fixture_evidence, public.guild_sanctions from service_role;
revoke update on table public.fixture_reports from service_role;
grant update (status, decided_at, decided_by) on table public.fixture_reports to service_role;
grant delete on table public.guild_leader_permissions to service_role;
-- Матчқа тек сұраныс кілті мен техникалық белгі жазылады (есеп өзгермейді)
grant update (request_id, technical, replay_of, replay_reason) on table public.tournament_matches to service_role;

do $$
declare f text;
begin
  foreach f in array array[
    'public.a782_perm_keys()',
    'public.a782_leader_can(uuid, uuid, text)',
    'public.a782_require_perm(uuid, uuid, text, text)',
    'public.a782_leader_perms_reset()',
    'public.a782_leader_permissions(uuid)',
    'public.a782_admin_set_leader_perms(uuid, uuid, text[])',
    'public.a782_admin_assign_leader(uuid, uuid, uuid, text[], text)',
    'public.a782_admin_account_by_telegram(bigint)',
    'public.a782_admin_audit_recent(integer, uuid)',
    'public.a782_notify_leader(uuid, text, jsonb)',
    'public.a782_notifications_claim(integer)',
    'public.a782_notifications_result(bigint, integer, boolean, text)',
    'public.a782_admin_create_fixture(uuid, uuid, uuid, uuid, text, timestamptz)',
    'public.a782_admin_reschedule_fixture(uuid, uuid, timestamptz)',
    'public.a782_submit_fixture_report(uuid, text, uuid, uuid, integer, integer, text, text, text)',
    'public.a782_fixture_review_refresh(uuid)',
    'public.a782_integrity_guard()',
    'public.a782_submit_fixture_evidence(uuid, text, uuid, uuid, text, text, text)',
    'public.a782_admin_resolve_fixture(uuid, uuid, text, integer, integer, text)',
    'public.a782_admin_set_fixture_video(uuid, uuid, boolean)',
    'public.a782_admin_sanction_guild(uuid, uuid, uuid, text, text, uuid)',
    'public.a782_admin_review_queue()',
    'public.a782_owner_alerts_claim(integer)',
    'public.a782_guild_rating_history(text)',
    'public.a782_admin_sanctions(uuid)',
    'public.a782_request_fixture_time(uuid, text, uuid, uuid, timestamptz, text)',
    'public.a782_admin_decide_time_request(uuid, uuid, boolean)',
    'public.a782_admin_confirm_fixture(uuid, uuid, integer, integer)',
    'public.a782_admin_cancel_fixture(uuid, uuid)',
    'public.a782_enqueue_fixture_reminders(integer)',
    'public.a782_tournament_fixtures(text, uuid)',
    'public.a782_admin_fixtures(uuid)',
    'public.a782_bracket_round_name(integer, integer)',
    'public.a782_admin_create_bracket(uuid, uuid, uuid[], timestamptz, integer)',
    'public.a782_bracket_rounds(integer)',
    'public.a782_bracket_winner(uuid, integer, integer)',
    'public.a782_bracket_loser(uuid, integer, integer)',
    'public.a782_bracket_try_advance(uuid, uuid, integer, integer)',
    'public.a782_admin_set_tournament_timing(uuid, uuid, integer, integer, text)',
    'public.a782_tournament_meta(text, uuid)',
    'public.a782_admin_record_match_once(uuid, uuid, uuid, uuid, integer, integer, text, uuid)',
    'public.a782_admin_record_replay(uuid, uuid, integer, integer, text, uuid)',
    'public.a782_media_orphans_enqueue(integer)',
    'public.a782_admin_correct_fixture(uuid, uuid, integer, integer, text)'
  ] loop
    execute 'revoke all on function ' || f || ' from public, anon, authenticated';
    execute 'grant execute on function ' || f || ' to service_role';
  end loop;
end $$;
revoke all on function public.a782_leader_perms_reset() from service_role;
revoke all on function public.a782_integrity_guard() from service_role;

-- =====================================================================
-- A782 — 4-кезең: ТЕСТТЕР (тек DRY_RUN ішінде; соңында әдейі қате — ештеңе сақталмайды)
-- Тест Telegram ID-лері: 999999990000201…212. Басында базада жоқ екені тексеріледі.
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

-- ===================== 4-кезең тесттері =====================
create function pg_temp.join_guild(n int, g text) returns void language plpgsql as $f$
begin
  perform public.a782_ensure_account(999999990000000 + n, 'Player ' || n, null);
  perform public.a782_apply_to_guild(pg_temp.acc(n), pg_temp.gid(g), '');
  perform public.a782_decide_application(null, 'owner', pg_temp.app(n, g), true);
end $f$;
create function pg_temp.tid(p text) returns uuid language sql as $f$ select id from public.tournaments where slug = p $f$;
create function pg_temp.fx(p_round text) returns uuid language sql as $f$ select id from public.tournament_fixtures where round = p_round $f$;
create function pg_temp.notes(p_kind text) returns bigint language sql as $f$ select count(*) from public.a782_notifications where kind = p_kind $f$;

select pg_temp.is_true('0. Тест Telegram ID-лері базада жоқ (201–212)', $$not exists (select 1 from public.accounts where telegram_id between 999999990000201 and 999999990000212)$$);
select pg_temp.ok('0а. Тест ойындары мен гильдиялар: F1, F2 (Test4 FF), S1 (Test4 SO)', $$insert into public.games (slug, name, sort_order) values ('test4-ff', 'Test4 FF', 9100), ('test4-so', 'Test4 SO', 9101);
  select public.a782_create_guild(null, 'test4-f1', 'Test4 F1', 'Test4 FF', '', '', '', 999999990000201, 'L201', ''),
         public.a782_create_guild(null, 'test4-f2', 'Test4 F2', 'Test4 FF', '', '', '', 999999990000202, 'L202', ''),
         public.a782_create_guild(null, 'test4-s1', 'Test4 S1', 'Test4 SO', '', '', '', 999999990000203, 'L203', '')$$);
select pg_temp.ok('0б. 204 → F1 мүшесі; 205 F1-ге өтінім берді', $$select pg_temp.join_guild(204, 'test4-f1'), public.a782_ensure_account(999999990000205, 'P205', null);
  select public.a782_apply_to_guild(pg_temp.acc(205), pg_temp.gid('test4-f1'), '')$$);

-- П. Басшы құқықтары
select pg_temp.is_true('П1. Әдепкі: Owner баптамаған басшыда барлық құқық', $$(public.a782_leader_permissions(pg_temp.gid('test4-f1'))->>'custom')::boolean = false and jsonb_array_length(public.a782_leader_permissions(pg_temp.gid('test4-f1'))->'perms') = 11$$);
select pg_temp.ok('П2. Басшы сипаттаманы өзгертеді (әдепкі құқық)', $$select public.a782_update_guild_profile(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'Test4 F1', 'Сипат', '', '')$$);
select pg_temp.ok('П3. Owner F1 басшысына тек турнир және матч есебі құқығын қалдырады', $$select public.a782_admin_set_leader_perms(null, pg_temp.gid('test4-f1'), array['tournaments', 'match_reports'])$$);
select pg_temp.fails('П4. Сипаттама құқығы жоқ', $$select public.a782_update_guild_profile(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'Test4 F1', 'Жаңа', '', '')$$, '42501');
select pg_temp.fails('П5. Түс құқығы жоқ', $$select public.a782_update_guild_profile(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'Test4 F1', 'Сипат', '', '#112233')$$, '42501');
select pg_temp.ok('П6. Ештеңе өзгермесе сақтау құқық сұрамайды', $$select public.a782_update_guild_profile(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'Test4 F1', 'Сипат', '', '')$$);
select pg_temp.fails('П7. Логотип құқығы жоқ', $$select public.a782_set_guild_media(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'logo', null)$$, '42501');
select pg_temp.fails('П8. Баннер құқығы жоқ', $$select public.a782_set_guild_media(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'banner', null)$$, '42501');
select pg_temp.fails('П9. Өтінім қабылдау құқығы жоқ', $$select public.a782_decide_application(pg_temp.acc(201), 'guild_leader', pg_temp.app(205, 'test4-f1'), true)$$, '42501');
select pg_temp.fails('П10. Орынбасар тағайындау құқығы жоқ', $$select public.a782_manage_member(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), pg_temp.acc(204), 'promote', '')$$, '42501');
select pg_temp.fails('П11. Мүшені шығару құқығы жоқ', $$select public.a782_manage_member(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), pg_temp.acc(204), 'remove', 'тест')$$, '42501');
select pg_temp.ok('П12. Owner-ге шектеу әсер етпейді (өтінімді қабылдайды)', $$select public.a782_decide_application(null, 'owner', pg_temp.app(205, 'test4-f1'), true)$$);
select pg_temp.fails('П13. Белгісіз құқық атауы', $$select public.a782_admin_set_leader_perms(null, pg_temp.gid('test4-f1'), array['add_rating_points'])$$, '22023');
select pg_temp.is_true('П14. Басшы басқа гильдияда ешқандай құқыққа ие емес', $$not public.a782_leader_can(pg_temp.gid('test4-f2'), pg_temp.acc(201), 'tournaments')$$);
select pg_temp.is_true('П15. Құқық өзгерісі журналда', $$exists (select 1 from public.audit_log where action = 'guild.leader_permissions' and entity_id = pg_temp.gid('test4-f1')::text)$$);
select pg_temp.denied('П16. authenticated құқық өзгерте алмайды', 'authenticated', $$select public.a782_admin_set_leader_perms(null, null, '{}')$$);

-- Н. Owner басшы тағайындайды (тек расталған тұрақты ID)
select pg_temp.ok('Н0. Telegram-сыз (расталмаған) аккаунт', $$insert into public.accounts (legacy_site_id, display_name) values ('abcdef0123456789', 'Site only')$$);
select pg_temp.fails('Н1. Расталмаған аккаунт басшы болмайды', $$select public.a782_admin_assign_leader(null, pg_temp.gid('test4-f1'), (select id from public.accounts where legacy_site_id = 'abcdef0123456789'), array['tournaments'], 'тест')$$, 'P0001');
select pg_temp.ok('Н2. 204 F1 басшысы болады (барлық құқық)', $$select public.a782_admin_assign_leader(null, pg_temp.gid('test4-f1'), pg_temp.acc(204), public.a782_perm_keys(), 'Тест ауыстыру')$$);
select pg_temp.is_true('Н3. Бұрынғы басшы 201 құқығынан бірден айырылды, құқық жазбасы өшті', $$not public.a782_leader_can(pg_temp.gid('test4-f1'), pg_temp.acc(201), 'tournaments')
  and not exists (select 1 from public.guild_leader_permissions where account_id = pg_temp.acc(201))
  and public.a782_leader_can(pg_temp.gid('test4-f1'), pg_temp.acc(204), 'edit_logo')$$);
select pg_temp.fails('Н4. Ескі басшы (ескі сессиямен) өзгерте алмайды', $$select public.a782_update_guild_profile(pg_temp.acc(201), 'guild_leader', pg_temp.gid('test4-f1'), 'Test4 F1', 'Ескі', '', '')$$, '42501');
select pg_temp.ok('Н5. 206 (жаңа, расталған) F2 басшысы — мүшелік автоматты', $$select public.a782_ensure_account(999999990000206, 'P206', null);
  select public.a782_admin_assign_leader(null, pg_temp.gid('test4-f2'), pg_temp.acc(206), public.a782_perm_keys(), 'Тест')$$);
select pg_temp.fails('Н6. Бір ойында екінші гильдияның басшысы бола алмайды', $$select public.a782_admin_assign_leader(null, pg_temp.gid('test4-f2'), pg_temp.acc(204), public.a782_perm_keys(), 'Тест')$$, '23505');
select pg_temp.is_true('Н7. Тағайындау хабары жаңа басшыларға кезекте', $$pg_temp.notes('leader.assigned') = 2$$);
select pg_temp.is_true('Н8. Telegram ID бойынша табу: гильдиялары көрінеді', $$(public.a782_admin_account_by_telegram(999999990000204)->'guilds'->0->>'role') = 'leader' and public.a782_admin_account_by_telegram(1) is null$$);

-- Т. Турнир торы, нәтиже есебі, уақыт өтінімі, Owner растауы
select pg_temp.ok('Т0. Турнир: тіркеу → F1, F2 қосылады → басталады', $$select public.a782_admin_save_tournament(null, null, 'test4-cup', 'Test4 Cup', 'test4-ff', '', 'Ойыншы саны: 4', '', 4, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-cup'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-cup'), pg_temp.gid('test4-f1')), public.a782_admin_add_guild(null, pg_temp.tid('test4-cup'), pg_temp.gid('test4-f2'));
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-cup'), 'ongoing')$$);
select pg_temp.fails('Т1. Басқа ойынның гильдиясымен матч құрылмайды', $$select public.a782_admin_create_fixture(null, pg_temp.tid('test4-cup'), pg_temp.gid('test4-f1'), pg_temp.gid('test4-s1'), 'x', now())$$, '23514');
select pg_temp.ok('Т2. Owner торға матч қосады', $$select public.a782_admin_create_fixture(null, pg_temp.tid('test4-cup'), pg_temp.gid('test4-f1'), pg_temp.gid('test4-f2'), '1-тур', now() + interval '3 hours')$$);
select pg_temp.is_true('Т3. Екі басшыға «жаңа қарсылас» хабары', $$pg_temp.notes('fixture.new') = 2 and exists (select 1 from public.a782_notifications where kind = 'fixture.new' and account_id = pg_temp.acc(206) and payload->>'opponent' = 'Test4 F1')$$);
select pg_temp.fails('Т4. Дәлел тек https сілтеме', $$select public.a782_submit_fixture_report(pg_temp.acc(204), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f1'), 2, 1, 'http://x.example/p.png', '')$$, '22023');
select pg_temp.ok('Т5. F1 басшысы нәтиже мен дәлел жібереді', $$select public.a782_submit_fixture_report(pg_temp.acc(204), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f1'), 2, 1, 'https://example.com/proof.png', 'Скрин')$$);
select pg_temp.fails('Т6. Қайталанған күтудегі есеп', $$select public.a782_submit_fixture_report(pg_temp.acc(204), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f1'), 3, 1, 'https://example.com/p2.png', '')$$, '23505');
select pg_temp.fails('Т7. Басқа гильдияның басшысы бөтен гильдия атынан жібере алмайды', $$select public.a782_submit_fixture_report(pg_temp.acc(203), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f2'), 0, 9, 'https://example.com/p.png', '')$$, '42501');
select pg_temp.fails('Т8. Матчқа қатыспайтын гильдия есеп жібере алмайды', $$select public.a782_submit_fixture_report(pg_temp.acc(203), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-s1'), 0, 9, 'https://example.com/p.png', '')$$, '42501');
select pg_temp.ok('Т9. Owner F2 басшысынан есеп құқығын алады', $$select public.a782_admin_set_leader_perms(null, pg_temp.gid('test4-f2'), array['reschedule'])$$);
select pg_temp.fails('Т10. Құқықсыз басшы есеп жібере алмайды', $$select public.a782_submit_fixture_report(pg_temp.acc(206), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f2'), 1, 2, 'https://example.com/p.png', '')$$, '42501');
select pg_temp.is_true('Т11. Басшының есебі нәтиже емес: матч та, ұпай да жоқ', $$not exists (select 1 from public.tournament_matches where tournament_id = pg_temp.tid('test4-cup')) and not exists (select 1 from public.rating_events where guild_id in (pg_temp.gid('test4-f1'), pg_temp.gid('test4-f2')))$$);
select pg_temp.fails('Т12. Өткен уақытқа өтінім берілмейді', $$select public.a782_request_fixture_time(pg_temp.acc(206), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f2'), now() - interval '1 hour', 'Себеп')$$, '22023');
select pg_temp.ok('Т13. F2 басшысы уақытты өзгертуге өтінім береді', $$select public.a782_request_fixture_time(pg_temp.acc(206), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f2'), now() + interval '5 hours', 'Ойыншы жоқ')$$);
select pg_temp.ok('Т14. Owner өтінімді қабылдайды', $$select public.a782_admin_decide_time_request(null, (select id from public.fixture_time_requests where status = 'pending'), true)$$);
select pg_temp.is_true('Т15. Уақыт жаңарды, екі басшыға хабар', $$(select scheduled_at > now() + interval '4 hours' from public.tournament_fixtures where id = pg_temp.fx('1-тур')) and pg_temp.notes('fixture.time') = 2
  and (select status from public.fixture_time_requests order by created_at desc limit 1) = 'approved'$$);
select pg_temp.denied('Т16. Басшы (authenticated) нәтижені растай алмайды', 'authenticated', $$select public.a782_admin_confirm_fixture(null, null, 1, 0)$$);
select pg_temp.ok('Т17. Owner нәтижені растайды 2:1', $$select public.a782_admin_confirm_fixture(null, pg_temp.fx('1-тур'), 2, 1)$$);
select pg_temp.is_true('Т18. Матч кестеге түсті, есеп қабылданды, нәтиже хабары', $$(select status from public.tournament_fixtures where id = pg_temp.fx('1-тур')) = 'confirmed'
  and (select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-cup') and score_a = 2 and score_b = 1) = 1
  and (select status from public.fixture_reports where fixture_id = pg_temp.fx('1-тур')) = 'accepted' and pg_temp.notes('fixture.result') = 2$$);
select pg_temp.fails('Т19. Қайта растау', $$select public.a782_admin_confirm_fixture(null, pg_temp.fx('1-тур'), 1, 1)$$, 'P0001');
select pg_temp.fails('Т20. Расталған матчқа есеп жіберілмейді', $$select public.a782_submit_fixture_report(pg_temp.acc(204), 'guild_leader', pg_temp.fx('1-тур'), pg_temp.gid('test4-f1'), 5, 0, 'https://example.com/p.png', '')$$, 'P0001');
select pg_temp.is_true('Т21. Жария торда есеп бар, дәлел сілтемесі жоқ', $$(public.a782_tournament_fixtures('test4-cup', null)->0->>'score_a') = '2' and position('example.com' in public.a782_tournament_fixtures('test4-cup', null)::text) = 0$$);
select pg_temp.is_true('Т22. Басшы торда өз матчын және өз есебін көреді', $$(public.a782_tournament_fixtures('test4-cup', pg_temp.acc(204))->0->>'mine') = pg_temp.gid('test4-f1')::text
  and (public.a782_tournament_fixtures('test4-cup', pg_temp.acc(204))->0->'my_report'->>'status') = 'accepted'$$);
select pg_temp.is_true('Т23. Owner көрінісінде дәлел сілтемесі бар', $$position('example.com/proof.png' in public.a782_admin_fixtures(pg_temp.tid('test4-cup'))::text) > 0$$);
select pg_temp.ok('Т24. Екінші матч 10 минуттан кейін', $$select public.a782_admin_create_fixture(null, pg_temp.tid('test4-cup'), pg_temp.gid('test4-f2'), pg_temp.gid('test4-f1'), '2-тур', now() + interval '10 minutes')$$);
select pg_temp.is_true('Т25. Алдағы матч ескертуі бір рет қана', $$public.a782_enqueue_fixture_reminders(60) = 1$$);
select pg_temp.is_true('Т25а. Қайта шақыру ескертпейді', $$public.a782_enqueue_fixture_reminders(60) = 0 and pg_temp.notes('fixture.soon') = 2$$);
create temp table t_claim as select public.a782_notifications_claim(100) as v;
select pg_temp.is_true('Т26. Бот хабарларды алады (Telegram ID бар, кілт жоқ)', $$jsonb_array_length((select v from t_claim)) >= 10 and position('IBX' in (select v from t_claim)::text) = 0$$);
select pg_temp.ok('Т27. Ескі талпыныс нөмірімен нәтиже еленбейді', $$select public.a782_notifications_result(((select v from t_claim)->0->>'id')::bigint, 99, true, null)$$);
select pg_temp.is_true('Т28. Хабар әлі pending', $$(select state from public.a782_notifications where id = ((select v from t_claim)->0->>'id')::bigint) = 'pending'$$);
select pg_temp.ok('Т29. Дұрыс талпыныс → sent', $$select public.a782_notifications_result(((select v from t_claim)->0->>'id')::bigint, ((select v from t_claim)->0->>'attempt')::int, true, null)$$);
select pg_temp.is_true('Т30. Жіберілген хабар қайта алынбайды', $$(select state from public.a782_notifications where id = ((select v from t_claim)->0->>'id')::bigint) = 'sent' and jsonb_array_length(public.a782_notifications_claim(100)) = 0$$);
select pg_temp.ok('Т31. Owner екінші матчты болдырмайды', $$select public.a782_admin_cancel_fixture(null, pg_temp.fx('2-тур'))$$);
select pg_temp.is_true('Т32. Болдырылмаған матч жария торда жоқ', $$jsonb_array_length(public.a782_tournament_fixtures('test4-cup', null)) = 1$$);
select pg_temp.is_true('Т33. Әрекеттер тарихы: тағайындау, құқық, тор', $$jsonb_array_length(public.a782_admin_audit_recent(50, null)) >= 6 and position('guild.leader_permissions' in public.a782_admin_audit_recent(50, null)::text) > 0$$);
select pg_temp.denied('Т34. anon торды Owner көрінісімен оқи алмайды', 'anon', $$select public.a782_admin_fixtures(null)$$);
select pg_temp.denied('Т35. authenticated хабар кезегін оқи алмайды', 'authenticated', $$select * from public.a782_notifications$$);

-- Б. Плей-офф торы (Single Elimination): құру, тең нәтиже жоқ, жеңімпаз келесі турға өтеді
create function pg_temp.bfx(r int, s int) returns uuid language sql as $f$ select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-po') and bracket_round = r and bracket_slot = s and status <> 'cancelled' $f$;
select pg_temp.ok('Б0. 4 гильдия, турнир басталды', $$select public.a782_create_guild(null, 'test4-b' || i, 'Test4 B' || i, 'Test4 FF', '', '', '', 999999990000206 + i, 'L' || i, '') from generate_series(1, 4) i;
  select public.a782_admin_save_tournament(null, null, 'test4-po', 'Test4 PO', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-po'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-po'), pg_temp.gid('test4-b' || i)) from generate_series(1, 4) i;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-po'), 'ongoing')$$);
select pg_temp.fails('Б1. 3 гильдиямен тор құрылмайды', $$select public.a782_admin_create_bracket(null, pg_temp.tid('test4-po'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3')], now(), 60)$$, '22023');
select pg_temp.fails('Б2. Қайталанған гильдия', $$select public.a782_admin_create_bracket(null, pg_temp.tid('test4-po'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b1'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], now(), 60)$$, '22023');
select pg_temp.fails('Б3. Турнирге қабылданбаған гильдия', $$select public.a782_admin_create_bracket(null, pg_temp.tid('test4-po'), array[pg_temp.gid('test4-f1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], now(), 60)$$, '23514');
select pg_temp.ok('Б4. Owner 4 гильдиялық тор құрады', $$select public.a782_admin_create_bracket(null, pg_temp.tid('test4-po'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], now() + interval '1 day', 60)$$);
select pg_temp.is_true('Б5. 1-тур: 2 матч, жартылай финал, 60 минут аралық', $$(select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-po') and bracket_round = 1 and round = '1/2 финал') = 2
  and (select scheduled_at from public.tournament_fixtures where id = pg_temp.bfx(1, 1)) - (select scheduled_at from public.tournament_fixtures where id = pg_temp.bfx(1, 0)) = interval '60 minutes'$$);
select pg_temp.fails('Б6. Екінші тор құрылмайды', $$select public.a782_admin_create_bracket(null, pg_temp.tid('test4-po'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], now(), 60)$$, '23505');
select pg_temp.fails('Б7. Тордағы матч болдырылмайды', $$select public.a782_admin_cancel_fixture(null, pg_temp.bfx(1, 0))$$, 'P0001');
select pg_temp.fails('Б8. Плей-оффта тең нәтиже жоқ', $$select public.a782_admin_confirm_fixture(null, pg_temp.bfx(1, 0), 1, 1)$$, '22023');
select pg_temp.ok('Б9. 1-матч: B1 жеңді', $$select public.a782_admin_confirm_fixture(null, pg_temp.bfx(1, 0), 2, 1)$$);
select pg_temp.is_true('Б10. Көрші матч расталмаған: финал әлі жоқ', $$pg_temp.bfx(2, 0) is null$$);
select pg_temp.ok('Б11. 2-матч: B4 жеңді', $$select public.a782_admin_confirm_fixture(null, pg_temp.bfx(1, 1), 0, 3)$$);
select pg_temp.is_true('Б12. Финал: B1 — B4, уақыты белгіленбеген', $$(select guild_a = pg_temp.gid('test4-b1') and guild_b = pg_temp.gid('test4-b4') and round = 'Финал' and scheduled_at is null from public.tournament_fixtures where id = pg_temp.bfx(2, 0))$$);
select pg_temp.is_true('Б13. Жария торда тор өлшемі және орын бар', $$(select bool_and((x->>'bracket_size')::int = 4 and x ? 'br') from jsonb_array_elements(public.a782_tournament_fixtures('test4-po', null)) x)$$);
select pg_temp.ok('Б14. Финал расталды', $$select public.a782_admin_confirm_fixture(null, pg_temp.bfx(2, 0), 1, 0)$$);
select pg_temp.is_true('Б15. Финалдан кейін жаңа матч құрылмайды; үшінші орын матчы (B2–B3) жартылай финалдан кейін құрылған', $$(select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-po')) = 4
  and (select guild_a = pg_temp.gid('test4-b2') and guild_b = pg_temp.gid('test4-b3') and round = 'Үшінші орын' and not require_video and status = 'scheduled' from public.tournament_fixtures where id = pg_temp.bfx(2, 1))$$);
select pg_temp.denied('Б16. anon тор құра алмайды', 'anon', $$select public.a782_admin_create_bracket(null, null, null, null, 0)$$);

-- К. Расталған нәтижені түзету (тек Owner, себеп міндетті, плей-оффта келесі тур ойналмаса ғана жеңімпаз ауысады)
select pg_temp.fails('К1. Себепсіз түзетілмейді', $$select public.a782_admin_correct_fixture(null, pg_temp.bfx(2, 0), 0, 1, '')$$, '22023');
select pg_temp.fails('К2. Өзгеріссіз нәтиже', $$select public.a782_admin_correct_fixture(null, pg_temp.bfx(2, 0), 1, 0, 'қате')$$, '22023');
select pg_temp.fails('К3. Плей-оффта тең нәтижеге түзетілмейді', $$select public.a782_admin_correct_fixture(null, pg_temp.bfx(2, 0), 1, 1, 'қате')$$, '22023');
select pg_temp.fails('К4. Финал расталған: жартылай финалдың жеңімпазы ауыспайды', $$select public.a782_admin_correct_fixture(null, pg_temp.bfx(1, 0), 1, 2, 'қате енгізілді')$$, 'P0001');
select pg_temp.ok('К5. Жеңімпаз ауыспаса жартылай финал есебі түзетіледі', $$select public.a782_admin_correct_fixture(null, pg_temp.bfx(1, 0), 3, 1, 'есеп қате енгізілді')$$);
select pg_temp.ok('К6. Финал нәтижесі түзетілді (B4 жеңді)', $$select public.a782_admin_correct_fixture(null, pg_temp.bfx(2, 0), 0, 2, 'скриншот бойынша')$$);
select pg_temp.is_true('К7. Ескі матч жазбасы өшті, матч саны өзгермеді, жаңа есеп', $$(select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-po')) = 3
  and (select m.score_a || ':' || m.score_b from public.tournament_fixtures f join public.tournament_matches m on m.id = f.match_id where f.id = pg_temp.bfx(2, 0)) = '0:2'
  and (select m.score_a || ':' || m.score_b from public.tournament_fixtures f join public.tournament_matches m on m.id = f.match_id where f.id = pg_temp.bfx(1, 0)) = '3:1'$$);
select pg_temp.is_true('К8. Түзету журналда (ескі/жаңа есеп, себеп)', $$(select count(*) from public.audit_log where action = 'tournament.fixture_corrected' and details->>'old' = '1:0' and details->>'new' = '0:2' and details->>'reason' = 'скриншот бойынша') = 1$$);
select pg_temp.ok('К9. Екінші тор: жартылай финалдар расталды, финал әлі ойналмаған', $$
  select public.a782_admin_save_tournament(null, null, 'test4-pq', 'Test4 PQ', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-pq'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-pq'), pg_temp.gid('test4-b' || i)) from generate_series(1, 4) i;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-pq'), 'ongoing');
  select public.a782_admin_create_bracket(null, pg_temp.tid('test4-pq'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], null, 0);
  select public.a782_admin_confirm_fixture(null, id, 2, 0) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and bracket_round = 1 order by bracket_slot$$);
select pg_temp.ok('К10. 2-жартылай финалдың жеңімпазы ауысты (B4 жеңді)', $$select public.a782_admin_correct_fixture(null, (select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and bracket_round = 1 and bracket_slot = 1), 0, 2, 'қате гильдия жазылды')$$);
select pg_temp.is_true('К11. Финалда B3 орнына B4 тұр', $$(select guild_a = pg_temp.gid('test4-b1') and guild_b = pg_temp.gid('test4-b4') from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and status <> 'cancelled' and bracket_round = 2 and bracket_slot = 0)$$);
select pg_temp.fails('К12. Расталмаған матч түзетілмейді', $$select public.a782_admin_correct_fixture(null, (select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and status <> 'cancelled' and bracket_round = 2 and bracket_slot = 0), 1, 0, 'қате')$$, 'P0001');
select pg_temp.denied('К13. anon түзете алмайды', 'anon', $$select public.a782_admin_correct_fixture(null, null, 0, 0, 'x')$$);

-- Ш. Басшы шектеуі басшылық ауысқанда сақталады (Codex #1: балама аккаунт арқылы айналып өту жоқ)
select pg_temp.ok('Ш1. F2-ге жаңа мүше 299 (F2 басшысы 206 тек reschedule құқығымен)', $$select public.a782_ensure_account(999999990000299, 'P299', null);
  insert into public.guild_members (guild_id, account_id, role) values (pg_temp.gid('test4-f2'), pg_temp.acc(299), 'member')$$);
select pg_temp.ok('Ш2. Шектелген басшы басшылықты 299-ға өзі береді', $$select public.a782_transfer_guild_leadership(pg_temp.gid('test4-f2'), pg_temp.acc(299), pg_temp.acc(206), 'guild_leader', 'балама аккаунт')$$);
select pg_temp.is_true('Ш3. Жаңа басшыда да сол шектеу: логотип жоқ, reschedule бар; ескі басшыда ешнәрсе жоқ', $$not public.a782_leader_can(pg_temp.gid('test4-f2'), pg_temp.acc(299), 'edit_logo')
  and public.a782_leader_can(pg_temp.gid('test4-f2'), pg_temp.acc(299), 'reschedule')
  and not public.a782_leader_can(pg_temp.gid('test4-f2'), pg_temp.acc(206), 'reschedule')
  and (public.a782_leader_permissions(pg_temp.gid('test4-f2'))->>'custom')::boolean
  and (select count(*) from public.guild_leader_permissions where guild_id = pg_temp.gid('test4-f2')) = 1$$);
select pg_temp.fails('Ш4. Жаңа басшы шектелген құқықты қолдана алмайды', $$select public.a782_set_guild_media(pg_temp.acc(299), 'guild_leader', pg_temp.gid('test4-f2'), 'logo', null)$$, '42501');

-- М. Матч пен уақыт тек жүріп жатқан турнирде (Codex #8, #9)
select pg_temp.ok('М1. test4-pr турнирі тіркеу кезеңінде, F1 және F2 қабылданған', $$
  select public.a782_admin_save_tournament(null, null, 'test4-pr', 'Test4 PR', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-pr'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-pr'), pg_temp.gid(x)) from unnest(array['test4-f1', 'test4-f2']) x$$);
select pg_temp.fails('М2. Тіркеу кезеңінде матч құрылмайды', $$select public.a782_admin_create_fixture(null, pg_temp.tid('test4-pr'), pg_temp.gid('test4-f1'), pg_temp.gid('test4-f2'), '1-тур', now() + interval '2 day')$$, 'P0001');
select pg_temp.ok('М3. Жүріп жатқанда матч құрылады, сосын турнир тоқтатылады', $$
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-pr'), 'ongoing');
  select public.a782_admin_create_fixture(null, pg_temp.tid('test4-pr'), pg_temp.gid('test4-f1'), pg_temp.gid('test4-f2'), 'PR-тур', now() + interval '2 day');
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-pr'), 'cancelled')$$);
select pg_temp.fails('М4. Тоқтатылған турнирде Owner уақытты өзгерте алмайды', $$select public.a782_admin_reschedule_fixture(null, (select id from public.tournament_fixtures where round = 'PR-тур'), now() + interval '3 day')$$, 'P0001');
select pg_temp.fails('М5. Тоқтатылған турнирде басшы уақыт өтінімін жібере алмайды', $$select public.a782_request_fixture_time(pg_temp.acc(299), 'guild_leader', (select id from public.tournament_fixtures where round = 'PR-тур'), pg_temp.gid('test4-f2'), now() + interval '3 day', 'кешігеміз')$$, 'P0001');

-- Ж. Жоба турнир гильдия профилінде көрінбейді (Codex #6)
select pg_temp.ok('Ж1. Owner F1-ді жоба турнирге қосады', $$select public.a782_admin_save_tournament(null, null, 'test4-secret', 'Құпия жоба', 'test4-ff', '', '', '', 8, 1, 5, 0, null, null, now() + interval '9 day', null);
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-secret'), pg_temp.gid('test4-f1'))$$);
select pg_temp.is_true('Ж2. Гильдия профилінде жоба турнир жоқ', $$not exists (select 1 from jsonb_array_elements(public.a782_guild_profile('test4-f1')->'tournaments') x where x->>'slug' = 'test4-secret')
  and exists (select 1 from public.tournament_registrations where tournament_id = pg_temp.tid('test4-secret') and status = 'approved')$$);
select pg_temp.is_true('К14. Жұп ауысқанда финалдағы қарсылас та жаңа хабар алады, еске салу қайта қосылады', $$(select count(*) from public.a782_notifications where kind = 'fixture.new' and payload->>'opponent' = 'Test4 B4' and payload->>'tournament' = 'Test4 PQ') = 3
  and (select guild_a = pg_temp.gid('test4-b2') and guild_b = pg_temp.gid('test4-b3') from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and status <> 'cancelled' and bracket_round = 2 and bracket_slot = 1)
  and (select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and status = 'cancelled' and bracket_round = 2 and bracket_slot = 1) = 1
  and (select reminded_at is null from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and status <> 'cancelled' and bracket_round = 2 and bracket_slot = 0)$$);

-- Д. Жалған нәтижеден қорғау: екі басшының тәуелсіз есебі, дау, дәлел, Owner шешімі, жаза (B1..B4 басшылары: 207..210)
select pg_temp.ok('Д1. Даулы тор: test4-dz, 4 гильдия (жартылай финал: B1–B2, B3–B4)', $$
  select public.a782_admin_save_tournament(null, null, 'test4-dz', 'Test4 DZ', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-dz'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-dz'), pg_temp.gid('test4-b' || i)) from generate_series(1, 4) i;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-dz'), 'ongoing');
  select public.a782_admin_create_bracket(null, pg_temp.tid('test4-dz'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], now() + interval '1 hour', 60)$$);
create function pg_temp.dz(r int, sl int) returns uuid language sql as $f$ select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-dz') and bracket_round = r and bracket_slot = sl and status <> 'cancelled' $f$;
select pg_temp.ok('Д2. B1 басшысы өз есебін жібереді (скриншот)', $$select public.a782_submit_fixture_report(pg_temp.acc(207), 'guild_leader', pg_temp.dz(1, 0), pg_temp.gid('test4-b1'), 2, 0, 'https://example.com/b1.png', '', 'screenshot')$$);
select pg_temp.is_true('Д3. Бір есеп — әлі open (екінші тарап күтілуде)', $$(select review from public.tournament_fixtures where id = pg_temp.dz(1, 0)) = 'open'$$);
select pg_temp.ok('Д4. B2 басшысы тәуелсіз, сол есепті жібереді', $$select public.a782_submit_fixture_report(pg_temp.acc(208), 'guild_leader', pg_temp.dz(1, 0), pg_temp.gid('test4-b2'), 2, 0, 'https://example.com/b2.png', '', 'screenshot')$$);
select pg_temp.is_true('Д5. Есептер сәйкес → Owner растауын күтеді', $$(select review from public.tournament_fixtures where id = pg_temp.dz(1, 0)) = 'awaiting_owner'$$);
select pg_temp.ok('Д6. Owner сәйкес есепті бекітеді', $$select public.a782_admin_resolve_fixture(null, pg_temp.dz(1, 0), 'approve', 2, 0, '')$$);
select pg_temp.ok('Д7. B3 мен B4 басшылары әртүрлі есеп жібереді', $$
  select public.a782_submit_fixture_report(pg_temp.acc(209), 'guild_leader', pg_temp.dz(1, 1), pg_temp.gid('test4-b3'), 2, 1, 'https://example.com/b3.png', '', 'screenshot');
  select public.a782_submit_fixture_report(pg_temp.acc(210), 'guild_leader', pg_temp.dz(1, 1), pg_temp.gid('test4-b4'), 1, 2, 'https://example.com/b4.mp4', '', 'video')$$);
select pg_temp.is_true('Д8. Сәйкес емес → DISPUTED, екі басшыға хабар', $$(select review from public.tournament_fixtures where id = pg_temp.dz(1, 1)) = 'disputed'
  and (select count(*) from public.a782_notifications where kind = 'fixture.disputed' and payload->>'tournament' = 'Test4 DZ') = 2$$);
select pg_temp.is_true('Д9. Owner кезегінде даулы матч бірінші', $$(public.a782_admin_review_queue()->0->>'id')::uuid = pg_temp.dz(1, 1) and public.a782_admin_review_queue()->0->>'review' = 'disputed'
  and jsonb_array_length(public.a782_admin_review_queue()->0->'reports') = 2$$);
select pg_temp.fails('Д10. Даулы матч тікелей расталмайды', $$select public.a782_admin_confirm_fixture(null, pg_temp.dz(1, 1), 2, 1)$$, 'P0001');
select pg_temp.fails('Д11. Даулы матчты себепсіз бекітуге болмайды', $$select public.a782_admin_resolve_fixture(null, pg_temp.dz(1, 1), 'approve', 2, 1, '')$$, '22023');
select pg_temp.is_true('Д12. Дау шешілмейінше жеңімпаз финалға өтпейді, матч кестеге түспейді', $$pg_temp.dz(2, 0) is null
  and (select count(*) from public.tournament_matches m join public.tournament_fixtures f on f.match_id = m.id where f.id = pg_temp.dz(1, 1)) = 0$$);
select pg_temp.ok('Д13. Owner қосымша дәлел сұрайды', $$select public.a782_admin_resolve_fixture(null, pg_temp.dz(1, 1), 'request_evidence', null, null, 'Соңғы раундтың толық видеосын жіберіңіз')$$);
select pg_temp.is_true('Д14. Күйі evidence_requested, басшыларға себебімен хабар', $$(select review from public.tournament_fixtures where id = pg_temp.dz(1, 1)) = 'evidence_requested'
  and (select count(*) from public.a782_notifications where kind = 'fixture.review' and payload->>'decision' = 'request_evidence') = 2$$);
select pg_temp.ok('Д15. B4 басшысы қосымша видео дәлел қосады', $$select public.a782_submit_fixture_evidence(pg_temp.acc(210), 'guild_leader', pg_temp.dz(1, 1), pg_temp.gid('test4-b4'), 'https://example.com/b4-full.mp4', 'video', 'толық раунд')$$);
select pg_temp.fails('Д16. Бөтен матчқа дәлел жіберілмейді', $$select public.a782_submit_fixture_evidence(pg_temp.acc(207), 'guild_leader', pg_temp.dz(1, 1), pg_temp.gid('test4-b1'), 'https://example.com/x.png', 'screenshot', '')$$, '42501');
select pg_temp.fails('Д17. Дәлел сілтемесін өзгертуге болмайды', $$update public.fixture_evidence set url = 'https://example.com/fake.mp4'$$, '42501');
select pg_temp.fails('Д18. Дәлелді өшіруге болмайды', $$delete from public.fixture_evidence$$, '42501');
select pg_temp.fails('Д19. Жіберілген есептің санын өзгертуге болмайды', $$update public.fixture_reports set score_a = 9 where fixture_id = pg_temp.dz(1, 1)$$, '42501');
select pg_temp.fails('Д20. Жіберілген есептің дәлелін ауыстыруға болмайды', $$update public.fixture_reports set proof_url = 'https://example.com/other.png' where fixture_id = pg_temp.dz(1, 1)$$, '42501');
select pg_temp.fails('Д21. Есепті өшіруге болмайды', $$delete from public.fixture_reports where fixture_id = pg_temp.dz(1, 1)$$, '42501');
select pg_temp.fails('Д22. Басшы сол матчқа екінші есеп жібере алмайды', $$select public.a782_submit_fixture_report(pg_temp.acc(209), 'guild_leader', pg_temp.dz(1, 1), pg_temp.gid('test4-b3'), 1, 2, 'https://example.com/b3b.png', '', 'screenshot')$$, '23505');
select pg_temp.ok('Д23. Owner дәлел бойынша B4 жеңісін бекітеді (себебімен)', $$select public.a782_admin_resolve_fixture(null, pg_temp.dz(1, 1), 'approve', 1, 2, 'B4 видеосы B4 жеңісін көрсетеді')$$);
select pg_temp.is_true('Д24. Финал құрылды (B1–B4), видео міндетті; есептер шешілді; шешім журналда', $$(select guild_a = pg_temp.gid('test4-b1') and guild_b = pg_temp.gid('test4-b4') and require_video from public.tournament_fixtures where id = pg_temp.dz(2, 0))
  and (select array_agg(status order by status) from public.fixture_reports where fixture_id = pg_temp.dz(1, 1)) = array['accepted', 'rejected']
  and (select count(*) from public.audit_log where action = 'fixture.review' and details->>'decision' = 'approve' and details->>'review_before' = 'evidence_requested' and details->>'reason' like 'B4 видеосы%') = 1$$);
select pg_temp.fails('Д25. Финалға скриншот жеткіліксіз (видео/стрим міндетті)', $$select public.a782_submit_fixture_report(pg_temp.acc(207), 'guild_leader', pg_temp.dz(2, 0), pg_temp.gid('test4-b1'), 3, 0, 'https://example.com/f.png', '', 'screenshot')$$, '22023');
select pg_temp.ok('Д26. Финалға стрим жазбасы қабылданады', $$select public.a782_submit_fixture_report(pg_temp.acc(207), 'guild_leader', pg_temp.dz(2, 0), pg_temp.gid('test4-b1'), 3, 0, 'https://example.com/stream', '', 'stream')$$);
select pg_temp.ok('Д27. Owner B3-ке жалған есеп үшін ескерту береді', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-dz'), pg_temp.gid('test4-b3'), 'warning', 'Жалған есеп жіберді (2:1)', pg_temp.dz(1, 1))$$);
select pg_temp.fails('Д28. Себепсіз жаза жоқ', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-dz'), pg_temp.gid('test4-b4'), 'disqualify', 'x', null)$$, '22023');
select pg_temp.ok('Д29. Owner B4-ті турнирден шеттетеді', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-dz'), pg_temp.gid('test4-b4'), 'disqualify', 'Финалда жалған дәлел жіберді', null)$$);
select pg_temp.is_true('Д29а. B4-тің финалы 0:3 техникалық жеңіліс (B1 жеңді)', $$(select m.score_a || ':' || m.score_b from public.tournament_fixtures f join public.tournament_matches m on m.id = f.match_id where f.id = pg_temp.dz(2, 0)) = '3:0'$$);
select pg_temp.is_true('Д29б. B4 тіркеуі алынды', $$(select status from public.tournament_registrations where tournament_id = pg_temp.tid('test4-dz') and guild_id = pg_temp.gid('test4-b4') order by created_at desc limit 1) = 'withdrawn'$$);
select pg_temp.fails('Д30. Шеттетілген гильдия қайта шеттетілмейді / орын ала алмайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-dz'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test4-b4'), 'place', 1)))$$, '23514');
select pg_temp.fails('Д31. Жаза жазбасын өзгертуге болмайды', $$update public.guild_sanctions set reason = 'өшірілді'$$, '42501');
select pg_temp.is_true('Д32. Жазалар журналда, басшыларға хабар кетті', $$(select count(*) from public.audit_log where action = 'tournament.sanction') = 2
  and (select count(*) from public.a782_notifications where kind = 'guild.sanction') = 2
  and jsonb_array_length(public.a782_admin_sanctions(pg_temp.tid('test4-dz'))) = 2$$);
select pg_temp.ok('Д33. Owner кез келген матчқа видео талабын қояды', $$select public.a782_admin_set_fixture_video(null, (select id from public.tournament_fixtures where status = 'scheduled' order by created_at limit 1), true)$$);
select pg_temp.denied('Д34. authenticated шешім қабылдай алмайды', 'authenticated', $$select public.a782_admin_resolve_fixture(null, null, 'approve', 0, 0, 'x')$$);
select pg_temp.denied('Д35. anon дәлел жібере алмайды', 'anon', $$select public.a782_submit_fixture_evidence(null, 'guild_leader', null, null, 'https://example.com/a.png', 'video', '')$$);
-- Codex тексеруінен кейінгі түзетулер
select pg_temp.ok('Д36. Екінші даулы тор: test4-dz2 (B1–B2, B3–B4)', $$
  select public.a782_admin_save_tournament(null, null, 'test4-dz2', 'Test4 DZ2', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-dz2'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-dz2'), pg_temp.gid('test4-b' || i)) from generate_series(1, 4) i;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-dz2'), 'ongoing');
  select public.a782_admin_create_bracket(null, pg_temp.tid('test4-dz2'), array[pg_temp.gid('test4-b1'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), pg_temp.gid('test4-b4')], now() + interval '1 hour', 60);
  select public.a782_submit_fixture_report(pg_temp.acc(207), 'guild_leader', f.id, pg_temp.gid('test4-b1'), 2, 0, 'https://example.com/z1.png', '', 'screenshot'),
         public.a782_submit_fixture_report(pg_temp.acc(208), 'guild_leader', f.id, pg_temp.gid('test4-b2'), 2, 0, 'https://example.com/z2.png', '', 'screenshot')
    from public.tournament_fixtures f where f.tournament_id = pg_temp.tid('test4-dz2') and f.bracket_round = 1 and f.bracket_slot = 0$$);
create function pg_temp.dz2(r int, sl int) returns uuid language sql as $f$ select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-dz2') and bracket_round = r and bracket_slot = sl and status <> 'cancelled' $f$;
select pg_temp.fails('Д37. Сәйкес есептерге қарсы нәтижені тікелей растауға болмайды', $$select public.a782_admin_confirm_fixture(null, pg_temp.dz2(1, 0), 0, 2)$$, 'P0001');
select pg_temp.ok('Д38. Owner видео талабын қосады (есептер тек скриншот)', $$select public.a782_admin_set_fixture_video(null, pg_temp.dz2(1, 0), true)$$);
select pg_temp.is_true('Д38а. Матч видео дәлелін күтеді, басшыларға хабар', $$(select review from public.tournament_fixtures where id = pg_temp.dz2(1, 0)) = 'evidence_requested'
  and (select count(*) from public.a782_notifications where kind = 'fixture.review' and payload->>'tournament' = 'Test4 DZ2') = 2$$);
select pg_temp.fails('Д38б. Видеосыз тікелей растау жоқ', $$select public.a782_admin_confirm_fixture(null, pg_temp.dz2(1, 0), 2, 0)$$, 'P0001');
select pg_temp.ok('Д39. Видео келді, Owner себебімен бекітеді (B1 жеңді)', $$
  select public.a782_submit_fixture_evidence(pg_temp.acc(207), 'guild_leader', pg_temp.dz2(1, 0), pg_temp.gid('test4-b1'), 'https://example.com/z1.mp4', 'video', '');
  select public.a782_admin_resolve_fixture(null, pg_temp.dz2(1, 0), 'approve', 2, 0, 'Видео 2:0 көрсетеді')$$);
select pg_temp.fails('Д40. Келесі турды күтіп тұрған B1-ді шеттету тоқтатылады', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-dz2'), pg_temp.gid('test4-b1'), 'disqualify', 'Жалған видео жіберді', null)$$, 'P0001');
select pg_temp.ok('Д41. B3 есепсіз қосымша дәлел жібереді', $$select public.a782_submit_fixture_evidence(pg_temp.acc(209), 'guild_leader', pg_temp.dz2(1, 1), pg_temp.gid('test4-b3'), 'https://example.com/z3.mp4', 'video', 'алдын ала')$$);
select pg_temp.is_true('Д41а. Есепсіз дәлел де Owner кезегінде', $$exists (select 1 from jsonb_array_elements(public.a782_admin_review_queue()) q where (q->>'id')::uuid = pg_temp.dz2(1, 1))$$);
select pg_temp.ok('Д42. Қатар матч расталды → финал құрылды → енді B1 шеттетіледі', $$
  select public.a782_admin_confirm_fixture(null, pg_temp.dz2(1, 1), 1, 0);
  select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-dz2'), pg_temp.gid('test4-b1'), 'disqualify', 'Жалған видео жіберді', null)$$);
select pg_temp.is_true('Д42а. Финал B1 үшін 0:3 техникалық жеңіліс', $$(select case when f.guild_a = pg_temp.gid('test4-b1') then m.score_a || ':' || m.score_b else m.score_b || ':' || m.score_a end
  from public.tournament_fixtures f join public.tournament_matches m on m.id = f.match_id where f.id = pg_temp.dz2(2, 0)) = '0:3'$$);select pg_temp.is_true('Д43. Даулы матч пен жаңа дәлел Owner хабар кезегінде, бір-ақ рет', $$(select count(*) from jsonb_array_elements(public.a782_owner_alerts_claim(50)) x where (x->>'id')::uuid = pg_temp.dz(2, 0)) = 0
  and (select count(*) from public.tournament_fixtures where owner_alert and status = 'scheduled') = 0$$);
select pg_temp.ok('Д43а. Жаңа дау Owner кезегіне түседі', $$
  select public.a782_admin_save_tournament(null, null, 'test4-dz3', 'Test4 DZ3', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-dz3'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-dz3'), pg_temp.gid('test4-b' || i)) from generate_series(2, 3) i;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-dz3'), 'ongoing');
  select public.a782_admin_create_fixture(null, pg_temp.tid('test4-dz3'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), '1-тур', now() + interval '2 hour');
  select public.a782_submit_fixture_report(pg_temp.acc(208), 'guild_leader', f.id, pg_temp.gid('test4-b2'), 2, 0, 'https://example.com/y2.png', '', 'screenshot'),
         public.a782_submit_fixture_report(pg_temp.acc(209), 'guild_leader', f.id, pg_temp.gid('test4-b3'), 0, 2, 'https://example.com/y3.png', '', 'screenshot')
    from public.tournament_fixtures f where f.tournament_id = pg_temp.tid('test4-dz3')$$);
select pg_temp.ok('Д43б. Бот Owner кезегін алады', $$select public.a782_owner_alerts_claim(50)$$);
select pg_temp.is_true('Д43в. Кезек босады (қайта жіберілмейді)', $$public.a782_owner_alerts_claim(50) = '[]'::jsonb
  and (select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-dz3') and review = 'disputed' and not owner_alert) = 1$$);
select pg_temp.is_true('Д44. Гильдия рейтинг тарихы ашық тізім ретінде қайтады', $$jsonb_typeof(public.a782_guild_rating_history('test4-b1')) = 'array'
  and public.a782_guild_rating_history('zz-joq') = '[]'::jsonb$$);
select pg_temp.denied('Д45. anon Owner хабар кезегін ала алмайды', 'anon', $$select public.a782_owner_alerts_claim(5)$$);
-- Codex қауіпсіздік аудитінен кейінгі түзетулер
select pg_temp.fails('Д46. Дау шешілмей турнир аяқталмайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-dz3'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test4-b2'), 'place', 1)))$$, 'P0001');
select pg_temp.ok('Д47. Екі басшы бірдей 1:0 жібереді', $$
  select public.a782_admin_create_fixture(null, pg_temp.tid('test4-dz3'), pg_temp.gid('test4-b2'), pg_temp.gid('test4-b3'), '2-тур', now() + interval '3 hour');
  select public.a782_submit_fixture_report(pg_temp.acc(208), 'guild_leader', f.id, pg_temp.gid('test4-b2'), 1, 0, 'https://example.com/w2.png', '', 'screenshot'),
         public.a782_submit_fixture_report(pg_temp.acc(209), 'guild_leader', f.id, pg_temp.gid('test4-b3'), 1, 0, 'https://example.com/w3.png', '', 'screenshot')
    from public.tournament_fixtures f where f.tournament_id = pg_temp.tid('test4-dz3') and f.round = '2-тур'$$);
select pg_temp.fails('Д47а. Сәйкес есептерге қарсы шешім себепсіз болмайды', $$select public.a782_admin_resolve_fixture(null, (select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-dz3') and round = '2-тур'), 'approve', 0, 1, '')$$, '22023');
select pg_temp.fails('Д48. Түзетуден кейін ескі финал ID-і расталмайды (ескі бот батырмасы)', $$select public.a782_admin_confirm_fixture(null, (select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-pq') and status = 'cancelled' and bracket_round = 2 and bracket_slot = 0), 1, 0)$$, 'P0001');
select pg_temp.ok('Д49. Басшылықтан кеткен адамға арналған кезектегі хабар', $$insert into public.a782_notifications (account_id, telegram_id, kind, payload)
  values (pg_temp.acc(207), (select telegram_id from public.accounts where id = pg_temp.acc(207)), 'fixture.review', jsonb_build_object('guild', 'Бұрынғы гильдия'))$$);
select pg_temp.ok('Д49а. Бот кезекті алады', $$select public.a782_notifications_claim(100)$$);
select pg_temp.is_true('Д49б. Ол жіберілмейді (not_leader)', $$(select state || ':' || last_error from public.a782_notifications where payload->>'guild' = 'Бұрынғы гильдия') = 'failed:not_leader'$$);-- 32 және 64 гильдиялық тордың логикасы: соңына дейін ойнатылады
select pg_temp.ok('ТР1. 64 тест гильдиясы', $$select public.a782_create_guild(null, 'test4-x' || i, 'Test4 X' || i, 'Test4 FF', '', '', '', 999999990001000 + i, 'LX' || i, '') from generate_series(1, 64) i$$);
create function pg_temp.play_out(p_t uuid) returns int language plpgsql as $f$
declare n int := 0; fx record;
begin
  loop
    select id into fx from public.tournament_fixtures where tournament_id = p_t and status = 'scheduled' and bracket_round is not null order by bracket_round, bracket_slot limit 1;
    exit when not found;
    perform public.a782_admin_confirm_fixture(null, fx.id, 2, 0);
    n := n + 1;
  end loop;
  return n;
end $f$;
create function pg_temp.make_bracket(p_slug text, p_n int) returns void language plpgsql as $f$
begin
  perform public.a782_admin_save_tournament(null, null, p_slug, 'Test4 ' || p_n, 'test4-ff', '', '', '', 64, 1, 5, 2, null, null, now() + interval '1 day', null);
  perform public.a782_admin_set_tournament_status(null, pg_temp.tid(p_slug), 'registration');
  perform public.a782_admin_add_guild(null, pg_temp.tid(p_slug), pg_temp.gid('test4-x' || i)) from generate_series(1, p_n) i;
  perform public.a782_admin_set_tournament_status(null, pg_temp.tid(p_slug), 'ongoing');
  perform public.a782_admin_create_bracket(null, pg_temp.tid(p_slug), (select array_agg(pg_temp.gid('test4-x' || i) order by i) from generate_series(1, p_n) i), now() + interval '1 hour', 30);
end $f$;
select pg_temp.ok('ТР2. 32 гильдиялық тор құрылды', $$select pg_temp.make_bracket('test4-t32', 32)$$);
select pg_temp.is_true('ТР3. 32: бірінші турда 16 матч', $$(select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-t32') and bracket_round = 1) = 16$$);
select pg_temp.is_true('ТР4. 32: соңына дейін 32 матч (үшінші орынмен) расталды', $$pg_temp.play_out(pg_temp.tid('test4-t32')) = 32$$);
select pg_temp.is_true('ТР5. 32: турлар 16/8/4/2/2 (финал + үшінші орын), финал видеомен, чемпион — X1', $$(select array_agg(c order by r) from (select bracket_round r, count(*) c from public.tournament_fixtures
     where tournament_id = pg_temp.tid('test4-t32') and status = 'confirmed' group by 1) q) = array[16, 8, 4, 2, 2]::bigint[]
  and (select require_video and guild_a = pg_temp.gid('test4-x1') from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-t32') and bracket_round = 5 and bracket_slot = 0)
  and (select count(*) from public.tournament_matches m join public.tournament_fixtures f on f.match_id = m.id where f.tournament_id = pg_temp.tid('test4-t32')) = 32$$);
select pg_temp.ok('ТР6. 64 гильдиялық тор құрылды', $$select pg_temp.make_bracket('test4-t64', 64)$$);
select pg_temp.is_true('ТР7. 64: соңына дейін 64 матч (үшінші орынмен) расталды', $$pg_temp.play_out(pg_temp.tid('test4-t64')) = 64$$);
select pg_temp.is_true('ТР8. 64: турлар 32/16/8/4/2/2, жалғыз финал, әр гильдия бір-ақ рет жеңіледі', $$(select array_agg(c order by r) from (select bracket_round r, count(*) c from public.tournament_fixtures
     where tournament_id = pg_temp.tid('test4-t64') and status = 'confirmed' group by 1) q) = array[32, 16, 8, 4, 2, 2]::bigint[]
  and (select count(distinct case when m.score_a > m.score_b then f.guild_b else f.guild_a end) from public.tournament_fixtures f join public.tournament_matches m on m.id = f.match_id
        where f.tournament_id = pg_temp.tid('test4-t64')) = 63$$);



-- ===================== Ф. Соңғы сынақ: 8 гильдиялық турнир басынан аяғына дейін (рейтинг v1) =====================
create function pg_temp.ff(p_slug text, r int, s int) returns uuid language sql as $f$ select id from public.tournament_fixtures where tournament_id = pg_temp.tid(p_slug) and bracket_round = r and bracket_slot = s and status <> 'cancelled' $f$;
create function pg_temp.pts(p_slug text, p_guild text, p_kind text default null) returns bigint language sql as $f$
  select coalesce(sum(points), 0) from public.rating_events where tournament_id = pg_temp.tid(p_slug) and guild_id = pg_temp.gid(p_guild) and (p_kind is null or kind = p_kind) $f$;
select pg_temp.ok('Ф1. Рейтинг формуласы v1 сақталып, Owner бекітті: жеңіс +30, орын 100/60/30, қатысу 0', $$
  select public.a782_admin_save_rating_formula(null, 'test4-ff', '{"type":"placement_table","places":[100,60,30],"participation":0,"min_guilds":4,"match_win":30}', 'v1');
  select public.a782_admin_approve_rating_formula(null, (select max(id) from public.rating_formulas where game = 'Test4 FF'))$$);
select pg_temp.ok('Ф2. 8 гильдиялық турнир, жеребе: X1–X2, X3–X4, X5–X6, X7–X8', $$select pg_temp.make_bracket('test4-f8', 8)$$);
select pg_temp.is_true('Ф3. 1/4 финал: 4 матч, BYE жоқ, мерзімдер әдепкі 15/60', $$(select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-f8') and bracket_round = 1) = 4
  and public.a782_tournament_meta('test4-f8') = '{"byes": [], "late_wait_minutes": 15, "report_deadline_minutes": 60}'::jsonb$$);
select pg_temp.ok('Ф4. 1/4 (X1–X2): екі басшы бірдей 2:1 жіберді', $$
  select public.a782_submit_fixture_report(pg_temp.acc(1001), 'guild_leader', pg_temp.ff('test4-f8', 1, 0), pg_temp.gid('test4-x1'), 2, 1, 'https://example.com/f1.png', '', 'screenshot');
  select public.a782_submit_fixture_report(pg_temp.acc(1002), 'guild_leader', pg_temp.ff('test4-f8', 1, 0), pg_temp.gid('test4-x2'), 2, 1, 'https://example.com/f2.png', '', 'screenshot')$$);
select pg_temp.ok('Ф5. Owner растады', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 1, 0), 2, 1)$$);
select pg_temp.ok('Ф6. Жалған нәтиже: X4 басшысы өзін жеңімпаз деп жіберді (X3 2:0 деп)', $$
  select public.a782_submit_fixture_report(pg_temp.acc(1003), 'guild_leader', pg_temp.ff('test4-f8', 1, 1), pg_temp.gid('test4-x3'), 2, 0, 'https://example.com/f3.png', '', 'screenshot');
  select public.a782_submit_fixture_report(pg_temp.acc(1004), 'guild_leader', pg_temp.ff('test4-f8', 1, 1), pg_temp.gid('test4-x4'), 0, 2, 'https://example.com/f4.png', '', 'screenshot')$$);
select pg_temp.is_true('Ф7. Дау: DISPUTED, Owner-ге хабар белгісі, тікелей растау тыйым', $$(select review = 'disputed' and owner_alert from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 1, 1))$$);
select pg_temp.fails('Ф8. Даулы матч тікелей расталмайды', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 1, 1), 2, 0)$$, 'P0001');
select pg_temp.ok('Ф9. Owner дәлел бойынша X3 жеңісін себебімен бекітті', $$select public.a782_admin_resolve_fixture(null, pg_temp.ff('test4-f8', 1, 1), 'approve', 2, 0, 'Видео бойынша X3 жеңді, X4 есебі жалған')$$);
select pg_temp.ok('Ф10. X5–X6 2:0, X7–X8 0:2 (қате енгізілді)', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 1, 2), 2, 0);
  select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 1, 3), 0, 2)$$);
select pg_temp.is_true('Ф11. Жартылай финалдар: X1–X3, X5–X8', $$(select guild_a = pg_temp.gid('test4-x1') and guild_b = pg_temp.gid('test4-x3') from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 2, 0))
  and (select guild_a = pg_temp.gid('test4-x5') and guild_b = pg_temp.gid('test4-x8') from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 2, 1))$$);
select pg_temp.ok('Ф12. Қауіпсіз түзету: X7–X8 нәтижесі 2:0 болып түзетілді (себебімен)', $$select public.a782_admin_correct_fixture(null, pg_temp.ff('test4-f8', 1, 3), 2, 0, 'Скриншотта X7 жеңгені анық')$$);
select pg_temp.is_true('Ф13. Жартылай финал жаңа ID-мен X5–X7; ескі X8 жеңісі өшті', $$(select guild_a = pg_temp.gid('test4-x5') and guild_b = pg_temp.gid('test4-x7') from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 2, 1))
  and (select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-f8') and bracket_round = 2 and bracket_slot = 1 and status = 'cancelled') = 1
  and not exists (select 1 from public.tournament_matches where tournament_id = pg_temp.tid('test4-f8') and score_b = 2 and guild_b = pg_temp.gid('test4-x8'))$$);
select pg_temp.fails('Ф14. Тор аяқталмай нәтиже енгізілмейді', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-f8'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test4-x1'), 'place', 1)))$$, 'P0001');
select pg_temp.ok('Ф15. Жартылай финалдар: X1 2:1 X3, X7 2:0 X5', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 2, 0), 2, 1);
  select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 2, 1), 0, 2)$$);
select pg_temp.is_true('Ф16. Финал X1–X7 (видео міндетті) және үшінші орын X3–X5 құрылды', $$(select guild_a = pg_temp.gid('test4-x1') and guild_b = pg_temp.gid('test4-x7') and round = 'Финал' and require_video from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 3, 0))
  and (select guild_a = pg_temp.gid('test4-x3') and guild_b = pg_temp.gid('test4-x5') and round = 'Үшінші орын' from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 3, 1))$$);
select pg_temp.ok('Ф17. Финал (BO5, бір матч) X1 3:2; үшінші орын X5 2:1', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 3, 0), 3, 2);
  select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 3, 1), 1, 2)$$);
select pg_temp.fails('Ф18. Қайталанған растау (екінші басу) өтпейді', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-f8', 3, 0), 3, 2)$$, 'P0001');
select pg_temp.fails('Ф19. Бір матч ID екі матч кестесіне жазылмайды (бірегей)', $$update public.tournament_fixtures set match_id = (select match_id from public.tournament_fixtures where id = pg_temp.ff('test4-f8', 3, 0)) where id = pg_temp.ff('test4-f8', 3, 1)$$, '23505');
select pg_temp.is_true('Ф20. Чемпион X1; 8 матч, үшінші орын соңынан', $$public.a782_bracket_winner(pg_temp.tid('test4-f8'), 3, 0) = pg_temp.gid('test4-x1')
  and (select count(*) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-f8') and status = 'confirmed') = 8
  and (select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-f8')) = 8$$);
select pg_temp.fails('Ф21. Орындар торға сәйкес болмаса нәтиже қабылданбайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-f8'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test4-x7'), 'place', 1), jsonb_build_object('guild_id', pg_temp.gid('test4-x1'), 'place', 2)))$$, '23514');
select pg_temp.fails('Ф21а. Чемпионсыз нәтиже (тек 5-орын) қабылданбайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-f8'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test4-x1'), 'place', 5)))$$, '23514');
select pg_temp.fails('Ф21б. Үшінші орын ойналса 3–4 орын міндетті', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-f8'), jsonb_build_array(jsonb_build_object('guild_id', pg_temp.gid('test4-x1'), 'place', 1), jsonb_build_object('guild_id', pg_temp.gid('test4-x7'), 'place', 2)))$$, '23514');
select pg_temp.fails('Ф21в. Торы бар турнирге қолмен матч енгізілмейді (бір матч екі рет саналмайды)', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-f8'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 2, 0, 'қосымша', 'a7820000-0000-4000-8000-00000000c0f8')$$, 'P0001');
select pg_temp.ok('Ф22. Нәтиже: 1 X1, 2 X7, 3 X5, 4 X3, 5–8 X2/X4/X6/X8', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-f8'), (select jsonb_agg(jsonb_build_object('guild_id', pg_temp.gid('test4-x' || g), 'place', p))
  from unnest(array[1, 7, 5, 3, 2, 4, 6, 8], array[1, 2, 3, 4, 5, 6, 7, 8]) u(g, p)))$$);
select pg_temp.is_true('Ф23. Ұпай берілді: 3 орын бонусы + 4 гильдияның матч жеңістері = 7 оқиға', $$public.a782_admin_award_tournament_rating(null, pg_temp.tid('test4-f8')) = 7$$);
select pg_temp.is_true('Ф24. X1 = 3×30 + 100 = 190; X7 = 2×30 + 60 = 120; X5 = 2×30 + 30 = 90; X3 = 30; X2/X4/X6/X8 = 0', $$
  pg_temp.pts('test4-f8', 'test4-x1') = 190 and pg_temp.pts('test4-f8', 'test4-x1', 'verified_activity') = 90 and pg_temp.pts('test4-f8', 'test4-x1', 'tournament_place') = 100
  and pg_temp.pts('test4-f8', 'test4-x7') = 120 and pg_temp.pts('test4-f8', 'test4-x7', 'verified_activity') = 60
  and pg_temp.pts('test4-f8', 'test4-x5') = 90 and pg_temp.pts('test4-f8', 'test4-x5', 'tournament_place') = 30
  and pg_temp.pts('test4-f8', 'test4-x3') = 30 and pg_temp.pts('test4-f8', 'test4-x3', 'tournament_place') = 0
  and pg_temp.pts('test4-f8', 'test4-x2') + pg_temp.pts('test4-f8', 'test4-x4') + pg_temp.pts('test4-f8', 'test4-x6') + pg_temp.pts('test4-f8', 'test4-x8') = 0
  and (select sum(points) from public.rating_events where tournament_id = pg_temp.tid('test4-f8')) = 430$$);
select pg_temp.is_true('Ф25. Тарих: матч жеңісі мен турнир бонусы бөлек жазба, формула нұсқасы сақталған', $$
  (select count(*) from jsonb_array_elements(public.a782_guild_rating_history('test4-x1')) h where h->>'tournament_slug' = 'test4-f8') = 2
  and (select reason from public.rating_events where tournament_id = pg_temp.tid('test4-f8') and guild_id = pg_temp.gid('test4-x1') and kind = 'verified_activity') like 'Матч жеңістері: 3 × 30 —%(формула v%)'
  and (select count(distinct formula_id) from public.rating_events where tournament_id = pg_temp.tid('test4-f8')) = 1
  and (select formula_id from public.tournament_awards where tournament_id = pg_temp.tid('test4-f8')) = (select id from public.rating_formulas where game = 'Test4 FF' and status = 'approved')$$);
select pg_temp.fails('Ф26. Ұпай екінші рет берілмейді', $$select public.a782_admin_award_tournament_rating(null, pg_temp.tid('test4-f8'))$$, 'P0001');
select pg_temp.ok('Ф27. Жаңа формула v2 (жеңіс +50) бекітілді', $$
  select public.a782_admin_save_rating_formula(null, 'test4-ff', '{"type":"placement_table","places":[100,60,30],"participation":0,"min_guilds":4,"match_win":50}', 'v2');
  select public.a782_admin_approve_rating_formula(null, (select max(id) from public.rating_formulas where game = 'Test4 FF'))$$);
select pg_temp.is_true('Ф28. Өткен турнир қайта есептелмейді (X1 бәрібір 190)', $$pg_temp.pts('test4-f8', 'test4-x1') = 190 and (select sum(points) from public.rating_events where tournament_id = pg_temp.tid('test4-f8')) = 430$$);
select pg_temp.fails('Ф29. Аяқталған турнирде себепсіз шеттету жоқ', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-f8'), pg_temp.gid('test4-x7'), 'disqualify', 'жоқ', null)$$, '22023');
select pg_temp.fails('Ф30. Аяқталған турнирде ескерту берілмейді', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-f8'), pg_temp.gid('test4-x7'), 'warning', 'Кеш келді деген шағым', null)$$, 'P0001');
select pg_temp.is_true('Ф31. Кейін дәлелденген алаяқтық: X7 шеттетілді', $$public.a782_admin_sanction_guild(null, pg_temp.tid('test4-f8'), pg_temp.gid('test4-x7'), 'disqualify', 'Жартылай финалда бөгде ойыншы ойнағаны дәлелденді', null) = 0$$);
select pg_temp.is_true('Ф32. X7-нің 120 ұпайы аудиттелетін түзетумен қайтарылды; басқаларға тимейді; себеп сақталған', $$pg_temp.pts('test4-f8', 'test4-x7') = 0
  and (select points from public.rating_events where tournament_id = pg_temp.tid('test4-f8') and guild_id = pg_temp.gid('test4-x7') and kind = 'manual_adjustment') = -120
  and (select reason from public.rating_events where tournament_id = pg_temp.tid('test4-f8') and guild_id = pg_temp.gid('test4-x7') and kind = 'manual_adjustment') = 'Турнирден шеттетілді, ұпай қайтарылды: Test4 8'
  and pg_temp.pts('test4-f8', 'test4-x1') = 190 and pg_temp.pts('test4-f8', 'test4-x5') = 90
  and exists (select 1 from public.guild_sanctions where tournament_id = pg_temp.tid('test4-f8') and guild_id = pg_temp.gid('test4-x7') and kind = 'disqualify' and reason like '%бөгде%')
  and exists (select 1 from public.audit_log where action = 'tournament.sanction' and entity_id = pg_temp.tid('test4-f8')::text and (details->>'revoked_points')::int = 120)$$);
select pg_temp.fails('Ф33. Қайта шеттету (екі рет қайтару) жоқ', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-f8'), pg_temp.gid('test4-x7'), 'disqualify', 'Тағы бір рет шеттету', null)$$, 'P0001');
select pg_temp.fails('Ф34. Аяқталған турнир мерзімі өзгермейді', $$select public.a782_admin_set_tournament_timing(null, pg_temp.tid('test4-f8'), 10, 30, 'себеп жазылды')$$, 'P0001');

-- ФБ. 6 гильдия: BYE, жүріп жатқанда шеттету, мерзім
select pg_temp.ok('ФБ1. 6 гильдиялық тор (X11–X16)', $$
  select public.a782_admin_save_tournament(null, null, 'test4-b6', 'Test4 B6', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-b6'), 'registration');
  select public.a782_admin_set_tournament_timing(null, pg_temp.tid('test4-b6'), 20, 90, '');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-b6'), pg_temp.gid('test4-x' || i)) from generate_series(11, 16) i;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-b6'), 'ongoing');
  select public.a782_admin_create_bracket(null, pg_temp.tid('test4-b6'), (select array_agg(pg_temp.gid('test4-x' || i) order by i) from generate_series(11, 16) i), now() + interval '1 hour', 30)$$);
select pg_temp.is_true('ФБ2. Өлшемі 8, 2 BYE екі жартыда (X11 — 0-орын, X14 — 2-орын), 2 матч, BYE үшін матч жазылмайды', $$(select size from public.tournament_brackets where tournament_id = pg_temp.tid('test4-b6')) = 8
  and (select jsonb_agg(jsonb_build_array(b->'slot', b->'guild'->>'name')) from jsonb_array_elements(public.a782_tournament_meta('test4-b6')->'byes') b) = '[[0, "Test4 X11"], [2, "Test4 X14"]]'::jsonb
  and (select array_agg(bracket_slot order by bracket_slot) from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-b6')) = array[1, 3]::smallint[]
  and not exists (select 1 from public.tournament_matches where tournament_id = pg_temp.tid('test4-b6'))
  and (public.a782_tournament_meta('test4-b6')->>'late_wait_minutes')::int = 20 and (public.a782_tournament_meta('test4-b6')->>'report_deadline_minutes')::int = 90$$);
select pg_temp.fails('ФБ3. Басталған турнирде мерзім себепсіз өзгермейді', $$select public.a782_admin_set_tournament_timing(null, pg_temp.tid('test4-b6'), 15, 60, '')$$, '22023');
select pg_temp.fails('ФБ4. Мерзім шектен тыс (5 минут) болмайды', $$select public.a782_admin_set_tournament_timing(null, pg_temp.tid('test4-b6'), 15, 5, 'себеп жазылды')$$, '22023');
select pg_temp.ok('ФБ5. Себебімен өзгертілді (60 мин), аудитке жазылды', $$select public.a782_admin_set_tournament_timing(null, pg_temp.tid('test4-b6'), 15, 60, 'Лидерлер келісімімен қайтарылды')$$);
select pg_temp.is_true('ФБ6. Аудитте ескі/жаңа мән мен себеп', $$exists (select 1 from public.audit_log where action = 'tournament.timing' and entity_id = pg_temp.tid('test4-b6')::text and details->>'deadline_from' = '90' and details->>'deadline_to' = '60' and details->>'reason' like 'Лидерлер%')$$);
select pg_temp.fails('ФБ7. BYE алған X14 келесі қарсыласын күтіп тұр: шеттету кейінге қалады', $$select public.a782_admin_sanction_guild(null, pg_temp.tid('test4-b6'), pg_temp.gid('test4-x14'), 'disqualify', 'тексеру үшін шеттету', null)$$, 'P0001');
select pg_temp.ok('ФБ8. Матч 2 сағат бұрын басталған; X16 есебі 61 минут бұрын жіберілген (мерзім 60)', $$select public.a782_admin_reschedule_fixture(null, pg_temp.ff('test4-b6', 1, 3), now() - interval '2 hours');
  insert into public.fixture_reports (fixture_id, guild_id, score_a, score_b, proof_url, proof_kind, note, submitted_by, created_at)
  values (pg_temp.ff('test4-b6', 1, 3), pg_temp.gid('test4-x16'), 0, 2, 'https://example.com/x16.png', 'screenshot', '', pg_temp.acc(1016), now() - interval '61 minutes')$$);
select pg_temp.fails('ФБ9. Мерзім өткен соң X15 есебі қабылданбайды (Owner шешеді)', $$select public.a782_submit_fixture_report(pg_temp.acc(1015), 'guild_leader', pg_temp.ff('test4-b6', 1, 3), pg_temp.gid('test4-x15'), 2, 0, 'https://example.com/x15.png', '', 'screenshot')$$, 'P0001');
select pg_temp.is_true('ФБ10. Owner кезегінде мерзімі өткені белгіленген', $$(select (q->>'overdue')::boolean and (q->>'late_wait_minutes')::int = 15 from jsonb_array_elements(public.a782_admin_review_queue()) q where q->>'id' = pg_temp.ff('test4-b6', 1, 3)::text)$$);
select pg_temp.ok('ФБ10а. X12–X13 матчы ертеңге ауыстырылды; X13 алдын ала есеп жіберді', $$select public.a782_admin_reschedule_fixture(null, pg_temp.ff('test4-b6', 1, 1), now() + interval '1 day');
  insert into public.fixture_reports (fixture_id, guild_id, score_a, score_b, proof_url, proof_kind, note, submitted_by, created_at)
  values (pg_temp.ff('test4-b6', 1, 1), pg_temp.gid('test4-x13'), 2, 0, 'https://example.com/x13.png', 'screenshot', '', pg_temp.acc(1013), now() - interval '3 hours')$$);
select pg_temp.ok('ФБ10б. Матч басталмағандықтан мерзім әлі санала бастаған жоқ: X12 есебі қабылданады', $$select public.a782_submit_fixture_report(pg_temp.acc(1012), 'guild_leader', pg_temp.ff('test4-b6', 1, 1), pg_temp.gid('test4-x12'), 2, 0, 'https://example.com/x12.png', '', 'screenshot')$$);
select pg_temp.ok('ФБ11. Owner дәлел бойынша X15 2:0; X12 2:0 X13', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-b6', 1, 3), 2, 0);
  select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-b6', 1, 1), 2, 0)$$);
select pg_temp.is_true('ФБ12. Жартылай финалдар: X11 (BYE) – X12, X14 (BYE) – X15', $$(select guild_a = pg_temp.gid('test4-x11') and guild_b = pg_temp.gid('test4-x12') from public.tournament_fixtures where id = pg_temp.ff('test4-b6', 2, 0))
  and (select guild_a = pg_temp.gid('test4-x14') and guild_b = pg_temp.gid('test4-x15') from public.tournament_fixtures where id = pg_temp.ff('test4-b6', 2, 1))$$);
select pg_temp.is_true('ФБ13. Жүріп жатқанда X12 шеттетілді (алаяқтық): жартылай финалы техникалық жеңіліс', $$public.a782_admin_sanction_guild(null, pg_temp.tid('test4-b6'), pg_temp.gid('test4-x12'), 'disqualify', 'Есептегі скриншот жасанды екені дәлелденді', null) = 1$$);
select pg_temp.is_true('ФБ14. Техникалық нәтиже белгіленген, X11 финалда', $$(select technical from public.tournament_matches m join public.tournament_fixtures f on f.match_id = m.id where f.id = pg_temp.ff('test4-b6', 2, 0))
  and public.a782_bracket_winner(pg_temp.tid('test4-b6'), 2, 0) = pg_temp.gid('test4-x11')$$);
select pg_temp.ok('ФБ15. Жартылай финал: X14 2:1 X15', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-b6', 2, 1), 2, 1)$$);
select pg_temp.is_true('ФБ16. Финал X11–X14; үшінші орын матчы жоқ (X12 шеттетілген), аудитте белгі', $$(select guild_a = pg_temp.gid('test4-x11') and guild_b = pg_temp.gid('test4-x14') from public.tournament_fixtures where id = pg_temp.ff('test4-b6', 3, 0))
  and pg_temp.ff('test4-b6', 3, 1) is null
  and exists (select 1 from public.audit_log where action = 'tournament.third_place_walkover' and entity_id = pg_temp.tid('test4-b6')::text)$$);
select pg_temp.ok('ФБ16а. Финал X14 2:0', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-b6', 3, 0), 0, 2)$$);
select pg_temp.fails('ФБ16б. Үшінші орын матчсыз: 3-орын басқа гильдияға (X13) берілмейді', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-b6'), (select jsonb_agg(jsonb_build_object('guild_id', pg_temp.gid('test4-x' || g), 'place', p))
    from unnest(array[14, 11, 13, 15], array[1, 2, 3, 4]) u(g, p)))$$, '23514');
select pg_temp.fails('ФБ16в. 4-орын шеттетілген X12-нікі: оны X13 алмайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-b6'), (select jsonb_agg(jsonb_build_object('guild_id', pg_temp.gid('test4-x' || g), 'place', p))
    from unnest(array[14, 11, 15, 13], array[1, 2, 3, 4]) u(g, p)))$$, '23514');
select pg_temp.ok('ФБ17. Нәтиже: 1 X14, 2 X11, 3 X15, 4-орын бос, 5 X13, 6 X16', $$
  select public.a782_admin_record_results(null, pg_temp.tid('test4-b6'), (select jsonb_agg(jsonb_build_object('guild_id', pg_temp.gid('test4-x' || g), 'place', p))
    from unnest(array[14, 11, 15, 13, 16], array[1, 2, 3, 5, 6]) u(g, p)))$$);
select pg_temp.is_true('ФБ18. v2 бойынша (жеңіс +50) берілді: 3 бонус + X14, X15 жеңістері = 5 оқиға', $$public.a782_admin_award_tournament_rating(null, pg_temp.tid('test4-b6')) = 5$$);
select pg_temp.is_true('ФБ19. X14 = 2×50 + 100 = 200 (BYE 0); X11 = 60 (техникалық жеңіс 0); X15 = 50 + 30 = 80 (адал жеңіс сақталды); X12 = 0 (шеттетілген); X13 = X16 = 0', $$
  pg_temp.pts('test4-b6', 'test4-x14') = 200 and pg_temp.pts('test4-b6', 'test4-x11') = 60 and pg_temp.pts('test4-b6', 'test4-x15') = 80
  and pg_temp.pts('test4-b6', 'test4-x12') = 0 and pg_temp.pts('test4-b6', 'test4-x13') = 0 and pg_temp.pts('test4-b6', 'test4-x16') = 0
  and (select details->'excluded' from public.audit_log where action = 'rating.awarded' and entity_id = pg_temp.tid('test4-b6')::text) = jsonb_build_array(pg_temp.gid('test4-x12'))$$);

-- ФИ. Owner қолмен енгізетін матч: қайталанатын сұраныстан қорғау
select pg_temp.ok('ФИ1. test4-m1 турнирі (X1, X2) жүріп жатыр', $$
  select public.a782_admin_save_tournament(null, null, 'test4-m1', 'Test4 M1', 'test4-ff', '', '', '', 8, 1, 5, 2, null, null, now() + interval '1 day', null);
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-m1'), 'registration');
  select public.a782_admin_add_guild(null, pg_temp.tid('test4-m1'), pg_temp.gid(x)) from unnest(array['test4-x1', 'test4-x2']) x;
  select public.a782_admin_set_tournament_status(null, pg_temp.tid('test4-m1'), 'ongoing')$$);
select pg_temp.ok('ФИ2. Матч енгізілді (кілт K1)', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 2, 1, 'BO3', 'a7820000-0000-4000-8000-00000000c001')$$);
select pg_temp.is_true('ФИ3. Сол сұраныс қайта жіберілді: сол матч қайтарылады, жаңасы жазылмайды', $$(public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 2, 1, 'BO3', 'a7820000-0000-4000-8000-00000000c001')->>'replayed')::boolean
  and (select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-m1')) = 1$$);
select pg_temp.fails('ФИ4. Сол кілт басқа есеппен — қате', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 1, 2, 'BO3', 'a7820000-0000-4000-8000-00000000c001')$$, '23505');
select pg_temp.fails('ФИ5. Кілтсіз енгізу жоқ', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 2, 1, 'BO3', null)$$, '22023');
select pg_temp.fails('ФИ6. Дерекқор деңгейінде де бір кілт — бір матч (бірегей индекс)', $$insert into public.tournament_matches (tournament_id, game, guild_a, guild_b, score_a, score_b, request_id)
  values (pg_temp.tid('test4-m1'), 'Test4 FF', pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 2, 1, 'a7820000-0000-4000-8000-00000000c001')$$, '23505');
select pg_temp.fails('ФИ6а. Бетті жаңартып (жаңа кілт) сол жұпты басқа тур атауымен қайта енгізу — қате, ұпай екі еселенбейді', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x2'), pg_temp.gid('test4-x1'), 1, 2, 'Қайта ойын', 'a7820000-0000-4000-8000-00000000c009')$$, '23505');
select pg_temp.fails('ФИ6б. Қайта ойын себепсіз жазылмайды', $$select public.a782_admin_record_replay(null, (select id from public.tournament_matches where request_id = 'a7820000-0000-4000-8000-00000000c001'), 0, 2, '  ', 'a7820000-0000-4000-8000-00000000c002')$$, '22023');
select set_config('a782.fi_orig', (select id::text from public.tournament_matches where request_id = 'a7820000-0000-4000-8000-00000000c001'), false);
select pg_temp.ok('ФИ7. «Қайта ойын» әрекеті себебімен орындалды', $$select public.a782_admin_record_replay(null, current_setting('a782.fi_orig')::uuid, 0, 2, 'Сервер үзілді, екі лидер келісіп қайта ойнады', 'a7820000-0000-4000-8000-00000000c002')$$);
select pg_temp.is_true('ФИ7а0. Жаңа матч бастапқыға байланды, бастапқысы тізімнен алынды (жұпта 1 матч, есеп 0:2, тур сол)', $$(select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-m1')) = 1
  and (select replay_of from public.tournament_matches where request_id = 'a7820000-0000-4000-8000-00000000c002') = current_setting('a782.fi_orig')::uuid
  and (select (score_a, score_b, round) from public.tournament_matches where request_id = 'a7820000-0000-4000-8000-00000000c002') = (0, 2, 'BO3'::text)$$);
select pg_temp.is_true('ФИ7в. Аудитте бастапқы матчтың толық жолы, жаңа матч пен себеп сақталды', $$exists (select 1 from public.audit_log where action = 'tournament.match_replay' and entity_id = pg_temp.tid('test4-m1')::text
  and (details->'original'->>'id')::uuid = current_setting('a782.fi_orig')::uuid and (details->'original'->>'score_a')::int = 2 and details->>'reason' like 'Сервер үзілді%')$$);
select pg_temp.is_true('ФИ7г. Сол сұраныс қайта жіберілді — сол қайта ойын қайтарылады, жаңасы жазылмайды', $$(public.a782_admin_record_replay(null, current_setting('a782.fi_orig')::uuid, 0, 2, 'Сервер үзілді, екі лидер келісіп қайта ойнады', 'a7820000-0000-4000-8000-00000000c002')->>'replayed')::boolean
  and (select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-m1')) = 1$$);
select pg_temp.fails('ФИ7д. Алынған бастапқы матчты екінші рет қайта ойнау — жоқ', $$select public.a782_admin_record_replay(null, current_setting('a782.fi_orig')::uuid, 1, 0, 'Тағы бір рет', 'a7820000-0000-4000-8000-00000000c003')$$, 'P0002');
select pg_temp.fails('ФИ7е. Қолмен енгізу кілтін қайта ойынға қолдану — қате', $$select public.a782_admin_record_replay(null, (select id from public.tournament_matches where request_id = 'a7820000-0000-4000-8000-00000000c002'), 1, 0, 'Кілт басқа', 'a7820000-0000-4000-8000-00000000c002')$$, '23505');
select pg_temp.ok('ФИ7а. X1–X2 үшін матч кестесі құрылды', $$select public.a782_admin_create_fixture(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x2'), pg_temp.gid('test4-x1'), 'M1-кесте', now() + interval '1 day')$$);
select pg_temp.fails('ФИ7б. Жоспарланған матчы бар жұпқа қолмен матч енгізілмейді', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), 1, 0, 'BO3', 'a7820000-0000-4000-8000-00000000c003')$$, 'P0001');
select pg_temp.is_true('ФИ8. Барлығы 1 матч (қайта ойын бастапқыны алмастырды)', $$(select count(*) from public.tournament_matches where tournament_id = pg_temp.tid('test4-m1')) = 1$$);
select pg_temp.denied('ФИ9а. anon қайта ойын жаза алмайды', 'anon', $$select public.a782_admin_record_replay(null, null, 0, 0, '', null)$$);
select pg_temp.denied('ФИ9. anon қолмен матч енгізе алмайды', 'anon', $$select public.a782_admin_record_match_once(null, null, null, null, 0, 0, '', null)$$);
select pg_temp.denied('ФИ10. authenticated мерзімді өзгерте алмайды', 'authenticated', $$select public.a782_admin_set_tournament_timing(null, null, 15, 60, 'x')$$);

-- ФК. Codex қайта тексерісі: финалшы шеттетілсе 2-орын бос қалады; бірінші есепке мерзім жоқ
select pg_temp.ok('ФК1. 4 гильдиялық тор (X1–X4), бірінші жартылай финал 3 сағат бұрын басталған', $$select pg_temp.make_bracket('test4-q4', 4);
  select public.a782_admin_reschedule_fixture(null, pg_temp.ff('test4-q4', 1, 0), now() - interval '3 hours')$$);
select pg_temp.ok('ФК2. Қарсылас есебі жоқ: матч уақыты көптен өтсе де бірінші есеп қабылданады', $$select public.a782_submit_fixture_report(pg_temp.acc(1001), 'guild_leader', pg_temp.ff('test4-q4', 1, 0), pg_temp.gid('test4-x1'), 2, 0, 'https://example.com/q1.png', '', 'screenshot')$$);
select pg_temp.ok('ФК3. Жартылай финалдар: X1 2:0 X2, X3 2:0 X4', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-q4', 1, 0), 2, 0);
  select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-q4', 1, 1), 2, 0)$$);
select pg_temp.is_true('ФК4. Финалист X3 шеттетілді: финал техникалық жеңіліс', $$public.a782_admin_sanction_guild(null, pg_temp.tid('test4-q4'), pg_temp.gid('test4-x3'), 'disqualify', 'Финалда бөгде аккаунт ойнады', null) = 1$$);
select pg_temp.ok('ФК5. Үшінші орын X2 2:1 X4', $$select public.a782_admin_confirm_fixture(null, pg_temp.ff('test4-q4', 2, 1), 2, 1)$$);
select pg_temp.fails('ФК6. 2-орынды басқа гильдияға (X2) беруге болмайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-q4'), (select jsonb_agg(jsonb_build_object('guild_id', pg_temp.gid('test4-x' || g), 'place', p))
    from unnest(array[1, 2, 4], array[1, 2, 3]) u(g, p)))$$, '23514');
select pg_temp.ok('ФК7. Нәтиже: 1 X1, 2-орын бос, 3 X2, 4 X4', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-q4'), (select jsonb_agg(jsonb_build_object('guild_id', pg_temp.gid('test4-x' || g), 'place', p))
    from unnest(array[1, 2, 4], array[1, 3, 4]) u(g, p)))$$);
select pg_temp.ok('ФК8. min_guilds: шеттетілген де бастапқы құрамда саналады (4) — ұпай беріледі', $$select public.a782_admin_award_tournament_rating(null, pg_temp.tid('test4-q4'))$$);
select pg_temp.is_true('ФК9. X3 ұпай алмайды; X1 = 50 (жартылай финал) + 0 (техникалық финал) + 100', $$pg_temp.pts('test4-q4', 'test4-x3') = 0 and pg_temp.pts('test4-q4', 'test4-x1') = 50 + 100$$);

-- ФД. Codex 3-тексерісі (1ea9816)
select pg_temp.fails('ФД1. Бұрынғы кілт, есеп NULL — replay емес, қате', $$select public.a782_admin_record_match_once(null, pg_temp.tid('test4-m1'), pg_temp.gid('test4-x1'), pg_temp.gid('test4-x2'), null, 2, 'BO3', 'a7820000-0000-4000-8000-00000000c002')$$, '23505');
select pg_temp.fails('ФД2. Нәтиже тізімі NULL — турнир аяқталмайды', $$select public.a782_admin_record_results(null, pg_temp.tid('test4-m1'), null)$$, '22023');
select pg_temp.is_true('ФД3. test4-m1 әлі жүріп жатыр', $$(select status from public.tournaments where id = pg_temp.tid('test4-m1')) = 'ongoing'$$);
select pg_temp.ok('ФД4. Есепсіз матчқа X1 қосымша дәлел жіберді', $$select public.a782_submit_fixture_evidence(pg_temp.acc(1001), 'guild_leader', (select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-m1') and status = 'scheduled'), pg_temp.gid('test4-x1'), 'https://example.com/m1.mp4', 'video', '')$$);
select pg_temp.is_true('ФД5. Кезекте есеп жоқ матчтың мерзімі жоқ (deadline_at = null, overdue = false)', $$exists (select 1 from jsonb_array_elements(public.a782_admin_review_queue()) q
  where q->>'id' = (select id from public.tournament_fixtures where tournament_id = pg_temp.tid('test4-m1') and status = 'scheduled')::text and q->'deadline_at' = 'null'::jsonb and not (q->>'overdue')::boolean)$$);
select pg_temp.is_true('ФД6. Аяқталған турнирде жеңімпаз X1 кейін шеттетілді', $$public.a782_admin_sanction_guild(null, pg_temp.tid('test4-q4'), pg_temp.gid('test4-x1'), 'disqualify', 'Кейін дәлелденген алаяқтық', null) = 0$$);
select pg_temp.is_true('ФД7. X1-дің 1-орны босады (басқаға ауыспады), ұпайы қайтарылды', $$not exists (select 1 from public.tournament_results where tournament_id = pg_temp.tid('test4-q4') and guild_id = pg_temp.gid('test4-x1'))
  and not exists (select 1 from public.tournament_results where tournament_id = pg_temp.tid('test4-q4') and place = 1)
  and pg_temp.pts('test4-q4', 'test4-x1') = 0$$);select pg_temp.is_true('ФД8. Аудитте босатылған орын (1) жазылды', $$exists (select 1 from public.audit_log where action = 'tournament.sanction' and entity_id = pg_temp.tid('test4-q4')::text
  and (details->>'vacated_place')::int = 1 and details->>'guild' = pg_temp.gid('test4-x1')::text)$$);

-- ФШ. 10 000-нан асатын ұпайды шеттетуде қайтару (бір жазба шегі ±10000)
select pg_temp.ok('ФШ1. X2-нің осы турнирдегі ұпайы 14 000-нан асты (тест үшін тікелей түзету жазбалары)', $$
  insert into public.rating_events (guild_id, game, kind, points, tournament_id, reason) values
    (pg_temp.gid('test4-x2'), 'Test4 FF', 'manual_adjustment', 9000, pg_temp.tid('test4-q4'), 'тест: үлкен ұпай 1'),
    (pg_temp.gid('test4-x2'), 'Test4 FF', 'manual_adjustment', 5000, pg_temp.tid('test4-q4'), 'тест: үлкен ұпай 2')$$);
select pg_temp.is_true('ФШ2. Аяқталған турнирде X2 шеттетілді (қате жоқ)', $$public.a782_admin_sanction_guild(null, pg_temp.tid('test4-q4'), pg_temp.gid('test4-x2'), 'disqualify', 'Кейін дәлелденген алаяқтық (үлкен ұпай)', null) = 0$$);
select pg_temp.is_true('ФШ3. Ұпай толық қайтарылды (жиыны 0), әр түзету ±10000 шегінде', $$pg_temp.pts('test4-q4', 'test4-x2') = 0
  and not exists (select 1 from public.rating_events where tournament_id = pg_temp.tid('test4-q4') and guild_id = pg_temp.gid('test4-x2') and abs(points) > 10000)$$);

-- ФС. Storage-тегі иесіз файлдар
select pg_temp.ok('ФС1. Storage: X1 логотипі (қолданыста, URL соңында ?v=2, ескі), иесіз ескі файл, иесіз жаңа файл, кезектегі файл, бөтен bucket, басқа пішім', $$
  insert into storage.buckets (id, name, public) values ('guild-media', 'guild-media', true) on conflict do nothing;
  insert into storage.buckets (id, name, public) values ('other', 'other', true) on conflict do nothing;
  update public.guilds set logo_url = 'https://abcdefghij0123456789.supabase.co/storage/v1/object/public/guild-media/guilds/' || pg_temp.gid('test4-x1') || '/logo-' || repeat('a', 32) || '.png?v=2' where id = pg_temp.gid('test4-x1');
  insert into storage.objects (bucket_id, name, created_at) values
    ('guild-media', 'guilds/' || pg_temp.gid('test4-x1') || '/logo-' || repeat('a', 32) || '.png', now() - interval '3 days'),
    ('guild-media', 'guilds/' || pg_temp.gid('test4-x1') || '/banner-' || repeat('b', 32) || '.jpg', now() - interval '2 hours'),
    ('guild-media', 'guilds/' || pg_temp.gid('test4-x1') || '/banner-' || repeat('c', 32) || '.jpg', now() - interval '20 minutes'),
    ('guild-media', 'guilds/' || pg_temp.gid('test4-x1') || '/logo-' || repeat('d', 32) || '.png', now() - interval '5 hours'),
    ('other', 'guilds/' || pg_temp.gid('test4-x1') || '/logo-' || repeat('e', 32) || '.png', now() - interval '5 hours'),
    ('guild-media', 'readme.txt', now() - interval '5 hours');
  insert into public.guild_media_cleanup (object_path, reason, next_attempt_at, state) values ('guilds/' || pg_temp.gid('test4-x1') || '/logo-' || repeat('d', 32) || '.png', 'rejected', now() + interval '1 hour', 'failed')$$);
select pg_temp.fails('ФС2. 60 минуттан жас шек берілмейді (жүктеліп жатқан файл қорғалады)', $$select public.a782_media_orphans_enqueue(30)$$, '22023');
select pg_temp.is_true('ФС3. Тек иесіз ескі файл кезекке түсті (1); қолданыстағы, жаңа, кезектегі, бөтен bucket, басқа пішім — жоқ', $$public.a782_media_orphans_enqueue(60) = 1$$);
select pg_temp.is_true('ФС4. Кезекте дәл сол файл; қолданыстағы логотип кезекте жоқ', $$exists (select 1 from public.guild_media_cleanup where object_path = 'guilds/' || pg_temp.gid('test4-x1') || '/banner-' || repeat('b', 32) || '.jpg' and state = 'pending')
  and not exists (select 1 from public.guild_media_cleanup where object_path like '%logo-' || repeat('a', 32) || '%')
  and not exists (select 1 from public.guild_media_cleanup where object_path like '%' || repeat('c', 32) || '%')$$);
select pg_temp.is_true('ФС5. Қайта шақыру қауіпсіз: жаңа жазба жоқ', $$public.a782_media_orphans_enqueue(60) = 0$$);
select pg_temp.is_true('ФС6. Жұмысшы кезектен алғанда қолданыстағы файл бермейді, иесізін береді', $$(select jsonb_agg(j->>'path') from jsonb_array_elements(public.a782_media_cleanup_claim(100)) j) = jsonb_build_array('guilds/' || pg_temp.gid('test4-x1') || '/banner-' || repeat('b', 32) || '.jpg')$$);
select pg_temp.denied('ФС7. anon шақыра алмайды', 'anon', $$select public.a782_media_orphans_enqueue(60)$$);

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
