# Telegram бот (ibutux-bot) сайттың ішінде

Бот пен сайт бір Render сервисінде, бір Node процесінде жүреді. Тегін 750 сағат бір сервиске жетеді.

## Файлдар
- `bot/bot.js`, `bot/guild-admin.js` — ibutux-bot репосындағы код (49a414c нұсқасы), аз өзгеріспен.
- `bot/test/` — боттың тесттері: `npm run test:bot`.
- `server.js` — ботты қосатын бірнеше жол (төменде).

## Қалай жұмыс істейді
1. `BOT_TOKEN` қойылса ғана server.js ботты жүктейді. Жоқ болса, сайт бұрынғыдай ботсыз жүреді.
2. Сайт іске қосылғаннан кейін бот басталады:
   - Render-де (`RENDER_EXTERNAL_URL` бар) — **webhook**: Telegram әр хабарламаны `https://a782.onrender.com/telegram/webhook` адресіне өзі жібереді.
   - Макта (адрес жоқ) не `BOT_MODE=polling` болса — бұрынғыдай **polling**.
3. `/telegram/webhook` сұранысындағы құпия белгі BOT_TOKEN-нан шығарылады. Белгісі қате сұраныс 401 алады.
4. Telegram-ға бірден 200 қайтарылады, хабарлама артынан өңделеді. Қайталанған хабарламаны `processedUpdates` екінші рет жазбайды.
5. `/bot/health` — боттың күйі (`telegram: ok` не 503).
6. Render ескі нұсқаны тоқтатқанда (SIGTERM) бот басталған жазбаларын аяқтайды (15 секундқа дейін).

## Айнымалылар (a782 сервисінде)
Міндетті: `BOT_TOKEN`. `SUPABASE_URL`, `SUPABASE_SECRET_KEY` сайттікі қолданылады.
`ADMIN_ID` қойылмаса, сайттың `ADMIN_TELEGRAM_ID` мәні алынады (екеуі бірдей сан).
Қалауынша: `CHANNEL_LINK`, `ACTIVITY_GROUPS`, `GUILD_NOTIFICATIONS`, `FREE_FIRE_LINK`, `COC_LINK`, `MINECRAFT_LINK`, `ROBLOX_LINK`, `STANDOFF_LINK`, `BRAWL_STARS_LINK`, `BLACK_RUSSIA_LINK`, `BOT_MODE`, `BOT_WEBHOOK_URL`.

## Ескерту
Ботты Макта `node bot/bot.js` арқылы қоссаң, ол webhook-ты өшіреді. Сонда сайттағы бот сайт қайта іске қосылғанша хабарлама алмайды.
