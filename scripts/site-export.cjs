#!/usr/bin/env node
// A782: Supabase-тегі сайт деректерін JSONBin пішіміндегі ШИФРЛАНҒАН көшірмеге экспорттау (кері қайтару үшін).
//
//   node scripts/site-export.cjs <out.json>
//
// Env: SUPABASE_URL, SUPABASE_SECRET_KEY, A782_BACKUP_PASSPHRASE (болмаса сұралады). Supabase-ке ештеңе жазылмайды.
// Нәтиже backup-tool.cjs форматында: `backup-tool.cjs verify` және `restore-jsonbin` (бөлек рұқсатпен) қолданылады.
// Көлем JSONBin Free шегімен (100 000 байт) салыстырылады: асса — кері қайтару JSONBin-ге СЫЙМАЙДЫ (exit 3), файл бәрібір сақталады.
// Экранға тек сандар шығады.
"use strict";
const fs = require("fs");
const readline = require("readline");
const { createClient } = require("@supabase/supabase-js");
const backup = require("../lib/backup");

const LIMIT = 100000;
const canon = v => Array.isArray(v) ? "[" + v.map(canon).join(",") + "]"
  : v && typeof v === "object" ? "{" + Object.keys(v).sort().map(k => JSON.stringify(k) + ":" + canon(v[k])).join(",") + "}"
  : JSON.stringify(v);

function ask(question) {
  return new Promise(resolve => {
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: true });
    rl._writeToOutput = text => { if (!rl._hidden) process.stdout.write(text); };
    rl.question(question, answer => { rl.close(); process.stdout.write("\n"); resolve(answer); });
    rl._hidden = true;
  });
}

async function main() {
  const out = process.argv[2];
  if (!out) { console.log("Қолдану: site-export.cjs <out.json>"); process.exit(2); }
  const { SUPABASE_URL: url, SUPABASE_SECRET_KEY: key } = process.env;
  if (!url || !key) throw new Error("SUPABASE_URL және SUPABASE_SECRET_KEY керек");
  if (!process.env.A782_BACKUP_PASSPHRASE && process.env.A782_NO_PROMPT) throw new Error("құпия сөз берілмеген (қайта сұралмайды)");
  const pass = process.env.A782_BACKUP_PASSPHRASE || await ask("Жаңа көшірме құпия сөзі (кемінде 12 таңба): ");
  backup.checkPassphrase(pass);
  const supabase = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
  const r = await supabase.rpc("a782_site_export", { p_sessions: false });
  if (r.error) throw new Error("Экспорт оқылмады: " + (r.error.code || "network"));
  const doc = r.data;
  if (!doc || typeof doc.owner !== "object" || !Array.isArray(doc.users)) throw new Error("A782 құжаты емес");
  if (JSON.stringify(doc).includes("\"data:image/")) throw new Error("Экспортта ішкі сурет бар — күтілмеген күй");
  const size = Buffer.byteLength(JSON.stringify(doc));
  fs.writeFileSync(out, JSON.stringify(backup.createBackup(doc, pass)), { mode: 0o600, flag: "wx" });
  const back = backup.openBackup(JSON.parse(fs.readFileSync(out, "utf8")), pass);
  if (canon(back) !== canon(doc)) throw new Error("❌ Файл қайта ашылғанда Supabase экспортымен сәйкес емес");
  console.log(`✅ Экспорт сақталды және қайта ашылып тексерілді: ${out}`);
  console.log("Құрамы:", backup.summarize(doc));
  console.log(`Көлемі: ${size} байт; JSONBin Free шегі ${LIMIT}: ${size <= LIMIT ? "✅ сыяды (қор " + (LIMIT - size) + ")" : "❌ СЫЙМАЙДЫ (артығы " + (size - LIMIT) + ")"}`);
  if (size > LIMIT) process.exit(3);
}
main().catch(e => { console.log("❌ " + e.message); process.exit(1); });
