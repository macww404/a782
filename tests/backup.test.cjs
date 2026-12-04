// Шифрланған сақтық көшірме: тек админ, құпия дерек ашылмайды, қалпына келтіруге жарайды
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const { execFileSync } = require("child_process");
const { ROOT, workspace, start, readData } = require("./support/server.cjs");
const backup = require("../lib/backup");

const PASS = "very-long-test-passphrase";
const TOOL = path.join(ROOT, "scripts", "backup-tool.cjs");
const PRELOAD = path.join(__dirname, "support", "preload.cjs");
const owner = { email: "owner@gmail.com", password: "owner-pass-1", nick: "Owner" };
const member = { email: "member@example.com", password: "member-pass-1", nick: "Member" };

async function adminSite() {
  const dir = workspace();
  let s = await start(dir);
  await s.call("POST", "/api/register", owner);
  const m = await s.call("POST", "/api/register", member);
  await s.call("POST", "/api/vip/trial", {}, s.auth(m.body.token));
  await s.stop();
  s = await start(dir, { ADMIN_EMAIL: "owner@gmail.com", ADMIN_PIN: "123456" });
  const o = s.auth((await s.call("POST", "/api/login", owner)).body.token);
  const pin = await s.call("POST", "/api/admin/login", { pin: "123456" }, o);
  return { s, dir, admin: { ...o, "x-admin-token": pin.body.token }, memberToken: m.body.token };
}

const tool = (args, env = {}) => execFileSync(process.execPath, [TOOL, ...args], {
  env: { PATH: process.env.PATH, A782_BACKUP_PASSPHRASE: PASS, ...env }, encoding: "utf8", stdio: "pipe"
});

test("көшірмені тек админ ала алады, әлсіз құпия сөз қабылданбайды", async () => {
  const { s, admin, memberToken } = await adminSite();
  try {
    assert.equal((await s.call("POST", "/api/admin/backup", { passphrase: PASS })).status, 403);
    assert.equal((await s.call("POST", "/api/admin/backup", { passphrase: PASS }, s.auth(memberToken))).status, 403);
    assert.equal((await s.call("POST", "/api/admin/backup", { passphrase: "short" }, admin)).status, 400);
    assert.equal((await s.call("POST", "/api/admin/backup", {}, admin)).status, 400);
    assert.equal((await s.call("POST", "/api/admin/backup", { passphrase: PASS }, admin)).status, 200);
  } finally { await s.stop(); }
});

test("файлда ашық дерек жоқ, сессиялар кірмейді, бұрыс құпия сөз не өзгерген файл ашылмайды", async () => {
  const { s, dir, admin } = await adminSite();
  try {
    const { body } = await s.call("POST", "/api/admin/backup", { passphrase: PASS }, admin);
    const text = JSON.stringify(body.file);
    const live = readData(dir);
    for (const secret of [owner.email, member.email, live.users[0].pass, live.users[0].salt, ...Object.keys(live.sessions)]) {
      assert.ok(!text.includes(secret), "файлда ашық мәтін жоқ");
    }
    assert.deepEqual(Object.keys(body.file).sort(), ["cipher", "createdAt", "data", "format", "iv", "kdf", "tag", "version"]);
    const opened = backup.openBackup(body.file, PASS);
    assert.deepEqual(opened.sessions, {}, "сессиялар көшірмеге кірмейді");
    assert.equal(opened.users.length, 2);
    assert.throws(() => backup.openBackup(body.file, PASS + "x"), /wrong_passphrase/);
    const tampered = { ...body.file, data: body.file.data.slice(0, -4) + (body.file.data.endsWith("AAAA") ? "BBBB" : "AAAA") };
    assert.throws(() => backup.openBackup(tampered, PASS), /wrong_passphrase_or_damaged/);
    assert.throws(() => backup.openBackup({ ...body.file, version: 9 }, PASS), /unknown_backup_format/);
    assert.ok(Object.keys(readData(dir).sessions).length >= 2, "көшірме жасау сайттағы сессияларды өшірмейді");
    for (let i = 2; i <= 5; i++) {
      assert.equal((await s.call("POST", "/api/admin/backup", { passphrase: PASS }, admin)).status, 200, i + "-көшірме");
    }
    assert.equal((await s.call("POST", "/api/admin/backup", { passphrase: PASS }, admin)).status, 429, "сағатына 5 рет");
  } finally { await s.stop(); }
});

test("көшірмені компьютерде тексеріп, жаңа серверде қалпына келтіруге болады", async () => {
  const { s, dir, admin } = await adminSite();
  const { body } = await s.call("POST", "/api/admin/backup", { passphrase: PASS }, admin);
  const before = readData(dir);
  await s.stop();
  const file = path.join(dir, "backup.json");
  fs.writeFileSync(file, JSON.stringify(body.file));
  assert.match(tool(["verify", file]), /users: 2/);
  assert.throws(() => tool(["verify", file], { A782_BACKUP_PASSPHRASE: "wrong-passphrase-123" }));

  const fresh = workspace();
  tool(["decrypt", file, path.join(fresh, "data.json")]);
  assert.throws(() => tool(["decrypt", file, path.join(fresh, "data.json")]), "бар файлдың үстінен жазбайды");
  const restored = await start(fresh);
  try {
    const login = await restored.call("POST", "/api/login", member);
    assert.equal(login.status, 200, "бұрынғы құпиясөзбен кіруге болады");
    assert.equal(login.body.user.vip.tier, "VIP-FREE", "VIP сақталды");
    const after = readData(fresh);
    for (const k of ["users", "orders", "games", "giveaways", "vipPlans"]) {
      assert.deepEqual(after[k], before[k], k + " өзгермеді");
    }
  } finally { await restored.stop(); }
});

test("JSONBin-ді қалпына келтіру алдымен қазіргі деректі сақтайды", async () => {
  const { s, dir, admin } = await adminSite();
  const { body } = await s.call("POST", "/api/admin/backup", { passphrase: PASS }, admin);
  await s.stop();
  const file = path.join(dir, "backup.json");
  fs.writeFileSync(file, JSON.stringify(body.file));
  const binDir = workspace();
  const broken = { owner: { name: "x" }, users: [] };
  fs.writeFileSync(path.join(binDir, "jsonbin.json"), JSON.stringify(broken));
  const env = { STUB_DIR: binDir, JSONBIN_ID: "bin", JSONBIN_KEY: "key", NODE_OPTIONS: "-r " + PRELOAD };
  assert.throws(() => tool(["restore-jsonbin", file], env), "--confirm керек");
  const out = execFileSync(process.execPath, [TOOL, "restore-jsonbin", file, "--confirm"], {
    cwd: binDir, env: { PATH: process.env.PATH, A782_BACKUP_PASSPHRASE: PASS, ...env }, encoding: "utf8"
  });
  assert.match(out, /қалпына келтірілді/);
  assert.equal(JSON.parse(fs.readFileSync(path.join(binDir, "jsonbin.json"), "utf8")).users.length, 2);
  const safety = fs.readdirSync(binDir).find(f => f.startsWith("jsonbin-before-restore-"));
  assert.ok(safety, "бұрынғы дерек сақталды");
  assert.deepEqual(backup.openBackup(JSON.parse(fs.readFileSync(path.join(binDir, safety), "utf8")), PASS).users, []);
});
