-- A782: public схемасындағы функциялардың коды. ТЕК ОҚИДЫ — ештеңені өзгертпейді.
-- Бұл функциялар кіру кілтін және күнделікті сыйлықты өңдейді.
-- Кодында құпия кілт болмауы керек. Егер бар болса, жібермей тұрып маған айтыңыз.

select p.proname as name,
       p.prosecdef as security_definer,
       pg_get_functiondef(p.oid) as code
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
order by p.proname;
