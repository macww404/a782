// Тесттер нақты Supabase-ке де, Telegram-ға да қосылмайды.
const test = require('node:test');
const assert = require('node:assert/strict');

const ADMIN = 999;
const GROUP = -100500;

Object.assign(process.env, {
    BOT_TOKEN: '1:test',
    ADMIN_ID: String(ADMIN),
    SUPABASE_URL: 'http://localhost:1',
    SUPABASE_SECRET_KEY: 'test-key',
    ACTIVITY_GROUPS: [GROUP, -100501, -100502, -100503].join(),
    FREE_FIRE_LINK: 'https://t.me/example',
    ROBLOX_LINK: 'https://t.me/roblox_channel',
    CHANNEL_LINK: 'https://t.me/test_channel',
    // Нақты .env-тегі ойын чаттары тестке араласпасын (dotenv бар айнымалыны алмастырмайды)
    COC_LINK: '',
    MINECRAFT_LINK: '',
    STANDOFF_LINK: '',
    BRAWL_STARS_LINK: '',
    BLACK_RUSSIA_LINK: ''
});

// --- Жалған Supabase: деректі JSON түрінде сақтайды, жауабы кешігеді ---
let store;
let faults;

const clone = value => JSON.parse(JSON.stringify(value));
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));

class Query {
    constructor(table) {
        this.table = table;
        this.filters = [];
    }

    select(columns, options) { this.head = options?.head; return this; }
    update(values) { this.values = clone(values); return this; }
    upsert(values) { this.upserted = clone(values); return this; }
    single() { this.one = true; return this; }
    maybeSingle() { this.one = true; return this; }
    in(column, list) {
        this.filters.push(row => list.includes(row[column]));
        return this;
    }
    eq(column, value) {
        this.filters.push(row => this.read(row, column) === value);
        return this;
    }
    is(column, value) { return this.eq(column, value); }

    read(row, column) {
        return column === 'data->>_rev' ? row.data._rev ?? null : row[column];
    }

    then(resolve, reject) { return this.run().then(resolve, reject); }

    async run() {
        await wait(Math.random() * 4);

        const rows = store[this.table];

        if (this.upserted) {
            rows.push(this.upserted);
            return { data: null, error: null };
        }

        if (!this.values && this.table === 'bot_data' && faults.reads > 0) {
            faults.reads--;
            return { data: null, error: { message: 'read failed' } };
        }

        const found = rows.filter(row => this.filters.every(f => f(row)));

        if (this.values) {
            found.forEach(row => Object.assign(row, this.values));

            if (faults.lostReplies > 0) {
                faults.lostReplies--;
                return { data: null, error: { message: 'reply lost' } };
            }
        }

        if (this.head) return { count: found.length, error: null };
        if (this.one) return { data: clone(found[0] ?? null), error: null };

        return { data: clone(found), error: null };
    }
}

const supabasePath = require.resolve('@supabase/supabase-js');

require.cache[supabasePath] = {
    id: supabasePath,
    filename: supabasePath,
    loaded: true,
    exports: {
        createClient: () => ({
            from: table => new Query(table),
            rpc: async () => ({
                data: [{ claimed: true, balance: 5 }], error: null
            })
        })
    }
};

// --- Жалған Telegram ---
let calls;
let telegram;

const { Telegram } = require('telegraf');

Telegram.prototype.callApi = async function (method, payload) {
    calls.push({ method, payload });

    for (const e of payload?.entities ?? []) {
        const part = payload.text.slice(e.offset, e.offset + e.length);

        assert.ok(e.length > 0 && part.length === e.length && part.trim(),
            'қате белгіленген мәтін: ' + payload.text);
        assert.equal(payload.parse_mode, undefined);
    }

    if (payload?.text) {
        assert.doesNotMatch(payload.text,
            /\[object|undefined|\bnull\b|NaN|\b(scheduled|active|finished)\b/);
    }

    const custom = await telegram(method, payload);

    if (custom !== undefined) return custom;
    if (method === 'getMe') {
        return { id: 1, is_bot: true, username: 'ibutux_bot' };
    }

    return { message_id: 1 };
};

const botPath = require.resolve('../bot.js');

// Әр шақыру — бөлек сервер сияқты жаңа көшірме
function loadBot() {
    delete require.cache[botPath];
    const app = require(botPath);
    app.bot.botInfo = { id: 1, is_bot: true, username: 'ibutux_bot' };
    return app;
}

let app;
let nextUpdate = 1;

test.beforeEach(() => {
    store = {
        bot_data: [{
            id: 1,
            data: {
                users: [{ id: '1' }],
                contests: [],
                participants: [],
                winners: [],
                referrals: [],
                activity: {},
                keepMe: 'ескі дерек'
            }
        }],
        users: [],
        login_keys: [],
        cosmetic_tokens: [{ telegram_id: '1', balance: 15 }]
    };
    faults = { reads: 0, lostReplies: 0 };
    calls = [];
    telegram = async () => undefined;
    app = loadBot();
});

const db = () => store.bot_data[0].data;
const replies = () => calls
    .filter(c => c.method === 'sendMessage')
    .map(c => c.payload.text);
const lastReply = () => replies().at(-1);
const buttons = () => calls
    .filter(c => c.method === 'sendMessage').at(-1)
    .payload.reply_markup.inline_keyboard.flat()
    .map(b => b.callback_data);

function textUpdate(from, text, options = {}) {
    const chat = options.chat || { id: from, type: 'private' };
    const entities = text.startsWith('/')
        ? [{ type: 'bot_command', offset: 0, length: text.split(' ')[0].length }]
        : undefined;

    return {
        update_id: options.updateId ?? nextUpdate++,
        message: {
            message_id: nextUpdate,
            date: options.date ?? Math.floor(Date.now() / 1000),
            from: { id: from, is_bot: !!options.isBot, first_name: 'Тест' },
            chat, text, entities
        }
    };
}

const say = (from, text, options) =>
    app.bot.handleUpdate(textUpdate(from, text, options));

const press = (from, data) => app.bot.handleUpdate({
    update_id: nextUpdate++,
    callback_query: {
        id: '1', data, chat_instance: '1',
        from: { id: from, is_bot: false, first_name: 'Тест' },
        message: {
            message_id: 1, date: 1, text: 'x',
            chat: { id: from, type: 'private' }
        }
    }
});

const contest = (id, start, end, extra) =>
    ({ id, name: 'Сыйлық ' + id, start, end, status: 'scheduled', ...extra });
const OPEN = ['01.01.2020', '31.12.2099'];
const FUTURE = ['01.01.2099', '31.12.2099'];
const PAST = ['01.01.2020', '02.01.2020'];

test('/start бұрынғы деректің ешқайсысын өшірмейді', async () => {
    db().contests.push(contest('5', ...OPEN));
    await say(2, '/start');

    assert.equal(db().contests.length, 1);
    assert.equal(db().keepMe, 'ескі дерек');
    assert.deepEqual(db().users.map(u => u.id), ['1', '2']);
    assert.equal(replies().length, 1);
});

test('бір update қайта келсе, тіпті қайта қосылғанда да бір-ақ жауап', async () => {
    const update = textUpdate(2, '/start');

    await app.bot.handleUpdate(update);
    await app.bot.handleUpdate(update);
    app = loadBot();
    await app.bot.handleUpdate(update);
    assert.equal(replies().length, 1);

    await say(2, '/start');
    assert.equal(replies().length, 2, 'жаңа /start жауапсыз қалмайды');
});

test('қатар келген 60 өзгерістің бәрі сақталады', async () => {
    await Promise.all(Array.from({ length: 60 }, (_, i) =>
        say(100 + i, '/start')
    ));
    assert.equal(db().users.length, 61);
    assert.equal(db().keepMe, 'ескі дерек');
});

test('екі сервер қатар жазса да, дерек жоғалмайды', async () => {
    const other = loadBot();
    const add = (server, id) => server.updateDB(d => {
        d.users.push({ id });
    });

    for (let i = 0; i < 15; i++) {
        await Promise.all([add(app, 'a' + i), add(other, 'b' + i)]);
    }
    assert.equal(db().users.length, 31);
});

test('жауабы жоғалған жазба екі рет орындалмайды', async () => {
    faults.lostReplies = 1;
    await app.updateDB(d => { d.users.push({ id: 'once' }); });
    assert.equal(db().users.filter(u => u.id === 'once').length, 1);
});

test('база бүлінсе, үстінен жазылмайды; async өзгеріс қабылданбайды', async () => {
    db().contests = 'бүлінген';
    await assert.rejects(app.updateDB(d => { d.users = []; }), /бүлінген/);
    assert.equal(db().contests, 'бүлінген');
    assert.equal(db().users.length, 1);

    db().contests = [];
    await assert.rejects(
        app.updateDB(async d => { d.users = []; }), /async/
    );
    assert.equal(db().users.length, 1);
});

test('жоқ массив қосылады, қалған дерек сақталады', async () => {
    delete db().contests;
    await say(2, '/start');
    assert.deepEqual(db().contests, []);
    assert.equal(db().keepMe, 'ескі дерек');
    assert.equal(db().users.length, 2);
});

test('база қысқа уақыт істемесе, қайталанады; мүлде істемесе, мәзір ашылады', async () => {
    faults.reads = 2;
    await say(2, '/start');
    assert.equal(db().users.length, 2);

    faults.reads = 3;
    await say(3, '/start');
    assert.match(lastReply(), /қош келдің/);
});

test('конкурс жасау қадамдары сервер қайта қосылса да сақталады', async () => {
    await press(ADMIN, 'admin_create');
    app = loadBot();
    await say(ADMIN, '👤 Профилім');
    assert.equal(db().adminSteps[ADMIN].step, 'name',
        'мәзір батырмасы атау болып сақталмайды');
    await say(ADMIN, 'Алмаз');
    app = loadBot();
    await say(ADMIN, '31.02.2099');
    assert.equal(db().adminSteps[ADMIN].step, 'start');
    await say(ADMIN, '01.12.2098');
    app = loadBot();
    await say(ADMIN, '01.11.2098');
    assert.equal(db().contests.length, 0, 'аяқталу күні ерте болмайды');
    await say(ADMIN, '31.12.2098');

    assert.equal(db().contests.length, 1);
    assert.equal(db().contests[0].name, 'Алмаз');
    assert.equal(db().contests[0].autoCheck, true);
    assert.equal(db().adminSteps[ADMIN], undefined);
    assert.match(lastReply(), /сәтті сақталды/);
});

test('/cancel қадамды тоқтатады', async () => {
    await press(ADMIN, 'admin_create');
    await say(ADMIN, '/cancel');
    await say(ADMIN, 'Алмаз');
    assert.equal(db().contests.length, 0);
    assert.deepEqual(db().adminSteps, {});
});

test('админ-панельдің барлық батырмасы жауап береді', async () => {
    for (const filled of [false, true]) {
        if (filled) {
            db().contests.push(
                contest('5', ...OPEN),
                contest('6', ...PAST),
                contest('7', ...FUTURE)
            );
            for (let i = 1; i <= 20; i++) {
                db().participants.push({
                    contestId: i % 2 ? '5' : '6', userId: i,
                    status: i % 3 ? 'approved' : 'pending', joinedAt: 'x'
                });
            }
        }

        await say(ADMIN, '/admin');
        const queue = buttons();
        const visited = new Set();

        assert.equal(queue.length, 8);

        while (queue.length) {
            const data = queue.shift();

            // Деректі өзгертетін батырмалар бөлек тексеріледі
            if (
                visited.has(data) ||
                /^(approve|reject|publish|confirm|editfield|ga:)/.test(data) // гильдия мәзірі: test/guild-admin.test.js
            ) continue;

            visited.add(data);
            assert.ok(Buffer.byteLength(data) <= 64, data);
            calls = [];
            await press(ADMIN, data);

            assert.ok(
                calls.some(c => c.method === 'answerCallbackQuery') &&
                replies().length === 1, data
            );
            assert.doesNotMatch(lastReply(), /Қате шықты/, data);
            assert.ok(lastReply().length < 4096, data);

            const markup = calls.find(c => c.method === 'sendMessage')
                .payload.reply_markup;
            if (markup) queue.push(...buttons());
        }

        if (filled) {
            for (const data of ['admin_users_1', 'result_6', 'manage_7',
                'editcontest_7', 'review_5', 'admin_check_referrals']) {
                assert.ok(visited.has(data), data);
            }
        }
    }
});

test('админ емес адам бірде-бір админ әрекетін орындай алмайды', async () => {
    db().contests.push(contest('6', ...PAST), contest('7', ...FUTURE));
    db().participants.push({ contestId: '6', userId: 4, status: 'pending' });
    const before = JSON.stringify(db());

    for (const data of ['admin_home', 'admin_create', 'admin_contests',
        'admin_users', 'admin_users_1', 'admin_stats', 'admin_spam',
        'admin_results', 'admin_settings', 'admin_check_referrals',
        'manage_7', 'close_7', 'confirmclose_7', 'review_6',
        'approve_6_4', 'reject_6_4', 'result_6', 'pick_6_4',
        'publish_6_4', 'editcontest_7', 'editfield_name_7',
        'deletecontest_7', 'confirmdelete_7']) {
        calls = [];
        await press(2, data);
        assert.deepEqual(calls.map(c => c.method), ['answerCallbackQuery'], data);
        assert.equal(calls[0].payload.text, 'Рұқсат жоқ!', data);
    }

    calls = [];
    await say(2, '/admin');
    assert.match(lastReply(), /Рұқсат жоқ/);
    await say(2, '/winner 6 4');
    await say(2, '/dbtest');
    await say(2, '/cancel');
    assert.equal(replies().length, 1);
    assert.equal(JSON.stringify(db()), before);
});

test('өтінім → растау → жабу → нәтиже толық істейді', async () => {
    db().contests.push(contest('5', ...OPEN));

    await Promise.all([press(2, 'join_5'), press(2, 'join_5')]);
    assert.equal(db().participants.length, 1, 'бір адам — бір өтінім');

    await press(ADMIN, 'approve_5_2');
    await press(ADMIN, 'reject_5_2');
    assert.equal(db().participants[0].status, 'approved');

    await press(ADMIN, 'publish_5_2');
    assert.equal(db().winners.length, 0, 'аяқталмаған конкурс жарияланбайды');

    await press(ADMIN, 'confirmclose_5');
    await press(3, 'join_5');
    assert.equal(db().participants.length, 1);

    await Promise.all([
        press(ADMIN, 'publish_5_2'), press(ADMIN, 'publish_5_2')
    ]);
    assert.equal(db().winners.length, 1);

    await say(2, '🏆 Жеңімпаздар');
    assert.match(lastReply(), /Сыйлық 5/);
    assert.doesNotMatch(lastReply(), /ID/);
});

// Telegram мүшелік жауабы: мәртебе немесе қате мәтіні.
// group — барлық топқа бір мән немесе әр топқа бөлек тізім
function setMembership(group, channel) {
    const { TelegramError } = require('telegraf');

    telegram = async (method, payload) => {
        if (method !== 'getChatMember') return undefined;

        await wait(5);
        const index = [GROUP, -100501, -100502, -100503]
            .indexOf(Number(payload.chat_id));
        const status = payload.chat_id === '@test_channel'
            ? channel
            : Array.isArray(group) ? group[index] : group;

        if (['member', 'left', 'kicked', 'administrator'].includes(status)) {
            return { status };
        }
        if (status === 'restricted') return { status, is_member: false };

        throw new TelegramError({ error_code: 400, description: status });
    };
}

const joinUrls = () => calls.filter(c => c.method === 'sendMessage').at(-1)
    .payload.reply_markup.inline_keyboard.flat().map(b => b.url).filter(Boolean);

test('автотексеру: екі шарт та орындалса ғана бірден расталады', async () => {
    db().contests.push(contest('5', ...OPEN, { autoCheck: true }));

    for (const [group, channel, urls] of [
        ['left', 'member', ['https://t.me/example']],
        ['member', 'left', ['https://t.me/test_channel']],
        ['kicked', 'Bad Request: user not found',
            ['https://t.me/example', 'https://t.me/test_channel']],
        ['restricted', 'member', ['https://t.me/example']]
    ]) {
        setMembership(group, channel);
        await press(2, 'join_5');
        assert.equal(db().participants.length, 0, `${group}/${channel}`);
        assert.match(lastReply(), /Қатысуға сәл қалды/);
        assert.deepEqual(joinUrls(), urls, 'Roblox арнасы ұсынылмайды');
        assert.ok(buttons().includes('join_5'));
    }

    setMembership('member', 'member');
    await Promise.all([press(2, 'join_5'), press(2, 'join_5')]);
    assert.deepEqual(
        db().participants.map(p => [p.userId, p.status, p.autoApproved]),
        [[2, 'approved', true]]
    );
    assert.match(lastReply(), /Сен конкурсқа қатысасың/);

    await press(2, 'join_5');
    assert.equal(db().participants.length, 1);
});

test('Black Russia чаттар тізімінде де, конкурс шартында да шығады', async () => {
    const link = 'https://t.me/BlackRussia_A782';

    process.env.BLACK_RUSSIA_LINK = link;

    try {
        await say(2, '🎮 Ойын чаттары');
        assert.ok(joinUrls().includes(link));

        db().contests.push(contest('5', ...OPEN, { autoCheck: true }));
        setMembership('left', 'member');
        await press(2, 'join_5');
        assert.ok(joinUrls().includes(link));
    } finally {
        delete process.env.BLACK_RUSSIA_LINK;
    }
});

test('автотексеру: дәл 3 чат жетеді, 2 чат жетпейді', async () => {
    db().contests.push(contest('5', ...OPEN, { autoCheck: true }));
    const [yes, no, error] = ['member', 'left', 'Internal Server Error'];

    for (const [groups, joined] of [
        [[no, no, no, no], 0],
        [[yes, yes, no, no], 2],
        [[yes, no, no, error], 1]
    ]) {
        setMembership(groups, yes);
        await press(2, 'join_5');
        assert.match(lastReply(), new RegExp(`Қазір: ${joined}/3`));
        assert.equal(db().participants.length, 0);
    }

    // Белгісіз чат шешуші болса, адам қабылданбай да, расталмай да қалады
    setMembership([yes, yes, no, error], yes);
    await press(2, 'join_5');
    assert.match(lastReply(), /тексеру мүмкін болмады/);
    assert.equal(db().participants.length, 0);

    setMembership([yes, yes, yes, no], no);
    await press(2, 'join_5');
    assert.equal(db().participants.length, 0, 'арна да міндетті');
    assert.doesNotMatch(lastReply(), /ойын чатымызға/);

    setMembership([yes, yes, error, yes], yes);
    await press(2, 'join_5');
    assert.equal(db().participants[0].status, 'approved');
});

test('автотексеру: Telegram жауап бермесе, ешкім расталмайды', async () => {
    db().contests.push(contest('5', ...OPEN, { autoCheck: true }));

    for (const [group, channel] of [
        ['member', 'Bad Request: member list is inaccessible'],
        ['Bad Request: chat not found', 'member'],
        ['Internal Server Error', 'Internal Server Error']
    ]) {
        setMembership(group, channel);
        await press(2, 'join_5');
        assert.equal(db().participants.length, 0);
        assert.match(lastReply(), /тексеру мүмкін болмады/);
    }
});

test('автотексеру: тексеру кезінде жабылған конкурсқа қосылмайды', async () => {
    db().contests.push(contest('5', ...OPEN, { autoCheck: true }));
    setMembership('member', 'member');

    const member = telegram;
    telegram = async (method, payload) => {
        if (method === 'getChatMember') db().contests[0].status = 'closed';
        return member(method, payload);
    };

    await press(2, 'join_5');
    assert.equal(db().participants.length, 0);
    assert.match(lastReply(), /қатысу мүмкін емес/);
});

test('ескі конкурс өзгермейді: мүшелік тексерілмейді, админ растайды', async () => {
    db().contests.push(contest('5', ...OPEN));
    db().participants.push({ contestId: '5', userId: 9, status: 'approved' });
    setMembership('left', 'left');

    await press(2, 'join_5');
    assert.ok(!calls.some(c => c.method === 'getChatMember'));
    assert.deepEqual(db().participants.map(p => [p.userId, p.status]),
        [[9, 'approved'], [2, 'pending']]);

    await say(2, '/contests');
    assert.doesNotMatch(lastReply(), /Қалай қатысамын/);
    db().contests[0].autoCheck = true;
    await say(2, '/contests');
    assert.match(lastReply(), /Қалай қатысамын[^]*арнамызға жазыл[^]*Кемінде 3 ойын/);
});

test('баптаулар боттың арнада админ екенін көрсетеді', async () => {
    setMembership('administrator', 'Bad Request: member list is inaccessible');
    await press(ADMIN, 'admin_settings');
    assert.match(lastReply(), /Арнаны тексеру: ❌/);

    setMembership('administrator', 'administrator');
    await press(ADMIN, 'admin_settings');
    assert.match(lastReply(), /Арнаны тексеру: ✅/);
});

test('конкурсты өзгерту және өшіру', async () => {
    db().contests.push(contest('7', ...FUTURE), contest('8', ...FUTURE));
    db().participants.push({ contestId: '8', userId: 4, status: 'pending' });

    await press(ADMIN, 'editfield_name_7');
    app = loadBot();
    await say(ADMIN, 'Жаңа атау');
    assert.equal(db().contests[0].name, 'Жаңа атау');

    await press(ADMIN, 'confirmdelete_7');
    await press(ADMIN, 'confirmdelete_8');
    assert.deepEqual(db().contests.map(c => c.id), ['8'],
        'қатысушысы бар конкурс өшірілмейді');
});

test('белсенділік: шек жоқ, спам мен бот есептелмейді', async () => {
    const chat = { id: GROUP, type: 'supergroup' };
    const base = Math.floor(Date.parse('2026-11-29T08:00:00Z') / 1000);
    const write = (text, at, extra) =>
        say(50, text, { chat, date: base + at, ...extra });

    for (let i = 0; i < 30; i++) await write('сөз номер ' + i, i * 5);
    assert.deepEqual(db().activity[50],
        { total: 30, today: 30, date: '2026-11-29' });

    await write('сөз номер 28', 200);
    await write('жылдам бір', 210);
    await write('жылдам екі', 211);
    await write('сілтеме https://x.com', 220);
    await write('12345', 230);
    await write('бот жазды', 240, { isBot: true });
    await say(50, 'басқа топ', { chat: { id: -1, type: 'supergroup' } });
    assert.equal(db().activity[50].total, 31);

    // Ақтау уақытымен 00:00 = 19:00 UTC
    await write('жаңа күн', 11 * 3600);
    assert.deepEqual(db().activity[50],
        { total: 32, today: 1, date: '2026-11-30' });
    assert.equal(db().keepMe, 'ескі дерек');
    assert.equal(replies().length, 0);

    await press(ADMIN, 'admin_spam');
    assert.match(lastReply(), /Күндік шектеу: жоқ/);
});

test('реферал ережелері', async () => {
    store.users.push({ telegram_id: '70' }, { telegram_id: '71' });

    await say(2, '/start ref_2');
    await say(3, '/start ref_1');
    await say(3, '/start ref_2');
    await say(4, '/start ref_12345');
    await say(70, '/start ref_1');
    await say(5, '/start ref_71');

    assert.deepEqual(
        db().referrals.map(r => [r.inviterId, r.invitedId]),
        [['1', '3'], ['71', '5']]
    );

    db().referrals[1].inviterId = '1';
    db().referrals[1].status = 'approved';
    await say(1, '/invite');
    assert.match(lastReply(), /Шақырылғандар: 2/);
    assert.match(lastReply(), /Расталған: 1/);
    assert.match(lastReply(), /Күтіп тұр: 1/);
});

test('рефералды тексеру: 24 сағаттан кейін расталады, қате тоқтатпайды', async () => {
    db().referrals.push({ inviterId: '1', invitedId: '3', status: 'pending' });
    telegram = async method => {
        if (method === 'getChatMember') return { status: 'member' };
    };

    await app.checkReferrals();
    assert.equal(db().referrals[0].status, 'pending');
    const seen = db().referrals[0].firstSeenInGroup -= 25 * 3600000;

    telegram = async method => {
        if (method === 'getChatMember') throw new Error('network');
    };
    await app.checkReferrals();
    assert.equal(db().referrals[0].firstSeenInGroup, seen);

    telegram = async method => {
        if (method === 'getChatMember') return { status: 'member' };
    };
    await app.checkReferrals();
    assert.equal(db().referrals[0].status, 'approved');

    faults.reads = 3;
    await app.checkReferrals();
});

test('пайдаланушы бөлімдері жауап береді, баланстар бөлек көрсетіледі', async () => {
    for (const text of ['🎁 Күнделікті сыйлық', '🎉 Тегін конкурстар',
        '🎁 Тегін конкурстар',
        '🎮 Ойын чаттары', '📊 Белсенділігім', '👥 Достарды шақыру',
        '🪙 Токендерім', '👤 Профилім', '🏆 Жеңімпаздар',
        '🌐 Ресми сайт', '💬 Админмен байланысу']) {
        calls = [];
        await say(1, text);
        assert.equal(replies().length, 1, text);
        assert.doesNotMatch(lastReply(), /Қате шықты/, text);

        const { entities } = calls.find(c => c.method === 'sendMessage').payload;
        assert.deepEqual([entities?.[0].type, entities?.[0].offset],
            ['bold', 0], text + ': тақырыбы қалың болуы керек');
    }

    await say(1, '/tokens');
    assert.match(lastReply(), /Негізгі токен: 0/);
    assert.match(lastReply(), /Косметикалық токен: 15/);
    await say(1, '/profile');
    assert.match(lastReply(), /Косметикалық токен: 15/);
});

test('кіру кілті: тек хэші сақталады, топта берілмейді', async () => {
    await say(1, '/login', { chat: { id: GROUP, type: 'supergroup' } });
    assert.equal(store.login_keys.length, 0);

    await say(1, '🔑 Сайтқа кіру');
    const key = lastReply().match(/IBX-[A-F0-9]{32}/)[0];
    const row = store.login_keys[0];

    assert.equal(row.key_hash, require('node:crypto')
        .createHash('sha256').update(key).digest('hex'));
    assert.ok(!JSON.stringify(row).includes(key));
    assert.equal(row.used, false);
    const ms = Date.parse(row.expires_at) - Date.parse(row.created_at);
    assert.ok(Math.abs(ms - 300000) < 1000);
});

test('батырма түстері дұрыс, мәтін қатары ├ └ белгілерімен шығады', async () => {
    const styles = () => Object.fromEntries(
        calls.filter(c => c.method === 'sendMessage').at(-1)
            .payload.reply_markup.inline_keyboard.flat()
            .map(b => [b.text, b.style])
    );

    await say(1, '/start');
    const menu = calls.at(-1).payload.reply_markup.keyboard.flat();
    assert.equal(menu.length, 11);
    assert.deepEqual(
        menu.filter(b => b.style).map(b => [b.text, b.style]),
        [['Сайтқа кіру', 'primary'], ['Күнделікті сыйлық', 'success']]
    );

    db().contests.push(contest('5', ...OPEN));
    db().participants.push({ contestId: '5', userId: 4, status: 'pending' });
    await say(1, '/contests');
    assert.equal(styles()['Қатысу'], 'success');
    await press(ADMIN, 'review_5');
    assert.equal(styles()['✅ Растау'], 'success');
    assert.equal(styles()['❌ Қабылдамау'], 'danger');
    await press(ADMIN, 'deletecontest_5');
    assert.equal(styles()['Иә, өшіру'], 'danger');

    await say(1, '/profile');
    assert.match(lastReply(),
        /Жетістіктерім\n├ Белсенділік ұпайы: 0\n├ [^\n]+\n└ Косметикалық/);
});

test('арнайы таңбалар өзгермейді, кілт көшіруге ыңғайлы', async () => {
    const name = '<b>Алмаз</b> _100_ *x* [сілтеме](a) & 👑';

    db().contests.push({ ...contest('5', ...OPEN), name });
    await say(1, '🎁 Тегін конкурстар');

    const { text, entities } = calls.at(-1).payload;
    assert.ok(text.startsWith(`🎉 ${name}\n`));
    assert.equal(text.slice(0, entities[0].length), `🎉 ${name}`);
    assert.match(text, /🟢 Қатысу ашық/);

    await say(1, '/login');
    const login = calls.at(-1).payload;
    const key = login.entities.find(e => e.type === 'code');
    assert.match(login.text.slice(key.offset, key.offset + key.length),
        /^IBX-[A-F0-9]{32}$/);
});

test('Telegram не батырма қатесі ботты тоқтатпайды', async () => {
    telegram = async method => {
        if (method === 'answerCallbackQuery') throw new Error('too old');
    };
    await press(ADMIN, 'admin_stats');
    assert.match(lastReply(), /Статистика/);

    telegram = async () => { throw new Error('bot was blocked'); };
    await say(2, '/start');
    await say(2, '🌐 Ресми сайт');
    await press(2, 'белгісіз');

    telegram = async () => undefined;
    calls = [];
    await press(2, 'белгісіз');
    assert.match(calls[0].payload.text, /ескірген/);
});

test('409 шықса, бот қайта қосылады және хабарламаларды өшірмейді', async () => {
    const { TelegramError } = require('telegraf');
    let polls = 0;

    telegram = async method => {
        if (method === 'deleteWebhook') return true;
        if (method !== 'getUpdates') return undefined;

        polls++;

        if (polls === 1) {
            throw new TelegramError({
                error_code: 409, description: 'Conflict'
            });
        }

        if (polls === 2) return [textUpdate(2, '/start')];

        await wait(20);
        return [];
    };

    assert.equal(app.isPollingHealthy(), false);
    app.runBot();

    for (let i = 0; i < 300 && replies().length === 0; i++) await wait(20);

    assert.ok(polls >= 2);
    assert.equal(app.isPollingHealthy(), true);
    assert.match(lastReply(), /қош келдің/);
    assert.ok(calls.filter(c => c.method === 'deleteWebhook')
        .every(c => c.payload.drop_pending_updates === false));
});
