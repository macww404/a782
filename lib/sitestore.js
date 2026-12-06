"use strict";
// Сайт деректерінің Supabase PostgreSQL қабаты (JSONBin-нің орнына).
// * Жадтағы модель (db) өзгермейді; әр жазуда тек ӨЗГЕРГЕН жолдар бір транзакциямен жіберіледі (a782_site_commit).
// * commit_id: жауап жоғалса, сол id-мен қайталау қауіпсіз (дерекқор бір рет қана қолданады).
// * Әр жолда revision: басқа жазумен қақтығыс → 409, жергілікті күй дерекқордан қайта жүктеледі.
// * Белгісіз нәтиже (желі/timeout/жарамсыз жауап) → тек сол сұраныс 503. Келесі сұраныстан бұрын сол жазу
//   СОЛ commit_id-мен қайта жіберіліп, нәтижесі анықталады, содан кейін күй дерекқордан оқылады (recover).
//   Бүкіл сайтты тұрақты бұғаттау (storageBlocked) жоқ.
// * Логқа тек операция мен қате коды жазылады: хабар мәтіні, кілт, токен, дерек мазмұны жазылмайды.
const crypto = require("crypto");

const SPECIAL = new Set(["users", "orders", "giveaways", "spinReceipts", "sessions"]);
const PG_CODE = /^[0-9A-Z]{5}$/;
// Кілт ретіне тәуелсіз салыстыру (jsonb кілттерді өз ретімен қайтарады)
const canon = v => Array.isArray(v) ? "[" + v.map(canon).join(",") + "]"
  : v && typeof v === "object" ? "{" + Object.keys(v).filter(k => v[k] !== undefined).sort().map(k => JSON.stringify(k) + ":" + canon(v[k])).join(",") + "}"
  : v === undefined ? "null" : JSON.stringify(v);
const same = (a, b) => canon(a) === canon(b);

function storeError(status, code, cause) {
  const e = new Error(code);
  e.status = status; e.code = code;
  if (cause) e.cause = cause;
  return e;
}

// Екі күйдің айырмасы → a782_site_commit пішімі
function diff(before, after, revs) {
  const out = {};
  const push = (k, v) => (out[k] ||= []).push(v);
  const rev = (kind, id) => Number(revs[kind]?.[id]) || 0;
  const list = v => (Array.isArray(v) ? v : []).filter(x => x && typeof x === "object");
  const byId = (kind, arr) => {
    const m = new Map();
    for (const x of list(arr)) {
      const id = String(x.id);
      // Бірдей id екі жазба: біреуі үнсіз жоғалмауы үшін жазу тоқтатылады (клиент қайталайды → жаңа id)
      if (m.has(id)) throw storeError(409, "conflict_retry");
      m.set(id, x);
    }
    return m;
  };

  const bu = byId("users", before.users), au = byId("users", after.users);
  for (const id of bu.keys()) if (!au.has(id)) throw storeError(500, "user_delete_not_supported");
  for (const [id, u] of au) if (!bu.has(id) || !same(bu.get(id), u)) push("users", { id, rev: rev("users", id), doc: u });

  for (const kind of ["orders", "giveaways"]) {
    const b = byId(kind, before[kind]), a = byId(kind, after[kind]);
    const ids = [...a.keys()];
    const newIds = ids.filter(id => !b.has(id));
    // Жаңа жазбалар массивтің басында болуы керек (unshift): дерекқор реті seq бойынша (кері)
    if (newIds.some(id => !ids.slice(0, newIds.length).includes(id))) throw storeError(500, kind + "_order_not_supported");
    // Ең жаңасы (массивтің басы) ең соңғы seq алуы үшін кері ретпен
    for (const id of [...newIds].reverse()) push(kind, { id, rev: 0, doc: a.get(id) });
    for (const [id, x] of a) if (b.has(id) && !same(b.get(id), x)) push(kind, { id, rev: rev(kind, id), doc: x });
    for (const id of b.keys()) if (!a.has(id)) push(kind, { id, rev: rev(kind, id), doc: null });
  }

  const br = before.spinReceipts || {}, ar = after.spinReceipts || {};
  for (const key of Object.keys(br)) if (!(key in ar)) throw storeError(500, "receipt_delete_not_supported");
  for (const [key, doc] of Object.entries(ar)) if (!(key in br) || !same(br[key], doc)) push("spin_receipts", { key, doc });

  const bs = before.sessions || {}, as = after.sessions || {};
  for (const [key, doc] of Object.entries(as)) if (!(key in bs) || !same(bs[key], doc)) push("sessions", { key, doc });
  for (const key of Object.keys(bs)) if (!(key in as)) push("sessions", { key, doc: null });

  const keys = new Set([...Object.keys(before), ...Object.keys(after)].filter(k => !SPECIAL.has(k)));
  for (const key of keys) {
    const b = before[key], a = after[key];
    if (a === undefined && b === undefined) continue;
    if (a === undefined) push("settings", { key, rev: rev("settings", key), value: null, delete: true });
    else if (b === undefined || !same(a, b)) push("settings", { key, rev: rev("settings", key), value: a });
  }
  return out;
}

// Нәтиже дұрыс па: applied/duplicate және әр жіберілген жолдың revision-ы бар
function validResult(result, changes) {
  if (!result || typeof result !== "object" || !["applied", "duplicate"].includes(result.status)) return false;
  const r = result.revs;
  if (!r || typeof r !== "object") return false;
  for (const kind of ["users", "orders", "giveaways"]) for (const e of changes[kind] || []) if (!r[kind] || !(e.id in r[kind])) return false;
  for (const e of changes.settings || []) if (!r.settings || !(e.key in r.settings)) return false;
  return true;
}

function createSiteStore({ supabase, log = console, retries = 3, retryDelayMs = 300, timeoutMs = 10000 }) {
  if (!supabase) throw new Error("Supabase бапталмаған (SUPABASE_URL / SUPABASE_SECRET_KEY)");
  let revs = { users: {}, orders: {}, giveaways: {}, settings: {} };
  let stale = false;
  let pending = null; // нәтижесі белгісіз жазу: { commitId, changes }

  const codeOf = error => PG_CODE.test(String(error?.code || "")) ? error.code : "network";
  const report = (op, error) => log.error(`[site-store] ${op}: ${codeOf(error)}`);

  async function rpc(name, args, op) {
    let last;
    for (let i = 0; i < retries; i++) {
      let res;
      // Жауапсыз сұраныс кезекті ұстап қалмайды: timeout → нәтиже белгісіз (сол commit_id-мен қайталау қауіпсіз)
      let timer;
      try {
        res = await Promise.race([
          supabase.rpc(name, args),
          new Promise((_, reject) => { timer = setTimeout(() => reject(new Error("timeout")), timeoutMs); })
        ]);
      }
      catch (error) { res = { data: null, error: { message: String(error?.message || error) } }; }
      finally { clearTimeout(timer); }
      if (!res.error) return res.data;
      last = res.error;
      // Postgres коды бар қате — транзакция анық кері қайтты: қайталамаймыз
      if (PG_CODE.test(String(last.code || ""))) break;
      if (i < retries - 1) await new Promise(r => setTimeout(r, retryDelayMs * (i + 1)));
    }
    report(op, last);
    throw Object.assign(new Error("rpc_failed"), { pg: last });
  }

  async function load() {
    const data = await rpc("a782_site_load", {}, "load");
    if (!data || typeof data !== "object" || !data.doc || typeof data.doc !== "object") throw new Error("Сайт деректері оқылмады");
    if (!data.imported) throw new Error("Сайт деректері Supabase-ке әлі импортталмаған — іске қосу тоқтатылды");
    revs = { users: {}, orders: {}, giveaways: {}, settings: {}, ...data.revs };
    stale = false;
    return data.doc;
  }

  // Белгісіз жазуды сол commit_id-мен шешу, содан кейін дерекқордан оқу. Сәтсіз болса — stale қалады.
  async function recover() {
    if (pending) {
      // Жабу: қолданылған болса сол күйі қалады, әйтпесе commit_id белгіленіп, кейін жеткен көшірме қолданылмайды
      const r = await rpc("a782_site_commit_fence", { p_commit_id: pending.commitId }, "fence");
      if (!["applied", "cancelled", "duplicate"].includes(r)) throw new Error("invalid_fence_result");
      pending = null;
    }
    return load();
  }

  // Жазу: тек өзгерістер. Сәтсіз болса — тек осы сұраныс қате береді.
  async function commit(before, after) {
    if (pending) throw storeError(503, "storage_failed");
    const changes = diff(before, after, revs);
    if (!Object.keys(changes).length) return null;
    const commitId = crypto.randomUUID();
    let result;
    try {
      result = await rpc("a782_site_commit", { p_commit_id: commitId, p_changes: changes }, "commit");
    } catch (error) {
      const code = String(error.pg?.code || "");
      if (code === "40001" || code === "40P01") { stale = true; throw storeError(409, "conflict_retry", error); }
      if (code === "23505") { stale = true; throw storeError(409, "conflict", error); }
      if (/^(22|23)/.test(code) || code === "P0001") throw storeError(400, "invalid", error);
      if (PG_CODE.test(code)) { stale = true; throw storeError(503, "storage_failed", error); } // қолжетімсіздік, транзакция кері қайтты
      stale = true; pending = { commitId, changes }; // нәтиже белгісіз
      throw storeError(503, "storage_failed", error);
    }
    if (!validResult(result, changes)) {
      report("commit", { code: "invalid_result" });
      stale = true; pending = { commitId, changes };
      throw storeError(503, "storage_failed");
    }
    for (const [kind, map] of Object.entries(result.revs)) {
      for (const [id, r] of Object.entries(map || {})) {
        if (r === null) delete revs[kind][id]; else revs[kind][id] = r;
      }
    }
    return result;
  }

  return {
    load, recover, commit,
    isStale: () => stale,
    revisions: () => structuredClone(revs)
  };
}

module.exports = { createSiteStore, diff, canon };
