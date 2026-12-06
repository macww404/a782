-- A782 — 5-кезеңді кері қайтару. Сайт кестелерінде КЕЗ КЕЛГЕН дерек болса — тоқтайды (деректер жоғалмайды).
-- Импорттан кейін кері қайту — тек a782_site_export() арқылы JSONBin-ге кері экспорт (бөлек рұқсатпен), бұл файл емес.
-- accounts кестесіне тимейді: импорт кезінде жасалған/байланған аккаунттар қалады (олар гильдия деректерімен байланысуы мүмкін).
begin;
lock table public.site_users, public.site_orders, public.site_giveaways, public.site_spin_receipts, public.site_sessions,
           public.site_settings, public.site_commits, public.site_import_manifest in access exclusive mode;
do $$
declare n bigint;
begin
  select (select count(*) from public.site_users) + (select count(*) from public.site_orders) + (select count(*) from public.site_giveaways)
       + (select count(*) from public.site_spin_receipts) + (select count(*) from public.site_sessions) + (select count(*) from public.site_settings)
       + (select count(*) from public.site_commits) + (select count(*) from public.site_import_manifest) into n;
  if n > 0 then raise exception '5-кезеңнің деректері бар (%). Кері қайтару тоқтатылды.', n; end if;
  select count(*) into n from storage.objects where bucket_id = 'site-media';
  if n > 0 then raise exception 'site-media ішінде % файл бар. Кері қайтару тоқтатылды.', n; end if;
end $$;
drop function public.a782_site_import(jsonb, text);
drop function public.a782_site_commit_fence(uuid);
drop function public.a782_site_commit(uuid, jsonb);
drop function public.a782_site_load();
drop function public.a782_site_export(boolean);
drop function public.a782_site_put_session(text, jsonb);
drop function public.a782_site_link_account(text, jsonb, uuid);
drop function public.a782_site_tg(jsonb);
drop function public.a782_site_rev(jsonb);
drop table public.site_import_manifest, public.site_commits, public.site_settings, public.site_sessions,
           public.site_spin_receipts, public.site_giveaways, public.site_orders, public.site_users;
-- Supabase-те storage.buckets-ті тікелей өшіруге тыйым болса: Dashboard → Storage арқылы site-media-ны өшіріп, UNDO-ны қайта іске қосыңыз.
do $$
begin
  delete from storage.buckets where id = 'site-media';
exception when others then
  raise exception 'site-media bucket өшпеді (%). Dashboard → Storage арқылы өшіріп, UNDO-ны қайта іске қосыңыз', sqlerrm;
end $$;
commit;
