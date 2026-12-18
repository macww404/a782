// «Гильдияларды басқару» модулі: нақты SQL (жергілікті PostgreSQL, 1–4-кезең), жалған Telegram.
// Нақты Supabase-ке де, Telegram-ға да қосылмайды. PostgreSQL болмаса — тест өткізіліп жіберіледі.
'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');

const DEV = process.env.A782_DEV || path.join(os.homedir(), 'index', 'a782-dev');
const DB = 'a782_bot_guild_admin_test';
const ADMIN = 999;
const STRANGER = 555;

let pg = null;
try { pg = require(path.join(DEV, 'tests', 'support', 'pg-supabase.cjs')); } catch { pg = null; }
const ready = !!pg && pg.setupDb(DB, DEV);
const opts = { skip: ready ? false : 'жергілікті PostgreSQL не a782-dev жоқ' };
const sql = ready ? q => { const r = pg.sqlFor(DB)(q); if (r.error) throw new Error(r.error.code + ' ' + r.error.message); return r.out; } : null;

const { Telegraf, Telegram, Markup } = require('telegraf');
let calls = [];
let sendFails = false;
Telegram.prototype.callApi = async function (method, payload) {
    calls.push({ method, payload });
    if (method === 'getMe') return { id: 1, is_bot: true, username: 'ibutux_bot' };
    if (method === 'sendMessage' && sendFails) throw new Error('Telegram 403');
    return method === 'sendMessage' ? { message_id: calls.length, date: 0, chat: { id: payload.chat_id }, text: payload.text } : true;
};

let bot, ga, uid = 1;
const users = { cand_user: '333' }; // username → telegram_id (боттың users кестесінің орнына)
const from = id => ({ id, is_bot: false, first_name: 'U' + id });
const press = (id, data) => bot.handleUpdate({ update_id: uid++, callback_query: { id: String(uid), from: from(id), chat_instance: '1', data, message: { message_id: 1, date: 0, chat: { id, type: 'private' } } } });
const say = (id, text) => bot.handleUpdate({ update_id: uid++, message: { message_id: uid, date: 0, chat: { id, type: 'private' }, from: from(id), text } });
const texts = () => calls.filter(c => c.method === 'sendMessage').map(c => c.payload.text);
const last = () => texts().at(-1) || '';
const buttons = () => {
    const m = calls.filter(c => c.method === 'sendMessage').at(-1);
    return (m?.payload?.reply_markup?.inline_keyboard || []).flat().map(b => b.callback_data);
};
const pick = prefix => buttons().find(d => d.startsWith(prefix)) || `${prefix}missing`;
const acc = tg => sql(`select id from public.accounts where telegram_id = ${tg}`);

let g1, g2, cup, reg2, fx;

test.before(() => {
    if (!ready) return;
    const stub = fs.mkdtempSync(path.join(os.tmpdir(), 'ga-test-'));
    process.env.STUB_DIR = stub;
    process.env.PG_TEST_DB = DB;
    sql(`insert into public.accounts (telegram_id, display_name) values (${ADMIN}, 'Owner'), (111, 'Leader One'), (222, 'Leader Two'), (333, 'Candidate')`);
    const mk = (slug, tg) => sql(`select public.a782_create_guild(null, '${slug}', '${slug.toUpperCase()}', 'Free Fire', '', '', '', ${tg}, 'L${tg}', 'тест')`);
    g1 = mk('ga-one', 111); g2 = mk('ga-two', 222);
    cup = sql(`select public.a782_admin_save_tournament(null, null, 'ga-cup', 'GA Cup', 'free-fire', '', '', '', 4, 1, 5, 0, null, null, '2031-01-01T10:00:00Z', null)`);
    sql(`select public.a782_admin_set_tournament_status(null, '${cup}', 'registration')`);
    reg2 = sql(`select (public.a782_register_guild('${acc(222)}', 'guild_leader', '${cup}', '${g2}'))::text`).replace(/^"|"$/g, '');
    bot = new Telegraf('1:test');
    bot.botInfo = { id: 1, is_bot: true, username: 'ibutux_bot' };
    ga = require('../guild-admin')({
        bot, Markup,
        // site_users: сайтқа тіркелгенін көрсету үшін нақты SQL (құқыққа әсер етпейді)
        supabase: pg.create({ from: t => t === 'site_users' ? { select: () => ({ eq: (c, v) => ({ limit: async () => ({
            data: /^[0-9a-f-]{36}$/.test(v) && Number(sql(`select count(*) from public.site_users where account_id = '${v}'`)) ? [{ legacy_id: 'x' }] : [], error: null }) }) }) } : null }),
        isAdmin: ctx => ctx.from?.id === ADMIN,
        ownerTelegramId: () => String(ADMIN),
        findTelegramIdByUsername: async u => users[u.toLowerCase()] || null,
        log: { error() {} }
    });
});
test.after(() => { if (ready) pg.dropDb(DB); });
test.beforeEach(() => { calls = []; sendFails = false; });

test('қарапайым пайдаланушы басқару мәзірін аша алмайды', opts, async () => {
    await press(STRANGER, 'ga_home');
    await press(STRANGER, `ga:ss:s:${g2}`);
    await press(STRANGER, 'ga:ps:abc');
    assert.equal(texts().length, 0, 'жауап хабары жоқ');
    assert.ok(calls.filter(c => c.method === 'answerCallbackQuery').every(c => c.payload.text === 'Рұқсат жоқ!'));
    assert.equal(sql(`select status from public.guilds where id = '${g2}'`), 'active');
    await press(ADMIN, 'ga_home');
    assert.ok(buttons().includes('ga:g:L') && buttons().includes('ga:log'));
});

test('лидер тағайындау: тіркелмеген → нұсқау, тіркелген → растау → құқықтар → DB', opts, async () => {
    await press(ADMIN, 'ga:g:L');
    assert.ok(buttons().includes('ga:G:L:free-fire'));
    await press(ADMIN, 'ga:G:L:free-fire');
    assert.ok(buttons().includes(`ga:L:${g1}`));
    await press(ADMIN, `ga:L:${g1}`);
    await say(ADMIN, '@ghost_user');
    assert.match(last(), /Аккаунт табылмады/);
    await say(STRANGER, '@cand_user'); // бөтен адамның мәтіні қадамға әсер етпейді
    await say(ADMIN, '@cand_user');
    assert.match(last(), /Telegram ID: 333/);
    assert.match(last(), /Username: @cand_user\nАты: .+\nTelegram ID: 333\nСайт: тіркелмеген/);
    await press(ADMIN, 'ga:lc');
    await press(ADMIN, pick('ga:pn:'));
    await press(ADMIN, pick('ga:pt:7:')); // tournaments
    await press(ADMIN, pick('ga:pt:9:')); // match_reports
    await press(ADMIN, pick('ga:ps:'));
    assert.match(last(), /басшысы болды/);
    assert.equal(sql(`select account_id from public.guild_members where guild_id = '${g1}' and role = 'leader'`), acc(333));
    assert.equal(sql(`select array_to_string(perms, ',') from public.guild_leader_permissions where guild_id = '${g1}'`), 'match_reports,tournaments');
    assert.equal(sql(`select public.a782_leader_can('${g1}', '${acc(111)}', 'tournaments')`), 'f', 'бұрынғы басшы бірден айырылды');
    assert.equal(sql(`select public.a782_leader_can('${g1}', '${acc(333)}', 'edit_logo')`), 'f');
    assert.equal(sql(`select count(*) from public.a782_notifications where kind = 'leader.assigned'`), '1');
});

test('лидер құқықтарын өзгерту аудитке жазылады', opts, async () => {
    const before = Number(sql(`select count(*) from public.audit_log where action = 'guild.leader_permissions'`));
    await press(ADMIN, `ga:P:${g1}`);
    const staleSave = pick('ga:ps:'); // g1 экранының ескі «Сақтау» батырмасы
    await press(ADMIN, `ga:P:${g2}`); // кейін басқа гильдия ашылды
    await press(ADMIN, staleSave);
    assert.match(last(), /ескірген/, 'ескі хабардағы батырма g2 құқығын сақтамайды');
    assert.equal(sql(`select count(*) from public.guild_leader_permissions where guild_id = '${g2}'`), '0');
    await press(ADMIN, `ga:P:${g1}`);
    await press(ADMIN, pick('ga:pa:'));
    const save = pick('ga:ps:');
    await press(ADMIN, save);
    assert.match(last(), /сақталды \(11\/11\)/);
    assert.equal(sql(`select public.a782_leader_can('${g1}', '${acc(333)}', 'edit_logo')`), 't');
    assert.equal(Number(sql(`select count(*) from public.audit_log where action = 'guild.leader_permissions'`)), before + 1);
    await press(ADMIN, save); // ескірген қадам
    assert.match(last(), /ескірген/);
});

test('турнир: өтінімді қабылдау, гильдия қосу, матч уақыты және нәтиже', opts, async () => {
    await press(ADMIN, `ga:tr:${cup}`);
    assert.ok(buttons().includes(`ga:rd:1:${reg2}`));
    await press(ADMIN, `ga:rd:1:${reg2}`);
    assert.equal(sql(`select status from public.tournament_registrations where id = '${reg2}'`), 'approved');
    await press(ADMIN, `ga:ta:${cup}`);
    const add = pick('ga:tg:');
    assert.ok(buttons().every(d => Buffer.byteLength(d) <= 64), 'барлық callback ≤ 64 байт');
    await press(ADMIN, add);
    assert.equal(sql(`select status from public.tournament_registrations where tournament_id = '${cup}' and guild_id = '${g1}'`), 'approved');
    sql(`select public.a782_admin_set_tournament_status(null, '${cup}', 'ongoing')`);
    fx = sql(`select public.a782_admin_create_fixture(null, '${cup}', '${g1}', '${g2}', '1-тур', '2031-01-01T12:00:00Z')`);
    await press(ADMIN, `ga:tf:${cup}`);
    assert.ok(buttons().includes(`ga:f:${fx}`));
    await press(ADMIN, `ga:ft:${fx}`);
    await say(ADMIN, '31.02.2031 18:30');
    assert.match(last(), /Формат/);
    await say(ADMIN, '20.12.2031 18:30');
    assert.match(last(), /20\.12\.2031 18:30/);
    assert.equal(sql(`select to_char(scheduled_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI') from public.tournament_fixtures where id = '${fx}'`), '2031-12-20 13:30');
    await press(ADMIN, `ga:fs:${fx}`);
    await say(ADMIN, '2:1');
    assert.ok(buttons().includes(`ga:fy:${fx}:2:1`));
    await press(STRANGER, `ga:fy:${fx}:2:1`);
    assert.equal(sql(`select status from public.tournament_fixtures where id = '${fx}'`), 'scheduled', 'бөтен адам растай алмайды');
    await press(ADMIN, `ga:fy:${fx}:2:1`);
    assert.equal(sql(`select status || ' ' || score_a || ':' || score_b from public.tournament_fixtures f join public.tournament_matches m on m.id = f.match_id where f.id = '${fx}'`), 'confirmed 2:1');
});

test('даулы матч: екі есеп сәйкес емес → Owner дәлелді қарап, себебімен шешеді; ескерту журналда', opts, async () => {
    const fx2 = sql(`select public.a782_admin_create_fixture(null, '${cup}', '${g1}', '${g2}', '2-тур', '2031-01-02T12:00:00Z')`);
    sql(`select public.a782_submit_fixture_report('${acc(333)}', 'guild_leader', '${fx2}', '${g1}', 2, 0, 'https://example.com/one.png', '', 'screenshot')`);
    sql(`select public.a782_submit_fixture_report('${acc(222)}', 'guild_leader', '${fx2}', '${g2}', 0, 3, 'https://example.com/two.mp4', 'біз жеңдік', 'video')`);
    assert.equal(sql(`select review from public.tournament_fixtures where id = '${fx2}'`), 'disputed');
    // Owner-ге Telegram хабары бір рет кетеді, «Қарау» батырмасымен
    calls = [];
    assert.equal(await ga.deliverOwnerAlerts(), 1);
    const om = calls.find(c => c.method === 'sendMessage');
    assert.equal(String(om.payload.chat_id), String(ADMIN));
    assert.match(om.payload.text, /ДАУЛЫ МАТЧ/);
    assert.ok(JSON.stringify(om.payload.reply_markup).includes(`ga:rv:${fx2}`));
    assert.equal(await ga.deliverOwnerAlerts(), 0, 'қайта жіберілмейді');
    await press(ADMIN, 'ga_home');
    assert.ok(buttons().includes('ga:rq'));
    await press(ADMIN, 'ga:rq');
    assert.ok(buttons().includes(`ga:rv:${fx2}`));
    await press(ADMIN, `ga:rv:${fx2}`);
    assert.match(last(), /ДАУЛЫ/);
    assert.match(last(), /2:0 \(скриншот\)/);
    assert.match(last(), /0:3 \(видео\)/);
    assert.match(last(), /себебін жазу міндетті/);
    assert.ok(buttons().every(d => Buffer.byteLength(d) <= 64), 'callback ≤ 64 байт');
    // ескі «растау» батырмасы даулы матчты өткізбейді
    await press(ADMIN, `ga:fy:${fx2}:2:0`);
    assert.match(last(), /даулы/);
    assert.equal(sql(`select status from public.tournament_fixtures where id = '${fx2}'`), 'scheduled');
    // ескерту: g2 жалған есеп жіберді
    await press(ADMIN, `ga:rs:${fx2}:b`);
    await press(ADMIN, `ga:rk:${fx2}:b:w`);
    await say(ADMIN, 'жоқ');
    assert.match(last(), /5–500/);
    await say(ADMIN, 'Видеода 0:3 есебі жоқ, скриншот 2:0 көрсетеді');
    await press(STRANGER, pick('ga:ry:'));
    assert.equal(sql(`select count(*) from public.guild_sanctions`), '0', 'бөтен адам раставайды');
    await press(ADMIN, pick('ga:ry:'));
    assert.equal(sql(`select kind from public.guild_sanctions where guild_id = '${g2}'`), 'warning');
    // шешім: себепсіз болмайды
    await press(ADMIN, `ga:rv:${fx2}`);
    await press(ADMIN, `ga:ra:${fx2}:2:0`);
    assert.match(last(), /себебін жазыңыз/);
    await say(ADMIN, 'ok');
    assert.match(last(), /3–500/);
    await say(ADMIN, 'Скриншот 2:0 нәтижесін анық көрсетеді');
    await press(ADMIN, pick('ga:ry:'));
    assert.match(last(), /2:0 бекітілді/);
    assert.equal(sql(`select f.status || ' ' || m.score_a || ':' || m.score_b from public.tournament_fixtures f join public.tournament_matches m on m.id = f.match_id where f.id = '${fx2}'`), 'confirmed 2:0');
    assert.equal(sql(`select count(*) from public.audit_log where action = 'fixture.review' and details->>'reason' like 'Скриншот%'`), '1');
    assert.equal(sql(`select count(*) from public.audit_log where action = 'tournament.sanction'`), '1');
    await press(ADMIN, 'ga:rq');
    assert.match(last(), /Тексеру күтетін матч жоқ/);
});

test('хабарландырулар жіберіледі, сәтсізі қайта кезекке қалады', opts, async () => {
    const pending = Number(sql(`select count(*) from public.a782_notifications where state = 'pending'`));
    assert.ok(pending >= 4, 'тағайындау, жаңа қарсылас, уақыт, нәтиже');
    sendFails = true;
    assert.equal(await ga.deliverNotifications(), 0);
    assert.equal(sql(`select count(*) from public.a782_notifications where state = 'sent'`), '0');
    sql(`update public.a782_notifications set next_at = now() where state = 'pending'`);
    calls = []; sendFails = false;
    const sent = await ga.deliverNotifications();
    assert.equal(sent, pending);
    assert.equal(sql(`select count(*) from public.a782_notifications where state <> 'sent'`), '0');
    assert.ok(texts().some(t => t.startsWith('👑')) && texts().some(t => t.startsWith('⏰')) && texts().some(t => t.startsWith('✅')));
    assert.ok(calls.filter(c => c.method === 'sendMessage').every(c => ['111', '222', '333'].includes(String(c.payload.chat_id))));
});

test('гильдия мәртебесі: тоқтату, мұрағат тек растаумен', opts, async () => {
    await press(ADMIN, `ga:ss:s:${g2}`);
    assert.equal(sql(`select status from public.guilds where id = '${g2}'`), 'suspended');
    await press(ADMIN, `ga:ss:x:${g2}`);
    assert.equal(sql(`select status from public.guilds where id = '${g2}'`), 'suspended', 'растаусыз мұрағатқа кетпейді');
    await press(ADMIN, `ga:sx:${g2}`);
    assert.equal(sql(`select status from public.guilds where id = '${g2}'`), 'archived');
    await press(ADMIN, 'ga:log');
    assert.match(last(), /guild\.leader_permissions/);
});

test('топтық чатта басқару ашылмайды (тек жеке чат)', opts, async () => {
    await bot.handleUpdate({ update_id: uid++, callback_query: { id: String(uid), from: from(ADMIN), chat_instance: '1', data: 'ga_home', message: { message_id: 1, date: 0, chat: { id: -100, type: 'supergroup' } } } });
    assert.equal(texts().length, 0, 'топқа мәзір жіберілмейді');
    assert.ok(calls.some(c => c.method === 'answerCallbackQuery' && c.payload.text === 'Тек ботпен жеке чатта'));
});

test('жүйелік slug (mine) бот арқылы гильдияға берілмейді', opts, async () => {
    await press(ADMIN, 'ga:g:add');
    const g = pick('ga:G:add:');
    await press(ADMIN, g);
    await say(ADMIN, 'Mine Guild');
    await say(ADMIN, 'mine');
    assert.match(last(), /жүйелік/);
    assert.equal(sql(`select count(*) from public.guilds where slug = 'mine'`), '0');
});
