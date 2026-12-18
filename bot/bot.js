require('dotenv').config();

const { createClient } = require('@supabase/supabase-js');

// Бот A782 сайтымен бір процесте жүреді (server.js оны осы файлдан қосады).
// Сайттағы ADMIN_TELEGRAM_ID — боттағы ADMIN_ID-мен бірдей мән, сондықтан
// ADMIN_ID бөлек қойылмаса, сол алынады.
if (!process.env.ADMIN_ID && process.env.ADMIN_TELEGRAM_ID) {
    process.env.ADMIN_ID = String(process.env.ADMIN_TELEGRAM_ID).trim();
}

// Айнымалы жетпесе, процесті өшірмейміз: қате лақтырамыз. Сайт оны ұстап,
// ботсыз жұмысын жалғастырады; `node bot/bot.js` болса, бұрынғыдай тоқтайды.
for (const name of ['BOT_TOKEN', 'ADMIN_ID', 'SUPABASE_URL', 'SUPABASE_SECRET_KEY']) {
    if (!process.env[name]) {
        throw new Error('Environment Variable орнатылмаған: ' + name);
    }
}

const supabase = createClient(
    process.env.SUPABASE_URL,
    process.env.SUPABASE_SECRET_KEY,
    {
        auth: { persistSession: false, autoRefreshToken: false },
        global: {
            // Желі тұрып қалса, сұраныс шексіз күтпейді
            fetch: (url, options = {}) => fetch(url, {
                ...options,
                signal: options.signal || AbortSignal.timeout(10000)
            })
        }
    }
);

const { Telegraf, Markup } = require('telegraf');
const { fmt, bold, italic, code, quote, join, FmtString } = require('telegraf/format');

const bot = new Telegraf(process.env.BOT_TOKEN);

// Премиум эмодзидің ID-ін алу (тек админ). Ең бірінші тұр, сондықтан
// конкурс не гильдия қадамы жүріп жатса да жұмыс істейді. Төмендегі replyPremiumEmoji.
bot.on('message', (ctx, next) => replyPremiumEmoji(ctx, next));

// Гильдияларды басқару (тек Owner, сайтпен бір Supabase дерекқоры). Username тек іздеу үшін:
// нақты құқық тұрақты Telegram ID мен сайттың account_id арқылы беріледі.
const guildAdmin = require('./guild-admin')({
    bot,
    supabase,
    Markup,
    isAdmin,
    ownerTelegramId: () => process.env.ADMIN_ID,
    findTelegramIdByUsername: async (username) => {
        const pattern = '@' + username.replace(/[\\%_]/g, '\\$&');
        const { data, error } = await supabase
            .from('users')
            .select('telegram_id')
            .ilike('username', pattern)
            .limit(2);
        if (error) throw new Error('Пайдаланушыны іздеу қатесі');
        return data && data.length === 1 ? String(data[0].telegram_id) : null; // бір мәнді болмаса — табылмады
    }
});

// Кез келген пайдаланушы гильдия аша алады (сайттағы гильдиялармен бір дерекқор).
// Мәзір батырмасы мен /guild командасы төменде, MENU анықталғаннан кейін тіркеледі.
const guildCreate = require('./guild-create')({
    bot,
    supabase,
    Markup,
    ownerTelegramId: () => process.env.ADMIN_ID,
    isMenuText: text => MENU_LABELS.has(text)
});

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

// Қатені логқа жазу (токен мен кілт ешқашан шықпайды)
function logError(label, error) {
    let text = String(error?.stack || error?.message || error);

    for (const name of ['BOT_TOKEN', 'SUPABASE_SECRET_KEY']) {
        text = text.split(process.env[name]).join('[жасырын]');
    }

    console.error(label + ':', text);
}

// ХАБАРЛАМАЛАРДЫҢ СТИЛІ
//
// card('Тақырып', [row('Атауы', мән)], note('кеңес')) — барлық хабарлама осылай
// құралады. Тақырып пен мәндер қалың, кеңес дәйексөз болып шығады.
// HTML/Markdown қолданылмайды: есімдегі <, _, * белгілері ештеңені бұзбайды.

const rows = new WeakSet();

const row = (label, value) => {
    const line = fmt`${label}: ${bold(String(value))}`;

    rows.add(line);
    return line;
};

const note = text => quote(text);

// Қатар тұрған бірнеше мән ├ └ белгілерімен бір топқа жиналады
function drawSection(section) {
    if (!Array.isArray(section)) return section;

    return join(section.map((line, i) => {
        if (!rows.has(line) || section.filter(x => rows.has(x)).length < 2) {
            return line;
        }

        return fmt`${rows.has(section[i + 1]) ? '├' : '└'} ${line}`;
    }), '\n');
}

const card = (title, ...sections) => join([
    bold(title),
    ...sections.filter(Boolean).map(drawSection)
], '\n\n');

// Нөмірленген қадамдар: steps('Қалай қатысамын?', 'бірінші', 'екінші')
const steps = (title, ...items) => [
    bold(title),
    ...items.map((item, i) => `${i + 1}. ${item}`)
];

// Түсті батырмалар. Ескі Telegram нұсқасында олар кәдімгі түсте көрінеді.
const colored = style => ({
    callback: (text, data) => ({ ...Markup.button.callback(text, data), style }),
    url: (text, url) => ({ ...Markup.button.url(text, url), style })
});

const green = colored('success');
const blue = colored('primary');
const red = colored('danger');

const CONTEST_STATUS = {
    scheduled: '🟡 Жақында ашылады',
    active: '🟢 Қатысу ашық',
    finished: '⚪ Аяқталды'
};

const seenUpdates = new Set();

bot.use(async (ctx, next) => {
    // Осы процесс өңдеген update қайта өңделмейді
    const updateId = ctx.update.update_id;

    if (seenUpdates.has(updateId)) return;

    seenUpdates.add(updateId);

    if (seenUpdates.size > 2000) {
        seenUpdates.delete(seenUpdates.values().next().value);
    }

    // Ескірген батырмаға жауап беру қатесі негізгі әрекетті тоқтатпайды
    if (ctx.callbackQuery) {
        const answer = ctx.answerCbQuery.bind(ctx);

        ctx.answerCbQuery = (...args) => answer(...args).catch(error => {
            console.error('Батырмаға жауап берілмеді:', error.message);
        });
    }

    return next();
});

// МӘЗІР ЖӘНЕ ПРЕМИУМ ЭМОДЗИЛЕР
//
// Әр бөлімнің: батырма мәтіні, кәдімгі эмодзиі, премиум эмодзи ID-і.
// Батырмада премиум эмодзи сурет (icon) болып шығады, сондықтан мәтінде эмодзи жоқ.
// Хабарламаларда premium() кәдімгі эмодзиді премиум эмодзиге айналдырады.
// old — телефонда ескі мәзірі ашық тұрғандардың батырмасы да істейді.

const MENU = {
    login: { text: 'Сайтқа кіру', emoji: '🔑', id: '5307843983102204243', style: 'primary' },
    daily: { text: 'Күнделікті сыйлық', emoji: '🎁', id: '5449800250032143374', style: 'success' },
    contests: { text: 'Тегін конкурстар', emoji: '🎉', id: '5208541126583136130' },
    guild: { text: 'Гильдия ашу', emoji: '🛡' }, // премиум эмодзи ID-і әзірге жоқ: кәдімгі батырма
    games: { text: 'Ойын чаттары', emoji: '🎮', id: '5258508428212445001' },
    activity: { text: 'Белсенділігім', emoji: '📊', id: '5231200819986047254' },
    invite: { text: 'Достарды шақыру', emoji: '👥', id: '5258513401784573443' },
    tokens: { text: 'Токендерім', emoji: '🪙', id: '5264713049637409446' },
    profile: { text: 'Профилім', emoji: '👤', id: '5316992572680320646' },
    winners: { text: 'Жеңімпаздар', emoji: '🏆', id: '5413566144986503832' },
    site: { text: 'Ресми сайт', emoji: '🌐', id: '5282843764451195532' },
    admin: { text: 'Админмен байланысу', emoji: '💬', id: '5443038326535759644' }
};

const MAIN_MENU = [
    ['login'],
    ['daily'],
    ['contests'],
    ['guild'],
    ['games', 'activity'],
    ['invite', 'tokens'],
    ['profile', 'winners'],
    ['site'],
    ['admin']
];

const menuKeyboard = () => Markup.keyboard(MAIN_MENU.map(
    line => line.map(key => {
        const { text, id, style } = MENU[key];
        const button = id ? { text, icon_custom_emoji_id: id } : { text };

        return style ? { ...button, style } : button;
    })
)).resize();

// Бөлімнің премиум эмодзиі: хабарламада pe('login') → 🔑 (премиум)
const pe = key => premium(MENU[key].emoji, MENU[key].id);

// Inline батырмаға премиум эмодзи қосу
const withIcon = (button, key) => ({ ...button, icon_custom_emoji_id: MENU[key].id });

// Батырманың жаңа мәтіні де, ескі мәтіні де (эмодзимен) қабылданады
const labels = key => [MENU[key].text, `${MENU[key].emoji} ${MENU[key].text}`];

// Телефонда ескі мәзірі ашық тұрған адамдардың батырмасы да істейді
const OLD_CONTESTS_LABEL = '🎁 Тегін конкурстар';

const MENU_LABELS = new Set([
    ...Object.keys(MENU).flatMap(labels),
    OLD_CONTESTS_LABEL
]);

// Сайтқа бұрын кірген аккаунттар (Supabase users кестесі)
async function findKnownAccounts(ids) {
    const { data, error } = await supabase
        .from('users')
        .select('telegram_id')
        .in('telegram_id', ids);

    if (error) {
        console.error('Аккаунттарды тексеру қатесі:', error.message);
        return new Set();
    }

    return new Set(data.map(row => String(row.telegram_id)));
}

// Пайдаланушыны тіркеу. Жаңа тіркелсе, true қайтарады.
function ensureUser(db, userId) {
    if (db.users.some(u => String(u.id) === userId)) return false;

    db.users.push({
        id: userId,
        joinedAt: new Date().toISOString()
    });

    return true;
}

function registerStart(db, userId, inviterId, known) {
    const isNew = ensureUser(db, userId);

    if (!isNew || !inviterId || inviterId === userId) return;

    // Бұрыннан бар пайдаланушы реферал болып есептелмейді
    if (
        known.has(userId) ||
        db.participants.some(p => String(p.userId) === userId) ||
        db.referrals.some(r => String(r.invitedId) === userId)
    ) {
        return;
    }

    const inviterExists = known.has(inviterId) ||
        db.users.some(u => String(u.id) === inviterId);

    if (!inviterExists) return;

    db.referrals.push({
        inviterId,
        invitedId: userId,
        status: 'pending',
        joinedAt: new Date().toISOString()
    });
}

bot.start(async (ctx) => {
    if (ctx.chat.type !== 'private') return;

    const userId = String(ctx.from.id);
    const match = (ctx.startPayload || '').match(/^ref_(\d{1,20})$/);
    const inviterId = match ? match[1] : null;

    try {
        const known = inviterId
            ? await findKnownAccounts([userId, inviterId])
            : new Set();

        const result = await updateDB(
            db => registerStart(db, userId, inviterId, known),
            ctx.update.update_id
        );

        // Бұл /start сервер қайта қосылғанға дейін өңделген
        if (result === DUPLICATE) return;
    } catch (error) {
        // База уақытша істемесе де, мәзір ашылады
        logError('START SAVE ERROR', error);
    }

    return ctx.reply(
        card(
            `Ассалаумағалейкум, ${ctx.from.first_name}! 👋`,
            fmt`${bold('ibutux')} — геймерлер қауымдастығына қош келдің!`,
            [
                bold('Мұнда не істей аласың?'),
                fmt`${pe('games')} Ойындастар тауып, чатта сөйлес`,
                fmt`${pe('contests')} Тегін конкурстарға қатыс`,
                fmt`${pe('daily')} Күн сайын сыйлық ал`,
                fmt`${pe('invite')} Достарыңды шақыр`
            ],
            italic('Төмендегі мәзірден бөлім таңда 👇')
        ),
        menuKeyboard()
    );
});

bot.hears(labels('site'), (ctx) => {
    return ctx.reply(
        card(fmt`${pe('site')} Ресми сайт`, 'Профилің мен жаңалықтар бір жерде.'),
        Markup.inlineKeyboard([
            [withIcon(blue.url('Сайтты ашу', 'https://a782.onrender.com'), 'site')]
        ])
    );
});

bot.hears(labels('admin'), (ctx) => {
    return ctx.reply(
        card(
            fmt`${pe('admin')} Көмек керек пе?`,
            'Админге жаз: @ibutux',
            note('Не болғанын қысқаша түсіндіріп, скриншотын жібер. ' +
                'Бірақ IBX- кілтің көрінбесін.')
        ),
        Markup.inlineKeyboard([
            [withIcon(blue.url('Админге жазу', 'https://t.me/ibutux'), 'admin')]
        ])
    );
});

function getContestStatus(contest) {
    const now = Date.now();

    // Қазақстан уақыты (UTC+5)
    const start = parseDate(contest.start) - 5 * 3600000;
    const end = parseDate(contest.end) + 19 * 3600000;

    if (contest.status === 'closed') return 'finished';
    if (now < start) return 'scheduled';
    if (now >= end) return 'finished';

    return 'active';
}

async function showContests(ctx) {
    if (ctx.chat.type !== 'private') return;

    const db = await readDB();

    if (db.contests.length === 0) {
        return ctx.reply(
            card(
                fmt`${pe('contests')} Тегін конкурстар`,
                'Қазір ашық конкурс жоқ.',
                note('Жаңа конкурс осы бөлімде шығады.')
            )
        );
    }

    for (const contest of db.contests) {
        const status = getContestStatus(contest);

        const count = db.participants.filter(
            p => p.contestId === contest.id
        ).length;

        const message = card(
            fmt`${pe('contests')} ${contest.name}`,
            CONTEST_STATUS[status],
            [
                row('Басталуы', contest.start),
                row('Аяқталуы', contest.end),
                row('Қатысушылар', count)
            ],
            contest.autoCheck && steps(
                'Қалай қатысамын?',
                'Ресми арнамызға жазыл',
                `Кемінде ${REQUIRED_GROUPS} ойын чатымызға қосыл`,
                '«Қатысу» батырмасын бас'
            ),
            note('Қатысу тегін.')
        );

        if (status === 'active') {
            await ctx.reply(
                message,
                Markup.inlineKeyboard([
                    [
                        green.callback(
                            'Қатысу',
                            `join_${contest.id}`
                        )
                    ]
                ])
            );
        } else {
            await ctx.reply(message);
        }
    }
}

bot.hears([...labels('contests'), OLD_CONTESTS_LABEL], showContests);
bot.command('contests', showContests);

// Гильдия ашу (кез келген адам, тек жеке чатта) — bot/guild-create.js
bot.hears(labels('guild'), guildCreate.start);
bot.command('guild', guildCreate.start);

// ҚАТЫСУ ШАРТЫН АВТОМАТТЫ ТЕКСЕРУ
//
// Тек autoCheck белгісі бар (жаңа) конкурстарға қолданылады.
// Ескі конкурстардың өтінімдерін админ өзі растайды.

const REQUIRED_GROUPS = 3;

const REQUIREMENT_TEXT =
    `Шарты: ресми арнаға жазылу және кемінде ${REQUIRED_GROUPS} ` +
    'ойын чатымызға қосылу.';

// Есептелетін топтардың ашық сілтемелері (Roblox — топ емес, арна)
const GROUP_LINK_KEYS = [
    'FREE_FIRE_LINK',
    'COC_LINK',
    'MINECRAFT_LINK',
    'STANDOFF_LINK',
    'BRAWL_STARS_LINK',
    'BLACK_RUSSIA_LINK'
];

function getChannelId() {
    const match = (process.env.CHANNEL_LINK || '')
        .match(/^https:\/\/t\.me\/([A-Za-z]\w{3,31})\/?$/);

    return match ? '@' + match[1] : null;
}

// true — мүше, false — мүше емес, null — Telegram нақты жауап бермеді
async function isMember(chatId, userId) {
    try {
        const member = await bot.telegram.getChatMember(chatId, userId);

        if (['creator', 'administrator', 'member'].includes(member.status)) {
            return true;
        }

        if (member.status === 'restricted') return Boolean(member.is_member);

        return ['left', 'kicked'].includes(member.status) ? false : null;
    } catch (error) {
        const reason = error?.response?.description || '';

        if (/user not found|member not found|participant_id_invalid/i
            .test(reason)) {
            return false;
        }

        console.error('Мүшелікті тексеру қатесі:', reason || error?.message);
        return null;
    }
}

async function checkRequirements(userId) {
    const groupIds = (process.env.ACTIVITY_GROUPS || '')
        .split(',')
        .map(id => id.trim())
        .filter(Boolean);

    const channelId = getChannelId();

    const [channel, ...groups] = await Promise.all([
        channelId ? isMember(channelId, userId) : null,
        ...groupIds.map(id => isMember(id, userId))
    ]);

    const joined = groups.filter(value => value === true).length;
    const unknown = groups.filter(value => value === null).length;

    let group = null;

    if (joined >= REQUIRED_GROUPS) {
        group = true;
    } else if (groupIds.length < REQUIRED_GROUPS) {
        // Баптау қатесі үшін қатысушы кінәлі емес
        console.error('ACTIVITY_GROUPS ішінде топ жеткіліксіз');
    } else if (joined + unknown < REQUIRED_GROUPS) {
        // Белгісіз топтар мүше болып шықса да, шарт орындалмайды
        group = false;
    }

    return { group, channel, joined };
}

function getJoinProblem(db, contestId, userId) {
    const contest = db.contests.find(c => c.id === contestId);

    if (!contest || getContestStatus(contest) !== 'active') {
        return 'Қазір қатысу мүмкін емес.';
    }

    if (db.participants.some(
        p => p.contestId === contestId && String(p.userId) === String(userId)
    )) {
        return 'Сен бұл конкурсқа өтінім бергенсің!';
    }

    return null;
}

function replyRequirements(ctx, contestId, { group, channel, joined }) {
    const buttons = [];

    if (group === false) {
        buttons.push(...gameChats
            .filter(([, key]) =>
                GROUP_LINK_KEYS.includes(key) && process.env[key])
            .map(([name, key]) => [
                Markup.button.url(name, process.env[key])
            ]));
    }

    if (channel === false) {
        buttons.push([
            blue.url('📢 Ресми арна', process.env.CHANNEL_LINK)
        ]);
    }

    buttons.push([
        blue.callback('Қайта тексеру', `join_${contestId}`)
    ]);

    const keyboard = Markup.inlineKeyboard(buttons);

    // Нақты орындалмаған шарт болмаса, адамды кінәламаймыз
    if (group !== false && channel !== false) {
        return ctx.reply(
            card(
                '⏳ Қазір тексеру мүмкін болмады',
                'Telegram жауап бермей жатыр, бұл сенің қатең емес.',
                note('Өтінімің әлі сақталған жоқ. Біраздан кейін ' +
                    '«Қайта тексеру» батырмасын бас.')
            ),
            keyboard
        );
    }

    return ctx.reply(
        card(
            'Қатысуға сәл қалды!',
            [
                group === false &&
                    `• Кемінде ${REQUIRED_GROUPS} ойын чатымызға қосыл. ` +
                    `Қазір: ${joined}/${REQUIRED_GROUPS}`,
                channel === false && '• Ресми арнамызға жазыл.'
            ].filter(Boolean),
            note('Дайын болсаң, «Қайта тексеру» батырмасын бас.')
        ),
        keyboard
    );
}

// Тексеру біткенше қайта басылған батырма екінші тексеруді бастамайды
const activeJoinChecks = new Set();

bot.action(/^join_(.+)$/, async (ctx) => {
    if (ctx.chat?.type !== 'private') {
        return ctx.answerCbQuery(
            'Боттың жеке чатына кіріңіз.'
        );
    }

    const contestId = ctx.match[1];
    const userId = ctx.from.id;
    const checkKey = `${contestId}:${userId}`;

    if (activeJoinChecks.has(checkKey)) {
        return ctx.answerCbQuery('Тексеріп жатырмын, күте тұр.');
    }

    activeJoinChecks.add(checkKey);

    try {
        const current = await readDB();
        const early = getJoinProblem(current, contestId, userId);

        if (early) return await ctx.answerCbQuery(early);

        const { autoCheck } = current.contests.find(c => c.id === contestId);

        if (autoCheck) {
            await ctx.answerCbQuery('Шарттарды тексеріп жатырмын…');

            const result = await checkRequirements(userId);

            if (!result.group || !result.channel) {
                return await replyRequirements(ctx, contestId, result);
            }
        }

        // Тексеру кезінде конкурс жабылып қалуы мүмкін, сондықтан қайта қараймыз
        const { contest, problem } = await updateDB(db => {
            const problem = getJoinProblem(db, contestId, userId);

            if (problem) return { problem };

            db.participants.push({
                contestId,
                userId,
                joinedAt: new Date().toISOString(),
                status: autoCheck ? 'approved' : 'pending',
                ...(autoCheck && { autoApproved: true })
            });

            return { contest: db.contests.find(c => c.id === contestId) };
        });

        if (problem) {
            return autoCheck
                ? await ctx.reply(problem)
                : await ctx.answerCbQuery(problem);
        }

        if (!autoCheck) await ctx.answerCbQuery('Өтінім қабылданды!');

        return await ctx.reply(autoCheck
            ? card(
                '✅ Сен конкурсқа қатысасың',
                [row('Сыйлық', contest.name)],
                note('Барлық шарт орындалды, өтінімің расталды. Сәттілік!')
            )
            : card(
                '✅ Өтінімің қабылданды',
                [row('Сыйлық', contest.name)],
                note('Енді админ тексереді. Нәтижесін бот саған жазады.')
            ));
    } finally {
        activeJoinChecks.delete(checkKey);
    }
});

bot.command('myid', (ctx) => {
    return ctx.reply(fmt`Сенің Telegram ID: ${code(String(ctx.from.id))}`);
});

function showAdminPanel(ctx) {
    return ctx.reply(
        card('🔐 Админ-панель', italic('Қажетті бөлімді таңда.')),
        Markup.inlineKeyboard([
            [green.callback('➕ Конкурс қосу', 'admin_create')],
            [Markup.button.callback('📋 Конкурстарды басқару', 'admin_contests')],
            [Markup.button.callback('👥 Қатысушылар', 'admin_users')],
            [Markup.button.callback('📊 Статистика', 'admin_stats')],
            [Markup.button.callback('🛡 Антиспам', 'admin_spam')],
            [Markup.button.callback('🏆 Нәтижелер', 'admin_results')],
            [Markup.button.callback('🛡 Гильдияларды басқару', 'ga_home')],
            [Markup.button.callback('⚙️ Баптаулар', 'admin_settings')]
        ])
    );
}

bot.command('admin', (ctx) => {
    if (!isAdmin(ctx)) return ctx.reply('⛔ Рұқсат жоқ!');

    return showAdminPanel(ctx);
});

bot.action('admin_home', async (ctx) => {
    if (!isAdmin(ctx)) return ctx.answerCbQuery('Рұқсат жоқ!');

    await ctx.answerCbQuery();
    return showAdminPanel(ctx);
});

// ДЕРЕКТЕР БАЗАСЫ
//
// Оқу:    const db = await readDB();
// Өзгерту: await updateDB(db => { ... });  — басқа жолмен сақтауға болмайды.
//
// updateDB өзгерістерді кезекпен жазады. Басқа сервер деректі осы арада
// өзгертіп қойса (_rev сәйкес келмесе), ештеңе өшірмей, жаңа деректі
// қайта оқып, өзгерісті соның үстіне енгізеді.

const CORE_ARRAYS = ['users', 'contests', 'participants', 'winners'];
const DB_ARRAYS = [...CORE_ARRAYS, 'referrals', 'processedUpdates'];
const DB_OBJECTS = ['activity', 'adminSteps'];

const DUPLICATE = Symbol('өңделген update');

function isPlainObject(value) {
    return value !== null &&
        typeof value === 'object' &&
        !Array.isArray(value) &&
        typeof value.then !== 'function';
}

function validateDB(db) {
    if (!isPlainObject(db)) {
        throw new Error('Деректер құрылымы дұрыс емес');
    }

    for (const key of DB_ARRAYS) {
        if (!Array.isArray(db[key])) {
            throw new Error('Базадағы массив бүлінген: ' + key);
        }
    }

    for (const key of DB_OBJECTS) {
        if (!isPlainObject(db[key])) {
            throw new Error('Базадағы бөлім бүлінген: ' + key);
        }
    }
}

async function readDB() {
    let lastError;

    for (let attempt = 1; attempt <= 3; attempt++) {
        const { data, error } = await supabase
            .from('bot_data')
            .select('data')
            .eq('id', 1)
            .single();

        if (!error) {
            const db = data.data;

            if (!isPlainObject(db)) {
                throw new Error('Деректер құрылымы дұрыс емес');
            }

            // Жоқ бөлім ғана қосылады. Бар дерекке тиіспейміз, ал түрі
            // бүлінген бөлім табылса, validateDB жазуды тоқтатады.
            for (const key of DB_ARRAYS) {
                if (db[key] == null) {
                    if (CORE_ARRAYS.includes(key)) {
                        console.error(
                            'НАЗАР АУДАРЫҢЫЗ: базада бөлім жоқ, ' +
                            'сақтық көшірмені тексеріңіз: ' + key
                        );
                    }

                    db[key] = [];
                }
            }

            for (const key of DB_OBJECTS) {
                db[key] ??= {};
            }

            validateDB(db);
            return db;
        }

        lastError = error;
        await sleep(300 * attempt);
    }

    throw new Error('Базаны оқу қатесі: ' + lastError.message);
}

let writeQueue = Promise.resolve();

// updateId берілсе, сол update базаға тек бір рет жазылады
function updateDB(mutate, updateId) {
    const run = writeQueue.then(() => commitUpdate(mutate, updateId));

    writeQueue = run.catch(() => {});

    return run;
}

async function commitUpdate(mutate, updateId) {
    // Жауабы жоғалып, бірақ шын мәнінде сақталған жазбаны тануға керек
    const attempts = new Map();

    for (let attempt = 1; attempt <= 8; attempt++) {
        const db = await readDB();
        const previousRev = db._rev ?? null;

        if (attempts.has(previousRev)) return attempts.get(previousRev);

        if (
            updateId !== undefined &&
            db.processedUpdates.includes(updateId)
        ) {
            return DUPLICATE;
        }

        const before = JSON.stringify(db);
        const result = mutate(db);

        if (typeof result?.then === 'function') {
            throw new Error('updateDB ішіндегі функция async болмауы керек');
        }

        if (updateId !== undefined) {
            db.processedUpdates =
                [...db.processedUpdates, updateId].slice(-300);
        }

        validateDB(db);

        if (JSON.stringify(db) === before) return result;

        const nextRev = crypto.randomUUID();

        db._rev = nextRev;
        attempts.set(nextRev, result);

        const query = supabase
            .from('bot_data')
            .update({
                data: db,
                updated_at: new Date().toISOString()
            })
            .eq('id', 1);

        const { data: saved, error } = await (
            previousRev === null
                ? query.is('data->>_rev', null)
                : query.eq('data->>_rev', previousRev)
        ).select('id');

        if (!error && saved?.length === 1) return result;

        if (error) {
            console.error('Базаға жазу қатесі:', error.message);
        }

        await sleep(50 * attempt + Math.random() * 100);
    }

    throw new Error('Деректі сақтау мүмкін болмады');
}

function isAdmin(ctx) {
    return ctx.chat?.type === 'private' &&
        String(ctx.from?.id) === process.env.ADMIN_ID;
}

function parseDate(text) {
    if (!/^\d{2}\.\d{2}\.\d{4}$/.test(text)) {
        return null;
    }

    const [day, month, year] = text.split('.').map(Number);
    const date = new Date(Date.UTC(year, month - 1, day));

    if (
        date.getUTCDate() !== day ||
        date.getUTCMonth() !== month - 1 ||
        date.getUTCFullYear() !== year
    ) {
        return null;
    }

    return date.getTime();
}

bot.action('admin_create', async (ctx) => {
    if (!isAdmin(ctx)) {
        return ctx.answerCbQuery('Рұқсат жоқ!');
    }

    await ctx.answerCbQuery();

    await updateDB(db => {
        db.adminSteps[ctx.from.id] = { step: 'name' };
    });

    return ctx.reply(
        card(
            'Жаңа конкурс · 1/3',
            'Сыйлықтың атауын енгізіңіз.',
            note('Болдырмау: /cancel')
        )
    );
});

bot.command('cancel', async (ctx) => {
    if (!isAdmin(ctx)) return;

    await updateDB(db => {
        delete db.adminSteps[ctx.from.id];
    });

    return ctx.reply('Әрекет тоқтатылды.');
});

// Конкурс әлі басталмаған және қатысушысы жоқ болса ғана өзгертіледі
function canModifyContest(db, contest) {
    return Boolean(contest) &&
        getContestStatus(contest) === 'scheduled' &&
        !db.participants.some(p => p.contestId === contest.id) &&
        !db.winners.some(w => w.contestId === contest.id);
}

// Күндердің қатесін қайтарады, қате болмаса — null
function checkContestDates(start, end) {
    if (parseDate(start) === null || parseDate(end) === null) {
        return 'Күнді КК.АА.ЖЖЖЖ түрінде енгізіңіз. Мысалы: 31.12.2026';
    }

    if (parseDate(end) < parseDate(start)) {
        return 'Аяқталу күні басталу күнінен ерте болмауы керек.';
    }

    if (Date.now() >= parseDate(end) + 19 * 3600000) {
        return 'Аяқталу күні өтіп кеткен. Басқа күн енгізіңіз.';
    }

    return null;
}

// Админнің бір қадамын орындап, жауап мәтінін қайтарады.
// Қадам мен конкурс бірге сақталады, сондықтан сервер қайта
// қосылса да жоғалмайды.
function applyAdminStep(db, adminId, text) {
    const state = db.adminSteps[adminId];

    if (!state) return null;

    if (state.step === 'editContest') {
        const contest = db.contests.find(c => c.id === state.contestId);

        if (
            !canModifyContest(db, contest) ||
            !['name', 'start', 'end'].includes(state.field)
        ) {
            delete db.adminSteps[adminId];
            return 'Конкурсты өзгерту мүмкін емес.';
        }

        if (state.field === 'name') {
            if (!text || text.length > 100) {
                return 'Атауы 1–100 таңба болуы керек.';
            }
        } else {
            const problem = checkContestDates(
                state.field === 'start' ? text : contest.start,
                state.field === 'end' ? text : contest.end
            );

            if (problem) return problem;
        }

        contest[state.field] = text;
        delete db.adminSteps[adminId];

        return '✅ Өзгерістер сақталды!';
    }

    if (state.step === 'name') {
        if (!text || text.length > 100) {
            return 'Атауы 1–100 таңба болуы керек.';
        }

        state.name = text;
        state.step = 'start';

        return card(
            'Жаңа конкурс · 2/3',
            'Басталу күнін енгізіңіз.',
            fmt`Мысалы: ${code('01.12.2026')}`
        );
    }

    if (state.step === 'start') {
        if (parseDate(text) === null) {
            return 'Күнді КК.АА.ЖЖЖЖ түрінде енгізіңіз. Мысалы: 01.12.2026';
        }

        state.start = text;
        state.step = 'end';

        return card(
            'Жаңа конкурс · 3/3',
            'Аяқталу күнін енгізіңіз.',
            fmt`Мысалы: ${code('31.12.2026')}`
        );
    }

    if (state.step === 'end') {
        const problem = checkContestDates(state.start, text);

        if (problem) return problem;

        let id = Date.now();

        while (db.contests.some(c => c.id === String(id))) id++;

        db.contests.push({
            id: String(id),
            name: state.name,
            start: state.start,
            end: text,
            status: 'scheduled',
            autoCheck: true
        });

        delete db.adminSteps[adminId];

        return card('✅ Конкурс сәтті сақталды', [
            row('Сыйлық', state.name),
            row('Басталуы', state.start),
            row('Аяқталуы', text),
            row('Өтінімді тексеру', 'автоматты')
        ], note(REQUIREMENT_TEXT));
    }

    delete db.adminSteps[adminId];
    return 'Әрекет тоқтатылды. /admin арқылы қайта бастаңыз.';
}

bot.on('text', async (ctx, next) => {
    if (!isAdmin(ctx)) return next();

    const text = ctx.message.text.trim();

    // Командалар мен мәзір батырмалары конкурс атауы болып сақталмайды
    if (text.startsWith('/') || MENU_LABELS.has(text)) return next();

    const adminId = String(ctx.from.id);

    if (!(await readDB()).adminSteps[adminId]) return next();

    const answer = await updateDB(
        db => applyAdminStep(db, adminId, text),
        ctx.update.update_id
    );

    if (answer === DUPLICATE) return;

    return answer ? ctx.reply(answer) : next();
});

// КОНКУРСТАРДЫ БАСҚАРУ

bot.action('admin_contests', async (ctx) => {
    if (!isAdmin(ctx)) {
        return ctx.answerCbQuery('Рұқсат жоқ!');
    }

    await ctx.answerCbQuery();

    const db = await readDB();

    if (!db.contests.length) {
        return ctx.reply('Әзірге конкурстар жоқ.');
    }

    // Соңғы 50 конкурс, жаңасы жоғарыда
    const buttons = db.contests.slice(-50).reverse().map(c => [
        Markup.button.callback(
            c.name,
            `manage_${c.id}`
        )
    ]);

    return ctx.reply(
        card('📋 Конкурстар', italic('Басқаратын конкурсты таңдаңыз.')),
        Markup.inlineKeyboard(buttons)
    );
});

bot.action(/^manage_(.+)$/, async (ctx) => {
    if (!isAdmin(ctx)) {
        return ctx.answerCbQuery('Рұқсат жоқ!');
    }

    await ctx.answerCbQuery();

    const db = await readDB();
    const contest = db.contests.find(
        c => c.id === ctx.match[1]
    );

    if (!contest) {
        return ctx.reply('Конкурс табылмады.');
    }

    const participants = db.participants.filter(
        p => p.contestId === contest.id
    );

    const approved = participants.filter(
        p => p.status === 'approved'
    ).length;

    const pending = participants.filter(
        p => p.status === 'pending'
    ).length;

    return ctx.reply(
        card(
            contest.name,
            CONTEST_STATUS[getContestStatus(contest)],
            [
                row('Басталуы', contest.start),
                row('Аяқталуы', contest.end)
            ],
            [
                row('Өтінімдер', participants.length),
                row('Расталған', approved),
                row('Тексерілмеген', pending)
            ],
            [row('Өтінімді тексеру', contest.autoCheck
                ? 'автоматты'
                : 'админ растайды')]
        ),
        Markup.inlineKeyboard([
            [Markup.button.callback(
    'Өзгерту',
    `editcontest_${contest.id}`
)],
[red.callback(
    'Өшіру',
    `deletecontest_${contest.id}`
)],
            [Markup.button.callback(
                'Өтінімдерді тексеру',
                `review_${contest.id}`
            )],
            [red.callback(
                'Конкурсты жабу',
                `close_${contest.id}`
            )],
            [Markup.button.callback(
                '‹ Артқа',
                'admin_contests'
            )]
        ])
    );
});

// КОНКУРСТЫ ЖАБУ

bot.action(/^close_(.+)$/, async (ctx) => {
    if (!isAdmin(ctx)) {
        return ctx.answerCbQuery('Рұқсат жоқ!');
    }

    await ctx.answerCbQuery();

    return ctx.reply(
        'Конкурсты жабуға сенімдісіз бе?',
        Markup.inlineKeyboard([
            [red.callback(
                'Иә, жабу',
                `confirmclose_${ctx.match[1]}`
            )],
            [Markup.button.callback(
                'Болдырмау',
                `manage_${ctx.match[1]}`
            )]
        ])
    );
});

bot.action(/^confirmclose_(.+)$/, async (ctx) => {
    if (!isAdmin(ctx)) {
        return ctx.answerCbQuery('Рұқсат жоқ!');
    }

    const contest = await updateDB(db => {
        const contest = db.contests.find(c => c.id === ctx.match[1]);

        if (contest) contest.status = 'closed';

        return contest;
    });

    if (!contest) {
        return ctx.answerCbQuery('Конкурс табылмады.');
    }

    await ctx.answerCbQuery('Конкурс жабылды!');

    return ctx.reply(
        card(`🔒 ${contest.name}`, 'Жаңа өтінімдер қабылданбайды.')
    );
});

// ӨТІНІМДЕРДІ ТЕКСЕРУ

bot.action(/^review_(.+)$/, async (ctx) => {
    if (!isAdmin(ctx)) {
        return ctx.answerCbQuery('Рұқсат жоқ!');
    }

    await ctx.answerCbQuery();

    const db = await readDB();
    const contestId = ctx.match[1];

    const pending = db.participants.filter(
        p => p.contestId === contestId &&
             p.status === 'pending'
    );

    if (!pending.length) {
        return ctx.reply(
            'Тексерілмеген өтінімдер жоқ.'
        );
    }

    const p = pending[0];

    return ctx.reply(
        card('Өтінімді тексеру', [
            fmt`Telegram ID: ${code(String(p.userId))}`,
            row('Жіберілген уақыты', formatTime(p.joinedAt)),
            row('Қалған өтінімдер', pending.length)
        ]),
        Markup.inlineKeyboard([
            [green.callback(
                '✅ Растау',
                `approve_${contestId}_${p.userId}`
            )],
            [red.callback(
                '❌ Қабылдамау',
                `reject_${contestId}_${p.userId}`
            )],
            [Markup.button.callback(
                '‹ Артқа',
                `manage_${contestId}`
            )]
        ])
    );
});

bot.action(
    /^(approve|reject)_(\d+)_(\d+)$/,
    async (ctx) => {
        if (!isAdmin(ctx)) {
            return ctx.answerCbQuery('Рұқсат жоқ!');
        }

        const [, action, contestId, userId] = ctx.match;

        const p = await updateDB(db => {
            const found = db.participants.find(
                p => p.contestId === contestId &&
                String(p.userId) === userId
            );

            if (!found || found.status !== 'pending') return null;

            found.status = action === 'approve'
                ? 'approved'
                : 'rejected';

            return found;
        });

        if (!p) {
            return ctx.answerCbQuery(
                'Өтінім бұрын тексерілген немесе табылмады.'
            );
        }

        await ctx.answerCbQuery('Сақталды!');

        const message = action === 'approve'
            ? card('✅ Өтінімің расталды', 'Конкурсқа қатысасың. Сәттілік!')
            : card('❌ Өтінімің расталмады', 'Сұрағың болса, жаз: @ibutux');

        try {
            await ctx.telegram.sendMessage(
                p.userId,
                message
            );
        } catch (error) {
            console.error(
                'Қатысушыға хабарлама жіберілмеді.'
            );
        }

        return ctx.editMessageText(
            action === 'approve'
                ? '✅ Қатысушы расталды!'
                : '❌ Өтінім қабылданбады.',
            Markup.inlineKeyboard([
                [blue.callback(
                    'Келесі өтінім ›',
                    `review_${contestId}`
                )]
            ])
        );
    }
);

// ЖАЛПЫ СТАТИСТИКА

bot.action('admin_stats', async (ctx) => {
    if (!isAdmin(ctx)) {
        return ctx.answerCbQuery('Рұқсат жоқ!');
    }

    await ctx.answerCbQuery();

    const db = await readDB();

    const active = db.contests.filter(
        c => getContestStatus(c) === 'active'
    ).length;

    return ctx.reply(
        card(
            '📊 Статистика',
            [
                row('Барлық конкурс', db.contests.length),
                row('Қазір ашық', active)
            ],
            [
                row('Барлық өтінім', db.participants.length),
                row('Расталған', db.participants.filter(
                    p => p.status === 'approved'
                ).length),
                row('Тексерілмеген', db.participants.filter(
                    p => p.status === 'pending'
                ).length)
            ],
            [row('Жеңімпаздар', db.winners.length)]
        )
    );
});


const gameChats = [
    ['🔥 Free Fire', 'FREE_FIRE_LINK'],
    ['⚔️ Clash of Clans', 'COC_LINK'],
    ['⛏️ Minecraft', 'MINECRAFT_LINK'],
    ['🧱 Roblox · арна', 'ROBLOX_LINK'],
    ['🎯 Standoff 2', 'STANDOFF_LINK'],
    ['⭐ Brawl Stars', 'BRAWL_STARS_LINK'],
    ['🚗 Black Russia', 'BLACK_RUSSIA_LINK'],
    ['📢 Ресми арна', 'CHANNEL_LINK']
];

async function showGameChats(ctx) {
    const buttons = gameChats
        .filter(([name, key]) => process.env[key])
        .map(([name, key]) => [
            Markup.button.url(name, process.env[key])
        ]);

    if (!buttons.length) {
        return ctx.reply('Чаттар әзірге қосылмаған.');
    }

    return ctx.reply(
        card(fmt`${pe('games')} Ойын чаттары`, 'Ойныңды таңда да, чатқа қосыл 👇'),
        Markup.inlineKeyboard(buttons)
    );
}

bot.hears(labels('games'), showGameChats);
bot.command('games', showGameChats);

// БЕЛСЕНДІЛІК ЖӘНЕ АНТИСПАМ

const crypto = require('crypto');

// Пайдаланушының соңғы хабарламалары (антиспам үшін)
const recentMessages = new Map();

// Хабарлама жарамды болса — true. Күндік шектеу жоқ.
function passesAntispam(userId, text, time) {
    const hash = crypto.createHash('sha256')
        .update(text.replace(/\s+/g, ' '))
        .digest('hex');

    const previous = recentMessages.get(userId) || { time: null, hashes: [] };

    const repeated = previous.hashes.includes(hash);
    const tooFast = previous.time !== null && time - previous.time < 3000;

    recentMessages.delete(userId);
    recentMessages.set(userId, {
        time,
        hashes: [...previous.hashes.filter(h => h !== hash), hash].slice(-10)
    });

    if (recentMessages.size > 5000) {
        recentMessages.delete(recentMessages.keys().next().value);
    }

    return !repeated && !tooFast;
}

function addActivityPoint(db, userId, date) {
    db.activity[userId] ??= { total: 0, today: 0, date };

    const activity = db.activity[userId];

    // Кешіккен ескі хабарлама бүгінгі санақты нөлдемейді
    if (date > activity.date) {
        activity.today = 0;
        activity.date = date;
    }

    if (date === activity.date) activity.today++;

    activity.total++;
}

function todayKey(time = Date.now()) {
    return new Date(time).toLocaleDateString('en-CA', {
        timeZone: 'Asia/Aqtau'
    });
}

// Топтың ID нөмірін анықтау
bot.command('chatid', (ctx) => {
    if (String(ctx.from.id) !== process.env.ADMIN_ID) {
        return;
    }

    if (!['group', 'supergroup'].includes(ctx.chat.type)) {
        return ctx.reply('Бұл команданы топта жіберіңіз.');
    }

    return ctx.reply(`Топтың ID: ${ctx.chat.id}`);
});

// Белсенділікті есептеу
bot.on('text', async (ctx, next) => {
    if (!['group', 'supergroup'].includes(ctx.chat.type)) {
        return next();
    }

    const allowedGroups = (process.env.ACTIVITY_GROUPS || '')
        .split(',')
        .map(id => id.trim());

    if (!allowedGroups.includes(String(ctx.chat.id))) {
        return next();
    }

    if (ctx.from.is_bot || ctx.message.sender_chat) {
        return next();
    }

    const text = ctx.message.text.trim().toLowerCase();

    if (
        text.startsWith('/') ||
        !/\p{L}/u.test(text) ||
        /https?:\/\/|t\.me\//i.test(text) ||
        ctx.message.entities?.some(
            e => ['url', 'text_link'].includes(e.type)
        )
    ) {
        return next();
    }

    const userId = String(ctx.from.id);

    // Сервер тоқтап тұрғанда келген хабарламалар да өз уақытымен есептеледі
    const sentAt = ctx.message.date * 1000;

    if (!passesAntispam(userId, text, sentAt)) return next();

    await updateDB(
        db => addActivityPoint(db, userId, todayKey(sentAt)),
        ctx.update.update_id
    );

    return next();
});

// Қатысушының жеке белсенділігі
async function showActivity(ctx) {
    if (ctx.chat.type !== 'private') return;

    const db = await readDB();

    const activity = db.activity?.[ctx.from.id];

    const total = activity?.total || 0;

    const today = activity?.date === todayKey()
        ? activity.today
        : 0;

    return ctx.reply(
        card(
            fmt`${pe('activity')} Менің белсенділігім`,
            [
                row('Бүгінгі ұпай', today),
                row('Жалпы ұпай', total)
            ],
            [
                bold('Ұпай қалай жиналады?'),
                fmt`${pe('games')} Ойын чаттарымызда жаз`,
                '• Бір жарамды хабарлама — 1 ұпай',
                '• Күндік шек жоқ'
            ],
            note('Қайталанған, тым жиі жазылған және сілтемесі бар ' +
                'хабарламалар есептелмейді. Ұпай токенге айналмайды.')
        )
    );
}

bot.hears(labels('activity'), showActivity);
bot.command('activity', showActivity);

// Админнің белсенділік статистикасы
bot.action('admin_spam', async (ctx) => {
    if (!isAdmin(ctx)) {
        return ctx.answerCbQuery('Рұқсат жоқ!');
    }

    await ctx.answerCbQuery();

    const db = await readDB();

    const count = Object.keys(db.activity || {}).length;

    return ctx.reply(
        card(
            '🛡 Антиспам',
            [row('Есепке алынған қатысушылар', count)],
            [
                row('Қайталанатын хабарлама', 'есептелмейді'),
                row('Жылдам спам', 'есептелмейді'),
                row('Күндік шектеу', 'жоқ')
            ]
        )
    );
});

// ДОСТАРДЫ ШАҚЫРУ ЖҮЙЕСІ

async function showInvite(ctx) {
    if (ctx.chat.type !== 'private') return;

    const userId = String(ctx.from.id);

    // Сілтемесін таратқан адам базада міндетті түрде болуы керек
    const referrals = await updateDB(db => {
        ensureUser(db, userId);
        return db.referrals.filter(r => String(r.inviterId) === userId);
    });

    const approved = referrals.filter(
        r => r.status === 'approved'
    ).length;

    const pending = referrals.filter(
        r => r.status === 'pending'
    ).length;

    const link =
        `https://t.me/ibutux_bot?start=ref_${userId}`;

    const shareUrl =
        'https://t.me/share/url?url=' +
        encodeURIComponent(link);

    return ctx.reply(
        card(
            fmt`${pe('invite')} Достарды шақыру`,
            [
                row('Шақырылғандар', referrals.length),
                row('Расталған', approved),
                row('Күтіп тұр', pending)
            ],
            fmt`${bold('Сенің сілтемең')}\n${link}`,
            steps(
                'Шақыру қалай расталады?',
                'Сілтемеңді ботқа кірмеген досыңа жібер',
                'Досың сілтемені ашып, Start басады',
                'Кемінде бір ойын чатымызға қосылып, 24 сағат сонда болады'
            ),
            note('Бот өзі тексереді, ештеңе басудың қажеті жоқ. ' +
                'Ресми арна мен Roblox арнасы чат болып есептелмейді.')
        ),
        Markup.inlineKeyboard([
            [
                withIcon(blue.url(
                    'Сілтемемен бөлісу',
                    shareUrl
                ), 'invite')
            ]
        ])
    );
}

bot.hears(labels('invite'), showInvite);
bot.command('invite', showInvite);

// АВТОМАТТЫ ШАҚЫРУ ТЕКСЕРУ

let referralCheckRunning = false;

async function checkReferrals() {
    if (referralCheckRunning) return;
    referralCheckRunning = true;

    try {
        const groups = (process.env.ACTIVITY_GROUPS || '')
            .split(',')
            .map(id => id.trim())
            .filter(Boolean);

        if (!groups.length) return;

        const pending = ((await readDB()).referrals || [])
            .filter(r => r.status === 'pending');

        for (const referral of pending) {
            if (referral.inviterId === referral.invitedId) {
                continue;
            }

            let joined = false;
            let checkError = false;

            for (const groupId of groups) {
                try {
                    const member = await bot.telegram.getChatMember(
                        groupId,
                        Number(referral.invitedId)
                    );

                    if (
                        ['creator', 'administrator', 'member']
                            .includes(member.status) ||
                        (member.status === 'restricted' &&
                         member.is_member)
                    ) {
                        joined = true;
                        break;
                    }
                } catch {
                    checkError = true;
                }
            }

            // Топтан шықпағаны анық болмаса, дерекке тиіспейміз
            if (!joined && checkError) continue;

            await updateDB(db => {
                const current = db.referrals.find(
                    r => r.invitedId === referral.invitedId &&
                         r.status === 'pending'
                );

                if (!current) return;

                if (!joined) {
                    delete current.firstSeenInGroup;
                    return;
                }

                if (!current.firstSeenInGroup) {
                    current.firstSeenInGroup = Date.now();
                    return;
                }

                const passed = Date.now() - current.firstSeenInGroup;

                if (passed < 24 * 60 * 60 * 1000) return;

                current.status = 'approved';
                current.approvedAt = new Date().toISOString();
            });
        }
    } catch (error) {
        logError('Шақыруларды тексеру қатесі', error);
    } finally {
        referralCheckRunning = false;
    }
}

// ЖЕКЕ ПРОФИЛЬ

// Косметикалық баланс. Оқу мүмкін болмаса — null.
async function getCosmeticBalance(telegramId) {
    const { data, error } = await supabase
        .from('cosmetic_tokens')
        .select('balance')
        .eq('telegram_id', String(telegramId))
        .maybeSingle();

    if (error) {
        console.error('Косметикалық баланс қатесі:', error.message);
        return null;
    }

    return data?.balance ?? 0;
}

async function showProfile(ctx) {
    if (ctx.chat.type !== 'private') return;

    const [db, cosmetic] = await Promise.all([
        readDB(),
        getCosmeticBalance(ctx.from.id)
    ]);

    const id = String(ctx.from.id);

    const participation = (db.participants || []).filter(
        p => String(p.userId) === id
    );

    const approved = participation.filter(
        p => p.status === 'approved'
    ).length;

    const activity = db.activity?.[id]?.total || 0;

    const referrals = (db.referrals || []).filter(
        r => r.inviterId === id &&
             r.status === 'approved'
    ).length;

    const wins = (db.winners || []).filter(
        w => String(w.userId) === id
    ).length;

    return ctx.reply(
        card(
            fmt`${pe('profile')} ${ctx.from.first_name}`,
            [
                bold('Жетістіктерім'),
                row('Белсенділік ұпайы', activity),
                row('Расталған достар', referrals),
                row('Косметикалық токен', cosmetic ?? 'уақытша белгісіз')
            ],
            [
                bold('Конкурстарым'),
                row('Берген өтінімім', participation.length),
                row('Расталғаны', approved),
                row('Жеңістерім', wins)
            ]
        )
    );
}

bot.hears(labels('profile'), showProfile);
bot.command('profile', showProfile);

// ЖЕҢІМПАЗДАР ТАРИХЫ

async function showWinners(ctx) {
    if (ctx.chat.type !== 'private') return;

    const db = await readDB();

    const winners = (db.winners || []).slice(-10).reverse();

    if (!winners.length) {
        return ctx.reply(
            card(
                fmt`${pe('winners')} Жеңімпаздар`,
                'Әзірге жеңімпаз жарияланған жоқ.',
                note('Конкурсқа қатыс, алғашқы жеңімпаз сен болуың мүмкін!')
            )
        );
    }

    const list = winners.map((w, i) => [
        fmt`${i + 1}. ${bold(w.prize || 'Сыйлық')}`,
        `${w.publicName || 'Қатысушы'} · ${w.date || 'күні көрсетілмеген'}`
    ]);

    return ctx.reply(
        card(fmt`${pe('winners')} Соңғы жеңімпаздар`, ...list)
    );
}

bot.hears(labels('winners'), showWinners);
bot.command('winners', showWinners);

// КОНКУРС НӘТИЖЕЛЕРІ

bot.action('admin_results', async (ctx) => {
    if (!isAdmin(ctx)) {
        return ctx.answerCbQuery('Рұқсат жоқ!');
    }

    await ctx.answerCbQuery();

    const db = await readDB();

    const finished = db.contests.filter(
        c => getContestStatus(c) === 'finished'
    );

    if (!finished.length) {
        return ctx.reply(
            card('🏆 Нәтижелер', 'Аяқталған конкурс әзірге жоқ.')
        );
    }

    return ctx.reply(
        card('🏆 Нәтижелер', italic('Аяқталған конкурсты таңдаңыз.')),
        Markup.inlineKeyboard(
            finished.map(c => [
                Markup.button.callback(
                    c.name,
                    `result_${c.id}`
                )
            ])
        )
    );
});

// Уақытты Ақтау уақытымен түсінікті етіп көрсету
function formatTime(value) {
    const date = new Date(value);

    if (Number.isNaN(date.getTime())) return 'белгісіз';

    return date.toLocaleString('ru-RU', {
        timeZone: 'Asia/Aqtau',
        dateStyle: 'short',
        timeStyle: 'short'
    });
}

// Тізімді беттерге бөлу
function paginate(items, page, size = 8) {
    const pages = Math.max(1, Math.ceil(items.length / size));
    const current = Math.min(Math.max(0, Number(page) || 0), pages - 1);

    return {
        items: items.slice(current * size, (current + 1) * size),
        start: current * size,
        current,
        pages
    };
}

// Беттер арасындағы батырмалар
function pageButtons(prefix, view) {
    const row = [];

    if (view.current > 0) {
        row.push(Markup.button.callback(
            '‹ Алдыңғы', `${prefix}_${view.current - 1}`
        ));
    }

    if (view.current < view.pages - 1) {
        row.push(Markup.button.callback(
            'Келесі ›', `${prefix}_${view.current + 1}`
        ));
    }

    return row.length ? [row] : [];
}

bot.action(/^result_(\d+)(?:_(\d+))?$/, async (ctx) => {
    if (!isAdmin(ctx)) {
        return ctx.answerCbQuery('Рұқсат жоқ!');
    }

    await ctx.answerCbQuery();

    const db = await readDB();

    const contest = db.contests.find(
        c => c.id === ctx.match[1]
    );

    if (!contest) {
        return ctx.reply('Конкурс табылмады.');
    }

    const approved = db.participants.filter(
        p => p.contestId === contest.id &&
             p.status === 'approved'
    );

    const winner = db.winners.find(
        w => w.contestId === contest.id
    );

    const view = paginate(approved, ctx.match[2]);
    const buttons = [];

    if (!winner && getContestStatus(contest) === 'finished') {
        for (const p of view.items) {
            buttons.push([Markup.button.callback(
                `ID ${p.userId}`,
                `pick_${contest.id}_${p.userId}`
            )]);
        }

        buttons.push(...pageButtons(`result_${contest.id}`, view));
    }

    buttons.push([Markup.button.callback('‹ Артқа', 'admin_results')]);

    let hint = '';

    if (!winner) {
        hint = approved.length
            ? 'Жеңімпазды төменнен таңдаңыз.'
            : 'Алдымен өтінімдерді растаңыз.';
    }

    return ctx.reply(
        card(
            `🏆 ${contest.name}`,
            [
                row('Расталған қатысушылар', approved.length),
                row('Нәтиже', winner
                    ? `жарияланған, ID ${winner.userId}`
                    : 'әлі жарияланбаған')
            ],
            hint && note(hint)
        ),
        Markup.inlineKeyboard(buttons)
    );
});

// ЖЕҢІМПАЗДЫ ТІРКЕУ

// Қате болса problem, сәтті болса contest қайтарады
function registerWinner(db, contestId, userId) {
    const contest = db.contests.find(c => c.id === contestId);

    if (!contest) return { problem: 'Конкурс табылмады.' };

    if (getContestStatus(contest) !== 'finished') {
        return { problem: 'Конкурс әлі аяқталған жоқ.' };
    }

    if (db.winners.some(w => w.contestId === contestId)) {
        return { problem: 'Нәтиже бұрын тіркелген.' };
    }

    if (!db.participants.some(
        p => p.contestId === contestId &&
             String(p.userId) === userId &&
             p.status === 'approved'
    )) {
        return { problem: 'Расталған қатысушы табылмады.' };
    }

    db.winners.push({
        contestId,
        userId,
        prize: contest.name,
        publicName: 'Расталған қатысушы',
        date: todayKey()
    });

    return { contest };
}

async function publishWinner(ctx, contestId, userId) {
    const { contest, problem } = await updateDB(
        db => registerWinner(db, contestId, userId)
    );

    if (problem) return ctx.reply(problem);

    try {
        await ctx.telegram.sendMessage(
            Number(userId),
            card(
                '🏆 Құттықтаймыз!',
                [row('Сыйлығың', contest.name)],
                'Сыйлықты алу үшін жаз: @ibutux'
            )
        );
    } catch (error) {
        logError('Жеңімпазға хабарлама жіберілмеді', error);

        return ctx.reply(
            'Нәтиже сақталды, бірақ хабарлама жеткізілмеді.'
        );
    }

    return ctx.reply('✅ Нәтиже сәтті тіркелді!');
}

bot.action(/^pick_(\d+)_(\d+)$/, async (ctx) => {
    if (!isAdmin(ctx)) return ctx.answerCbQuery('Рұқсат жоқ!');

    await ctx.answerCbQuery();

    const [, contestId, userId] = ctx.match;

    return ctx.reply(
        card(
            'Нәтижені жариялаймыз ба?',
            fmt`Жеңімпаз ID: ${code(userId)}`,
            note('Кейін өзгерту мүмкін емес.')
        ),
        Markup.inlineKeyboard([
            [green.callback(
                'Иә, жариялау',
                `publish_${contestId}_${userId}`
            )],
            [Markup.button.callback(
                '‹ Болдырмау',
                `result_${contestId}`
            )]
        ])
    );
});

bot.action(/^publish_(\d+)_(\d+)$/, async (ctx) => {
    if (!isAdmin(ctx)) return ctx.answerCbQuery('Рұқсат жоқ!');

    await ctx.answerCbQuery();

    return publishWinner(ctx, ctx.match[1], ctx.match[2]);
});

bot.command('winner', async (ctx) => {
    if (!isAdmin(ctx)) return;

    const [, contestId, userId] =
        ctx.message.text.trim().split(/\s+/);

    if (!contestId || !userId) {
        return ctx.reply(
            'Қолдану үлгісі:\n' +
            '/winner КОНКУРС_ID ҚАТЫСУШЫ_ID'
        );
    }

    return publishWinner(ctx, contestId, userId);
});

// ҚАТЫСУШЫЛАР

bot.action(/^admin_users(?:_(\d+))?$/, async (ctx) => {
    if (!isAdmin(ctx)) return ctx.answerCbQuery('Рұқсат жоқ!');

    await ctx.answerCbQuery();

    const db = await readDB();
    const names = new Map(db.contests.map(c => [c.id, c.name]));
    const count = status => db.participants.filter(
        p => p.status === status
    ).length;

    const statusText = {
        pending: '⏳ тексерілмеген',
        approved: '✅ расталған',
        rejected: '❌ қабылданбаған'
    };

    // Жаңа өтінімдер жоғарыда
    const view = paginate([...db.participants].reverse(), ctx.match[1]);

    const list = view.items.map((p, i) => [
        fmt`${view.start + i + 1}. ${bold(
            names.get(p.contestId) || 'Конкурс табылмады'
        )}`,
        fmt`${code(String(p.userId))} · ${statusText[p.status] || 'белгісіз'}`
    ]);

    const waiting = db.contests.filter(c => db.participants.some(
        p => p.contestId === c.id && p.status === 'pending'
    )).slice(-10);

    return ctx.reply(
        card(
            '👥 Қатысушылар',
            [
                row('Бот пайдаланушылары', db.users.length),
                row('Барлық өтінім', db.participants.length)
            ],
            [
                row('Расталған', count('approved')),
                row('Тексерілмеген', count('pending')),
                row('Қабылданбаған', count('rejected'))
            ],
            ...(list.length ? list : ['Әзірге өтінім жоқ.']),
            view.pages > 1 &&
                italic(`Бет: ${view.current + 1}/${view.pages}`)
        ),
        Markup.inlineKeyboard([
            ...waiting.map(c => [Markup.button.callback(
                `Тексеру: ${c.name.slice(0, 40)}`,
                `review_${c.id}`
            )]),
            ...pageButtons('admin_users', view),
            [Markup.button.callback('‹ Админ-панель', 'admin_home')]
        ])
    );
});

// БАПТАУЛАР

async function showSettings(ctx) {
    let database = '✅ істеп тұр';

    try {
        await readDB();
    } catch (error) {
        logError('Баптаулар: база қатесі', error);
        database = '❌ қате бар, логты тексеріңіз';
    }

    const groups = (process.env.ACTIVITY_GROUPS || '')
        .split(',')
        .filter(id => id.trim()).length;

    // Арнаға жазылғандарды тексеру үшін бот сонда админ болуы керек
    const channelId = getChannelId();
    let channelCheck = '❌ бот арнада админ емес';

    try {
        const me = channelId && await ctx.telegram.getChatMember(
            channelId, ctx.botInfo.id
        );

        if (me?.status === 'administrator') channelCheck = '✅ істеп тұр';
    } catch (error) {
        console.error('Арнаны тексеру қатесі:', error.message);
    }

    const links = gameChats.map(
        ([name, key]) =>
            `${process.env[key] ? '✅' : '❌'} ${name.replace(/^\S+ /, '')}`
    );

    return ctx.reply(
        card(
            '⚙️ Баптаулар',
            [
                row('Дерекқор', database),
                row('Telegram байланысы', isPollingHealthy()
                    ? '✅ істеп тұр'
                    : '⚠️ расталмады'),
                row('Белсенділік топтары', groups),
                row('Арнаны тексеру', channelCheck),
                row(
                    'Үздіксіз жұмыс',
                    `${Math.floor(process.uptime() / 60)} мин`
                )
            ],
            [bold('Сілтемелер'), ...links],
            note('Сілтемелер мен топтар Render → Environment ' +
                'бөлімінде өзгертіледі.')
        ),
        Markup.inlineKeyboard([
            [Markup.button.callback('Жаңарту', 'admin_settings')],
            [Markup.button.callback(
                'Шақыруларды қазір тексеру',
                'admin_check_referrals'
            )],
            [Markup.button.callback('‹ Админ-панель', 'admin_home')]
        ])
    );
}

bot.action('admin_settings', async (ctx) => {
    if (!isAdmin(ctx)) return ctx.answerCbQuery('Рұқсат жоқ!');

    await ctx.answerCbQuery();
    return showSettings(ctx);
});

bot.action('admin_check_referrals', async (ctx) => {
    if (!isAdmin(ctx)) return ctx.answerCbQuery('Рұқсат жоқ!');

    await ctx.answerCbQuery('Тексеру басталды');

    await checkReferrals();

    const { referrals } = await readDB();
    const count = status => referrals.filter(
        r => r.status === status
    ).length;

    return ctx.reply(
        card('👥 Шақырулар', [
            row('Расталған', count('approved')),
            row('Расталмаған', count('pending'))
        ])
    );
});

// КОНКУРСТЫ ӨЗГЕРТУ

bot.action(/^editcontest_(\d+)$/, async (ctx) => {
    if (!isAdmin(ctx)) {
        return ctx.answerCbQuery('Рұқсат жоқ!');
    }

    const id = ctx.match[1];

    await ctx.answerCbQuery();

    return ctx.reply(
        card('Конкурсты өзгерту', italic('Нені өзгерткіңіз келеді?')),
        Markup.inlineKeyboard([
            [Markup.button.callback(
                'Сыйлық атауы',
                `editfield_name_${id}`
            )],
            [Markup.button.callback(
                'Басталу күні',
                `editfield_start_${id}`
            )],
            [Markup.button.callback(
                'Аяқталу күні',
                `editfield_end_${id}`
            )],
            [Markup.button.callback(
                '‹ Артқа',
                `manage_${id}`
            )]
        ])
    );
});

bot.action(
    /^editfield_(name|start|end)_(\d+)$/,
    async (ctx) => {
        if (!isAdmin(ctx)) {
            return ctx.answerCbQuery('Рұқсат жоқ!');
        }

        const [, field, id] = ctx.match;

        const allowed = await updateDB(db => {
            const contest = db.contests.find(c => c.id === id);

            if (!canModifyContest(db, contest)) return false;

            db.adminSteps[ctx.from.id] = {
                step: 'editContest',
                contestId: id,
                field
            };

            return true;
        });

        if (!allowed) {
            return ctx.answerCbQuery(
                'Басталған немесе қатысушысы бар конкурс өзгертілмейді.',
                { show_alert: true }
            );
        }

        await ctx.answerCbQuery();

        return ctx.reply(
            field === 'name'
                ? 'Жаңа атауын енгізіңіз:'
                : 'Жаңа күнді енгізіңіз: КК.АА.ЖЖЖЖ'
        );
    }
);

// КОНКУРСТЫ ӨШІРУ

bot.action(/^deletecontest_(\d+)$/, async (ctx) => {
    if (!isAdmin(ctx)) {
        return ctx.answerCbQuery('Рұқсат жоқ!');
    }

    await ctx.answerCbQuery();

    return ctx.reply(
        'Конкурсты өшіргіңіз келе ме?',
        Markup.inlineKeyboard([
            [red.callback(
                'Иә, өшіру',
                `confirmdelete_${ctx.match[1]}`
            )],
            [Markup.button.callback(
                '‹ Болдырмау',
                `manage_${ctx.match[1]}`
            )]
        ])
    );
});

bot.action(/^confirmdelete_(\d+)$/, async (ctx) => {
    if (!isAdmin(ctx)) {
        return ctx.answerCbQuery('Рұқсат жоқ!');
    }

    const id = ctx.match[1];

    const deleted = await updateDB(db => {
        const contest = db.contests.find(c => c.id === id);

        if (!canModifyContest(db, contest)) return false;

        db.contests = db.contests.filter(c => c.id !== id);
        return true;
    });

    if (!deleted) {
        return ctx.answerCbQuery(
            'Басталған немесе қатысушысы бар конкурс өшірілмейді.',
            { show_alert: true }
        );
    }

    await ctx.answerCbQuery('Өшірілді!');

    return ctx.editMessageText('✅ Конкурс өшірілді.');
});

// САЙТҚА КІРУ КІЛТІ

async function showLoginKey(ctx) {
    if (ctx.chat.type !== 'private') return;

    const userId = String(ctx.from.id);

    const username = ctx.from.username
        ? '@' + ctx.from.username
        : userId;

    const key = 'IBX-' + crypto
        .randomBytes(16)
        .toString('hex')
        .toUpperCase();

    const keyHash = crypto
        .createHash('sha256')
        .update(key)
        .digest('hex');

    // Пайдаланушыны Supabase-қа сақтау
    const { error: userError } = await supabase
        .from('users')
        .upsert({
            telegram_id: userId,
            username: username,
            display_name: ctx.from.first_name
        }, {
            onConflict: 'telegram_id'
        });

    if (userError) {
        console.error(userError.message);
        return ctx.reply('❌ Аккаунтты сақтау қатесі.');
    }

    // Жеке кілтті Supabase-қа сақтау
    const { error: keyError } = await supabase
        .from('login_keys')
        .upsert({
            telegram_id: userId,
            key_hash: keyHash,
            created_at: new Date().toISOString(),
            expires_at: new Date(
                Date.now() + 300000
            ).toISOString(),
            used: false
        }, {
            onConflict: 'telegram_id'
        });

    if (keyError) {
        console.error(keyError.message);
        return ctx.reply('❌ Кілтті сақтау қатесі.');
    }

    return ctx.reply(
        card(
            fmt`${pe('login')} Сайтқа кіру`,
            [row('Telegram', username)],
            fmt`${bold('Жеке кілтің')} (басып, көшір)\n${code(key)}`,
            steps(
                'Қалай кіремін?',
                'Кілтті басып, көшіріп ал',
                '«Сайтқа өту» батырмасын бас',
                'Telegram атың мен кілтіңді енгіз'
            ),
            note('Кілт 5 минут жарамды және бір рет қолданылады. ' +
                'Оны ешкімге берме!')
        ),
        Markup.inlineKeyboard([
            [withIcon(blue.url(
                'Сайтқа өту',
                'https://a782.onrender.com'
            ), 'login')],
            [Markup.button.callback(
                'Жаңа кілт алу',
                'new_login_key'
            )]
        ])
    );
}

bot.hears(labels('login'), showLoginKey);
bot.command('login', showLoginKey);

bot.action('new_login_key', async (ctx) => {
    await ctx.answerCbQuery();
    return showLoginKey(ctx);
});

bot.command('dbtest', async (ctx) => {
    if (!isAdmin(ctx)) return;

    const { count, error } = await supabase
        .from('users')
        .select('telegram_id', {
            count: 'exact',
            head: true
        });

    if (error) {
        return ctx.reply('❌ Қате: ' + error.message);
    }

    return ctx.reply(
        card('✅ Supabase қосылды', [row('Пайдаланушылар', count)])
    );
});

bot.catch(async (error, ctx) => {
    logError('BOT ERROR', error);

    // Топтарға қате туралы хабарлама жіберілмейді
    if (ctx.chat?.type !== 'private') return;

    try {
        await ctx.reply('⚠️ Қате шықты. Біраздан кейін қайталап көр.');
    } catch (replyError) {
        logError('Қате туралы хабарлама жіберілмеді', replyError);
    }
});

async function showTokens(ctx) {
    if (ctx.chat.type !== 'private') return;

    const { data, error } = await supabase
        .from('users')
        .select('tokens')
        .eq('telegram_id', String(ctx.from.id))
        .maybeSingle();

    if (error) {
        console.error(error.message);
        return ctx.reply('Балансты оқу мүмкін болмады.');
    }

    const cosmetic = await getCosmeticBalance(ctx.from.id);

    return ctx.reply(
        card(
            fmt`${pe('tokens')} Менің токендерім`,
            [
                row('Негізгі токен', data?.tokens ?? 0),
                row('Косметикалық токен', cosmetic ?? 'уақытша белгісіз')
            ],
            note('Косметикалық токен күнделікті сыйлықтан жиналады және ' +
                'тек профиль дизайнына арналған. ' +
                'Белсенділік ұпайы токенге айналмайды.')
        )
    );
}

bot.hears(labels('tokens'), showTokens);
bot.command('tokens', showTokens);

async function dailyReward(ctx) {
    if (ctx.chat.type !== 'private') return;

    const { data, error } = await supabase
        .rpc('claim_daily_cosmetic', {
            p_telegram_id: String(ctx.from.id)
        });

    if (error || !data?.length) {
        console.error(error?.message || 'Empty response');
        return ctx.reply('❌ Сыйлықты алу мүмкін болмады.');
    }

    const result = data[0];

    if (!result.claimed) {
        return ctx.reply(
            card(
                fmt`${pe('daily')} Бүгінгі сыйлығыңды алдың`,
                [
                    row('Косметикалық баланс', result.balance),
                    row('Келесі сыйлық', 'ертең 00:00')
                ]
            )
        );
    }

    return ctx.reply(
        card(
            fmt`${pe('daily')} Сыйлық сенікі!`,
            [
                row('Алдың', '+5 косметикалық токен'),
                row('Косметикалық баланс', result.balance)
            ],
            note('Келесі сыйлық — ертең 00:00-ден бастап (Ақтау уақыты).')
        )
    );
}

bot.hears(labels('daily'), dailyReward);
bot.command('daily', dailyReward);

// ПРЕМИУМ ЭМОДЗИ
//
// Бот иесінде Telegram Premium болса, бот хабарламасында премиум эмодзи қолдана алады.
// Әр премиум эмодзидің өз ID-і бар. Хабарламаға қосу үшін:
//   card(fmt`${premium('🔥', '5368324170671202286')} Жаңа конкурс`, ...)
// Бірінші мән — Premium жоқ адамдарға көрінетін кәдімгі эмодзи, екіншісі — ID.

const premium = (emoji, id) => new FmtString(emoji, [{
    type: 'custom_emoji',
    offset: 0,
    length: emoji.length,
    custom_emoji_id: String(id)
}]);

// Хабарламадағы премиум эмодзилерді тауып, әрқайсысын бір рет қайтарады
function findPremiumEmoji(message) {
    const text = message.text || message.caption || '';
    const entities = message.entities || message.caption_entities || [];
    const found = new Map();

    for (const e of entities) {
        if (e.type !== 'custom_emoji' || found.has(e.custom_emoji_id)) continue;

        found.set(e.custom_emoji_id, text.slice(e.offset, e.offset + e.length));
    }

    return [...found].map(([id, emoji]) => ({ id, emoji }));
}

// Хабарламада премиум эмодзиден басқа ештеңе жоқ па (бос орыннан басқа)
function onlyPremiumEmoji(message) {
    const text = message.text || message.caption || '';
    const entities = message.entities || message.caption_entities || [];
    let rest = text;

    // Соңынан бастап кесеміз, сонда алдыңғы эмодзилердің орны жылжымайды
    for (const e of [...entities].sort((a, b) => b.offset - a.offset)) {
        if (e.type !== 'custom_emoji') continue;

        rest = rest.slice(0, e.offset) + rest.slice(e.offset + e.length);
    }

    return rest.trim() === '';
}

// Админ ботқа тек премиум эмодзи жіберсе, бот оның ID-ін жазып береді.
// Бұл конкурс не гильдия қадамынан бұрын тексеріледі, бірақ қадамды өзгертпейді:
// эмодзиден кейін бот күтіп тұрған мәтінді жаза бересің.
async function replyPremiumEmoji(ctx, next) {
    if (!ctx.message || !isAdmin(ctx)) return next();

    const list = findPremiumEmoji(ctx.message).slice(0, 50);

    if (!list.length || !onlyPremiumEmoji(ctx.message)) return next();

    const lines = useEmoji => list.map(({ id, emoji }) =>
        fmt`${useEmoji ? premium(emoji, id) : emoji} — ${code(id)}`);

    const answer = useEmoji => card(
        '✨ Премиум эмодзи ID',
        lines(useEmoji),
        note('ID-ді басып көшір. Кодта: premium(\'🔥\', \'ID\')')
    );

    try {
        return await ctx.reply(answer(true));
    } catch (error) {
        // Бот иесінде Premium болмаса, Telegram премиум эмодзиді қабылдамауы мүмкін
        logError('PREMIUM EMOJI ERROR', error);
        return ctx.reply(answer(false));
    }
}

// Танылмаған немесе ескірген батырма да жауапсыз қалмайды
bot.on('callback_query', ctx =>
    ctx.answerCbQuery('Бұл батырма ескірген. Мәзірді ашу үшін /start жаз.')
);

// БОТТЫ ІСКЕ ҚОСУ

let stopping = false;
let lastPollAt = 0;

// Telegram-нан соңғы рет қашан сәтті жауап келгенін белгілейміз
const callApi = bot.telegram.callApi.bind(bot.telegram);

bot.telegram.callApi = async (method, ...args) => {
    const result = await callApi(method, ...args);

    if (method === 'getUpdates') lastPollAt = Date.now();

    return result;
};

// getUpdates 50 секундқа дейін күтеді, сондықтан шек — 2 минут
function isPollingHealthy() {
    return !stopping && Date.now() - lastPollAt < 120000;
}

// Байланыс үзілсе не 409 Conflict шықса, процесс тоқтамайды:
// бот біраз күтіп, қайта қосылады. Кезекте тұрған хабарламалар өшірілмейді.
async function runBot() {
    let delay = 3000;

    while (!stopping) {
        const startedAt = Date.now();

        try {
            await bot.launch({ dropPendingUpdates: false });
        } catch (error) {
            if (stopping) return;

            const code = error?.response?.error_code;

            if (code === 409) {
                console.error(
                    '409 Conflict: бот басқа жерде де қосулы. ' +
                    'Жаңа нұсқа жарияланғанда бұл уақытша болуы мүмкін.'
                );
            } else if (code === 401) {
                console.error('401: BOT_TOKEN жарамсыз.');
                delay = 60000;
            } else {
                logError('START ERROR', error);
            }
        }

        if (stopping) return;

        if (Date.now() - startedAt > 60000) delay = 3000;

        await sleep(delay);
        delay = Math.min(delay * 2, 30000);
    }
}

// --- WEBHOOK: Telegram хабарламаны сайттың өз адресіне жібереді ---
//
// Бот сайтпен бір Render сервисінде тұрғанда getUpdates-пен (long polling)
// сұрап отырмайды. Оның орнына Telegram әр жаңа хабарламаны
// https://<сайт>/telegram/webhook адресіне POST етіп өзі әкеледі.
// Пайдасы: бөлек порт пен бөлек сервер керек емес, жаңа нұсқа жарияланғанда
// 409 Conflict болмайды, ал сервис ұйықтап қалса, хабарлама оны оятады.

const WEBHOOK_PATH = '/telegram/webhook';
const WEBHOOK_MAX_BODY = 1024 * 1024;

// Құпия белгі BOT_TOKEN-нан шығарылады, сондықтан бөлек айнымалы керек емес.
// Telegram оны әр сұраныстың X-Telegram-Bot-Api-Secret-Token тақырыбында
// қайтарады: белгісі жоқ не қате сұранысты басқа ешкім жібере алмайды.
const WEBHOOK_SECRET = crypto
    .createHash('sha256')
    .update('a782-webhook:' + process.env.BOT_TOKEN)
    .digest('hex');

let mode = null;
let running = Promise.resolve();
let webhookReady = false;
const timers = [];

function sameSecret(value) {
    const got = Buffer.from(String(value || ''));
    const want = Buffer.from(WEBHOOK_SECRET);

    return got.length === want.length && crypto.timingSafeEqual(got, want);
}

// server.js әр /telegram/webhook сұранысын осында береді
function handleWebhook(req, res) {
    const end = (status) => {
        if (res.headersSent || res.destroyed) return;
        res.writeHead(status, { 'Content-Type': 'text/plain; charset=utf-8' });
        res.end();
    };

    if (mode !== 'webhook') return end(404); // polling кезінде бұл адрес қолданылмайды
    if (req.method !== 'POST') return end(405);
    if (!sameSecret(req.headers['x-telegram-bot-api-secret-token'])) return end(401);
    if (stopping) return end(503); // Telegram кейін қайта жібереді

    const chunks = [];
    let size = 0;

    req.on('data', chunk => {
        size += chunk.length;

        if (size > WEBHOOK_MAX_BODY) {
            end(413);
            req.destroy();
            return;
        }

        chunks.push(chunk);
    });

    req.on('end', () => {
        if (size > WEBHOOK_MAX_BODY) return;

        let update;

        try {
            update = JSON.parse(Buffer.concat(chunks).toString('utf8'));
        } catch {
            return end(400);
        }

        // Telegram-ға бірден 200 қайтарамыз, ал хабарламаны артынан өңдейміз.
        // Әйтпесе ұзақ әрекет кезінде Telegram күтіп, сол update-ті қайта жібереді.
        // Қайталанған update болса да, updateDB оны processedUpdates арқылы
        // екінші рет жазбайды.
        end(200);

        bot.handleUpdate(update).catch(error => logError('UPDATE ERROR', error));
    });

    req.on('error', () => end(400));
}

// Telegram-ға «хабарламаларды осы адреске жібер» деп тіркейміз.
// Желі үзілсе, бірнеше рет қайталап көреміз.
async function setupWebhook(domain) {
    const url = domain.replace(/\/+$/, '') + WEBHOOK_PATH;
    let delay = 3000;

    while (!stopping) {
        try {
            bot.botInfo ??= await bot.telegram.getMe();
            await bot.telegram.setWebhook(url, {
                secret_token: WEBHOOK_SECRET,
                drop_pending_updates: false // кезекте тұрған хабарламалар өшпейді
            });
            webhookReady = true;
            console.log('Telegram webhook орнатылды: ' + url);
            return;
        } catch (error) {
            if (stopping) return;

            if (error?.response?.error_code === 401) {
                console.error('401: BOT_TOKEN жарамсыз.');
                delay = 60000;
            } else {
                logError('WEBHOOK ERROR', error);
            }
        }

        await sleep(delay);
        delay = Math.min(delay * 2, 60000);
    }
}

// Бот жұмыс істеп тұр ма: webhook режимінде — Telegram адресті қабылдады ма,
// polling режимінде — Telegram-нан соңғы 2 минутта жауап келді ме
function isHealthy() {
    if (stopping) return false;

    return mode === 'webhook' ? webhookReady : isPollingHealthy();
}

// Ботты іске қосу. domain берілсе — webhook, берілмесе — бұрынғыдай polling.
function start({ domain } = {}) {
    if (mode) return;

    mode = domain ? 'webhook' : 'polling';
    console.log('ibutux BOT іске қосылуда (' + mode + ')...');

    // Турнир хабарландырулары: 4-кезең SQL қолданылғаннан кейін ғана GUILD_NOTIFICATIONS=1 қойылады
    if (process.env.GUILD_NOTIFICATIONS === '1') {
        timers.push(setInterval(() => guildAdmin.deliverNotifications(), 60000).unref());
    }

    running = mode === 'webhook' ? setupWebhook(domain) : runBot();

    // Әр 5 минут сайын және бот қосылғанда шақыруларды тексеру
    checkReferrals();
    timers.push(setInterval(checkReferrals, 5 * 60 * 1000).unref());
}


// Тоқтату: жаңа хабарлама қабылданбайды, басталған жазбалар аяқталады (15 с дейін).
// Webhook әдейі өшірілмейді: жаңа нұсқа сол адресті қайта орнатады.
async function stop(signal = 'SIGTERM') {
    if (stopping) return;

    stopping = true;
    console.log(signal + ': бот тоқтатылуда...');

    for (const timer of timers) clearInterval(timer);

    if (mode === 'polling') {
        try {
            bot.stop(signal);
        } catch {
            // Бот әлі Telegram-ға қосылып үлгермеген
        }
    }

    await Promise.race([
        running.then(() => writeQueue),
        sleep(15000)
    ]);
}

// Қате болса, процесс тоқтамайды, тек логқа жазылады (токен жасырылады).
// Бұл бұрын да ботта болған; енді сайт пен бот бір процесте болғандықтан,
// server.js оны бот қосылғанда бір рет орнатады.
function installErrorLogging() {
    process.on('unhandledRejection', error => {
        logError('UNHANDLED REJECTION', error);
    });

    // Мұндай қатеден кейін процестің күйі сенімсіз, Render қайта қосады
    process.on('uncaughtException', error => {
        logError('UNCAUGHT EXCEPTION', error);
        process.exit(1);
    });
}

// Ботты жеке өзі іске қосу (мысалы, Макта тексеру үшін: node bot/bot.js).
// Мұнда бұрынғыдай polling және өзінің кішкентай HTTP сервері.
// Ескерту: бұл режим Telegram-дағы webhook-ты өшіреді, сайттағы бот
// сайт қайта іске қосылғанша хабарлама алмайды.
function main() {
    const PORT = process.env.PORT || 3000;

    // "/" — HTTP сервердің, "/health" — Telegram байланысының күйі
    const server = http.createServer((req, res) => {
        const isHealth = (req.url || '').split('?')[0] === '/health';
        const ok = !isHealth || isPollingHealthy();

        res.writeHead(ok ? 200 : 503, {
            'Content-Type': 'text/plain; charset=utf-8'
        });

        if (isHealth) {
            return res.end(ok ? 'telegram: ok' : 'telegram: not connected');
        }

        return res.end('ibutux BOT is online');
    });

    server.listen(PORT, '0.0.0.0', () => {
        console.log('HTTP server started on port ' + PORT);
    });

    start();

    const shutdown = async (signal) => {
        server.close();
        await stop(signal);
        process.exit(0);
    };

    process.once('SIGINT', () => shutdown('SIGINT'));
    process.once('SIGTERM', () => shutdown('SIGTERM'));

    installErrorLogging();
}

const http = require('http');

if (require.main === module) main();

module.exports = {
    bot,
    readDB,
    updateDB,
    checkReferrals,
    isPollingHealthy,
    runBot,
    DUPLICATE,
    // Сайт (server.js) осыларды қолданады
    WEBHOOK_PATH,
    WEBHOOK_SECRET,
    handleWebhook,
    isHealthy,
    start,
    stop,
    installErrorLogging
};
