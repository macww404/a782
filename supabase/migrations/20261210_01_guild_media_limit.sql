-- guild-media bucket: файл шегі 3 МБ → 10 МБ (баннер 10 МБ, логотип 5 МБ — сайт пен API-де бөлек тексеріледі).
-- Тек осы bucket-тің file_size_limit мәні өзгереді; формат (PNG/JPEG/WebP) пен ашық оқу өзгермейді. Файлдарға тиіспейді.
begin;
do $$
declare v bigint;
begin
  select file_size_limit into v from storage.buckets where id = 'guild-media' for update;
  if not found then raise exception 'guild-media bucket жоқ: миграция тоқтатылды' using errcode = 'P0002'; end if;
  if v is distinct from 3145728 and v is distinct from 10485760 then
    raise exception 'guild-media шегі күтілмеген (%): қолмен тексеріңіз', v using errcode = 'P0001';
  end if;
end $$;
update storage.buckets set file_size_limit = 10485760 where id = 'guild-media';
commit;
