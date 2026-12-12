// Тесттерге арналған Supabase клиенті. RPC production-дағыдай service_role атынан шақырылады (құқық жетіспесе 42501).
// Тесттерге арналған Supabase клиенті: a782_* RPC және гильдия кестелері ЖЕРГІЛІКТІ PostgreSQL-де нақты орындалады
// (psql арқылы), Storage жадта сақталып, тексеру үшін STUB_DIR/storage.json-ға жазылады. Желі қолданылмайды.
"use strict";
const fs = require("fs");
const path = require("path");
const { spawnSync } = require("child_process");

const PSQL = process.env.PG_PSQL || "/opt/homebrew/opt/postgresql@16/bin/psql";
const PORT = process.env.PG_TEST_PORT || "54329";

const q = s => "'" + String(s).replace(/'/g, "''") + "'";
const lit = v => v === null || v === undefined ? "NULL" : typeof v === "boolean" ? (v ? "true" : "false")
  : typeof v === "number" ? String(v)
  : Array.isArray(v) && v.every(x => typeof x === "string") ? q("{" + v.map(x => '"' + x.replace(/["\\]/g, "") + '"').join(",") + "}") // uuid[]
  : typeof v === "object" ? q(JSON.stringify(v)) // jsonb
  : q(v);

function sql(query, db = process.env.PG_TEST_DB) {
  const r = spawnSync(PSQL, ["-h", "127.0.0.1", "-p", PORT, "-U", "postgres", "-d", db, "-X", "-q", "-At", "-v", "ON_ERROR_STOP=1"],
    { input: "set log_min_error_statement = panic;\nset log_statement = 'none';\n\\set VERBOSITY verbose\n" + query + "\n", encoding: "utf8" });
  if (r.status !== 0) {
    const m = /ERROR:\s+([0-9A-Z]{5}):\s*(.*)/.exec(r.stderr || "");
    return { error: { code: m ? m[1] : "XX000", message: m ? m[2] : String(r.stderr).slice(0, 300) } };
  }
  return { out: r.stdout.replace(/\n$/, "") };
}
const parse = out => {
  if (out === "") return null;
  if (out[0] === "{" || out[0] === "[") return JSON.parse(out);
  if (/^-?\d{1,15}$/.test(out)) return Number(out); // PostgREST сияқты: integer/bigint → сан
  return out === "t" ? true : out === "f" ? false : out;
};

function storage(dir) {
  const file = path.join(dir, "storage.json");
  const read = () => fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, "utf8")) : {};
  const write = s => fs.writeFileSync(file, JSON.stringify(s));
  return {
    from(bucket) {
      return {
        async upload(p, buf, opts) {
          const s = read(); const key = bucket + "/" + p;
          if (s[key] && !opts?.upsert) return { data: null, error: { message: "The resource already exists", statusCode: "409" } };
          if (fs.existsSync(path.join(dir, "storage-upload-fail"))) return { data: null, error: { message: "storage 503" } };
          s[key] = { size: buf.length, contentType: opts?.contentType, b64: Buffer.from(buf).toString("base64") }; write(s);
          return { data: { path: p }, error: null };
        },
        async download(p) {
          const o = read()[bucket + "/" + p];
          return o ? { data: new Blob([Buffer.from(o.b64 || "", "base64")]), error: null } : { data: null, error: { message: "not found" } };
        },
        async remove(paths) {
          if (fs.existsSync(path.join(dir, "storage-remove-fail"))) return { data: null, error: { message: "storage 503" } }; // тест: Storage істен шықты
          const s = read(); for (const p of paths) delete s[bucket + "/" + p]; write(s); return { data: paths, error: null };
        }
      };
    }
  };
}

// Сервер қолданатын from(...) тізбектерінің шағын жиыны
function from(table) {
  const st = { table, filters: [], isNull: [], insert: null, limit: null, order: null };
  const chain = {
    select() { return chain; }, order(col, o) { st.order = [col, o?.ascending !== false]; return chain; },
    limit(n) { st.limit = n; return chain; }, eq(c, v) { st.filters.push([c, v]); return chain; },
    is(c) { st.isNull.push(c); return chain; }, insert(row) { st.insert = row; return chain; },
    then(resolve, reject) { return Promise.resolve(run(st)).then(resolve, reject); }
  };
  return chain;
}
function where(st, alias = "") {
  const w = st.filters.map(([c, v]) => `${alias}${c} = ${lit(v)}`).concat(st.isNull.map(c => `${alias}${c} is null`));
  return w.length ? " where " + w.join(" and ") : "";
}
function run(st) {
  let q;
  if (st.table === "games" && st.insert) {
    const r = sql(`insert into public.games (slug, name) values (${lit(st.insert.slug)}, ${lit(st.insert.name)})`);
    return r.error ? { data: null, error: r.error } : { data: null, error: null };
  }
  if (st.table === "games") q = `select coalesce(jsonb_agg(jsonb_build_object('slug', slug, 'name', name, 'status', status) order by name), '[]') from public.games`;
  else if (st.table === "guild_members") q = `select coalesce(jsonb_agg(jsonb_build_object('role', m.role, 'joined_at', m.joined_at, 'guilds',
      jsonb_build_object('id', g.id, 'slug', g.slug, 'name', g.name, 'game', g.game, 'logo_url', g.logo_url, 'accent_color', g.accent_color, 'status', g.status))), '[]')
      from public.guild_members m join public.guilds g on g.id = m.guild_id${where(st, "m.")}`;
  else if (st.table === "audit_log") q = `select coalesce(jsonb_agg(to_jsonb(x)), '[]') from (select id, action, actor_kind, entity_id, details, created_at
      from public.audit_log${where(st)} order by id desc limit ${Number(st.limit) || 200}) x`;
  else return { data: null, error: { message: "unsupported table " + st.table } };
  const r = sql(q);
  return r.error ? { data: null, error: r.error } : { data: parse(r.out), error: null };
}

function create(fallback) {
  return {
    async rpc(name, args) {
      if (!name.startsWith("a782_")) return fallback.rpc(name, args);
      // Тест: желі істен шықты (сұраныс жетпеді) / жауап жоғалды (сұраныс орындалды, жауап келмеді)
      const flag = f => process.env.STUB_DIR && fs.existsSync(path.join(process.env.STUB_DIR, f));
      if (flag("pg-fail")) return { data: null, error: { message: "TypeError: fetch failed" } };
      const call = `set role service_role; select (public.${name}(${Object.entries(args || {}).map(([k, v]) => `${k} => ${lit(v)}`).join(", ")}))::text`;
      const r = sql(call);
      if (flag("pg-lose-response")) return { data: null, error: { message: "TypeError: fetch failed" } };
      return r.error ? { data: null, error: r.error } : { data: parse(r.out), error: null };
    },
    from(table) { return ["games", "guild_members", "audit_log"].includes(table) ? from(table) : fallback.from(table); },
    storage: storage(process.env.STUB_DIR)
  };
}

// Тест дерекқорын дайындау: shim → 1-кезең → 2-кезең (реподағы миграциялар)
function setupDb(name, root) {
  const admin = args => spawnSync(PSQL, ["-h", "127.0.0.1", "-p", PORT, "-U", "postgres", "-X", "-q", ...args], { encoding: "utf8" });
  if (admin(["-c", "select 1"]).status !== 0) return false;
  admin(["-c", `drop database if exists ${name}`]); admin(["-c", `create database ${name}`]);
  for (const f of ["supabase/tests/local/supabase_shim.sql", "supabase/migrations/20261205_01_stage1_schema.sql", "supabase/migrations/20261206_01_stage2_guilds.sql",
    "supabase/migrations/20261207_01_stage3_tournaments.sql", "supabase/migrations/20261208_01_stage4_roles.sql", "supabase/migrations/20261209_01_stage5_site.sql",
    "supabase/migrations/20261210_01_guild_media_limit.sql", "supabase/migrations/20261211_01_rating_v1.sql", "supabase/migrations/20261212_01_profiles.sql",
    "supabase/migrations/20261212_10_tournament_admin.sql"]) {
    const r = admin(["-d", name, "-v", "ON_ERROR_STOP=1", "-f", path.join(root, f)]);
    if (r.status !== 0) throw new Error(f + ": " + r.stderr.slice(0, 500));
  }
  return true;
}
const dropDb = name => spawnSync(PSQL, ["-h", "127.0.0.1", "-p", PORT, "-U", "postgres", "-X", "-q", "-c", `drop database if exists ${name}`]);

module.exports = { create, setupDb, dropDb, sqlFor: db => q => sql(q, db) };
