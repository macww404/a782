// Тесттерде нақты Supabase, JSONBin және интернет қолданылмайды.
"use strict";
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const Module = require("module");
const dir = process.env.STUB_DIR;

const keys = new Map(["A", "B", "C", "D", "E"].map((ch, i) => [
  crypto.createHash("sha256").update("IBX-" + ch.repeat(32)).digest("hex"),
  { telegram_id: String(111 * (i + 1)), username: "@user" + (i + 1), display_name: "Player" + (i + 1) }
]));
const rpc = async (name, args) => {
  if (name !== "redeem_login_key") return { data: null, error: { message: "unknown" } };
  const account = keys.get(args.p_key_hash);
  keys.delete(args.p_key_hash);
  return { data: account ? [account] : [], error: null };
};
// Боттың users кестесі (басшыны @username бойынша іздеу тесттері үшін)
const BOT_USERS = ["A", "B", "C", "D", "E"].map((ch, i) => ({ telegram_id: String(111 * (i + 1)), username: "@user" + (i + 1), display_name: "Player" + (i + 1) }));
const query = table => {
  let like = null;
  const q = { select: () => q, eq: () => q, abortSignal: () => q, order: () => q,
    ilike: (col, pattern) => { like = new RegExp("^" + pattern.replace(/\\([\\%_])|([%_])|([^\\%_])/g, (m, esc, wild, ch) =>
      esc ? esc.replace(/[.*+?^${}()|[\]\\]/g, "\\$&") : wild ? (wild === "%" ? ".*" : ".") : ch.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")) + "$", "i"); return q; },
    limit: n => Promise.resolve({ data: table === "users" ? BOT_USERS.filter(u => !like || like.test(u.username)).slice(0, n) : [], error: null }),
    maybeSingle: async () => ({ data: table === "bot_data" ? { data: { activity: {}, referrals: [], participants: [], winners: [] } } : null, error: null }) };
  return q;
};
const load = Module._load;
Module._load = function (name, ...rest) {
  if (name === "@supabase/supabase-js") return { createClient: () => process.env.PG_TEST_DB
    ? require("./pg-supabase.cjs").create({ rpc, from: query }) // гильдия тесттері: жергілікті PostgreSQL
    : ({ rpc, from: query }) };
  return load.call(this, name, ...rest);
};

const realFetch = globalThis.fetch;
const bin = () => path.join(dir, "jsonbin.json");
globalThis.fetch = async (url, options = {}) => {
  const u = String(url);
  if (u.startsWith("http://127.0.0.1") || u.startsWith("http://localhost")) return realFetch(url, options);
  if (u.includes("api.jsonbin.io")) {
    if (fs.existsSync(path.join(dir, "jsonbin-fail"))) throw new TypeError("fetch failed");
    if ((options.method || "GET") === "PUT") {
      fs.writeFileSync(bin(), options.body);
      return new Response("{}", { status: 200 });
    }
    return new Response(JSON.stringify({ record: JSON.parse(fs.readFileSync(bin(), "utf8")) }), { status: 200 });
  }
  // Google/Apple ашық кілттері: тест өз кілтін TEST_JWKS арқылы береді
  if (process.env.TEST_JWKS && (u === "https://www.googleapis.com/oauth2/v3/certs" || u === "https://appleid.apple.com/auth/keys"))
    return new Response(process.env.TEST_JWKS, { status: 200 });
  return new Response("{}", { status: 503 });
};
