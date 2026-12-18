// A782 — Telegram боттағы «Гильдияларды басқару» (тек Owner).
// Сайтпен бір Supabase дерекқоры және сол SQL функциялары қолданылады; бөлек кесте жасалмайды.
// Owner тек тұрақты Telegram ID арқылы танылады (isAdmin → ADMIN_ID). Username тек іздеу үшін.
'use strict';

const STATUS = { active: '🟢 Белсенді', suspended: '⏸ Тоқтатылған', hidden: '🙈 Жасырын', archived: '📦 Мұрағат' };
const STATUS_CODES = { a: 'active', s: 'suspended', h: 'hidden', x: 'archived' };
const T_STATUS = { draft: 'Жоба', registration: 'Тіркеу ашық', ongoing: 'Жүріп жатыр', finished: 'Аяқталды', cancelled: 'Болдырылмады' };
const ROLE = { leader: 'басшы', deputy: 'орынбасар', member: 'мүше' };
const PERM_LABELS = {
    edit_logo: 'Логотипті өзгерту',
    edit_banner: 'Баннерді өзгерту',
    edit_description: 'Сипаттаманы өзгерту',
    edit_color: 'Негізгі түсті өзгерту',
    members: 'Мүшелерді басқару',
    applications: 'Өтінімдерді қабылдау',
    deputy: 'Орынбасар тағайындау',
    tournaments: 'Турнирлерге қатысу',
    withdraw: 'Турнир тіркеуін қайтару',
    match_reports: 'Матч нәтижесі мен дәлел жіберу',
    reschedule: 'Матч уақытына өтінім беру'
};
const PERMS = Object.keys(PERM_LABELS);
// Сайттағы /guilds/<slug> жолымен қақтығысатын жүйелік атаулар (lib/guilds.js RESERVED тізімімен бірдей)
const RESERVED_SLUGS = new Set(['mine', 'applications', 'manage', 'new', 'admin', 'game', 'rating', 'tournaments']);
const TZ = '+05:00'; // Қазақстан уақыты
const REGISTER_HELP =
    'Аккаунт табылмады не расталмаған.\n\n' +
    'Басшы болатын адамға айтыңыз:\n' +
    '1) @ibutux_bot ботына /start жазсын;\n' +
    '2) /login арқылы кілт алып, сайтқа Telegram арқылы кірсін.\n\n' +
    'Содан кейін қайта іздеңіз. Аккаунт расталмайынша басшы құқықтары берілмейді.';

// "20.12.2026 18:30" → ISO (Қазақстан уақыты)
function parseDateTime(text) {
    const m = /^(\d{2})\.(\d{2})\.(\d{4})\s+(\d{1,2}):(\d{2})$/.exec(String(text || '').trim());
    if (!m) return null;
    const [, d, mo, y, h, mi] = m;
    if (Number(h) > 23 || Number(mi) > 59) return null;
    const iso = `${y}-${mo}-${d}T${h.padStart(2, '0')}:${mi}:00${TZ}`;
    const date = new Date(iso);
    if (Number.isNaN(date.getTime()) || date.getUTCDate() === undefined) return null;
    const back = new Date(date.getTime() + 5 * 3600e3);
    if (back.getUTCDate() !== Number(d) || back.getUTCMonth() + 1 !== Number(mo)) return null;
    return date.toISOString();
}

function fmtDate(iso) {
    if (!iso) return 'уақыты белгіленбеген';
    const d = new Date(new Date(iso).getTime() + 5 * 3600e3);
    const p = n => String(n).padStart(2, '0');
    return `${p(d.getUTCDate())}.${p(d.getUTCMonth() + 1)}.${d.getUTCFullYear()} ${p(d.getUTCHours())}:${p(d.getUTCMinutes())}`;
}

const NOTIFY_TEXT = {
    'fixture.new': p => `⚔️ Жаңа қарсылас: ${p.opponent}\nТурнир: ${p.tournament}${p.round ? `\nТур: ${p.round}` : ''}\nУақыты: ${fmtDate(p.at)}`,
    'fixture.time': p => `⏰ Матч уақыты өзгерді\nТурнир: ${p.tournament}\nЖаңа уақыт: ${fmtDate(p.at)}`,
    'fixture.soon': p => `🔔 Жақында матч: ${p.guild} — ${p.opponent}\nТурнир: ${p.tournament}\nУақыты: ${fmtDate(p.at)}`,
    'fixture.result': p => `✅ Матч нәтижесі расталды: ${p.score}\nТурнир: ${p.tournament}`,
    'leader.assigned': p => `👑 Сіз «${p.guild}» гильдиясының басшысы болып тағайындалдыңыз.\nСайттағы «Менің гильдиям» → «Басқару» бөлімі ашылды.`,
    'leader.permissions': p => `🔐 «${p.guild}» гильдиясындағы құқықтарыңыз өзгерді.`,
    'fixture.disputed': p => `⚖️ Матч даулы: екі басшының есебі сәйкес келмеді.\nТурнир: ${p.tournament}${p.round ? `\nТур: ${p.round}` : ''}\nOwner дәлелдерді қарап шешеді. Рейтинг пен келесі кезең шешімге дейін өзгермейді.`,
    'fixture.review': p => p.decision === 'request_evidence'
        ? `📎 Owner қосымша дәлел сұрады${p.video ? ' (толық экран видеосы не стрим жазбасы)' : ''}.\nТурнир: ${p.tournament}\nСебебі: ${p.reason}\nСайттағы матч бетінен «Қосымша дәлел қосу».`
        : `✕ Матч есептері қабылданбады.\nТурнир: ${p.tournament}\nСебебі: ${p.reason}\nНәтиже мен дәлелді қайта жіберіңіз.`,
    'guild.sanction': p => p.kind === 'disqualify'
        ? `🚫 «${p.guild}» гильдиясы «${p.tournament}» турнирінен шеттетілді.\nСебебі: ${p.reason}`
        : `⚠️ «${p.guild}» гильдиясына ескерту берілді («${p.tournament}»).\nСебебі: ${p.reason}`
};
const REVIEW = { open: 'есеп күтілуде', awaiting_owner: '✅ есептер сәйкес', disputed: '⚖️ ДАУЛЫ', evidence_requested: '📎 дәлел сұралды' };
const KIND = { screenshot: 'скриншот', video: 'видео', stream: 'стрим жазбасы' };

module.exports = function setupGuildAdmin({ bot, supabase, Markup, isAdmin, findTelegramIdByUsername, ownerTelegramId, log = console }) {
    const states = new Map(); // adminId → қадам күйі (жадта; бот қайта қосылса, жай қайта бастайды)
    const picks = new Map();  // adminId → турнирге қосылатын гильдиялар тізімі (callback 64 байттан аспасын)
    const nonce = () => Math.random().toString(36).slice(2, 7);
    const btn = (text, data) => Markup.button.callback(text, data);
    const back = (data = 'ga_home') => [btn('← Артқа', data)];

    async function rpc(name, args) {
        const { data, error } = await supabase.rpc(name, args);
        if (error) {
            const e = new Error(error.message || 'Дерекқор қатесі');
            e.code = error.code;
            throw e;
        }
        return data;
    }

    async function ownerActor() {
        const acc = await rpc('a782_admin_account_by_telegram', { p_telegram_id: Number(ownerTelegramId()) });
        return acc && acc.id ? acc.id : null;
    }

    // Боттың қалған бөлімдері сияқты әр қадам — жаңа хабар
    function show(ctx, text, rows) {
        return ctx.reply(text, Markup.inlineKeyboard(rows));
    }

    function fail(ctx, error) {
        const msg = String(error && error.message || 'Белгісіз қате').slice(0, 300);
        log.error('Гильдия әкімшісі қатесі:', msg);
        return ctx.reply('❌ ' + msg);
    }

    // Тек Owner: әрбір батырма мен мәтін осы тексерістен өтеді
    function guard(handler) {
        return async ctx => {
            if (!isAdmin(ctx)) {
                if (ctx.callbackQuery) return ctx.answerCbQuery('Рұқсат жоқ!');
                return ctx.reply('⛔ Рұқсат жоқ!');
            }
            // Басқару тек Owner-дің жеке чатында: топта басқалар хабарды/батырманы көрмесін
            if (!ctx.chat || ctx.chat.type !== 'private') {
                if (ctx.callbackQuery) return ctx.answerCbQuery('Тек ботпен жеке чатта');
                return ctx.reply('Гильдия басқаруы тек ботпен жеке чатта жұмыс істейді.');
            }
            if (ctx.callbackQuery) await ctx.answerCbQuery().catch(() => {});
            try { return await handler(ctx); } catch (error) { return fail(ctx, error); }
        };
    }

    async function guildsOfGame(slug) {
        const games = (await rpc('a782_game_list', {})) || [];
        const game = games.find(g => g.slug === slug);
        if (!game) throw new Error('Ойын табылмады');
        const all = (await rpc('a782_admin_guild_list', {})) || [];
        return { game, guilds: all.filter(g => g.game === game.name) };
    }

    async function guildById(id) {
        const all = (await rpc('a782_admin_guild_list', {})) || [];
        const g = all.find(x => x.id === id);
        if (!g) throw new Error('Гильдия табылмады');
        return g;
    }

    // ---------- Басты мәзір ----------
    const home = guard(ctx => {
        states.delete(String(ctx.from.id));
        return show(ctx, '🛡 Гильдияларды басқару\n\nБасқару рөлдері: Owner, гильдия басшысы, орынбасар, мүше.\nТурнир нәтижесін түпкілікті тек Owner растайды.', [
            [btn('➕ Гильдия қосу', 'ga:g:add')],
            [btn('📋 Гильдиялар тізімі', 'ga:g:list')],
            [btn('👑 Лидер тағайындау', 'ga:g:L'), btn('🔁 Лидерді ауыстыру', 'ga:g:L')],
            [btn('🔐 Лидердің құқықтары', 'ga:g:P')],
            [btn('🚦 Гильдия мәртебесі', 'ga:g:S')],
            [btn('🏆 Турнирлерді басқару', 'ga:g:tour')],
            [btn('⚖️ Тексеру күтетін матчтар', 'ga:rq')],
            [btn('📜 Әрекеттер тарихы', 'ga:log')],
            back('admin_home')
        ]);
    });
    bot.action('ga_home', home);

    // Ойын таңдау
    bot.action(/^ga:g:(add|list|L|P|S|tour)$/, guard(async ctx => {
        const act = ctx.match[1];
        const games = (await rpc('a782_game_list', {})) || [];
        return show(ctx, '🎮 Ойынды таңдаңыз:', [...games.map(g => [btn(g.name, `ga:G:${act}:${g.slug}`)]), back()]);
    }));

    bot.action(/^ga:G:(add|list|L|P|S|tour):([a-z0-9-]{1,40})$/, guard(async ctx => {
        const [, act, slug] = ctx.match;
        const adminId = String(ctx.from.id);
        if (act === 'add') {
            const { game } = await guildsOfGame(slug);
            states.set(adminId, { step: 'add_name', game: game.name });
            return ctx.reply(`➕ Жаңа гильдия (${game.name})\n\nГильдия атауын жазыңыз (2–60 таңба). Тоқтату: /cancel`);
        }
        if (act === 'tour') return showTournaments(ctx, slug);
        const { game, guilds } = await guildsOfGame(slug);
        if (!guilds.length) return show(ctx, `${game.name}: гильдия әлі жоқ.`, [back()]);
        if (act === 'list') {
            const lines = guilds.map(g => `• ${g.name} — ${STATUS[g.status] || g.status}\n  Басшы: ${g.leader ? `${g.leader.name} (ID ${g.leader.telegram_id})` : 'жоқ'} · мүше: ${g.member_count} · ұпай: ${g.points}`);
            return show(ctx, `📋 ${game.name} гильдиялары:\n\n${lines.join('\n')}`.slice(0, 3900), [...guilds.slice(0, 30).map(g => [btn(g.name, `ga:i:${g.id}`)]), back()]);
        }
        return show(ctx, `${game.name}: гильдияны таңдаңыз`, [...guilds.slice(0, 40).map(g => [btn(`${g.name} · ${STATUS[g.status] || g.status}`, `ga:${act}:${g.id}`)]), back()]);
    }));

    // Гильдия картасы
    bot.action(/^ga:i:([0-9a-f-]{36})$/, guard(async ctx => {
        const g = await guildById(ctx.match[1]);
        return show(ctx, `🛡 ${g.name}\nОйын: ${g.game}\nМәртебе: ${STATUS[g.status] || g.status}\nБасшы: ${g.leader ? `${g.leader.name} (ID ${g.leader.telegram_id})` : 'жоқ'}\nМүше: ${g.member_count} · Ұпай: ${g.points}`, [
            [btn('👑 Лидер', `ga:L:${g.id}`), btn('🔐 Құқықтар', `ga:P:${g.id}`)],
            [btn('🚦 Мәртебе', `ga:S:${g.id}`)],
            back()
        ]);
    }));

    // ---------- Лидер тағайындау / ауыстыру ----------
    bot.action(/^ga:L:([0-9a-f-]{36})$/, guard(async ctx => {
        const g = await guildById(ctx.match[1]);
        states.set(String(ctx.from.id), { step: 'lead_user', guild: g.id, guildName: g.name, game: g.game });
        return ctx.reply(`👑 «${g.name}» басшысы\nҚазіргі: ${g.leader ? g.leader.name : 'жоқ'}\n\nЖаңа басшының Telegram username-ін жазыңыз (мысалы @name). Тоқтату: /cancel`);
    }));

    async function lookup(username) {
        const tg = await findTelegramIdByUsername(username);
        if (!tg) return null;
        const acc = await rpc('a782_admin_account_by_telegram', { p_telegram_id: Number(tg) });
        if (!acc || !acc.id) return null;
        // Сайтқа тіркелгені — тек ақпарат (құқыққа әсер етпейді); тексеру мүмкін болмаса — белгісіз
        let site = null;
        try {
            const { data, error } = await supabase.from('site_users').select('legacy_id').eq('account_id', acc.id).limit(1);
            if (!error) site = Array.isArray(data) && data.length > 0;
        } catch { site = null; }
        return { ...acc, telegram_id: String(tg), username: '@' + username, site };
    }

    // Username — тек іздеу үшін; құқық сандық Telegram ID арқылы беріледі
    const who = acc => `Username: ${acc.username}\nАты: ${acc.display_name}\nTelegram ID: ${acc.telegram_id}\nСайт: ${acc.site === true ? 'тіркелген' : acc.site === false ? 'тіркелмеген' : 'белгісіз'}`;

    function confirmCard(state, acc) {
        const guilds = (acc.guilds || []).map(x => `• ${x.guild} (${x.game}) — ${ROLE[x.role] || x.role}`).join('\n') || '• гильдия жоқ';
        return `Табылған аккаунт:\n${who(acc)}\nГильдиялары:\n${guilds}\n\nОсы адам «${state.guildName}» (${state.game}) гильдиясының басшысы болсын ба?`;
    }

    function permsView(ctx, state, title) {
        // Батырмада осы экранның белгісі (n): ескі хабардағы батырма басқа гильдияның құқығын сақтап жібермейді
        const n = state.n;
        const rows = PERMS.map((k, i) => [btn(`${state.perms.has(k) ? '✅' : '⬜'} ${PERM_LABELS[k]}`, `ga:pt:${i}:${n}`)]);
        rows.push([btn('Бәрі', `ga:pa:${n}`), btn('Ешқайсы', `ga:pn:${n}`)]);
        rows.push([btn('💾 Сақтау', `ga:ps:${n}`)]);
        rows.push(back());
        return show(ctx, `${title}\n\nЛидер өзіне рейтинг ұпайын қоса алмайды, нәтижені түпкілікті растай алмайды және турнир торын өзгерте алмайды.`, rows);
    }

    bot.action('ga:lc', guard(async ctx => {
        const state = states.get(String(ctx.from.id));
        if (!state || state.step !== 'lead_confirm') return ctx.reply('Әрекет ескірген. Қайта бастаңыз: /admin');
        state.step = 'perms';
        state.mode = 'assign';
        state.perms = new Set(PERMS);
        state.n = nonce();
        return permsView(ctx, state, `🔐 ${state.acc.display_name} — құқықтарды таңдаңыз`);
    }));

    // ---------- Лидер құқықтары ----------
    bot.action(/^ga:P:([0-9a-f-]{36})$/, guard(async ctx => {
        const g = await guildById(ctx.match[1]);
        const p = await rpc('a782_leader_permissions', { p_guild: g.id });
        if (!p || !p.leader) return show(ctx, `«${g.name}» гильдиясында басшы жоқ. Алдымен лидер тағайындаңыз.`, [[btn('👑 Лидер тағайындау', `ga:L:${g.id}`)], back()]);
        const state = { step: 'perms', mode: 'edit', guild: g.id, guildName: g.name, perms: new Set(p.perms || []), n: nonce() };
        states.set(String(ctx.from.id), state);
        return permsView(ctx, state, `🔐 «${g.name}» басшысының құқықтары (${g.leader ? g.leader.name : ''})`);
    }));

    const permsState = (ctx, n) => {
        const s = states.get(String(ctx.from.id));
        return s && s.step === 'perms' && s.n === n ? s : null;
    };
    bot.action(/^ga:pt:(\d{1,2}):(\w+)$/, guard(ctx => {
        const s = permsState(ctx, ctx.match[2]); const k = PERMS[Number(ctx.match[1])];
        if (!s || !k) return ctx.reply('Әрекет ескірген. Қайта бастаңыз: /admin');
        if (s.perms.has(k)) s.perms.delete(k); else s.perms.add(k);
        return permsView(ctx, s, `🔐 «${s.guildName}» — құқықтар`);
    }));
    bot.action(/^ga:p([an]):(\w+)$/, guard(ctx => {
        const s = permsState(ctx, ctx.match[2]);
        if (!s) return ctx.reply('Әрекет ескірген. Қайта бастаңыз: /admin');
        s.perms = new Set(ctx.match[1] === 'a' ? PERMS : []);
        return permsView(ctx, s, `🔐 «${s.guildName}» — құқықтар`);
    }));
    bot.action(/^ga:ps:(\w+)$/, guard(async ctx => {
        const s = permsState(ctx, ctx.match[1]);
        if (!s) return ctx.reply('Әрекет ескірген. Қайта бастаңыз: /admin');
        const actor = await ownerActor();
        const perms = PERMS.filter(k => s.perms.has(k));
        if (s.mode === 'assign') {
            await rpc('a782_admin_assign_leader', { p_actor: actor, p_guild: s.guild, p_account: s.acc.id, p_perms: perms, p_reason: 'Owner Telegram бот арқылы тағайындады' });
            states.delete(String(ctx.from.id));
            return show(ctx, `✅ ${s.acc.display_name} «${s.guildName}» гильдиясының басшысы болды.\nҚұқықтар: ${perms.length}/${PERMS.length}.\nСайтта «Менің гильдиям» және «Басқару» бірден ашылды; бұрынғы басшының құқығы тоқтады.`, [back()]);
        }
        await rpc('a782_admin_set_leader_perms', { p_actor: actor, p_guild: s.guild, p_perms: perms });
        states.delete(String(ctx.from.id));
        return show(ctx, `✅ «${s.guildName}» басшысының құқықтары сақталды (${perms.length}/${PERMS.length}). Сайтта бірден күшіне енді.`, [back()]);
    }));

    // ---------- Мәртебе ----------
    bot.action(/^ga:S:([0-9a-f-]{36})$/, guard(async ctx => {
        const g = await guildById(ctx.match[1]);
        const rows = Object.entries(STATUS_CODES).filter(([, st]) => st !== g.status).map(([c, st]) => [btn(STATUS[st], `ga:ss:${c}:${g.id}`)]);
        return show(ctx, `🚦 «${g.name}»\nҚазіргі мәртебе: ${STATUS[g.status] || g.status}`, [...rows, back()]);
    }));
    bot.action(/^ga:ss:([ashx]):([0-9a-f-]{36})$/, guard(async ctx => {
        const [, code, id] = ctx.match;
        const st = STATUS_CODES[code];
        if (st === 'archived') return show(ctx, '📦 Мұрағатқа жіберілген гильдияны өзгертуге болмайды. Растайсыз ба?', [[btn('📦 Иә, мұрағатқа', `ga:sx:${id}`)], back()]);
        await rpc('a782_set_guild_status', { p_actor: await ownerActor(), p_guild: id, p_status: st, p_reason: 'Owner Telegram бот арқылы', p_until: null });
        return show(ctx, `✅ Мәртебе: ${STATUS[st]}`, [back()]);
    }));
    bot.action(/^ga:sx:([0-9a-f-]{36})$/, guard(async ctx => {
        await rpc('a782_set_guild_status', { p_actor: await ownerActor(), p_guild: ctx.match[1], p_status: 'archived', p_reason: 'Owner Telegram бот арқылы', p_until: null });
        return show(ctx, `✅ Мәртебе: ${STATUS.archived}`, [back()]);
    }));

    // ---------- Әрекеттер тарихы ----------
    bot.action('ga:log', guard(async ctx => {
        const rows = (await rpc('a782_admin_audit_recent', { p_limit: 15, p_guild: null })) || [];
        const lines = rows.map(r => `${fmtDate(r.at)} · ${r.action}${r.actor ? ' · ' + r.actor : r.kind === 'owner' ? ' · Owner' : ''}`);
        return show(ctx, `📜 Соңғы әрекеттер:\n\n${lines.join('\n') || 'Әзірге жоқ.'}`.slice(0, 3900), [back()]);
    }));

    // ---------- Турнирлер ----------
    async function showTournaments(ctx, slug) {
        const a = await rpc('a782_admin_tournaments', { p_game_slug: slug });
        const list = (a.tournaments || []).filter(t => ['registration', 'ongoing'].includes(t.status));
        if (!list.length) return show(ctx, 'Тіркеу ашық не жүріп жатқан турнир жоқ. Турнирді сайттағы Owner панелінен құрыңыз.', [back()]);
        return show(ctx, '🏆 Турнирді таңдаңыз:', [...list.map(t => [btn(`${t.title} · ${T_STATUS[t.status]}`, `ga:t:${t.id}`)]), back()]);
    }

    async function tournament(id) {
        const games = (await rpc('a782_game_list', {})) || [];
        for (const g of games) {
            const a = await rpc('a782_admin_tournaments', { p_game_slug: g.slug });
            const t = (a.tournaments || []).find(x => x.id === id);
            if (t) return { t, game: g, eligible: a.guilds || [] };
        }
        throw new Error('Турнир табылмады');
    }

    bot.action(/^ga:t:([0-9a-f-]{36})$/, guard(async ctx => {
        const { t } = await tournament(ctx.match[1]);
        const regs = t.registrations || [];
        const pending = regs.filter(r => r.status === 'pending').length;
        const approved = regs.filter(r => r.status === 'approved').map(r => r.guild.name);
        return show(ctx, `🏆 ${t.title}\nМәртебе: ${T_STATUS[t.status]}\nҚабылданған: ${approved.join(', ') || 'жоқ'}\nКүтудегі өтінім: ${pending}`, [
            [btn(`📥 Өтінімдер (${pending})`, `ga:tr:${t.id}`)],
            [btn('➕ Гильдия қосу', `ga:ta:${t.id}`)],
            [btn('⚔️ Матчтар: уақыт және растау', `ga:tf:${t.id}`)],
            back()
        ]);
    }));

    bot.action(/^ga:tr:([0-9a-f-]{36})$/, guard(async ctx => {
        const { t } = await tournament(ctx.match[1]);
        const pending = (t.registrations || []).filter(r => r.status === 'pending');
        if (!pending.length) return show(ctx, 'Күтудегі өтінім жоқ.', [back(`ga:t:${t.id}`)]);
        return show(ctx, '📥 Өтінімдер:', [...pending.map(r => [btn(`✅ ${r.guild.name}`, `ga:rd:1:${r.id}`), btn('✕', `ga:rd:0:${r.id}`)]), back(`ga:t:${t.id}`)]);
    }));
    bot.action(/^ga:rd:([01]):([0-9a-f-]{36})$/, guard(async ctx => {
        await rpc('a782_admin_decide_registration', { p_actor: await ownerActor(), p_registration: ctx.match[2], p_approve: ctx.match[1] === '1' });
        return show(ctx, ctx.match[1] === '1' ? '✅ Өтінім қабылданды.' : '✕ Өтінім қабылданбады.', [back()]);
    }));

    bot.action(/^ga:ta:([0-9a-f-]{36})$/, guard(async ctx => {
        const { t, eligible } = await tournament(ctx.match[1]);
        const taken = new Set((t.registrations || []).filter(r => ['pending', 'approved'].includes(r.status)).map(r => r.guild.id));
        const free = eligible.filter(g => !taken.has(g.id));
        if (!free.length) return show(ctx, 'Қосуға болатын гильдия жоқ.', [back(`ga:t:${t.id}`)]);
        const list = free.slice(0, 40);
        const n = nonce();
        picks.set(String(ctx.from.id), { n, t: t.id, ids: list.map(g => g.id) });
        // Екі UUID callback-ке сыймайды (Telegram шегі 64 байт) — тізімдегі реттік нөмір мен экран белгісі ғана
        return show(ctx, '➕ Қай гильдияны қосамыз?', [...list.map((g, i) => [btn(g.name, `ga:tg:${i}:${n}`)]), back(`ga:t:${t.id}`)]);
    }));
    bot.action(/^ga:tg:(\d{1,2}):(\w+)$/, guard(async ctx => {
        const p = picks.get(String(ctx.from.id));
        const guild = p && p.n === ctx.match[2] ? p.ids[Number(ctx.match[1])] : null;
        if (!guild) return ctx.reply('Әрекет ескірген. Қайта бастаңыз: /admin');
        picks.delete(String(ctx.from.id));
        await rpc('a782_admin_add_guild', { p_actor: await ownerActor(), p_tournament: p.t, p_guild: guild });
        return show(ctx, '✅ Гильдия турнирге қосылды.', [back(`ga:t:${p.t}`)]);
    }));

    bot.action(/^ga:tf:([0-9a-f-]{36})$/, guard(async ctx => {
        const fx = ((await rpc('a782_admin_fixtures', { p_tournament: ctx.match[1] })) || []).filter(f => f.status === 'scheduled');
        if (!fx.length) return show(ctx, 'Жоспарланған матч жоқ. Торды сайттағы Owner панелінен құрыңыз.', [back(`ga:t:${ctx.match[1]}`)]);
        return show(ctx, '⚔️ Матчты таңдаңыз:', [...fx.map(f => [btn(`${f.a} — ${f.b} · ${fmtDate(f.at)}`, `ga:f:${f.id}`)]), back(`ga:t:${ctx.match[1]}`)]);
    }));

    async function fixture(id) {
        const games = (await rpc('a782_game_list', {})) || [];
        for (const g of games) {
            const a = await rpc('a782_admin_tournaments', { p_game_slug: g.slug });
            for (const t of a.tournaments || []) {
                if (!['registration', 'ongoing'].includes(t.status)) continue;
                const f = ((await rpc('a782_admin_fixtures', { p_tournament: t.id })) || []).find(x => x.id === id);
                if (f) return { f, t };
            }
        }
        throw new Error('Матч табылмады');
    }

    bot.action(/^ga:f:([0-9a-f-]{36})$/, guard(async ctx => {
        const { f, t } = await fixture(ctx.match[1]);
        const reports = (f.reports || []).filter(r => r.status === 'pending');
        const reqs = (f.time_requests || []).filter(q => q.status === 'pending');
        const rows = [[btn('⏰ Уақытты өзгерту', `ga:ft:${f.id}`)]];
        for (const r of reports) rows.push([btn(`✅ Растау ${r.score_a}:${r.score_b} (${r.guild} есебі)`, `ga:fc:${f.id}:${r.score_a}:${r.score_b}`)]);
        rows.push([btn('✍️ Басқа есеппен растау', `ga:fs:${f.id}`)]);
        for (const q of reqs) rows.push([btn(`🕒 ${q.guild}: ${fmtDate(q.at)} ✓`, `ga:qd:1:${q.id}`), btn('✕', `ga:qd:0:${q.id}`)]);
        rows.push(back(`ga:tf:${t.id}`));
        const rep = reports.map(r => `• ${r.guild}: ${r.score_a}:${r.score_b}\n  Дәлел: ${r.proof_url}${r.note ? `\n  ${r.note}` : ''}`).join('\n') || '• жоқ';
        const rq = reqs.map(q => `• ${q.guild}: ${fmtDate(q.at)} — ${q.reason}`).join('\n') || '• жоқ';
        return show(ctx, `⚔️ ${f.a} — ${f.b}\nТурнир: ${t.title}\nУақыты: ${fmtDate(f.at)}\n\nБасшылардың есебі:\n${rep}\n\nУақыт өтінімдері:\n${rq}`.slice(0, 3900), rows);
    }));
    bot.action(/^ga:ft:([0-9a-f-]{36})$/, guard(ctx => {
        states.set(String(ctx.from.id), { step: 'fx_time', fixture: ctx.match[1] });
        return ctx.reply('⏰ Жаңа уақытты жазыңыз: КК.АА.ЖЖЖЖ СС:ММ (Қазақстан уақыты), мысалы 20.12.2026 18:30. Тоқтату: /cancel');
    }));
    bot.action(/^ga:fs:([0-9a-f-]{36})$/, guard(ctx => {
        states.set(String(ctx.from.id), { step: 'fx_score', fixture: ctx.match[1] });
        return ctx.reply('✍️ Түпкілікті есепті жазыңыз, мысалы 2:1 (бірінші сан — сол жақтағы гильдия). Тоқтату: /cancel');
    }));
    bot.action(/^ga:fc:([0-9a-f-]{36}):(\d{1,3}):(\d{1,3})$/, guard(ctx => {
        const [, id, a, b] = ctx.match;
        return show(ctx, `Нәтиже ${a}:${b} түпкілікті расталсын ба? Кейін өзгертілмейді.`, [[btn('✅ Иә, растау', `ga:fy:${id}:${a}:${b}`)], back(`ga:f:${id}`)]);
    }));
    bot.action(/^ga:fy:([0-9a-f-]{36}):(\d{1,3}):(\d{1,3})$/, guard(async ctx => {
        const [, id, a, b] = ctx.match;
        await rpc('a782_admin_confirm_fixture', { p_actor: await ownerActor(), p_fixture: id, p_score_a: Number(a), p_score_b: Number(b) });
        return show(ctx, `✅ Нәтиже расталды: ${a}:${b}. Рейтингтегі жеңіс/жеңіліс жаңарды, басшыларға хабар кетеді.`, [back()]);
    }));

    // ---------- Матч нәтижесін тексеру (екі басшының есебі, дау, дәлел, жаза) ----------
    async function queueItem(id) {
        const q = (await rpc('a782_admin_review_queue', {})) || [];
        const f = q.find(x => x.id === id);
        if (!f) throw new Error('Матч тексеру кезегінде жоқ (расталған не болдырылмаған)');
        return f;
    }
    bot.action('ga:rq', guard(async ctx => {
        const q = (await rpc('a782_admin_review_queue', {})) || [];
        if (!q.length) return show(ctx, '⚖️ Тексеру күтетін матч жоқ.', [back()]);
        return show(ctx, `⚖️ Тексеру күтетін матчтар (${q.length}):`, [...q.slice(0, 30).map(f => [btn(`${REVIEW[f.review] || f.review} · ${f.a} — ${f.b}`, `ga:rv:${f.id}`)]), back()]);
    }));
    bot.action(/^ga:rv:([0-9a-f-]{36})$/, guard(async ctx => {
        const f = await queueItem(ctx.match[1]);
        const strict = ['disputed', 'evidence_requested'].includes(f.review);
        const reps = (f.reports || []).map(r => `• ${r.guild}: ${r.score_a}:${r.score_b} (${KIND[r.proof_kind] || r.proof_kind})\n  ${r.proof_url}${r.note ? `\n  «${r.note}»` : ''}`).join('\n') || '• жоқ';
        const ev = (f.evidence || []).map(e => `• ${e.guild} (${KIND[e.kind] || e.kind}): ${e.url}${e.note ? ` — «${e.note}»` : ''}`).join('\n');
        const scores = [...new Map((f.reports || []).map(r => [`${r.score_a}:${r.score_b}`, r])).values()];
        const rows = scores.map(r => [btn(`✅ Бекіту ${r.score_a}:${r.score_b} (${r.guild})`, `ga:ra:${f.id}:${r.score_a}:${r.score_b}`)]);
        rows.push([btn('✍️ Басқа есеппен бекіту', `ga:rw:${f.id}`)]);
        rows.push([btn('📎 Қосымша дәлел сұрау', `ga:re:${f.id}`), btn('✕ Қабылдамау', `ga:rx:${f.id}`)]);
        rows.push([btn(f.require_video ? '🎥 Видео талабын алу' : '🎥 Видео талап ету', `ga:rvd:${f.id}:${f.require_video ? 0 : 1}`)]);
        rows.push([btn(`⚠️ Жаза: ${f.a}`, `ga:rs:${f.id}:a`), btn(`⚠️ Жаза: ${f.b}`, `ga:rs:${f.id}:b`)]);
        rows.push(back('ga:rq'));
        const text = `⚖️ ${f.a} — ${f.b}\nТурнир: ${f.tournament}${f.round ? ` · ${f.round}` : ''}\nКүйі: ${REVIEW[f.review] || f.review}${f.require_video ? '\n🎥 Видео/стрим міндетті' : ''}`
            + `${f.review_note ? `\nOwner ескертпесі: ${f.review_note}` : ''}\n\nБасшылардың есебі (тәуелсіз):\n${reps}${ev ? `\n\nҚосымша дәлелдер:\n${ev}` : ''}`
            + `${strict ? '\n\nДаулы матч: бекіту үшін себебін жазу міндетті.' : ''}\nРасталмайынша рейтинг пен келесі кезең өзгермейді.`;
        return show(ctx, text.slice(0, 3900), rows);
    }));
    const askReason = (ctx, st, prompt) => { states.set(String(ctx.from.id), st); return ctx.reply(`${prompt}\nТоқтату: /cancel`); };
    bot.action(/^ga:ra:([0-9a-f-]{36}):(\d{1,3}):(\d{1,3})$/, guard(async ctx => {
        const [, id, a, b] = ctx.match;
        const f = await queueItem(id);
        const n = nonce();
        if (['disputed', 'evidence_requested'].includes(f.review)) {
            return askReason(ctx, { step: 'rv_reason', fixture: id, decision: 'approve', a: Number(a), b: Number(b), n }, `⚖️ ${a}:${b} нәтижесін бекіту себебін жазыңыз (мысалы: «B4 видеосы жеңісті көрсетеді»).`);
        }
        states.set(String(ctx.from.id), { step: 'rv_confirm', fixture: id, decision: 'approve', a: Number(a), b: Number(b), reason: '', n });
        return show(ctx, `Нәтиже ${a}:${b} түпкілікті бекітілсін бе? Рейтингтегі жеңіс/жеңіліс жаңарады, плей-оффта жеңімпаз келесі турға өтеді.`, [[btn('✅ Иә, бекіту', `ga:ry:${n}`)], back(`ga:rv:${id}`)]);
    }));
    bot.action(/^ga:rw:([0-9a-f-]{36})$/, guard(ctx => askReason(ctx, { step: 'rv_score', fixture: ctx.match[1] }, '✍️ Бекітілетін есепті жазыңыз, мысалы 2:1 (бірінші сан — сол жақтағы гильдия).')));
    bot.action(/^ga:re:([0-9a-f-]{36})$/, guard(ctx => askReason(ctx, { step: 'rv_reason', fixture: ctx.match[1], decision: 'request_evidence', n: nonce() },
        '📎 Басшыларға не жіберу керегін жазыңыз (мысалы: «соңғы раундтың толық экран видеосы»). Бұл мәтін екі басшыға жіберіледі.')));
    bot.action(/^ga:rx:([0-9a-f-]{36})$/, guard(ctx => askReason(ctx, { step: 'rv_reason', fixture: ctx.match[1], decision: 'reject', n: nonce() },
        '✕ Есептерді қабылдамау себебін жазыңыз. Басшылар нәтиже мен дәлелді қайта жібереді.')));
    bot.action(/^ga:rvd:([0-9a-f-]{36}):([01])$/, guard(async ctx => {
        await rpc('a782_admin_set_fixture_video', { p_actor: await ownerActor(), p_fixture: ctx.match[1], p_required: ctx.match[2] === '1' });
        return show(ctx, ctx.match[2] === '1' ? '🎥 Бұл матчқа енді видео/стрим жазбасы міндетті.' : '🎥 Видео талабы алынды.', [back(`ga:rv:${ctx.match[1]}`)]);
    }));
    bot.action(/^ga:rs:([0-9a-f-]{36}):([ab])$/, guard(async ctx => {
        const f = await queueItem(ctx.match[1]);
        const side = ctx.match[2];
        return show(ctx, `«${side === 'a' ? f.a : f.b}» гильдиясына қандай жаза?`, [
            [btn('⚠️ Ескерту', `ga:rk:${f.id}:${side}:w`)],
            [btn('🚫 Турнирден шеттету', `ga:rk:${f.id}:${side}:d`)],
            back(`ga:rv:${f.id}`)]);
    }));
    bot.action(/^ga:rk:([0-9a-f-]{36}):([ab]):([wd])$/, guard(async ctx => {
        const f = await queueItem(ctx.match[1]);
        const side = ctx.match[2];
        return askReason(ctx, { step: 'rv_sanction', fixture: f.id, tournament: f.tournament_id, guild: side === 'a' ? f.a_id : f.b_id, guildName: side === 'a' ? f.a : f.b,
            kind: ctx.match[3] === 'd' ? 'disqualify' : 'warning', n: nonce() }, 'Не расталғанын жазыңыз (жаза себебі, 5 таңбадан көп). Бұл мәтін журналға және гильдия басшысына жіберіледі.');
    }));
    bot.action(/^ga:ry:(\w+)$/, guard(async ctx => {
        const s = states.get(String(ctx.from.id));
        if (!s || s.n !== ctx.match[1] || !['rv_confirm', 'rv_sanction_confirm'].includes(s.step)) return ctx.reply('Әрекет ескірген. Қайта бастаңыз: /admin');
        states.delete(String(ctx.from.id));
        const actor = await ownerActor();
        if (s.step === 'rv_sanction_confirm') {
            const n = await rpc('a782_admin_sanction_guild', { p_actor: actor, p_tournament: s.tournament, p_guild: s.guild, p_kind: s.kind, p_reason: s.reason, p_fixture: s.fixture });
            return show(ctx, s.kind === 'disqualify' ? `🚫 «${s.guildName}» турнирден шеттетілді. Техникалық жеңіліс: ${n} матч. Журналға жазылды.` : `⚠️ «${s.guildName}» гильдиясына ескерту берілді. Журналға жазылды.`, [back('ga:rq')]);
        }
        await rpc('a782_admin_resolve_fixture', { p_actor: actor, p_fixture: s.fixture, p_decision: s.decision, p_score_a: s.a ?? null, p_score_b: s.b ?? null, p_reason: s.reason || '' });
        const done = { approve: `✅ Нәтиже ${s.a}:${s.b} бекітілді. Басшыларға хабар кетеді.`, request_evidence: '📎 Қосымша дәлел сұралды. Екі басшыға хабар кетеді.', reject: '✕ Есептер қабылданбады. Басшылар қайта жібереді.' };
        return show(ctx, done[s.decision], [back('ga:rq')]);
    }));
    bot.action(/^ga:qd:([01]):([0-9a-f-]{36})$/, guard(async ctx => {
        await rpc('a782_admin_decide_time_request', { p_actor: await ownerActor(), p_request: ctx.match[2], p_approve: ctx.match[1] === '1' });
        return show(ctx, ctx.match[1] === '1' ? '✅ Уақыт өзгерді, басшыларға хабар кетеді.' : '✕ Өтінім қабылданбады.', [back()]);
    }));

    // ---------- Мәтін қадамдары (тек Owner, тек белсенді қадам болса) ----------
    bot.on('text', async (ctx, next) => {
        if (!isAdmin(ctx) || ctx.chat?.type !== 'private') return next();
        const adminId = String(ctx.from.id);
        const state = states.get(adminId);
        if (!state || !['add_name', 'add_slug', 'add_leader', 'lead_user', 'fx_time', 'fx_score', 'rv_reason', 'rv_score', 'rv_sanction'].includes(state.step)) return next();
        const text = ctx.message.text.trim();
        if (text.startsWith('/')) { states.delete(adminId); if (text === '/cancel') return ctx.reply('Гильдия әрекеті тоқтатылды.'); return next(); }
        try {
            if (state.step === 'add_name') {
                if (text.length < 2 || text.length > 60) return ctx.reply('Атау 2–60 таңба болуы керек.');
                state.name = text; state.step = 'add_slug';
                return ctx.reply('Сайттағы сілтеме атауын (slug) жазыңыз: тек латын кіші әріп, сан және сызықша, 3–40 таңба. Мысалы: redline-ff');
            }
            if (state.step === 'add_slug') {
                const slug = text.toLowerCase();
                if (!/^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/.test(slug)) return ctx.reply('Slug дұрыс емес. Мысалы: redline-ff');
                if (RESERVED_SLUGS.has(slug)) return ctx.reply('Бұл атау сайт бетіне бос емес (жүйелік). Басқа slug жазыңыз.');
                state.slug = slug; state.step = 'add_leader';
                return ctx.reply('Гильдия басшысының Telegram username-ін жазыңыз (мысалы @name).');
            }
            if (state.step === 'add_leader' || state.step === 'lead_user') {
                const username = text.replace(/^@/, '');
                if (!/^[A-Za-z0-9_]{4,32}$/.test(username)) return ctx.reply('Username дұрыс емес. Мысалы: @name');
                const acc = await lookup(username);
                if (!acc) return ctx.reply(REGISTER_HELP);
                if (acc.status !== 'active') return ctx.reply('⛔ Бұл аккаунт бұғатталған. Басшы етуге болмайды.');
                state.acc = acc;
                if (state.step === 'add_leader') {
                    state.step = 'add_confirm';
                    return ctx.reply(`Жаңа гильдия:\nАтауы: ${state.name}\nОйын: ${state.game}\nSlug: ${state.slug}\nБасшы:\n${who(acc)}\n\nҚұрамыз ба?`,
                        Markup.inlineKeyboard([[btn('✅ Құру', 'ga:ac')], back()]));
                }
                state.step = 'lead_confirm';
                return ctx.reply(confirmCard(state, acc), Markup.inlineKeyboard([[btn('✅ Растау және құқықтарды таңдау', 'ga:lc')], back()]));
            }
            if (state.step === 'fx_time') {
                const iso = parseDateTime(text);
                if (!iso) return ctx.reply('Формат: КК.АА.ЖЖЖЖ СС:ММ, мысалы 20.12.2026 18:30');
                await rpc('a782_admin_reschedule_fixture', { p_actor: await ownerActor(), p_fixture: state.fixture, p_at: iso });
                states.delete(adminId);
                return ctx.reply(`✅ Матч уақыты: ${fmtDate(iso)}. Екі басшыға хабар кетеді.`);
            }
            if (state.step === 'rv_score') {
                const m = /^(\d{1,3})\s*[:\-]\s*(\d{1,3})$/.exec(text);
                if (!m) return ctx.reply('Формат: 2:1');
                const f = await queueItem(state.fixture);
                const st = { step: 'rv_reason', fixture: state.fixture, decision: 'approve', a: Number(m[1]), b: Number(m[2]), n: nonce() };
                if (['disputed', 'evidence_requested'].includes(f.review)) { states.set(adminId, st); return ctx.reply(`⚖️ ${m[1]}:${m[2]} нәтижесін бекіту себебін жазыңыз.`); }
                states.set(adminId, { ...st, step: 'rv_confirm', reason: '' });
                return ctx.reply(`Нәтиже ${m[1]}:${m[2]} түпкілікті бекітілсін бе?`, Markup.inlineKeyboard([[btn('✅ Иә, бекіту', `ga:ry:${st.n}`)], back(`ga:rv:${state.fixture}`)]));
            }
            if (state.step === 'rv_reason') {
                if (text.length < 3 || text.length > 500) return ctx.reply('Себеп 3–500 таңба болуы керек.');
                states.set(adminId, { ...state, step: 'rv_confirm', reason: text });
                const what = { approve: `Нәтиже ${state.a}:${state.b} бекітіледі`, request_evidence: 'Екі басшыдан қосымша дәлел сұралады', reject: 'Екі басшының есебі қабылданбайды' }[state.decision];
                return ctx.reply(`${what}.\nСебебі: ${text}\n\nРастайсыз ба?`, Markup.inlineKeyboard([[btn('✅ Иә', `ga:ry:${state.n}`)], back(`ga:rv:${state.fixture}`)]));
            }
            if (state.step === 'rv_sanction') {
                if (text.length < 5 || text.length > 500) return ctx.reply('Себеп 5–500 таңба болуы керек.');
                states.set(adminId, { ...state, step: 'rv_sanction_confirm', reason: text });
                const what = state.kind === 'disqualify'
                    ? `🚫 «${state.guildName}» турнирден шеттетіледі. Қалған матчтары 0:3 техникалық жеңіліс болады. Бұл қайтарылмайды.`
                    : `⚠️ «${state.guildName}» гильдиясына ескерту беріледі.`;
                return ctx.reply(`${what}\nСебебі: ${text}\n\nРастайсыз ба?`, Markup.inlineKeyboard([[btn('✅ Иә', `ga:ry:${state.n}`)], back(`ga:rv:${state.fixture}`)]));
            }
            if (state.step === 'fx_score') {
                const m = /^(\d{1,3})\s*[:\-]\s*(\d{1,3})$/.exec(text);
                if (!m) return ctx.reply('Формат: 2:1');
                states.delete(adminId);
                return ctx.reply(`Нәтиже ${m[1]}:${m[2]} түпкілікті расталсын ба? Кейін өзгертілмейді.`, Markup.inlineKeyboard([[btn('✅ Иә, растау', `ga:fy:${state.fixture}:${m[1]}:${m[2]}`)], back()]));
            }
        } catch (error) {
            return fail(ctx, error);
        }
        return next();
    });

    bot.action('ga:ac', guard(async ctx => {
        const s = states.get(String(ctx.from.id));
        if (!s || s.step !== 'add_confirm') return ctx.reply('Әрекет ескірген. Қайта бастаңыз: /admin');
        const id = await rpc('a782_create_guild', {
            p_actor: await ownerActor(), p_slug: s.slug, p_name: s.name, p_game: s.game, p_description: '', p_telegram_url: '', p_accent_color: '',
            p_leader_telegram_id: Number(s.acc.telegram_id), p_leader_name: s.acc.display_name, p_note: 'Owner Telegram бот арқылы'
        });
        states.delete(String(ctx.from.id));
        return show(ctx, `✅ «${s.name}» гильдиясы құрылды. Басшы: ${s.acc.display_name}.\nҚұқықтарды баптау үшін төмендегі батырманы басыңыз (әдепкі — барлығы).`, [[btn('🔐 Құқықтар', `ga:P:${id}`)], back()]);
    }));

    // ---------- Owner-ге дау / жаңа дәлел хабары (бір рет; толық тізім — «Тексеру күтетін матчтар») ----------
    async function deliverOwnerAlerts() {
        const owner = Number(ownerTelegramId());
        if (!owner) return 0;
        let batch = [];
        try { batch = (await rpc('a782_owner_alerts_claim', { p_limit: 10 })) || []; } catch (e) { log.error('Owner кезегі қатесі:', String(e.message).slice(0, 200)); return 0; }
        let sent = 0;
        for (const f of batch) {
            const head = f.review === 'disputed' ? '⚠️ ДАУЛЫ МАТЧ' : f.review === 'evidence_requested' ? '📎 Сұралған дәлел келді' : '📎 Жаңа дәлел';
            const text = `${head}\n${f.tournament}${f.round ? ' · ' + f.round : ''}\n${f.a} — ${f.b}\nДәлелдер: ${Number(f.evidence) || 0}. Шешім қабылданбайынша рейтинг пен тор тоқтатулы.`;
            try { await bot.telegram.sendMessage(owner, text, Markup.inlineKeyboard([[btn('⚖️ Қарау', `ga:rv:${f.id}`)]])); sent++; }
            catch (e) { log.error('Owner хабары жіберілмеді:', String(e.message || e).slice(0, 200)); }
        }
        return sent;
    }

    // ---------- Хабарландыру жұмысшысы (тек жүктелген ботта қосылады) ----------
    async function deliverNotifications() {
        await deliverOwnerAlerts();
        try { await rpc('a782_enqueue_fixture_reminders', { p_minutes: 60 }); } catch (e) { log.error('Ескерту қатесі:', String(e.message).slice(0, 200)); }
        let batch = [];
        try { batch = (await rpc('a782_notifications_claim', { p_limit: 20 })) || []; } catch (e) { log.error('Хабар кезегі қатесі:', String(e.message).slice(0, 200)); return 0; }
        let sent = 0;
        for (const n of batch) {
            const make = NOTIFY_TEXT[n.kind];
            let ok = false, err = null;
            try {
                if (!make) throw new Error('unknown kind');
                await bot.telegram.sendMessage(n.telegram_id, make(n.payload || {}));
                ok = true; sent++;
            } catch (e) { err = String(e.message || e).slice(0, 200); }
            try { await rpc('a782_notifications_result', { p_id: n.id, p_attempt: n.attempt, p_ok: ok, p_error: err }); } catch (e) { log.error('Хабар нәтижесі қатесі:', String(e.message).slice(0, 200)); }
        }
        return sent;
    }

    return { home, deliverNotifications, deliverOwnerAlerts, parseDateTime, fmtDate, states };
};
