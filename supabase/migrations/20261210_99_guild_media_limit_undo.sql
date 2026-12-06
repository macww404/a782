-- Кері қайтару: guild-media шегі 10 МБ → 3 МБ. 3 МБ-тан үлкен бар файлдар өшпейді (тек жаңа жүктеу шектеледі).
-- Сайт кодын да алдыңғы нұсқаға қайтару керек (логотип 1 МБ, баннер 3 МБ).
begin;
update storage.buckets set file_size_limit = 3145728 where id = 'guild-media' and file_size_limit = 10485760;
commit;
