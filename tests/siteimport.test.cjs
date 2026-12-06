// JSONBin көшірмесінен Supabase-ке импорт (scripts/site-import.cjs) және сайт суреттері Storage-те.
// Нақты SQL жергілікті PostgreSQL-де, Storage — жергілікті stub. Деректер ойдан шығарылған.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const zlib = require("zlib");
const { execFileSync } = require("child_process");
const { ROOT, workspace, start } = require("./support/server.cjs");
const pg = require("./support/pg-supabase.cjs");
const backup = require("../lib/backup");

const DB = "a782_site_import_test";
const ready = pg.setupDb(DB, ROOT);
const sql = pg.sqlFor(DB);
const opts = { skip: ready ? false : "жергілікті PostgreSQL жоқ (127.0.0.1:54329)" };
const one = q => { const r = sql(q); if (r.error) throw new Error(r.error.code + " " + r.error.message); return r.out; };
const PASS = "test-passphrase-12345";
const SUPA = "https://abcdefghijklmnopqrst.supabase.co";
const TOOL = path.join(ROOT, "scripts", "site-import.cjs");
const PRELOAD = path.join(ROOT, "tests", "support", "preload.cjs");

function png(w, h) {
  const chunk = (type, data) => {
    const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
    const td = Buffer.concat([Buffer.from(type), data]); const crc = Buffer.alloc(4); crc.writeUInt32BE(zlib.crc32(td) >>> 0);
    return Buffer.concat([len, td, crc]);
  };
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 2;
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk("IHDR", ihdr), chunk("IDAT", zlib.deflateSync(Buffer.alloc((w * 3 + 1) * h))), chunk("IEND", Buffer.alloc(0))]);
}
const dataUrl = buf => "data:image/png;base64," + buf.toString("base64");

let dir, doc, file;
function tool(args, extra = {}) {
  try {
    return { code: 0, out: execFileSync(process.execPath, ["-r", PRELOAD, TOOL, ...args], {
      env: { PATH: process.env.PATH, STUB_DIR: dir, PG_TEST_DB: DB, SUPABASE_URL: SUPA, SUPABASE_SECRET_KEY: "local-test-key", A782_BACKUP_PASSPHRASE: PASS, ...extra },
      encoding: "utf8" }) };
  } catch (e) { return { code: e.status, out: String(e.stdout || "") + String(e.stderr || "") }; }
}
const writeBackup = (name, data, pass = PASS) => { const f = path.join(dir, name); fs.writeFileSync(f, JSON.stringify(backup.createBackup(data, pass))); return f; };

test.before(async () => {
  if (!ready) return;
  dir = workspace();
  const s = await start(dir);
  for (const n of [1, 2]) assert.equal((await s.call("POST", "/api/register", { email: `imp${n}@example.com`, password: "test-pass-" + n, nick: "Imp" + n })).status, 200);
  await s.stop();
  doc = JSON.parse(fs.readFileSync(path.join(dir, "data.json"), "utf8"));
  fs.rmSync(path.join(dir, "data.json"));
  doc.users[0].avatar = dataUrl(png(64, 64));
  doc.users[1].telegramId = 999999990000601;
  doc.users[1].email = "tg999999990000601@telegram.invalid";
  doc.orders = [{ id: "ORD-2", userId: doc.users[1].id, total: 0 }, { id: "ORD-1", userId: doc.users[0].id, total: 500 }];
  doc.spinReceipts = { [doc.users[0].id + ":rq-aaaaaaaaaaaaaaaa"]: { index: 0, winId: "w1" } };
  file = writeBackup("jsonbin-test.json", doc);
});
test.after(() => { if (ready) pg.dropDb(DB); });

test("plan: тек тексереді, ештеңе жазбайды, жеке дерек шығармайды", opts, () => {
  const r = tool(["plan", file]);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /PLAN: ештеңе жазылған жоқ/);
  assert.match(r.out, /ішкі суреттер: 1 /);
  assert.ok(!r.out.includes("imp1@example.com") && !r.out.includes("999999990000601") && !r.out.includes("base64"), "жеке дерек шықпайды");
  assert.equal(one("select count(*) from public.site_users"), "0");
  assert.ok(!fs.existsSync(path.join(dir, "storage.json")), "сурет жүктелмеді");
});

test("apply: --confirm-сіз және қате құпия сөзбен тоқтайды", opts, () => {
  assert.notEqual(tool(["apply", file]).code, 0);
  const wrong = tool(["apply", file, "--confirm"], { A782_BACKUP_PASSPHRASE: "wrong-passphrase-123" });
  assert.notEqual(wrong.code, 0);
  assert.equal(one("select count(*) from public.site_users"), "0");
});

test("apply: импорт, сурет Storage-те, дерекқорда data:image жоқ, тәуелсіз тексеру өтті", opts, () => {
  const r = tool(["apply", file, "--confirm"]);
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Импорт расталды/);
  assert.equal(one("select count(*) from public.site_users"), "2");
  assert.equal(one("select count(*) from public.site_users where doc::text like '%data:image%'"), "0");
  const url = one(`select doc ->> 'avatar' from public.site_users where legacy_id = '${doc.users[0].id}'`);
  assert.match(url, new RegExp("^" + SUPA + "/storage/v1/object/public/site-media/users/" + doc.users[0].id + "/[a-f0-9]{40}\\.png$"));
  const stored = JSON.parse(fs.readFileSync(path.join(dir, "storage.json"), "utf8"));
  assert.equal(Object.keys(stored).length, 1);
  assert.equal(one(`select a.telegram_id from public.site_users s join public.accounts a on a.id = s.account_id where s.legacy_id = '${doc.users[1].id}'`), "999999990000601");
  assert.equal(one("select count(*) from public.site_sessions"), "0", "ескі сессиялар көшірілмеді");
  assert.equal(one("select (counts ->> 'orders')::int from public.site_import_manifest"), "2");
});

test("apply қайта: өзгеріссіз (бұрын импортталған), тірі деректер салыстырылмайды; басқа көшірме Storage-ке жүктемей тоқтайды", opts, () => {
  const again = tool(["apply", file, "--confirm"]);
  assert.equal(again.code, 0, again.out);
  assert.match(again.out, /already_imported/);
  assert.match(again.out, /салыстыру жасалмады/);
  assert.equal(one("select count(*) from public.site_users"), "2");
  assert.match(tool(["plan", file]).out, /осы көшірме бұрын импортталған/);
  const other = structuredClone(doc); other.users[1].nick = "Changed";
  const otherFile = writeBackup("jsonbin-other.json", other);
  const pl = tool(["plan", otherFile]);
  assert.equal(pl.code, 4, "plan: басқа көшірме → R4-ке өтпеу белгісі");
  assert.match(pl.out, /БАСҚА көшірме импортталған/);
  const r = tool(["apply", otherFile, "--confirm"]);
  assert.notEqual(r.code, 0);
  assert.match(r.out, /Басқа көшірме бұрын импортталған — ештеңе жазылмады/);
  assert.equal(one(`select doc ->> 'nick' from public.site_users where legacy_id = '${doc.users[1].id}'`), "Imp2");
});

test("Сайт: импортталған аккаунтпен кіру; жаңа аватар Storage-ке, дерекқорға тек сілтеме; жарамсыз сурет 400", opts, async () => {
  const s = await start(dir, { SITE_STORE: "", SUPABASE_URL: SUPA, SUPABASE_SECRET_KEY: "local-test-key", PG_TEST_DB: DB });
  try {
    const login = await s.call("POST", "/api/login", { email: "imp1@example.com", password: "test-pass-1" });
    assert.equal(login.status, 200, "құпия сөз сақталған");
    assert.match(login.body.user.avatar, /^https:\/\/.*\/site-media\//);
    const a = await s.call("PUT", "/api/me", { avatar: dataUrl(png(96, 96)) }, s.auth(login.body.token));
    assert.equal(a.status, 200, JSON.stringify(a.body));
    assert.match(a.body.user.avatar, /^https:\/\/abcdefghijklmnopqrst\.supabase\.co\/storage\/v1\/object\/public\/site-media\/users\//);
    assert.equal(one("select count(*) from public.site_users where doc::text like '%data:image%'"), "0");
    assert.equal(Object.keys(JSON.parse(fs.readFileSync(path.join(dir, "storage.json"), "utf8"))).length, 2);
    const bad = await s.call("PUT", "/api/me", { avatar: "data:image/png;base64," + Buffer.from("not an image").toString("base64") }, s.auth(login.body.token));
    assert.equal(bad.status, 400);
    fs.writeFileSync(path.join(dir, "storage-upload-fail"), "");
    try {
      const down = await s.call("PUT", "/api/me", { avatar: dataUrl(png(80, 80)), bio: "сақталмауы керек" }, s.auth(login.body.token));
      assert.equal(down.status, 503, "Storage істен шықса — тек осы сұраныс қате");
      assert.notEqual(one("select doc ->> 'bio' from public.site_users where email = 'imp1@example.com'"), "сақталмауы керек");
    } finally { fs.rmSync(path.join(dir, "storage-upload-fail"), { force: true }); }
    assert.equal((await s.call("PUT", "/api/me", { bio: "қайта істейді" }, s.auth(login.body.token))).status, 200);
  } finally { await s.stop(); }
});

test("Кері экспорт + кері қайтару репетициясы: b8e82d8 сервері экспортпен іске қосылады, Supabase-тегі жаңа деректер жоғалмайды", opts, async () => {
  const out = path.join(dir, "export.json");
  const r = execFileSync(process.execPath, ["-r", PRELOAD, path.join(ROOT, "scripts", "site-export.cjs"), out], {
    env: { PATH: process.env.PATH, STUB_DIR: dir, PG_TEST_DB: DB, SUPABASE_URL: SUPA, SUPABASE_SECRET_KEY: "local-test-key", A782_BACKUP_PASSPHRASE: PASS }, encoding: "utf8" });
  assert.match(r, /сыяды/);
  assert.ok(!r.includes("imp1@example.com"), "жеке дерек шықпайды");
  assert.equal((fs.statSync(out).mode & 0o777).toString(8), "600");
  const exported = backup.openBackup(JSON.parse(fs.readFileSync(out, "utf8")), PASS);
  assert.equal(exported.users.length, 2);
  assert.equal(exported.users.find(u => u.email === "imp1@example.com").bio, "қайта істейді", "импорттан кейінгі жаңа дерек экспортта");
  // b8e82d8 (қазіргі production коды) — файл режимінде экспортталған деректермен
  const old = fs.mkdtempSync(path.join(require("os").tmpdir(), "a782-old-"));
  try {
    execFileSync("/bin/sh", ["-c", `git -C "${ROOT}" archive b8e82d8 | tar -x -C "${old}"`]);
    fs.symlinkSync(path.join(ROOT, "node_modules"), path.join(old, "node_modules"));
    fs.writeFileSync(path.join(old, "data.json"), JSON.stringify(exported));
    const s = await start(old, { SITE_STORE: "", JSONBIN_ID: "", JSONBIN_KEY: "" });
    try {
      const login = await s.call("POST", "/api/login", { email: "imp1@example.com", password: "test-pass-1" });
      assert.equal(login.status, 200, "ескі серверде сол құпия сөзбен кіру");
      assert.match(login.body.user.avatar, /^https:\/\/.*site-media/, "аватар сілтемесі ескі серверде жарамды");
      assert.equal(login.body.user.bio, "қайта істейді");
      assert.equal((await s.call("POST", "/api/login", { email: "tg999999990000601@telegram.invalid", password: "x" })).status, 401);
    } finally { await s.stop(); }
  } finally { fs.rmSync(old, { recursive: true, force: true }); }
});
