#!/usr/bin/env node
// A782: JSONBin шифрланған көшірмесінен (backup-tool / jsonbin_backup.sh форматы) Supabase-ке БІР РЕТТІК импорт.
//
//   node scripts/site-import.cjs plan  <backup.json>   — тек тексеру: ештеңе жазылмайды (Supabase-тен тек күй оқылады)
//   node scripts/site-import.cjs apply <backup.json> --confirm
//
// Env: A782_BACKUP_PASSPHRASE (болмаса сұралады), SUPABASE_URL, SUPABASE_SECRET_KEY.
// * Ішкі суреттер (data:image) site-media-ға жүктеліп, сілтемемен ауыстырылады (жол = мазмұн SHA-256: қайталау қауіпсіз).
// * Импорт дерекқорда бір транзакция: соңында экспорт бастапқымен дәл салыстырылады; айырма болса — бәрі кері.
// * Қайта іске қосу қауіпсіз: сол көшірме → «бұрын импортталған» + қайта тексеру; басқа көшірме → тоқтайды.
// * Экранға тек сандар шығады: аттар, email, Telegram ID, хэштер, суреттер шықпайды.
"use strict";
const fs = require("fs");
const crypto = require("crypto");
const readline = require("readline");
const { createClient } = require("@supabase/supabase-js");
const backup = require("../lib/backup");
const images = require("../lib/siteimages");

const SPECIAL = new Set(["users", "orders", "giveaways", "spinReceipts", "sessions"]);

function ask(question) {
  return new Promise(resolve => {
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: true });
    rl._writeToOutput = text => { if (!rl._hidden) process.stdout.write(text); };
    rl.question(question, answer => { rl.close(); process.stdout.write("\n"); resolve(answer); });
    rl._hidden = true;
  });
}

// Кілт ретін тұрақтандырып салыстыру (jsonb кілттерді өз ретімен қайтарады)
const canon = v => Array.isArray(v) ? "[" + v.map(canon).join(",") + "]"
  : v && typeof v === "object" ? "{" + Object.keys(v).sort().map(k => JSON.stringify(k) + ":" + canon(v[k])).join(",") + "}"
  : JSON.stringify(v);

// Ішкі суреттерді табу: орны бойынша Storage папкасы
function collectImages(doc) {
  const found = [];
  const folderFor = p => {
    if (p[0] === "users" && typeof p[1] === "number") return "users/" + String(doc.users[p[1]]?.id || "unknown").replace(/[^A-Za-z0-9_-]/g, "").slice(0, 64);
    if (p[0] === "owner") return "owner";
    if (p[0] === "products") return "products";
    return "misc";
  };
  (function walk(v, p) {
    if (typeof v === "string") { if (images.isDataImage(v)) found.push({ path: p, folder: folderFor(p), value: v }); return; }
    if (Array.isArray(v)) return v.forEach((x, i) => walk(x, [...p, i]));
    if (v && typeof v === "object") for (const [k, x] of Object.entries(v)) walk(x, [...p, k]);
  })(doc, []);
  return found;
}
const setAt = (obj, p, value) => { let o = obj; for (const k of p.slice(0, -1)) o = o[k]; o[p[p.length - 1]] = value; };

function summary(doc) {
  const U = doc.users || [];
  return {
    users: U.length,
    telegram: U.filter(u => u.telegramId !== undefined && u.telegramId !== null && u.telegramId !== "").length,
    hashes: U.filter(u => typeof u.salt === "string" && typeof u.pass === "string").length,
    orders: (doc.orders || []).length,
    giveaways: (doc.giveaways || []).length,
    participants: (doc.giveaways || []).reduce((n, g) => n + (Array.isArray(g.participants) ? g.participants.length : 0), 0),
    wins: U.reduce((n, u) => n + (Array.isArray(u.wins) ? u.wins.length : 0), 0),
    codes: U.reduce((n, u) => n + Object.keys(u.codes || {}).length, 0),
    vip: U.filter(u => u.vip).length,
    spinReceipts: Object.keys(doc.spinReceipts || {}).length,
    settings: Object.keys(doc).filter(k => !SPECIAL.has(k)).length,
    sessionsSkipped: Object.keys(doc.sessions || {}).length
  };
}

async function main() {
  const [command, file, flag] = process.argv.slice(2);
  if (!["plan", "apply"].includes(command) || !file) {
    console.log("Қолдану: plan <backup.json> | apply <backup.json> --confirm");
    process.exit(2);
  }
  if (command === "apply" && flag !== "--confirm") throw new Error("apply үшін --confirm керек");
  const { SUPABASE_URL: url, SUPABASE_SECRET_KEY: key } = process.env;
  if (!url || !key) throw new Error("SUPABASE_URL және SUPABASE_SECRET_KEY керек");

  const encrypted = JSON.parse(fs.readFileSync(file, "utf8"));
  if (!process.env.A782_BACKUP_PASSPHRASE && process.env.A782_NO_PROMPT) throw new Error("құпия сөз берілмеген (қайта сұралмайды)");
  const pass = process.env.A782_BACKUP_PASSPHRASE || await ask("Көшірме құпия сөзі: ");
  const doc = backup.openBackup(encrypted, pass);
  if (!doc || typeof doc.owner !== "object" || !Array.isArray(doc.users)) throw new Error("A782 құжаты емес");
  const sourceSha = crypto.createHash("sha256").update(JSON.stringify(doc)).digest("hex");

  // Суреттер
  const found = collectImages(doc);
  const plans = found.map(f => ({ ...f, plan: images.planImage(f.value, f.folder) }));
  const bad = plans.filter(p => !p.plan.ok);
  const target = structuredClone(doc);
  for (const p of plans) if (p.plan.ok) setAt(target, p.path, images.publicUrl(url, p.plan.path));
  target.sessions = {}; // ескі сессиялар көшірілмейді (Owner шешімі)

  const s = summary(doc);
  console.log("== Көшірме: ашылды; SHA-256 (дерек) " + sourceSha.slice(0, 12) + "…");
  console.log(`  пайдаланушы ${s.users} (Telegram ${s.telegram}, хэш ${s.hashes}); тапсырыс ${s.orders}; конкурс ${s.giveaways} (қатысушы ${s.participants}); ұтыс ${s.wins}; купон ${s.codes}; VIP ${s.vip}; түбіртек ${s.spinReceipts}; баптау кілті ${s.settings}`);
  console.log(`  ескі сессиялар көшірілмейді: ${s.sessionsSkipped}`);
  console.log(`  ішкі суреттер: ${found.length} (${found.reduce((n, f) => n + f.value.length, 0)} таңба) → site-media; жарамсыз: ${bad.length}`);
  console.log(`  Supabase-ке түсетін құжат: ${Buffer.byteLength(JSON.stringify(target))} байт`);
  if (bad.length) throw new Error("Жарамсыз ішкі сурет бар (" + bad.map(b => b.plan.code).join(", ") + ") — импорт тоқтатылды");

  const supabase = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
  const state = await supabase.rpc("a782_site_load", {});
  if (state.error) throw new Error("Supabase күйі оқылмады: " + (state.error.code || "network"));
  console.log("== Supabase: " + (!state.data.imported ? "импорт әлі жасалмаған"
    : state.data.source_sha === sourceSha ? "осы көшірме бұрын импортталған (JSONBin содан бері өзгермеген болса — сәйкес)"
    : "❌ БАСҚА көшірме импортталған — JSONBin импорттан кейін өзгерген болуы мүмкін, R4-ке өтпеңіз"));
  if (command === "plan" && state.data.imported && state.data.source_sha !== sourceSha) process.exitCode = 4;
  if (command === "plan") { console.log("✅ PLAN: ештеңе жазылған жоқ"); return; }
  // Басқа көшірме импортталған болса — Storage-ке де ештеңе жүктемей тоқтау
  if (state.data.imported && state.data.source_sha !== sourceSha) throw new Error("Басқа көшірме бұрын импортталған — ештеңе жазылмады");

  // 1. Суреттер (идемпотентті)
  for (const p of plans) await images.upload(supabase, p.plan);
  console.log(`== Суреттер жүктелді: ${plans.length}`);
  // 2. Импорт (бір транзакция, дерекқор ішінде дәл салыстыру)
  const imp = await supabase.rpc("a782_site_import", { p_doc: target, p_source_sha: sourceSha });
  // Тек қате коды: хабар мәтінінде дерек үзіндісі болуы мүмкін
  if (imp.error) throw new Error("Импорт тоқтатылды: " + (imp.error.code || "network"));
  console.log("== Импорт: " + imp.data.status + " " + JSON.stringify(imp.data.counts || {}));
  if (imp.data.status === "already_imported") {
    // Сайт импорттан кейін жұмыс істеген болуы мүмкін: тірі дерекқорды көшірмемен салыстыру мағынасыз
    console.log("ℹ️ Бұрын импортталған (сол көшірме): қайта жазылған жоқ, тірі деректермен салыстыру жасалмады");
    return;
  }
  // 3. Тәуелсіз тексеру: дерекқордан экспорт = мақсатты құжат; суреттер Storage-те дәл сол байттар
  const exp = await supabase.rpc("a782_site_export", { p_sessions: false });
  if (exp.error) throw new Error("Экспорт оқылмады: " + (exp.error.code || "network"));
  if (canon(exp.data) !== canon(target)) throw new Error("❌ Дерекқордағы құжат мақсатты құжатпен сәйкес емес");
  const back = summary(exp.data);
  for (const k of Object.keys(s)) if (k !== "sessionsSkipped" && back[k] !== s[k]) throw new Error(`❌ ${k}: көшірмеде ${s[k]}, дерекқорда ${back[k]}`);
  for (const p of plans) {
    const d = await supabase.storage.from(images.BUCKET).download(p.plan.path);
    const buf = d.data ? Buffer.from(await d.data.arrayBuffer()) : null;
    if (!buf || crypto.createHash("sha256").update(buf).digest("hex") !== p.plan.sha) throw new Error("❌ Storage-тегі сурет сәйкес емес");
  }
  // Суреттен басқа барлық өріс көшірмемен бірдей (суреттер тек сілтемеге ауысты)
  const restored = structuredClone(exp.data);
  for (const p of plans) setAt(restored, p.path, p.value);
  if (canon({ ...restored, sessions: {} }) !== canon({ ...doc, sessions: {} })) throw new Error("❌ Суреттерді кері қойғанда көшірмемен сәйкес емес");
  console.log("✅ Импорт расталды: сандар, барлық өрістер және суреттер көшірмемен дәл сәйкес (сессиялардан басқа)");
}

main().catch(e => { console.log("❌ " + e.message); process.exit(1); });
