// Сайттың уақытша көшірмесін бөлек папкада іске қосу
"use strict";
const fs = require("fs");
const os = require("os");
const net = require("net");
const path = require("path");
const { spawn } = require("child_process");

const ROOT = path.resolve(__dirname, "..", "..");
const PRELOAD = path.join(__dirname, "preload.cjs");

// Тест біткенде уақытша папкалар өшіріледі
const created = [];
process.on("exit", () => {
  for (const dir of created) fs.rmSync(dir, { recursive: true, force: true });
});

function workspace() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "a782-test-"));
  created.push(dir);
  for (const item of ["server.js", "minecraft.js", "lib", "public"]) {
    fs.cpSync(path.join(ROOT, item), path.join(dir, item), { recursive: true });
  }
  return dir;
}

const freePort = () => new Promise(resolve => {
  const s = net.createServer().listen(0, "127.0.0.1", () => { const { port } = s.address(); s.close(() => resolve(port)); });
});

async function start(dir, env = {}) {
  const port = await freePort();
  const child = spawn(process.execPath, ["-r", PRELOAD, "server.js"], {
    cwd: dir,
    env: { PATH: process.env.PATH, PORT: String(port), STUB_DIR: dir, SITE_STORE: "file", SUPABASE_URL: "http://stub", SUPABASE_SECRET_KEY: "stub", VIP_PUBLIC: "1", ...env }
  });
  let log = "";
  child.stdout.on("data", d => { log += d; });
  child.stderr.on("data", d => { log += d; });
  for (let i = 0; i < 100 && !/порт/.test(log); i++) {
    if (child.exitCode !== null) break;
    await new Promise(r => setTimeout(r, 50));
  }
  if (!/порт/.test(log)) { child.kill(); throw new Error("server did not start:\n" + log); }
  const base = `http://127.0.0.1:${port}`;
  async function call(method, url, body, headers = {}) {
    const res = await fetch(base + url, {
      method, headers: { "Content-Type": "application/json", ...headers },
      body: body === undefined ? undefined : JSON.stringify(body)
    });
    const text = await res.text();
    let json = null;
    try { json = JSON.parse(text); } catch {}
    return { status: res.status, body: json, text, headers: res.headers };
  }
  const auth = token => ({ Authorization: "Bearer " + token });
  async function stop() {
    if (child.exitCode !== null) return;
    child.kill();
    await new Promise(r => child.once("exit", r));
  }
  return { base, call, auth, stop, log: () => log, dir };
}

const readData = dir => JSON.parse(fs.readFileSync(path.join(dir, "data.json"), "utf8"));
const writeData = (dir, data) => fs.writeFileSync(path.join(dir, "data.json"), JSON.stringify(data));
const tgKey = ch => "IBX-" + ch.repeat(32);

module.exports = { ROOT, workspace, start, readData, writeData, tgKey };
