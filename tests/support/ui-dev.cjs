// Тек жергілікті UI тексерісі: тест тіректерімен (жалған Telegram кілттері, жергілікті PostgreSQL) сайтты 5781 портта ашады.
// Owner = Telegram ID 333 (кілт IBX-CCCC…), PIN 123456. Production-ға қатысы жоқ.
"use strict";
const path = require("path");
const fs = require("fs");
const os = require("os");
const { spawn } = require("child_process");
const pg = require("./pg-supabase.cjs");
const ROOT = path.resolve(__dirname, "..", "..");
const DB = "a782_ui_dev";
if (!pg.setupDb(DB, ROOT)) { console.error("жергілікті PostgreSQL жоқ"); process.exit(1); }
pg.sqlFor(DB)("insert into public.a782_settings (key, value) values ('storage_origin', 'https://abcdefghijklmnopqrst.supabase.co')");
const dir = fs.mkdtempSync(path.join(os.tmpdir(), "a782-ui-"));
for (const item of ["server.js", "minecraft.js", "lib", "public"]) fs.cpSync(path.join(ROOT, item), path.join(dir, item), { recursive: true });
const child = spawn(process.execPath, ["-r", path.join(__dirname, "preload.cjs"), "server.js"], {
  cwd: dir, stdio: "inherit",
  env: { PATH: process.env.PATH, PORT: "5781", STUB_DIR: dir, SITE_STORE: "file", SUPABASE_URL: "https://abcdefghijklmnopqrst.supabase.co",
    SUPABASE_SECRET_KEY: "stub", PG_TEST_DB: DB, ADMIN_TELEGRAM_ID: "333", ADMIN_PIN: "123456" }
});
const stop = () => { child.kill(); fs.rmSync(dir, { recursive: true, force: true }); process.exit(0); };
process.on("SIGTERM", stop); process.on("SIGINT", stop);
