#!/usr/bin/env node
// A782 сақтық көшірме құралы (компьютерде іске қосылады, серверде емес).
//
//   node scripts/backup-tool.cjs verify  <backup.json>
//   node scripts/backup-tool.cjs decrypt <backup.json> <out-data.json>
//   node scripts/backup-tool.cjs restore-jsonbin <backup.json> --confirm
//
// Құпия сөз A782_BACKUP_PASSPHRASE айнымалысынан алынады, болмаса сұралады.
// restore-jsonbin үшін JSONBIN_ID және JSONBIN_KEY керек. Ол алдымен JSONBin-дегі
// қазіргі деректі шифрланған файлға сақтайды, содан кейін ғана қалпына келтіреді.
"use strict";
const fs = require("fs");
const path = require("path");
const readline = require("readline");
const backup = require("../lib/backup");

function ask(question) {
  return new Promise(resolve => {
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: true });
    rl._writeToOutput = text => { if (!rl._hidden) process.stdout.write(text); };
    rl.question(question, answer => { rl.close(); process.stdout.write("\n"); resolve(answer); });
    rl._hidden = true;
  });
}

async function passphrase() {
  if (!process.env.A782_BACKUP_PASSPHRASE && process.env.A782_NO_PROMPT) throw new Error("құпия сөз берілмеген (қайта сұралмайды)");
  return process.env.A782_BACKUP_PASSPHRASE || ask("Құпия сөз: ");
}

function writeNew(file, text) {
  fs.writeFileSync(file, text, { mode: 0o600, flag: "wx" });
}

async function main() {
  const [command, file, out] = process.argv.slice(2);
  if (!command || !file) {
    console.log("Қолдану: verify <файл> | decrypt <файл> <data.json> | restore-jsonbin <файл> --confirm");
    process.exit(2);
  }
  const encrypted = JSON.parse(fs.readFileSync(file, "utf8"));
  const pass = await passphrase();
  const data = backup.openBackup(encrypted, pass);
  const summary = backup.summarize(data);

  if (command === "verify") {
    console.log("✅ Көшірме ашылды және құрылымы дұрыс.", "Жасалған уақыты:", encrypted.createdAt);
    console.log(summary);
    return;
  }
  if (command === "decrypt") {
    if (!out) throw new Error("Шығатын файлдың атын жазыңыз");
    writeNew(path.resolve(out), JSON.stringify(data, null, 2));
    console.log("✅ Ашылған дерек сақталды:", out, summary);
    console.log("Бұл файлда құпиясөз хэштері бар. Оны ешкімге жібермеңіз, жұмыс біткен соң өшіріңіз.");
    return;
  }
  if (command === "restore-jsonbin") {
    if (!process.argv.includes("--confirm")) throw new Error("Қалпына келтіру үшін --confirm қосыңыз");
    const { JSONBIN_ID: id, JSONBIN_KEY: key } = process.env;
    if (!id || !key) throw new Error("JSONBIN_ID және JSONBIN_KEY керек");
    const url = `https://api.jsonbin.io/v3/b/${id}`;
    const current = await fetch(url + "/latest", { headers: { "X-Master-Key": key } });
    if (!current.ok) throw new Error("JSONBin оқылмады: " + current.status);
    const before = (await current.json()).record;
    const safety = `jsonbin-before-restore-${Date.now()}.json`;
    writeNew(safety, JSON.stringify(backup.createBackup(backup.validateData(before), pass)));
    console.log("Қазіргі дерек шифрланып сақталды:", safety);
    const put = await fetch(url, {
      method: "PUT",
      headers: { "Content-Type": "application/json", "X-Master-Key": key },
      body: JSON.stringify(data)
    });
    if (!put.ok) throw new Error("JSONBin-ге жазылмады: " + put.status);
    console.log("✅ JSONBin қалпына келтірілді.", summary);
    console.log("Енді Render-де сайтты қайта іске қосыңыз (Manual Deploy → Restart). Барлық қолданушы қайта кіреді.");
    return;
  }
  throw new Error("Белгісіз команда: " + command);
}

main().catch(error => { console.error("❌", error.message); process.exit(1); });
