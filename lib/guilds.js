"use strict";
// ГИЛЬДИЯ API (2-кезең). Деректер тек Supabase-те; JSONBin кезегін күттірмейді.
// Қауіпсіздік қағидасы: актор әрқашан сервер сессиясынан анықталады. Клиент жіберген account_id,
// telegram_id, actor_kind, owner мәндері ешқашан құқық бермейді. Әр әрекетті SQL функциясы қайта тексереді.
const crypto = require("crypto");
const { validateImage } = require("./images");
const { decorateGames, rosterDefaults } = require("./game-presets");

const BUCKET = "guild-media";
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const SLUG = /^[a-z0-9]([a-z0-9-]{1,38}[a-z0-9])$/;
const GAME_SLUG = /^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$/;
const COLOR = /^#[0-9A-Fa-f]{6}$/;
const PROOF_KINDS = new Set(["screenshot", "video", "stream"]);
const RESERVED = new Set(["mine", "applications", "manage", "new", "admin", "game", "rating", "tournaments"]);
const TOURNEY_SLUG = /^[a-z0-9]([a-z0-9-]{1,58}[a-z0-9])$/;
const TG_URL = /^https:\/\/t\.me\/[A-Za-z0-9_+\/-]{2,120}$/;
const SQL_STATUS = { "42501": [403, "forbidden"], P0002: [404, "not_found"], "23505": [409, "conflict"], P0001: [409, "state"],
  "23514": [400, "invalid"], "22023": [400, "invalid"], "23503": [400, "invalid_reference"], "42710": [409, "conflict"],
  "55000": [503, "storage_not_configured"] };
// Тек нақты Supabase жобасының хосты (жоба ref — 20 кіші әріп/сан)
const STORAGE_ORIGIN = /^https:\/\/[a-z0-9]{20}\.supabase\.co$/;

class ApiError extends Error { constructor(status, code) { super(code); this.status = status; this.code = code; } }
const fail = (status, code) => { throw new ApiError(status, code); };
const text = (v, max) => String(v ?? "").replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "").trim().slice(0, max);
const reasonOf = b => { const v = text(b && b.reason, 300); if (v.length < 3) fail(400, "reason_required"); return v; };
const optional = (v, re) => { const s = text(v, 200); if (!s) return ""; if (!re.test(s)) fail(400, "invalid"); return s; };

function readRaw(req, limit) {
  return new Promise((resolve, reject) => {
    const chunks = []; let size = 0; let done = false;
    const end = (err, val) => { if (done) return; done = true; clearTimeout(t); err ? reject(err) : resolve(val); };
    const t = setTimeout(() => { end(new ApiError(408, "request_timeout")); req.resume(); }, 20000);
    req.on("data", c => { size += c.length; if (size > limit) { end(new ApiError(413, "too_large")); req.resume(); } else chunks.push(c); });
    req.on("end", () => end(null, Buffer.concat(chunks)));
    req.on("error", () => end(new ApiError(400, "request_closed")));
    req.on("close", () => end(new ApiError(400, "request_closed")));
  });
}

function createGuildApi({ supabase, supabaseUrl, userFrom, isAdmin, clientIp, tooMany, count, readJson, renameSiteUser = null, siteProfile = null, log = console }) {
  const origin = String(supabaseUrl || "").replace(/\/+$/, "");
  const storageReady = STORAGE_ORIGIN.test(origin);
  if (supabase && !storageReady) log.error("guild media disabled: SUPABASE_URL is not https://<ref>.supabase.co");
  const publicPrefix = `${origin}/storage/v1/object/public/${BUCKET}/`;
  const cache = new Map(); // кілт → { at, data, gen } (ойындар тізімі, ойын каталогы, ойын рейтингі)
  const accountCache = new Map(); // site user id → { id, at }

  async function rpc(name, args) {
    if (!supabase) fail(503, "guilds_unavailable");
    const { data, error } = await supabase.rpc(name, args);
    if (error) {
      const mapped = SQL_STATUS[error.code];
      if (!mapped) log.error("guild rpc failed", name, error.code);
      fail(...(mapped || [500, "generic"]));
    }
    return data;
  }
  let catalogGen = 0;
  const invalidate = () => { cache.clear(); catalogGen++; };
  async function cached(key, ttl, load) {
    const hit = cache.get(key);
    if (hit && Date.now() - hit.at < ttl) return hit.data;
    const gen = catalogGen;
    const data = await load();
    if (gen === catalogGen) { if (cache.size > 200) cache.clear(); cache.set(key, { at: Date.now(), data }); }
    return data;
  }

  // Сайт пайдаланушысы → Supabase аккаунты. Тек сервер сессиясындағы Telegram ID қолданылады.
  async function accountOf(user) {
    if (!user) fail(401, "auth");
    const tg = Number(user.telegramId);
    if (!Number.isSafeInteger(tg) || tg <= 0) fail(403, "telegram_required");
    const ck = user.id + ":" + tg;
    const hit = accountCache.get(ck);
    if (hit && Date.now() - hit.at < 60e3) return hit.id;
    const id = await rpc("a782_ensure_account", { p_telegram_id: tg, p_display_name: text(user.nick || "Player", 40) || "Player", p_legacy_site_id: String(user.id) });
    if (accountCache.size > 5000) accountCache.clear();
    accountCache.set(ck, { id, at: Date.now() });
    return id;
  }
  // Басқарушы: иесі (PIN + иесінің аккаунты) немесе осы гильдияның басшысы (SQL тексереді)
  async function manager(req, user) {
    if (isAdmin(req)) return { actor: null, kind: "owner" };
    return { actor: await accountOf(user), kind: "guild_leader" };
  }
  function limit(req, user, bucket, max, windowMs) {
    const key = `guild:${bucket}:${user ? "u" + user.id : "ip" + clientIp(req)}`;
    if (tooMany(key, max, windowMs)) fail(429, "rate_limited");
    count(key, windowMs);
  }
  // Ашық оқу: кірген пайдаланушы өз аккаунты бойынша (120/мин), кірмеген — IP бойынша (120/мин).
  // Бір IP-дің жалпы шегі 1200/мин: бір Wi-Fi/CGNAT артындағы ойыншылар бір-біріне кедергі болмайды, бірақ бір IP-ден тасқын шектеледі.
  const READ_PER_USER = 120, READ_PER_IP = Number(process.env.GUILD_READ_PER_IP) || 1200;
  function readLimit(req) {
    const ipKey = `guild:read-ip:${clientIp(req)}`;
    if (tooMany(ipKey, READ_PER_IP, 60e3)) fail(429, "rate_limited");
    limit(req, userFrom(req) || null, "read", READ_PER_USER, 60e3);
    count(ipKey, 60e3);
  }
  const id = v => { const s = String(v || "").toLowerCase(); if (!UUID.test(s)) fail(400, "invalid"); return s; };

  // Әр ойын бөлек: каталог, рейтинг, турнирлер тек бір ойын бойынша (SQL ойын слагымен сүзеді)
  const games = () => cached("games", 30e3, async () => (await rpc("a782_game_list", {})) || []);
  async function gameSlug(raw) {
    const list = await games();
    const s = text(raw, 40).toLowerCase();
    if (!s) { if (!list.length) fail(404, "no_games"); return list[0].slug; } // әдепкі — ең кіші sort_order (Free Fire)
    const byName = list.find(g => String(g.name).toLowerCase() === s); // ескі ?game=Free Fire сілтемелері
    if (byName) return byName.slug;
    if (!GAME_SLUG.test(s) || !list.some(g => g.slug === s)) fail(404, "game_not_found");
    return s;
  }
  const gameGuilds = slug => cached("guilds:" + slug, 30e3, () => rpc("a782_game_guilds", { p_game_slug: slug }));
  const gameRating = slug => cached("rating:" + slug, 30e3, () => rpc("a782_game_rating", { p_game_slug: slug }));
  // Сайт профилінің ашық өрістері (ник, аватар, баннер, био, ойын никтері) — ойыншы өзі өзгерткені бірден көрінеді.
  // «_site» (сайт аккаунт кілті) тек сервер ішінде қолданылады, жауаптан әрдайым өшіріледі.
  function withSite(x, full) {
    const card = x && x._site && siteProfile ? siteProfile(String(x._site)) : null;
    if (x) delete x._site;
    if (!card) return x;
    if (card.nick) x.name = card.nick;
    x.avatar = card.avatar || null;
    if (full) Object.assign(x, { banner: card.banner || null, bio: card.bio || "", icon: card.icon || null, games: card.games || {}, contact: !!card.tg }); // username жауапта жоқ — тек «байланыс бар» белгісі
    return x;
  }
  // Гильдияның ойын рейтингіндегі орны мен W/L (ойын аты → слаг; рейтингте жоқ болса null)
  async function standing(gameName, slug) {
    const g = (await games()).find(x => String(x.name).toLowerCase() === String(gameName || "").toLowerCase());
    if (!g) return null;
    const e = ((await gameRating(g.slug))?.entries || []).find(x => x.slug === slug);
    return { game_slug: g.slug, rank: e ? Number(e.rank) || null : null, wins: e ? Number(e.wins) || 0 : 0, losses: e ? Number(e.losses) || 0 : 0 };
  }
  const uuidList = (v, max) => {
    if (v == null) return [];
    if (!Array.isArray(v) || v.length > max) fail(400, "invalid");
    return v.map(id);
  };
  const when = (v, required) => {
    if (v == null || v === "") { if (required) fail(400, "invalid"); return null; }
    const d = new Date(v); if (Number.isNaN(d.getTime())) fail(400, "invalid"); return d.toISOString();
  };
  const intOrNull = (v, lo, hi) => {
    if (v == null || v === "") return null;
    // Тек сан не сандық жол (true/false/[] сияқты мәндер 0/1 болып кетпейді)
    if (!(typeof v === "number" || (typeof v === "string" && /^-?\d+$/.test(v.trim())))) fail(400, "invalid");
    const n = Number(v); if (!Number.isInteger(n) || n < lo || n > hi) fail(400, "invalid"); return n;
  };
  // Команда өлшемі: админ жазса — сол; жаңа турнирде жазылмаса — ойынның өз форматы (FF 4, SO2 5, BS 3).
  // Бар турнирді өзгерткенде бұрынғыдай (SQL өзі шешеді), сондықтан ескі турнирлер өзгермейді.
  function rosterArgs(b, idValue) {
    const out = { p_roster_min: intOrNull(b.rosterMin, 1, 50), p_roster_max: intOrNull(b.rosterMax, 1, 50), p_substitutes_max: intOrNull(b.substitutesMax, 0, 20) };
    const def = idValue == null ? rosterDefaults(text(b.game, 40).toLowerCase()) : null;
    if (def) {
      if (out.p_roster_min == null) out.p_roster_min = Math.min(def.min, out.p_roster_max ?? def.min);
      if (out.p_roster_max == null) out.p_roster_max = Math.max(def.max, out.p_roster_min);
      if (out.p_substitutes_max == null) out.p_substitutes_max = def.subs;
    }
    if (out.p_roster_min != null && out.p_roster_max != null && out.p_roster_min > out.p_roster_max) fail(400, "invalid");
    return out;
  }
  function tournamentArgs(b, idValue) {
    const slug = text(b.slug, 60); const title = text(b.title, 100);
    if (!TOURNEY_SLUG.test(slug) || title.length < 3) fail(400, "invalid");
    return { p_actor: null, p_id: idValue, p_slug: slug, p_title: title, p_game_slug: text(b.game, 40).toLowerCase(),
      p_description: text(b.description, 4000), p_rules: text(b.rules, 8000), p_prizes: text(b.prizes, 2000),
      p_max_guilds: intOrNull(b.maxGuilds, 2, 256), ...rosterArgs(b, idValue), p_registration_opens_at: when(b.registrationOpensAt), p_registration_closes_at: when(b.registrationClosesAt),
      p_starts_at: when(b.startsAt, true), p_ends_at: when(b.endsAt) };
  }

  // Тазалау кезегі (SQL): ескі файл SQL транзакциясында кезекке түседі, мұнда тек өшіріледі.
  // Қолданыстағы файлды SQL ешқашан бермейді; сәтсіз өшіру кідіріспен қайталанады.
  let draining = null, lastOrphanSweep = 0;
  function drainMediaCleanup() {
    if (!supabase || !storageReady) return Promise.resolve(0);
    if (draining) return draining;
    draining = (async () => {
      let done = 0;
      // Сағатына бір рет: Storage-тегі иесіз (60+ минут, ешбір гильдияда жоқ, кезекте жоқ) файлдар кезекке қосылады.
      // Қате шықса — тек журнал; өшіру кезегі әдеттегідей жалғасады.
      if (Date.now() - lastOrphanSweep > 60 * 60e3) {
        lastOrphanSweep = Date.now();
        try { await rpc("a782_media_orphans_enqueue", { p_min_age_minutes: 60 }); }
        catch (e) { log.error("guild media orphan sweep failed", e && e.code || ""); }
      }
      for (let round = 0; round < 5; round++) {
        const jobs = (await rpc("a782_media_cleanup_claim", { p_limit: 20 })) || [];
        for (const j of jobs) {
          let ok = false, err = null;
          try {
            const { error } = await supabase.storage.from(BUCKET).remove([j.path]);
            ok = !error; err = error ? String(error.message || "remove_failed") : null;
          } catch (e) { err = String(e && e.message || "remove_failed"); }
          await rpc("a782_media_cleanup_result", { p_id: j.id, p_ok: ok, p_error: err });
          if (ok) done++;
        }
        if (jobs.length < 20) break;
      }
      return done;
    })().catch(e => { log.error("guild media cleanup run failed", e && e.code || ""); return 0; })
      .finally(() => { draining = null; });
    return draining;
  }
  async function enqueueCleanup(path, reason, delay) {
    try { await rpc("a782_media_cleanup_enqueue", { p_path: path, p_reason: reason, p_delay_seconds: delay }); }
    catch { log.error("guild media enqueue failed", path); }
  }
  if (supabase && storageReady) setInterval(() => { drainMediaCleanup(); }, 5 * 60e3).unref();
  async function uploadMedia(req, user, guildId, kind) {
    if (!storageReady) fail(503, "storage_not_configured");
    const who = await manager(req, user);
    await rpc("a782_require_manager", { p_guild: guildId, p_actor: who.actor, p_actor_kind: who.kind, p_op: "edit" });
    // Owner шектеген басшының файлы storage-ке мүлде жүктелмейді (кейін өшіруге қалдырмай, бірден 403)
    await rpc("a782_require_perm", { p_guild: guildId, p_actor: who.actor, p_actor_kind: who.kind, p_perm: kind === "logo" ? "edit_logo" : "edit_banner" });
    const buf = await readRaw(req, kind === "logo" ? 5 * 1024 * 1024 : 10 * 1024 * 1024); // lib/images.js және guild-media bucket (10 МБ) шектерімен бірдей
    const check = validateImage(buf, kind);
    if (!check.ok) fail(400, "image_" + check.code);
    const path = `guilds/${guildId}/${kind}-${crypto.randomBytes(16).toString("hex")}.${check.info.ext}`;
    // Процесс жүктеу мен сақтау арасында үзілсе де файл иесіз қалмайды: тазалау жазбасы алдын ала (15 мин) жасалады.
    // Файл қолданысқа енсе, SQL оны кезектен алып тастайды — қолданыстағы файл өшпейді. Жазба жасалмаса — жүктеу басталмайды.
    const reservedAt = Date.now();
    try { await rpc("a782_media_cleanup_enqueue", { p_path: path, p_reason: "uncertain", p_delay_seconds: 900 }); }
    catch { fail(503, "storage_queue_unavailable"); }
    const up = await supabase.storage.from(BUCKET).upload(path, buf, { contentType: check.info.mime, upsert: false, cacheControl: "31536000" });
    if (up.error) fail(502, "upload_failed");
    // Сақтық жазбасының мерзімі (15 мин) жақындаса, файл орнатылмайды: жұмысшы оны өшіріп үлгеруі мүмкін (жазба кезекте қалады, файл кейін өшеді)
    if (Date.now() - reservedAt > 10 * 60e3) { await enqueueCleanup(path, "rejected", 0); fail(503, "upload_timeout"); } // жазба жоғалса, жаңасы қойылады
    try {
      await rpc("a782_set_guild_media", { p_actor: who.actor, p_actor_kind: who.kind, p_guild: guildId, p_kind: kind, p_url: publicPrefix + path });
    } catch (e) {
      // Нақты бас тарту → бірден өшіріледі. Белгісіз нәтиже → 15 минуттан кейін; файл сол кезде қолданыста болса, SQL оны өшіруге бермейді.
      if (e.status && e.status < 500) await enqueueCleanup(path, "rejected", 0); else await enqueueCleanup(path, "uncertain", 900);
      drainMediaCleanup();
      throw e;
    }
    invalidate();
    await drainMediaCleanup(); // ескі файл
    return { url: publicPrefix + path, width: check.info.width, height: check.info.height };
  }

  async function uploadProof(req, user, fixtureId, guildId) {
    if (!storageReady) fail(503, "storage_not_configured");
    const who = await manager(req, user);
    await rpc("a782_require_manager", { p_guild: guildId, p_actor: who.actor, p_actor_kind: who.kind, p_op: "view" });
    const buf = await readRaw(req, 10 * 1024 * 1024);
    const check = validateImage(buf, "proof");
    if (!check.ok) fail(400, "image_" + check.code);
    const path = `proofs/${fixtureId}/${guildId}-${crypto.randomBytes(16).toString("hex")}.${check.info.ext}`;
    const up = await supabase.storage.from(BUCKET).upload(path, buf, { contentType: check.info.mime, upsert: false, cacheControl: "31536000" });
    if (up.error) fail(502, "upload_failed");
    return { url: publicPrefix + path, width: check.info.width, height: check.info.height };
  }

  async function myGuilds(account) {
    const { data, error } = await supabase.from("guild_members")
      .select("role, joined_at, guilds!inner(id, slug, name, game, logo_url, accent_color, status)")
      .eq("account_id", account).is("left_at", null);
    if (error) fail(500, "generic");
    return (data || []).filter(r => r.guilds && r.guilds.status !== "archived").map(r => ({ role: r.role, joinedAt: r.joined_at, ...r.guilds }));
  }

  async function body(req) { return readJson(req, 16 * 1024); }

  async function route(req, url) {
    const m = req.method; const p = url.pathname; const user = userFrom(req);
    let r;
    // --- Ашық оқу
    if (m === "GET" && p === "/api/games") {
      readLimit(req);
      return [200, { games: decorateGames(await games()) }];
    }
    if (m === "GET" && (p === "/api/guilds" || (r = p.match(/^\/api\/games\/([a-z0-9-]{1,40})\/guilds$/)))) {
      readLimit(req);
      const slug = await gameSlug(r ? r[1] : url.searchParams.get("game"));
      const data = await gameGuilds(slug);
      const q = text(url.searchParams.get("q"), 60).toLowerCase();
      return [200, { game: data.game, games: decorateGames(await games()), guilds: (data.guilds || []).filter(g => !q || String(g.name).toLowerCase().includes(q)) }];
    }
    if (m === "GET" && (r = p.match(/^\/api\/games\/([a-z0-9-]{1,40})\/rating$/))) {
      readLimit(req);
      return [200, await gameRating(await gameSlug(r[1]))];
    }
    if (m === "GET" && (r = p.match(/^\/api\/games\/([a-z0-9-]{1,40})\/tournaments$/))) {
      readLimit(req);
      const slug = await gameSlug(r[1]);
      return [200, { tournaments: (await rpc("a782_tournament_list", { p_game_slug: slug })) || [] }];
    }
    if (m === "GET" && (r = p.match(/^\/api\/tournaments\/([a-z0-9-]{3,60})$/)) && TOURNEY_SLUG.test(r[1])) {
      readLimit(req);
      let viewer = null;
      if (user && Number(user.telegramId) > 0) viewer = await accountOf(user);
      const [tournament, fixtures, meta] = await Promise.all([rpc("a782_tournament_detail", { p_slug: r[1], p_viewer: viewer }), rpc("a782_tournament_fixtures", { p_slug: r[1], p_viewer: viewer }),
        rpc("a782_tournament_meta", { p_slug: r[1], p_tournament: null })]);
      return [200, { tournament: { ...tournament, fixtures: fixtures || [], meta: meta || null }, isAdmin: isAdmin(req) }];
    }
    // --- Гильдия басшысы: турнирге тіркелу, құрам
    if (m === "POST" && (r = p.match(/^\/api\/tournaments\/([^/]+)\/register$/))) {
      limit(req, user, "tournament", 30, 60e3);
      const b = await body(req); const who = await manager(req, user);
      const reg = await rpc("a782_register_guild", { p_actor: who.actor, p_actor_kind: who.kind, p_tournament: id(r[1]), p_guild: id(b.guildId) });
      return [200, { ok: true, registration: reg }];
    }
    if (m === "POST" && (r = p.match(/^\/api\/tournaments\/fixtures\/([^/]+)\/report$/))) {
      limit(req, user, "tournament", 30, 60e3);
      const b = await body(req); const actor = await accountOf(user);
      const sa = intOrNull(b.scoreA, 0, 999), sb = intOrNull(b.scoreB, 0, 999); if (sa == null || sb == null) fail(400, "invalid");
      const proof = text(b.proofUrl, 500); if (!/^https:\/\/[^\s<>"']{8,}$/.test(proof)) fail(400, "invalid_proof");
      const kind = PROOF_KINDS.has(b.proofKind) ? b.proofKind : "screenshot";
      const rid = await rpc("a782_submit_fixture_report", { p_actor: actor, p_actor_kind: "guild_leader", p_fixture: id(r[1]), p_guild: id(b.guildId), p_score_a: sa, p_score_b: sb, p_proof_url: proof, p_note: text(b.note, 500), p_proof_kind: kind });
      return [200, { ok: true, id: rid }];
    }
    if (m === "POST" && (r = p.match(/^\/api\/tournaments\/fixtures\/([^/]+)\/evidence$/))) {
      // Қосымша дәлел: тек қосылады (өзгертілмейді, өшірілмейді) — тексеріс SQL-де
      limit(req, user, "tournament", 30, 60e3);
      const b = await body(req); const actor = await accountOf(user);
      const url = text(b.url, 500); if (!/^https:\/\/[^\s<>"']{8,}$/.test(url)) fail(400, "invalid_proof");
      if (!PROOF_KINDS.has(b.kind)) fail(400, "invalid");
      const eid = await rpc("a782_submit_fixture_evidence", { p_actor: actor, p_actor_kind: "guild_leader", p_fixture: id(r[1]), p_guild: id(b.guildId), p_url: url, p_kind: b.kind, p_note: text(b.note, 500) });
      return [200, { ok: true, id: eid }];
    }
    if (m === "POST" && (r = p.match(/^\/api\/tournaments\/fixtures\/([^/]+)\/time-request$/))) {
      limit(req, user, "tournament", 30, 60e3);
      const b = await body(req); const actor = await accountOf(user);
      const reason = text(b.reason, 300); if (reason.length < 3) fail(400, "reason_required");
      const rid = await rpc("a782_request_fixture_time", { p_actor: actor, p_actor_kind: "guild_leader", p_fixture: id(r[1]), p_guild: id(b.guildId), p_at: when(b.at, true), p_reason: reason });
      return [200, { ok: true, id: rid }];
    }
    if (m === "POST" && (r = p.match(/^\/api\/tournaments\/registrations\/([^/]+)\/withdraw$/))) {
      limit(req, user, "tournament", 30, 60e3);
      const who = await manager(req, user);
      await rpc("a782_withdraw_registration", { p_actor: who.actor, p_actor_kind: who.kind, p_registration: id(r[1]) });
      return [200, { ok: true }];
    }
    if (m === "PUT" && (r = p.match(/^\/api\/tournaments\/registrations\/([^/]+)\/roster$/))) {
      limit(req, user, "tournament", 30, 60e3);
      const b = await body(req); const who = await manager(req, user);
      await rpc("a782_set_roster", { p_actor: who.actor, p_actor_kind: who.kind, p_registration: id(r[1]), p_main: uuidList(b.main, 50), p_subs: uuidList(b.subs, 20) });
      return [200, { ok: true }];
    }
    if (m === "GET" && p === "/api/guilds/mine") {
      readLimit(req);
      if (!user) fail(401, "auth");
      if (!Number(user.telegramId)) return [200, { linked: false, guilds: [] }];
      return [200, { linked: true, guilds: await myGuilds(await accountOf(user)) }];
    }
    if (m === "GET" && (r = p.match(/^\/api\/guilds\/([a-z0-9-]{3,40})$/)) && SLUG.test(r[1])) {
      readLimit(req);
      let viewer = null;
      if (user && Number(user.telegramId) > 0) viewer = await accountOf(user);
      const [profile, history, sites] = await Promise.all([rpc("a782_guild_profile", { p_slug: r[1], p_viewer: viewer }), rpc("a782_guild_rating_history", { p_guild_slug: r[1] }),
        rpc("a782_guild_member_sites", { p_slug: r[1] })]);
      if (!profile) fail(404, "not_found");
      (profile.members || []).forEach(x => { x._site = sites && sites[x.id]; withSite(x); });
      return [200, { guild: profile, standing: await standing(profile.game, profile.slug), ratingHistory: (history || []).slice(0, 50), canManage: isAdmin(req) || profile.viewer?.role === "leader" }];
    }
    // «Хабарласу»: ойыншы профилінде өзі жазған Telegram username-ға бағыттау. Username бетте/JSON-да көрсетілмейді.
    if (m === "GET" && (r = p.match(/^\/api\/players\/([0-9a-fA-F-]{36})\/contact$/))) {
      readLimit(req);
      const player = await rpc("a782_player_profile", { p_id: id(r[1]) });
      const card = player && player._site && siteProfile ? siteProfile(String(player._site)) : null;
      if (!card || !card.tg) fail(404, "not_found");
      return [302, null, { Location: "https://t.me/" + encodeURIComponent(card.tg) }];
    }
    // Ойыншы профилі: ашық, тек оқу. Идентификатор — accounts.id (Telegram ID емес)
    if (m === "GET" && (r = p.match(/^\/api\/players\/([0-9a-fA-F-]{36})$/))) {
      readLimit(req);
      const player = await rpc("a782_player_profile", { p_id: id(r[1]) });
      if (!player) fail(404, "not_found");
      withSite(player, true);
      player.guilds = await Promise.all((player.guilds || []).map(async g => ({ ...g, standing: await standing(g.game, g.slug) })));
      return [200, { player, canEdit: isAdmin(req) }];
    }
    // --- Ойыншы
    if (m === "POST" && (r = p.match(/^\/api\/guilds\/([^/]+)\/apply$/))) {
      limit(req, user, "apply", 10, 36e5);
      const b = await body(req);
      const appId = await rpc("a782_apply_to_guild", { p_account: await accountOf(user), p_guild: id(r[1]), p_message: text(b.message, 300) });
      return [200, { ok: true, application: appId }];
    }
    if (m === "POST" && (r = p.match(/^\/api\/guilds\/applications\/([^/]+)\/withdraw$/))) {
      limit(req, user, "write", 30, 60e3);
      await rpc("a782_withdraw_application", { p_account: await accountOf(user), p_application: id(r[1]) });
      return [200, { ok: true }];
    }
    // --- Басшы немесе иесі
    if (m === "GET" && (r = p.match(/^\/api\/guilds\/([^/]+)\/manage$/))) {
      readLimit(req);
      const who = await manager(req, user);
      const view = await rpc("a782_guild_manage_view", { p_actor: who.actor, p_actor_kind: who.kind, p_guild: id(r[1]) });
      return [200, { ...view, permissions: await rpc("a782_leader_permissions", { p_guild: id(r[1]) }) }];
    }
    if (m === "PUT" && (r = p.match(/^\/api\/guilds\/([^/]+)\/profile$/))) {
      limit(req, user, "write", 30, 60e3);
      const b = await body(req); const who = await manager(req, user);
      const name = text(b.name, 60); if (name.length < 2) fail(400, "invalid");
      await rpc("a782_update_guild_profile", { p_actor: who.actor, p_actor_kind: who.kind, p_guild: id(r[1]), p_name: name,
        p_description: text(b.description, 1000), p_telegram_url: optional(b.telegramUrl, TG_URL), p_accent_color: optional(b.accentColor, COLOR) });
      invalidate(); return [200, { ok: true }];
    }
    if (m === "PUT" && (r = p.match(/^\/api\/tournaments\/fixtures\/([^/]+)\/proof-image$/))) {
      // Матч дәлелінің скриншоты: тек осы гильдияның басшысы (не Owner+PIN); URL кейін есеппен/дәлелмен бірге жіберіледі,
      // матчқа қатысуды SQL (a782_submit_fixture_report / _evidence) тексереді. Жол proofs/… — гильдия суреттерінің тазалауына кірмейді.
      limit(req, user, "upload", 10, 10 * 60e3);
      return [200, await uploadProof(req, user, id(r[1]), id(url.searchParams.get("guild")))];
    }
    if (m === "PUT" && (r = p.match(/^\/api\/guilds\/([^/]+)\/media\/(logo|banner)$/))) {
      limit(req, user, "upload", 10, 10 * 60e3);
      return [200, await uploadMedia(req, user, id(r[1]), r[2])];
    }
    if (m === "DELETE" && (r = p.match(/^\/api\/guilds\/([^/]+)\/media\/(logo|banner)$/))) {
      limit(req, user, "write", 30, 60e3);
      const who = await manager(req, user); const g = id(r[1]);
      await rpc("a782_set_guild_media", { p_actor: who.actor, p_actor_kind: who.kind, p_guild: g, p_kind: r[2], p_url: null });
      invalidate(); await drainMediaCleanup(); return [200, { ok: true }];
    }
    if (m === "POST" && (r = p.match(/^\/api\/guilds\/applications\/([^/]+)\/decide$/))) {
      limit(req, user, "write", 60, 60e3);
      const b = await body(req); if (typeof b.approve !== "boolean") fail(400, "invalid");
      const who = await manager(req, user);
      await rpc("a782_decide_application", { p_actor: who.actor, p_actor_kind: who.kind, p_application: id(r[1]), p_approve: b.approve });
      invalidate(); return [200, { ok: true }];
    }
    if (m === "POST" && (r = p.match(/^\/api\/guilds\/([^/]+)\/members\/([^/]+)$/))) {
      limit(req, user, "write", 30, 60e3);
      const b = await body(req); if (!["promote", "demote", "remove"].includes(b.action)) fail(400, "invalid");
      const who = await manager(req, user);
      await rpc("a782_manage_member", { p_actor: who.actor, p_actor_kind: who.kind, p_guild: id(r[1]), p_target: id(r[2]), p_action: b.action, p_reason: text(b.reason, 300) });
      invalidate(); return [200, { ok: true }];
    }
    // Мүше атағы (көрінетін ат, мысалы «Капитан»). Рөл мен құқық өзгермейді. Owner не басшы ('members' құқығы) — SQL тексереді.
    if (m === "PUT" && (r = p.match(/^\/api\/guilds\/([^/]+)\/members\/([^/]+)\/title$/))) {
      limit(req, user, "write", 30, 60e3);
      const b = await body(req); const title = text(b.title, 25);
      if (title.length > 24 || /[<>]/.test(title)) fail(400, "invalid");
      const who = await manager(req, user);
      await rpc("a782_set_member_title", { p_actor: who.actor, p_actor_kind: who.kind, p_guild: id(r[1]), p_target: id(r[2]), p_title: title || null });
      invalidate(); return [200, { ok: true }];
    }
    if (m === "POST" && (r = p.match(/^\/api\/guilds\/([^/]+)\/transfer$/))) {
      limit(req, user, "transfer", 10, 60e3); // жеке санағыш: профиль өзгерістері басшылық беруді бұғаттамайды
      const b = await body(req); const who = await manager(req, user);
      const reason = text(b.reason, 300); if (reason.length < 3) fail(400, "reason_required");
      await rpc("a782_transfer_guild_leadership", { p_guild_id: id(r[1]), p_new_leader: id(b.accountId), p_actor: who.actor, p_actor_kind: who.kind, p_reason: reason });
      invalidate(); return [200, { ok: true }];
    }
    // --- Тек иесі
    if (p.startsWith("/api/admin/tournament") || p.startsWith("/api/admin/rating")) {
      if (!isAdmin(req)) fail(403, "forbidden");
      limit(req, user, "admin", 120, 60e3);
      if (m === "GET" && p === "/api/admin/tournaments") {
        const out = await rpc("a782_admin_tournaments", { p_game_slug: await gameSlug(url.searchParams.get("game")) });
        // R10: тоқтату күйі (a782_admin_tournaments өзгертілмейді — бөлек оқылады)
        const ids = ((out && out.tournaments) || []).filter(t => t.status === "ongoing").map(t => t.id);
        if (ids.length) {
          const st = (await rpc("a782_admin_pause_state", { p_ids: ids })) || {};
          for (const t of out.tournaments) { const x = st[t.id]; t.paused_at = x ? x.paused_at : null; t.pause_reason = x ? x.pause_reason : null; }
        }
        return [200, out];
      }
      if (m === "POST" && p === "/api/admin/tournaments") {
        const t = await rpc("a782_admin_save_tournament", tournamentArgs(await body(req), null)); invalidate(); return [200, { ok: true, id: t }];
      }
      if (m === "PUT" && (r = p.match(/^\/api\/admin\/tournaments\/([^/]+)$/))) {
        await rpc("a782_admin_save_tournament", tournamentArgs(await body(req), id(r[1]))); invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/([^/]+)\/status$/))) {
        const b = await body(req); if (!["draft", "registration", "ongoing", "cancelled"].includes(b.status)) fail(400, "invalid");
        await rpc("a782_admin_set_tournament_status", { p_actor: null, p_id: id(r[1]), p_status: b.status }); invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/registrations\/([^/]+)\/decide$/))) {
        const b = await body(req); if (typeof b.approve !== "boolean") fail(400, "invalid");
        await rpc("a782_admin_decide_registration", { p_actor: null, p_registration: id(r[1]), p_approve: b.approve }); return [200, { ok: true }];
      }
      if (m === "GET" && (r = p.match(/^\/api\/admin\/tournaments\/([^/]+)\/fixtures$/))) {
        const tid = id(r[1]);
        const [fixtures, meta] = await Promise.all([rpc("a782_admin_fixtures", { p_tournament: tid }), rpc("a782_tournament_meta", { p_slug: null, p_tournament: tid })]);
        return [200, { fixtures: fixtures || [], meta: meta || null }];
      }
      if (m === "PUT" && (r = p.match(/^\/api\/admin\/tournaments\/([^/]+)\/timing$/))) {
        const b = await body(req);
        const late = intOrNull(b.lateWaitMinutes, 0, 120), dl = intOrNull(b.reportDeadlineMinutes, 10, 1440);
        if (late == null || dl == null) fail(400, "invalid");
        await rpc("a782_admin_set_tournament_timing", { p_actor: null, p_tournament: id(r[1]), p_late: late, p_deadline: dl, p_reason: text(b.reason, 500) });
        invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/([^/]+)\/fixtures$/))) {
        const b = await body(req);
        const fid = await rpc("a782_admin_create_fixture", { p_actor: null, p_tournament: id(r[1]), p_guild_a: id(b.guildA), p_guild_b: id(b.guildB), p_round: text(b.round, 60), p_at: when(b.at, false) });
        invalidate(); return [200, { ok: true, id: fid }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/([^/]+)\/bracket$/))) {
        // Плей-офф торы: гильдиялар реті — жұптар (1–2, 3–4, ...); өлшемі мен тексерісі SQL-де
        const b = await body(req);
        if (!Array.isArray(b.guilds) || b.guilds.length > 64) fail(400, "invalid");
        const gap = intOrNull(b.gapMinutes ?? 0, 0, 10080); if (gap == null) fail(400, "invalid");
        const n = await rpc("a782_admin_create_bracket", { p_actor: null, p_tournament: id(r[1]), p_guilds: b.guilds.map(id), p_first_at: when(b.firstAt, false), p_gap_minutes: gap });
        invalidate(); return [200, { ok: true, size: n }];
      }
      if (m === "PUT" && (r = p.match(/^\/api\/admin\/tournaments\/fixtures\/([^/]+)\/time$/))) {
        // Себеп берілсе — себебімен аудитке (R10); берілмесе — бұрынғы функция (үйлесімділік)
        const b = await body(req);
        if (b.reason != null) {
          await rpc("a782_admin_set_fixture_time", { p_actor: null, p_fixture: id(r[1]), p_at: when(b.at, true), p_reason: reasonOf(b) });
        } else {
          await rpc("a782_admin_reschedule_fixture", { p_actor: null, p_fixture: id(r[1]), p_at: when(b.at, true) });
        }
        invalidate(); return [200, { ok: true }];
      }
      // --- R10: Tournament Admin Control. Бәрінде себеп міндетті (3–300), тексеріс пен аудит SQL-де.
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/fixtures\/([^/]+)\/forfeit$/))) {
        const b = await body(req);
        const mid = await rpc("a782_admin_forfeit_fixture", { p_actor: null, p_fixture: id(r[1]), p_loser: id(b.loserId), p_reason: reasonOf(b) });
        invalidate(); return [200, { ok: true, match: mid }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/fixtures\/([^/]+)\/replace$/))) {
        const b = await body(req);
        const fid = await rpc("a782_admin_replace_fixture_guild", { p_actor: null, p_fixture: id(r[1]), p_old: id(b.oldGuildId), p_new: id(b.newGuildId), p_reason: reasonOf(b) });
        invalidate(); return [200, { ok: true, id: fid }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/fixtures\/([^/]+)\/swap$/))) {
        const b = await body(req);
        const out = await rpc("a782_admin_swap_fixture_guilds", { p_actor: null, p_fixture1: id(r[1]), p_guild1: id(b.guildId), p_fixture2: id(b.otherFixtureId), p_guild2: id(b.otherGuildId), p_reason: reasonOf(b) });
        invalidate(); return [200, { ok: true, ...(out || {}) }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/fixtures\/([^/]+)\/reopen$/))) {
        await rpc("a782_admin_reopen_fixture", { p_actor: null, p_fixture: id(r[1]), p_reason: reasonOf(await body(req)) });
        invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/([^/]+)\/pause$/))) {
        const b = await body(req); if (typeof b.paused !== "boolean") fail(400, "invalid");
        await rpc("a782_admin_pause_tournament", { p_actor: null, p_tournament: id(r[1]), p_pause: b.paused, p_reason: reasonOf(b) });
        invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/fixtures\/([^/]+)\/confirm$/))) {
        const b = await body(req); const sa = intOrNull(b.scoreA, 0, 999), sb = intOrNull(b.scoreB, 0, 999); if (sa == null || sb == null) fail(400, "invalid");
        const mid = await rpc("a782_admin_confirm_fixture", { p_actor: null, p_fixture: id(r[1]), p_score_a: sa, p_score_b: sb }); invalidate(); return [200, { ok: true, match: mid }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/fixtures\/([^/]+)\/resolve$/))) {
        // Owner шешімі: approve / reject / request_evidence. Даулы матчта және бас тартуда себеп міндетті (SQL тексереді)
        const b = await body(req);
        if (!["approve", "reject", "request_evidence"].includes(b.decision)) fail(400, "invalid");
        const sa = intOrNull(b.scoreA, 0, 999), sb = intOrNull(b.scoreB, 0, 999);
        if (b.decision === "approve" && (sa == null || sb == null)) fail(400, "invalid");
        const mid = await rpc("a782_admin_resolve_fixture", { p_actor: null, p_fixture: id(r[1]), p_decision: b.decision, p_score_a: sa, p_score_b: sb, p_reason: text(b.reason, 500) });
        invalidate(); return [200, { ok: true, match: mid || null }];
      }
      if (m === "PUT" && (r = p.match(/^\/api\/admin\/tournaments\/fixtures\/([^/]+)\/video$/))) {
        const b = await body(req); if (typeof b.required !== "boolean") fail(400, "invalid");
        await rpc("a782_admin_set_fixture_video", { p_actor: null, p_fixture: id(r[1]), p_required: b.required }); invalidate(); return [200, { ok: true }];
      }
      if (m === "GET" && p === "/api/admin/tournaments/review-queue") {
        return [200, { queue: (await rpc("a782_admin_review_queue", {})) || [] }];
      }
      if (m === "GET" && (r = p.match(/^\/api\/admin\/tournaments\/([^/]+)\/sanctions$/))) {
        return [200, { sanctions: (await rpc("a782_admin_sanctions", { p_tournament: id(r[1]) })) || [] }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/([^/]+)\/sanctions$/))) {
        // Ескерту не шеттету (шеттетуде қалған матчтар техникалық жеңіліс). Қайтарылмайды — журналда
        const b = await body(req);
        if (!["warning", "disqualify"].includes(b.kind)) fail(400, "invalid");
        const reason = text(b.reason, 500); if (reason.length < 5) fail(400, "reason_required");
        const n = await rpc("a782_admin_sanction_guild", { p_actor: null, p_tournament: id(r[1]), p_guild: id(b.guildId), p_kind: b.kind, p_reason: reason, p_fixture: b.fixtureId ? id(b.fixtureId) : null });
        invalidate(); return [200, { ok: true, technicalLosses: n }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/fixtures\/([^/]+)\/correct$/))) {
        // Расталған нәтижені түзету: себебі міндетті, журналға жазылады, плей-оффта ережелері SQL-де
        const b = await body(req); const sa = intOrNull(b.scoreA, 0, 999), sb = intOrNull(b.scoreB, 0, 999); if (sa == null || sb == null) fail(400, "invalid");
        const reason = text(b.reason, 300); if (reason.length < 3) fail(400, "reason_required");
        await rpc("a782_admin_correct_fixture", { p_actor: null, p_fixture: id(r[1]), p_score_a: sa, p_score_b: sb, p_reason: reason }); invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/fixtures\/([^/]+)\/cancel$/))) {
        await rpc("a782_admin_cancel_fixture", { p_actor: null, p_fixture: id(r[1]) }); invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/time-requests\/([^/]+)\/decide$/))) {
        const b = await body(req); if (typeof b.approve !== "boolean") fail(400, "invalid");
        await rpc("a782_admin_decide_time_request", { p_actor: null, p_request: id(r[1]), p_approve: b.approve }); invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/([^/]+)\/guilds$/))) {
        const reg = await rpc("a782_admin_add_guild", { p_actor: null, p_tournament: id(r[1]), p_guild: id((await body(req)).guildId) });
        invalidate(); return [200, { ok: true, id: reg }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/([^/]+)\/matches$/))) {
        const b = await body(req);
        const sa = intOrNull(b.scoreA, 0, 999), sb = intOrNull(b.scoreB, 0, 999);
        if (sa == null || sb == null) fail(400, "invalid");
        const res = await rpc("a782_admin_record_match_once", { p_actor: null, p_tournament: id(r[1]), p_guild_a: id(b.guildA), p_guild_b: id(b.guildB), p_score_a: sa, p_score_b: sb,
          p_round: text(b.round, 60), p_request_id: id(b.requestId) });
        invalidate(); return [200, { ok: true, id: res && res.id, replayed: !!(res && res.replayed) }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/matches\/([^/]+)\/replay$/))) {
        const b = await body(req);
        const sa = intOrNull(b.scoreA, 0, 999), sb = intOrNull(b.scoreB, 0, 999);
        if (sa == null || sb == null) fail(400, "invalid");
        const res = await rpc("a782_admin_record_replay", { p_actor: null, p_match: id(r[1]), p_score_a: sa, p_score_b: sb, p_reason: text(b.reason, 500), p_request_id: id(b.requestId) });
        invalidate(); return [200, { ok: true, id: res && res.id, replayed: !!(res && res.replayed) }];
      }
      if (m === "DELETE" && (r = p.match(/^\/api\/admin\/tournaments\/matches\/([^/]+)$/))) {
        await rpc("a782_admin_delete_match", { p_actor: null, p_match: id(r[1]) }); invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/([^/]+)\/results$/))) {
        const b = await body(req);
        if (!Array.isArray(b.results) || !b.results.length || b.results.length > 256) fail(400, "invalid");
        const results = b.results.map(x => ({ guild_id: id(x && x.guildId), place: intOrNull(x && x.place, 1, 256) ?? fail(400, "invalid") }));
        await rpc("a782_admin_record_results", { p_actor: null, p_tournament: id(r[1]), p_results: results }); invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/tournaments\/([^/]+)\/award$/))) {
        const n = await rpc("a782_admin_award_tournament_rating", { p_actor: null, p_tournament: id(r[1]) }); invalidate(); return [200, { ok: true, events: n }];
      }
      if (m === "POST" && p === "/api/admin/rating-formulas") {
        const b = await body(req); const c = b.config;
        if (!c || typeof c !== "object" || Array.isArray(c)) fail(400, "invalid");
        const config = { type: "placement_table", places: c.places, participation: c.participation, min_guilds: c.min_guilds };
        if (c.match_win != null && c.match_win !== "" && c.match_win !== 0) config.match_win = c.match_win; // міндетті емес: жеңіс үшін ұпай
        const f = await rpc("a782_admin_save_rating_formula", { p_actor: null, p_game_slug: await gameSlug(b.game), p_config: config, p_note: text(b.note, 500) });
        return [200, { ok: true, id: f }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/rating-formulas\/(\d{1,15})\/approve$/))) {
        if ((await body(req)).confirm !== true) fail(400, "confirm_required"); // иесінің нақты растауы
        await rpc("a782_admin_approve_rating_formula", { p_actor: null, p_formula: Number(r[1]) }); invalidate(); return [200, { ok: true }];
      }
    }
    // Owner: ойыншы атын түзету. PIN (isAdmin) + себеп; SQL audit_log-қа жазады.
    // Сайт аккаунты байланысқан болса, сайттағы ник те жаңарады — әйтпесе келесі кіруде ensure_account ескі никті қайта жазады.
    if (m === "PUT" && (r = p.match(/^\/api\/admin\/players\/([^/]+)\/name$/))) {
      if (!isAdmin(req)) fail(403, "forbidden");
      limit(req, user, "admin", 120, 60e3);
      const b = await body(req);
      const name = text(b.name, 41), reason = text(b.reason, 300);
      if (!name || name.length > 24) fail(400, "invalid"); // сайт ник шегі 24 — екі жақ бірдей болуы үшін
      if (reason.length < 3) fail(400, "reason_required");
      const res = await rpc("a782_admin_set_player_name", { p_actor: null, p_account: id(r[1]), p_name: name, p_reason: reason });
      if (res?.legacy_site_id && renameSiteUser) await renameSiteUser(String(res.legacy_site_id), name);
      accountCache.clear(); invalidate();
      return [200, { ok: true, name: res?.name || name }];
    }
    if (p.startsWith("/api/admin/guild")) {
      if (!isAdmin(req)) fail(403, "forbidden");
      limit(req, user, "admin", 120, 60e3);
      if (m === "GET" && p === "/api/admin/guilds") return [200, { guilds: (await rpc("a782_admin_guild_list", {})) || [] }];
      if (m === "POST" && (r = p.match(/^\/api\/admin\/guilds\/([^/]+)\/leader-permissions$/))) {
        const b = await body(req); if (!Array.isArray(b.perms) || b.perms.length > 20 || !b.perms.every(x => typeof x === "string" && /^[a-z_]{3,30}$/.test(x))) fail(400, "invalid");
        await rpc("a782_admin_set_leader_perms", { p_actor: null, p_guild: id(r[1]), p_perms: b.perms }); invalidate(); return [200, { ok: true }];
      }
      if (m === "GET" && p === "/api/admin/guild-games") {
        const { data, error } = await supabase.from("games").select("slug, name, status, sort_order").order("sort_order");
        if (error) fail(500, "generic"); return [200, { games: data || [] }];
      }
      if (m === "POST" && p === "/api/admin/guild-games") {
        const b = await body(req); const slug = text(b.slug, 40); const name = text(b.name, 60);
        const sortOrder = intOrNull(b.sortOrder, 0, 10000) ?? 100;
        if (!GAME_SLUG.test(slug) || !name) fail(400, "invalid");
        const { error } = await supabase.from("games").insert({ slug, name, sort_order: sortOrder });
        if (error) fail(...(SQL_STATUS[error.code] || [500, "generic"])); invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && p === "/api/admin/guilds") {
        const b = await body(req); const tg = Number(b.leaderTelegramId);
        if (!SLUG.test(text(b.slug, 40)) || RESERVED.has(text(b.slug, 40)) || text(b.name, 60).length < 2 || !Number.isSafeInteger(tg) || tg <= 0) fail(400, "invalid");
        const guild = await rpc("a782_create_guild", { p_actor: null, p_slug: text(b.slug, 40), p_name: text(b.name, 60), p_game: text(b.game, 60),
          p_description: text(b.description, 1000), p_telegram_url: optional(b.telegramUrl, TG_URL), p_accent_color: optional(b.accentColor, COLOR),
          p_leader_telegram_id: tg, p_leader_name: text(b.leaderName, 40) || "Leader", p_note: text(b.note, 300) });
        invalidate(); return [200, { ok: true, id: guild }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/guilds\/([^/]+)\/leader$/))) {
        const b = await body(req); const tg = Number(b.telegramId); const reason = text(b.reason, 300);
        if (!Number.isSafeInteger(tg) || tg <= 0 || reason.length < 3) fail(400, "invalid");
        await rpc("a782_admin_set_leader", { p_actor: null, p_guild: id(r[1]), p_telegram_id: tg, p_name: text(b.name, 40) || "Leader", p_reason: reason });
        invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/guilds\/([^/]+)\/status$/))) {
        const b = await body(req); const until = b.until ? new Date(b.until) : null;
        if (until && !(until > new Date())) fail(400, "invalid");
        await rpc("a782_set_guild_status", { p_actor: null, p_guild: id(r[1]), p_status: text(b.status, 20), p_reason: text(b.reason, 300), p_until: until ? until.toISOString() : null });
        invalidate(); return [200, { ok: true }];
      }
      if (m === "POST" && (r = p.match(/^\/api\/admin\/guilds\/([^/]+)\/alliance$/))) {
        const b = await body(req); if (typeof b.member !== "boolean") fail(400, "invalid");
        await rpc("a782_set_alliance", { p_actor: null, p_guild: id(r[1]), p_member: b.member, p_reason: text(b.reason, 300) });
        invalidate(); return [200, { ok: true }];
      }
      if (m === "GET" && p === "/api/admin/guild-audit") {
        const g = url.searchParams.get("guild");
        let q = supabase.from("audit_log").select("id, action, actor_kind, entity_id, details, created_at").eq("entity_type", "guild").order("id", { ascending: false }).limit(200);
        if (g) q = q.eq("entity_id", id(g));
        const { data, error } = await q; if (error) fail(500, "generic"); return [200, { events: data || [] }];
      }
    }
    return null;
  }

  // true қайтарса, сұраныс өңделді
  async function handle(req, res, url, send) {
    const P = url.pathname;
    if (!["/api/guilds", "/api/games", "/api/tournaments", "/api/admin/guild", "/api/admin/tournament", "/api/admin/rating", "/api/players/", "/api/admin/players/"].some(x => P === x || P.startsWith(x))) return false;
    try {
      const out = await route(req, url);
      if (!out) return false;
      if (res.destroyed) return true;
      if (out[0] === 302) { res.writeHead(302, { Location: out[2].Location, "Cache-Control": "no-store", "Referrer-Policy": "no-referrer" }); res.end(); }
      else send(res, out[0], out[1]);
    } catch (e) {
      const status = e.status || 500;
      if (status === 500) log.error(e);
      if (!res.destroyed) { if (status === 413 || status === 408) res.setHeader("Connection", "close"); send(res, status, { error: status === 500 ? "generic" : e.code }); }
    }
    return true;
  }
  return { handle, drainMediaCleanup, _test: { publicPrefix, storageReady } };
}

module.exports = { createGuildApi };
