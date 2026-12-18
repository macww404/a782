// «Гильдия ашу» (кез келген пайдаланушы): жалған бот пен жалған Supabase.
// Telegraf та, дерекқор да керек емес — модульдің қадамдары мен тексерістері ғана тексеріледі.
'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const setup = require('../guild-create');

const OWNER = 999;
const GAMES = [{ slug: 'free-fire', name: 'Free Fire' }, { slug: 'pubg', name: 'PUBG Mobile' }];

function world({ accounts = {}, createError = null } = {}) {
    const sent = [];
    const created = [];
    const actions = [];
    const texts = [];
    const bot = {
        action: (re, fn) => actions.push([re, fn]),
        on: (kind, fn) => { assert.equal(kind, 'text'); texts.push(fn); },
        telegram: { sendMessage: async (chat, text, extra) => { sent.push({ chat, text, extra }); } }
    };
    const Markup = {
        button: { callback: (text, data) => ({ text, callback_data: data }) },
        inlineKeyboard: rows => ({ reply_markup: { inline_keyboard: rows } })
    };
    const supabase = {
        rpc: async (name, args) => {
            if (name === 'a782_game_list') return { data: GAMES, error: null };
            if (name === 'a782_admin_account_by_telegram') return { data: accounts[args.p_telegram_id] || null, error: null };
            if (name === 'a782_create_guild') {
                if (createError) return { data: null, error: { message: createError, code: '23505' } };
                created.push(args);
                return { data: '00000000-0000-4000-8000-000000000001', error: null };
            }
            throw new Error('unexpected rpc ' + name);
        }
    };
    const gc = setup({ bot, supabase, Markup, ownerTelegramId: () => String(OWNER), isMenuText: t => t === 'Профилім', log: { error() {} } });

    const ctxFor = (id, extra = {}, type = 'private') => ({
        from: { id, first_name: 'U' + id },
        chat: { id, type },
        reply: async (text, markup) => { sent.push({ chat: id, text, extra: markup }); },
        answerCbQuery: async () => {},
        ...extra
    });
    const press = async (id, data) => {
        for (const [re, fn] of actions) {
            const m = typeof re === 'string' ? (re === data ? [data] : null) : re.exec(data);
            if (m) return fn(ctxFor(id, { match: m, callbackQuery: { data } }));
        }
        throw new Error('no action for ' + data);
    };
    let passed = 0;
    const say = async (id, text) => {
        const ctx = ctxFor(id, { message: { text } });
        for (const fn of texts) await fn(ctx, async () => { passed++; });
    };
    const last = () => sent.at(-1);
    const buttons = () => (last()?.extra?.reply_markup?.inline_keyboard || []).flat().map(b => b.callback_data);
    const pick = prefix => buttons().find(d => d.startsWith(prefix));
    return { gc, sent, created, press, say, last, buttons, pick, ctxFor, passed: () => passed };
}

const ACTIVE = id => ({ id: 'acc-' + id, display_name: 'Player' + id, status: 'active', guilds: [] });

test('slug ұсынысы кирилл атауды латынға айналдырады', () => {
    assert.equal(setup.suggestSlug('Қыран FF'), 'qyran-ff');
    assert.equal(setup.suggestSlug('Red Line'), 'red-line');
    assert.equal(setup.suggestSlug('Ұлы Дала Team'), 'uly-dala-team');
    assert.equal(setup.suggestSlug('★★'), null);
    assert.equal(setup.suggestSlug('admin'), null); // сайттың жүйелік беті
});

test('кез келген тіркелген пайдаланушы гильдия ашады және басшы болады', async () => {
    const w = world({ accounts: { 111: ACTIVE(111) } });
    await w.gc.start(w.ctxFor(111));
    assert.match(w.last().text, /Ойынды таңдаңыз/);
    assert.deepEqual(w.buttons(), ['gc:g:free-fire', 'gc:g:pubg', 'gc:x']);
    await w.press(111, 'gc:g:free-fire');
    assert.match(w.last().text, /атауын жазыңыз/);
    await w.say(111, 'Қыран FF');
    assert.match(w.last().text, /qyran-ff/);
    await w.press(111, w.pick('gc:s:'));
    assert.match(w.last().text, /Басшы: сіз/);
    await w.press(111, w.pick('gc:ok:'));
    assert.equal(w.created.length, 1);
    const a = w.created[0];
    assert.equal(a.p_leader_telegram_id, 111);
    assert.equal(a.p_slug, 'qyran-ff');
    assert.equal(a.p_name, 'Қыран FF');
    assert.equal(a.p_game, 'Free Fire');
    assert.equal(a.p_actor, null);
    assert.match(w.sent.find(m => m.chat === 111 && /ашылды/.test(m.text)).text, /Сіз — басшысыз/);
    const toOwner = w.sent.find(m => m.chat === OWNER);
    assert.ok(toOwner, 'Owner-ге хабар кетеді');
    assert.deepEqual(toOwner.extra.reply_markup.inline_keyboard.flat().map(b => b.callback_data), ['ga:i:00000000-0000-4000-8000-000000000001']);
});

test('растау батырмасын екі рет басса, бір гильдия ғана ашылады', async () => {
    const w = world({ accounts: { 111: ACTIVE(111) } });
    await w.gc.start(w.ctxFor(111));
    await w.press(111, 'gc:g:pubg');
    await w.say(111, 'Red Line');
    await w.say(111, 'red-line-kz');
    const ok = w.pick('gc:ok:');
    await w.press(111, ok);
    await w.press(111, ok);
    assert.equal(w.created.length, 1);
    assert.match(w.last().text, /ескірген/);
});

test('сайтқа кірмеген адамға алдымен /login айтылады', async () => {
    const w = world();
    await w.gc.start(w.ctxFor(222));
    assert.match(w.last().text, /сайтқа Telegram арқылы кіріңіз/);
    assert.equal(w.created.length, 0);
});

test('бұғатталған аккаунт гильдия аша алмайды', async () => {
    const w = world({ accounts: { 333: { ...ACTIVE(333), status: 'banned' } } });
    await w.gc.start(w.ctxFor(333));
    assert.match(w.last().text, /бұғатталған/);
});

test('бір ойында гильдиясы бар адамға ол ойын ұсынылмайды', async () => {
    const w = world({ accounts: { 111: { ...ACTIVE(111), guilds: [{ guild: 'X', game: 'Free Fire', role: 'member' }] } } });
    await w.gc.start(w.ctxFor(111));
    assert.deepEqual(w.buttons(), ['gc:g:pubg', 'gc:x']);
});

test('slug ережелері және жүйелік атаулар', async () => {
    const w = world({ accounts: { 111: ACTIVE(111) } });
    await w.gc.start(w.ctxFor(111));
    await w.press(111, 'gc:g:free-fire');
    await w.say(111, 'X');
    assert.match(w.last().text, /2–60/);
    await w.say(111, '★★★');
    assert.doesNotMatch(w.last().text, /ұсынысты/); // жарамды ұсыныс жоқ
    await w.say(111, 'Bad Slug!');
    assert.match(w.last().text, /Slug дұрыс емес/);
    await w.say(111, 'admin');
    assert.match(w.last().text, /жүйелік/);
});

test('бос емес атау түсінікті қатемен жауап береді', async () => {
    const w = world({ accounts: { 111: ACTIVE(111) }, createError: 'duplicate key value violates unique constraint "guilds_name_lower_key"' });
    await w.gc.start(w.ctxFor(111));
    await w.press(111, 'gc:g:free-fire');
    await w.say(111, 'Taken');
    await w.say(111, 'taken-ff');
    await w.press(111, w.pick('gc:ok:'));
    assert.match(w.last().text, /Бұл атаумен гильдия бар/);
});

test('/cancel пен мәзір батырмасы қадамды тоқтатады; топта жұмыс істемейді', async () => {
    const w = world({ accounts: { 111: ACTIVE(111) } });
    await w.gc.start(w.ctxFor(111));
    await w.press(111, 'gc:g:free-fire');
    await w.say(111, '/cancel');
    assert.match(w.last().text, /тоқтатылды/);
    assert.equal(w.gc.states.size, 0);

    await w.press(111, 'gc:g:free-fire');
    await w.say(111, 'Профилім');
    assert.equal(w.gc.states.size, 0);
    assert.equal(w.passed(), 1); // мәзір батырмасы өз бөліміне өтеді

    await w.gc.start(w.ctxFor(111, {}, 'group'));
    assert.match(w.last().text, /жеке чатта/);
});
