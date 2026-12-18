// A782 — кез келген пайдаланушы Telegram боттан өз гильдиясын аша алады.
// Сайттағы гильдиялармен бір Supabase дерекқоры және сол SQL функциялары қолданылады
// (a782_game_list, a782_admin_account_by_telegram, a782_create_guild). Жаңа кесте жоқ.
// Ашқан адам — гильдия басшысы. Бір ойында бір адам тек бір гильдияда бола алады:
// мұны дерекқордың өзі де тексереді (guild_members_one_guild_per_game_key).
'use strict';

// Сайттағы /guilds/<slug> жолымен қақтығысатын жүйелік атаулар (lib/guilds.js RESERVED тізімімен бірдей)
const RESERVED_SLUGS = new Set(['mine', 'applications', 'manage', 'new', 'admin', 'game', 'rating', 'tournaments']);
const SLUG_RE = /^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/;
const STEP_TTL = 15 * 60e3;   // 15 минут ішінде аяқталмаса, қадам ұмытылады
const COOLDOWN = 10 * 60e3;   // бір адам 10 минутта бір гильдиядан көп ашпайды

const NO_ACCOUNT =
    'Гильдия ашу үшін алдымен сайтқа Telegram арқылы кіріңіз:\n' +
    '1) мәзірден «Сайтқа кіру» (/login) басып, кілт алыңыз;\n' +
    '2) сол кілтпен сайтқа кіріңіз.\n\n' +
    'Содан кейін осында қайта «Гильдия ашу» басыңыз.';

// Кирилл (қазақ/орыс) әріптерін латынға айналдыру — slug ұсынысы үшін ғана
const TRANSLIT = {
    а: 'a', ә: 'a', б: 'b', в: 'v', г: 'g', ғ: 'g', д: 'd', е: 'e', ё: 'e', ж: 'zh', з: 'z', и: 'i', й: 'i',
    к: 'k', қ: 'q', л: 'l', м: 'm', н: 'n', ң: 'n', о: 'o', ө: 'o', п: 'p', р: 'r', с: 's', т: 't', у: 'u',
    ұ: 'u', ү: 'u', ф: 'f', х: 'h', һ: 'h', ц: 'ts', ч: 'ch', ш: 'sh', щ: 'sh', ъ: '', ы: 'y', і: 'i',
    ь: '', э: 'e', ю: 'yu', я: 'ya'
};

// «Қыран FF» → "qyran-ff". Жарамды slug шықпаса — null
function suggestSlug(name) {
    const latin = [...String(name || '').toLowerCase()].map(ch => (ch in TRANSLIT ? TRANSLIT[ch] : ch)).join('');
    const slug = latin.replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40).replace(/-+$/, '');
    return SLUG_RE.test(slug) && !RESERVED_SLUGS.has(slug) ? slug : null;
}

// Дерекқордың бірегейлік қатесін түсінікті мәтінге айналдыру
function explainError(error) {
    const msg = String(error && error.message || '');
    if (msg.includes('guilds_name_lower_key')) return 'Бұл атаумен гильдия бар. Басқа атау таңдаңыз.';
    if (msg.includes('guilds_slug_key')) return 'Бұл сілтеме атауы (slug) бос емес. Басқасын жазыңыз.';
    if (msg.includes('guild_members_one_guild_per_game_key')) return 'Сіз бұл ойында басқа гильдиядасыз. Бір ойында тек бір гильдияда бола аласыз.';
    if (msg.includes('Ойын тізімде жоқ')) return 'Бұл ойын қазір тізімде жоқ.';
    return null;
}

module.exports = function setupGuildCreate({ bot, supabase, Markup, ownerTelegramId, isMenuText = () => false, log = console }) {
    const states = new Map();      // userId → { step, game, name, slug, at, n }
    const lastCreated = new Map(); // userId → соңғы гильдия ашылған уақыт
    const btn = (text, data) => Markup.button.callback(text, data);
    const nonce = () => Math.random().toString(36).slice(2, 7);

    async function rpc(name, args) {
        const { data, error } = await supabase.rpc(name, args);
        if (error) {
            const e = new Error(error.message || 'Дерекқор қатесі');
            e.code = error.code;
            throw e;
        }
        return data;
    }

    function getState(userId) {
        const s = states.get(userId);
        if (s && Date.now() - s.at > STEP_TTL) { states.delete(userId); return null; }
        return s || null;
    }

    function fail(ctx, error) {
        const known = explainError(error);
        if (!known) log.error('Гильдия ашу қатесі:', String(error && error.message || error).slice(0, 300));
        return ctx.reply('❌ ' + (known || 'Қазір гильдия ашылмады. Кейінірек қайталап көріңіз.'));
    }

    // Тек жеке чатта: топта басқалар қадамдарды көрмесін
    function privateOnly(handler) {
        return async ctx => {
            if (!ctx.chat || ctx.chat.type !== 'private') {
                if (ctx.callbackQuery) return ctx.answerCbQuery('Тек ботпен жеке чатта');
                return ctx.reply('Гильдия ашу тек ботпен жеке чатта жұмыс істейді.');
            }
            if (ctx.callbackQuery) await ctx.answerCbQuery().catch(() => {});
            try { return await handler(ctx); } catch (error) { return fail(ctx, error); }
        };
    }

    // Пайдаланушының сайттағы аккаунты (сайтқа Telegram арқылы кіргенде жасалады)
    async function account(telegramId) {
        const acc = await rpc('a782_admin_account_by_telegram', { p_telegram_id: Number(telegramId) });
        return acc && acc.id ? acc : null;
    }

    // 1-қадам: ойын таңдау (/guild не мәзірдегі «Гильдия ашу»)
    const start = privateOnly(async ctx => {
        const userId = String(ctx.from.id);
        states.delete(userId);
        const acc = await account(userId);
        if (!acc) return ctx.reply(NO_ACCOUNT);
        if (acc.status !== 'active') return ctx.reply('⛔ Аккаунтыңыз бұғатталған, гильдия ашуға болмайды.');
        const last = lastCreated.get(userId);
        if (last && Date.now() - last < COOLDOWN) return ctx.reply('Сіз жаңа ғана гильдия аштыңыз. Бірнеше минуттан соң қайталаңыз.');
        const busy = new Set((acc.guilds || []).map(g => g.game));
        const games = ((await rpc('a782_game_list', {})) || []).filter(g => !busy.has(g.name));
        if (!games.length) return ctx.reply('Барлық ойында гильдияңыз бар. Бір ойында тек бір гильдияда бола аласыз.');
        return ctx.reply('🛡 Жаңа гильдия ашу\n\nОйынды таңдаңыз:',
            Markup.inlineKeyboard([...games.slice(0, 40).map(g => [btn(g.name, `gc:g:${g.slug}`)]), [btn('✕ Болдырмау', 'gc:x')]]));
    });

    // 2-қадам: атау сұрау
    bot.action(/^gc:g:([a-z0-9-]{1,40})$/, privateOnly(async ctx => {
        const games = (await rpc('a782_game_list', {})) || [];
        const game = games.find(g => g.slug === ctx.match[1]);
        if (!game) return ctx.reply('Бұл ойын қазір тізімде жоқ. Қайта бастаңыз: /guild');
        states.set(String(ctx.from.id), { step: 'name', game: game.name, at: Date.now() });
        return ctx.reply(`🛡 ${game.name}: гильдия атауын жазыңыз (2–60 таңба).\nБолдырмау: /cancel`);
    }));

    bot.action('gc:x', privateOnly(async ctx => {
        states.delete(String(ctx.from.id));
        return ctx.reply('Гильдия ашу тоқтатылды.');
    }));

    // Ұсынылған slug-ты қабылдау
    bot.action(/^gc:s:([a-z0-9]{5})$/, privateOnly(async ctx => {
        const userId = String(ctx.from.id);
        const s = getState(userId);
        if (!s || s.step !== 'slug' || s.n !== ctx.match[1] || !s.suggested) return ctx.reply('Әрекет ескірген. Қайта бастаңыз: /guild');
        return askConfirm(ctx, userId, s, s.suggested);
    }));

    function askConfirm(ctx, userId, s, slug) {
        const next = { ...s, step: 'confirm', slug, at: Date.now(), n: nonce() };
        states.set(userId, next);
        return ctx.reply(
            `Жаңа гильдия:\nОйын: ${s.game}\nАтауы: ${s.name}\nСайттағы сілтеме: /guilds/${slug}\nБасшы: сіз\n\nАшамыз ба?`,
            Markup.inlineKeyboard([[btn('✅ Ашу', `gc:ok:${next.n}`)], [btn('✕ Болдырмау', 'gc:x')]])
        );
    }

    // 3–4-қадам: атау мен slug мәтін арқылы келеді
    bot.on('text', async (ctx, next) => {
        if (ctx.chat?.type !== 'private') return next();
        const userId = String(ctx.from.id);
        const s = getState(userId);
        if (!s || !['name', 'slug'].includes(s.step)) return next();
        const text = ctx.message.text.trim();
        // Басқа команда не мәзір батырмасы — қадамды тоқтатып, әрі қарай береміз
        if (text.startsWith('/') || isMenuText(text)) {
            states.delete(userId);
            if (text === '/cancel') return ctx.reply('Гильдия ашу тоқтатылды.');
            return next();
        }
        try {
            if (s.step === 'name') {
                if (text.length < 2 || text.length > 60) return ctx.reply('Атау 2–60 таңба болуы керек.');
                const suggested = suggestSlug(text);
                const st = { ...s, step: 'slug', name: text, suggested, at: Date.now(), n: nonce() };
                states.set(userId, st);
                const ask = 'Сайттағы сілтеме атауын (slug) жазыңыз: тек латын кіші әріп, сан және сызықша, 3–40 таңба. Мысалы: redline-ff';
                if (!suggested) return ctx.reply(ask);
                return ctx.reply(`${ask}\n\nНемесе ұсынысты қабылдаңыз: ${suggested}`,
                    Markup.inlineKeyboard([[btn(`✅ ${suggested}`, `gc:s:${st.n}`)], [btn('✕ Болдырмау', 'gc:x')]]));
            }
            const slug = text.toLowerCase();
            if (!SLUG_RE.test(slug)) return ctx.reply('Slug дұрыс емес. Мысалы: redline-ff');
            if (RESERVED_SLUGS.has(slug)) return ctx.reply('Бұл атау сайтта жүйелік бетке берілген. Басқа slug жазыңыз.');
            return askConfirm(ctx, userId, s, slug);
        } catch (error) {
            return fail(ctx, error);
        }
    });

    // 5-қадам: растау → сайттағы a782_create_guild функциясы (иесінің панеліндегідей)
    bot.action(/^gc:ok:([a-z0-9]{5})$/, privateOnly(async ctx => {
        const userId = String(ctx.from.id);
        const s = getState(userId);
        if (!s || s.step !== 'confirm' || s.n !== ctx.match[1]) return ctx.reply('Әрекет ескірген. Қайта бастаңыз: /guild');
        states.delete(userId); // екі рет басылса, екінші рет құрылмайды
        const acc = await account(userId);
        if (!acc) return ctx.reply(NO_ACCOUNT);
        if (acc.status !== 'active') return ctx.reply('⛔ Аккаунтыңыз бұғатталған, гильдия ашуға болмайды.');
        if ((acc.guilds || []).some(g => g.game === s.game)) return ctx.reply('Сіз бұл ойында басқа гильдиядасыз. Бір ойында тек бір гильдияда бола аласыз.');
        const id = await rpc('a782_create_guild', {
            p_actor: null, p_slug: s.slug, p_name: s.name, p_game: s.game, p_description: '', p_telegram_url: '', p_accent_color: '',
            p_leader_telegram_id: Number(userId), p_leader_name: acc.display_name || ctx.from.first_name || 'Leader',
            p_note: 'Басшы Telegram бот арқылы өзі ашты'
        });
        lastCreated.set(userId, Date.now());
        await notifyOwner(s, acc, userId, id);
        return ctx.reply(
            `✅ «${s.name}» гильдиясы ашылды! Сіз — басшысыз.\n\n` +
            'Сайттағы «Менің гильдиям» → «Басқару» бөлімінен логотип, сипаттама қосып, мүшелердің өтінімдерін қабылдай аласыз.'
        );
    }));

    // Owner-ге жаңа гильдия туралы хабар: қажет болса, бір батырмамен ашып, мәртебесін өзгертеді
    async function notifyOwner(s, acc, userId, guildId) {
        const owner = Number(ownerTelegramId());
        if (!owner || String(owner) === userId) return;
        const text = `🆕 Жаңа гильдия ашылды (бот арқылы)\n${s.name} · ${s.game}\nСілтеме: /guilds/${s.slug}\nБасшы: ${acc.display_name || '—'} (ID ${userId})`;
        try { await bot.telegram.sendMessage(owner, text, Markup.inlineKeyboard([[btn('🛡 Ашу', `ga:i:${guildId}`)]])); }
        catch (e) { log.error('Owner-ге гильдия хабары жіберілмеді:', String(e.message || e).slice(0, 200)); }
    }

    return { start, states, suggestSlug, explainError };
};

module.exports.suggestSlug = suggestSlug;
module.exports.explainError = explainError;
