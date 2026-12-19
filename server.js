// A782 DIGITAL — backend v3. Node.js 18+, басқа пакет қажет емес.
const http = require("http");
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const { createClient } = require("@supabase/supabase-js");
const { createGuildApi } = require("./lib/guilds");
const backup = require("./lib/backup");
const { createSiteStore } = require("./lib/sitestore");
const siteImages = require("./lib/siteimages");
const oidc = require("./lib/oidc");

const supabase =
  process.env.SUPABASE_URL &&
  process.env.SUPABASE_SECRET_KEY
    ? createClient(
        process.env.SUPABASE_URL,
        process.env.SUPABASE_SECRET_KEY,
        {
          auth: {
            persistSession: false,
            autoRefreshToken: false
          }
        }
      )
    : null;
const PORT = process.env.PORT || 3000;
const DATA_FILE = path.join(__dirname, "data.json");
// Serve only the front end; the database stays private.
const rootIndex = path.join(__dirname, "public", "index.html");
const indexFile = fs.existsSync(rootIndex) ? rootIndex : path.join(__dirname, "public", "index.html");
// VIP дайын болғанша жабық: жаңа сынақ/тапсырыс қабылданбайды. Бұрынғы VIP-тер мен деректер сақталады.
const VIP_PUBLIC = process.env.VIP_PUBLIC === "1";
const ADMIN_PIN = process.env.ADMIN_PIN || crypto.randomBytes(3).toString("hex");
// PIN мәні ешқашан логқа шықпайды: тек әлсіз екені туралы ескерту (ұзындығы < 8 немесе бір ғана таңба түрі)
if (process.env.ADMIN_PIN && (ADMIN_PIN.length < 8 || /^(\d+|[a-z]+|[A-Z]+)$/.test(ADMIN_PIN))) console.warn("ADMIN_PIN әлсіз: кемінде 8 таңба, әріп пен сан аралас болсын");
// Configure ONLY in Render Environment. Fail closed when no owner email is configured.
const ADMIN_EMAIL = String(process.env.ADMIN_EMAIL || "").trim().toLowerCase();
// Owner — бот растаған тұрақты сандық Telegram ID бойынша (боттағы ADMIN_ID-мен бірдей мән). Username ешқашан құқық бермейді.
// ADMIN_TELEGRAM_ID қойылса, тек сол ереже жұмыс істейді (ADMIN_EMAIL еленбейді); мәні қате болса — Owner жоқ.
// ADMIN_TELEGRAM_ID жоқ болса ғана бұрынғы ADMIN_EMAIL ережесі (ауысу кезеңі).
const ADMIN_TELEGRAM_ID_RAW = String(process.env.ADMIN_TELEGRAM_ID || "").trim();
const ADMIN_TELEGRAM_ID = /^[1-9][0-9]{0,15}$/.test(ADMIN_TELEGRAM_ID_RAW) && Number.isSafeInteger(Number(ADMIN_TELEGRAM_ID_RAW)) ? ADMIN_TELEGRAM_ID_RAW : "";
if (ADMIN_TELEGRAM_ID_RAW && !ADMIN_TELEGRAM_ID) console.error("ADMIN_TELEGRAM_ID қате: Owner режимі өшік");
const isOwnerAccount = u => {
  if (!u) return false;
  if (ADMIN_TELEGRAM_ID_RAW) return !!ADMIN_TELEGRAM_ID && String(u.telegramId || "") === ADMIN_TELEGRAM_ID;
  return !!(ADMIN_EMAIL && /^[^\s@]+@gmail\.com$/.test(ADMIN_EMAIL) && String(u.email || "").trim().toLowerCase() === ADMIN_EMAIL);
};
// GOOGLE / APPLE АРҚЫЛЫ КІРУ. Render Environment-те айнымалы қойылса ғана батырма шығады.
// Бұл — ашық идентификатор (құпия емес): ол браузерге де беріледі. Құпия кілт (client secret) керек емес.
// GOOGLE_CLIENT_ID — Google Cloud-тағы "OAuth client ID" (…apps.googleusercontent.com).
// APPLE_CLIENT_ID — Apple-дағы "Services ID" (мысалы com.a782.web). Ақылы Apple Developer аккаунты керек,
// сондықтан әзірге қойылмайды: қойылмаса Apple батырмасы сайтта мүлдем көрінбейді.
const envId = (name, re) => { const v = String(process.env[name] || "").trim(); if (v && !re.test(v)) console.error(name + " қате: өшірулі"); return re.test(v) ? v : ""; };
const GOOGLE_CLIENT_ID = envId("GOOGLE_CLIENT_ID", /^[\w.-]{10,200}\.apps\.googleusercontent\.com$/);
const APPLE_CLIENT_ID = envId("APPLE_CLIENT_ID", /^[A-Za-z0-9.-]{3,150}$/);
const oidcVerifier = oidc.createVerifier({ clientIds: { google: GOOGLE_CLIENT_ID, apple: APPLE_CLIENT_ID } });
// Тексерілген Google/Apple деректері сұранысқа осы жерде байланады (клиент оны өз денесіне жазып жібере алмайды)
const verifiedOidc = new WeakMap();
// Demo төлем тек әдейі қосылса істейді (DEMO_PAY=1). Әдепкіде өшірулі.
const DEMO_PAY = process.env.DEMO_PAY === "1";
// Сайт деректері: Supabase PostgreSQL (әдепкі). data.json тек SITE_STORE=file болса (жергілікті әзірлеу/тест).
// JSONBin енді қолданылмайды.
const FILE_STORE = process.env.SITE_STORE === "file";
if (!FILE_STORE && !supabase) {
  console.error("Supabase бапталмаған (SUPABASE_URL / SUPABASE_SECRET_KEY). Жергілікті әзірлеу үшін SITE_STORE=file");
  process.exit(1);
}
if (process.env.JSONBIN_ID || process.env.JSONBIN_KEY) console.warn("JSONBIN_* айнымалылары енді қолданылмайды (көшуден кейін Render-ден өшіріңіз)");
const siteStore = FILE_STORE ? null : createSiteStore({ supabase });
const UA = "A782DIGITAL/3.0 (+https://t.me/ibutux)";
// MyMemory accepts at most 500 UTF-8 bytes per query.
function splitText(line) {
  const chunks = [];
  let rest = line;
  while (Buffer.byteLength(rest) > 500) {
    let bytes = 0, end = 0, boundary = 0;
    for (const char of rest) {
      bytes += Buffer.byteLength(char);
      if (bytes > 500) break;
      end += char.length;
      if (/\s/u.test(char)) boundary = end;
    }
    const cut = boundary || end;
    chunks.push(rest.slice(0, cut));
    rest = rest.slice(cut);
  }
  if (rest) chunks.push(rest);
  return chunks;
}

function createTranslator(userAgent, request = fetch) {
  const cache = new Map();
  const pending = new Map();
  async function translatePart(text, from, to) {
    const key = JSON.stringify([text, from, to]);
    if (cache.has(key)) return cache.get(key);
    if (pending.has(key)) return pending.get(key);
    const job = (async () => {
      const query = new URLSearchParams({q: text, langpair: from + "|" + to});
      const response = await request("https://api.mymemory.translated.net/get?" + query, {
        headers: {"User-Agent": userAgent}, signal: AbortSignal.timeout(10000)
      });
      if (!response.ok) throw new Error("translation_failed");
      const data = await response.json();
      const result = data.responseData?.translatedText;
      if (Number(data.responseStatus) !== 200 || data.quotaFinished || typeof result !== "string" || !result.trim()) {
        throw new Error("translation_failed");
      }
      const entities = {"&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": '"', "&#39;": "'"};
      const translated = result.trim().replace(/&(?:amp|lt|gt|quot|#39);/g, entity => entities[entity]);
      if (cache.size >= 2000) cache.delete(cache.keys().next().value);
      cache.set(key, translated);
      return translated;
    })();
    pending.set(key, job);
    try { return await job; }
    finally { pending.delete(key); }
  }
  return async function translate(text, from, to) {
    const output = [];
    for (const line of text.split(/(\r\n|[\r\n])/)) {
      for (const part of splitText(line)) {
        if (!part.trim()) { output.push(part); continue; }
        const translated = await translatePart(part.trim(), from, to);
        output.push(part.match(/^\s*/)[0], translated, part.match(/\s*$/)[0]);
      }
    }
    return output.join("");
  };
}

const translate = createTranslator(UA);
const ICONS = ["gift", "users", "gem", "bolt", "trophy", "shield", "star", "swords", "cube", "flame", "gamepad"];
const AVATARS = ["user", "gem", "bolt", "cube", "trophy", "shield", "star", "swords"];
const P_CATS = ["pack", "over", "design", "guide"];
const M_CATS = ["rpg", "pvp", "tech", "anime", "surv"];

console.log("Деректер:", FILE_STORE ? "data.json" : "Supabase");

const L3 = (kk, ru, en) => ({ kk, ru, en });
const blackRussiaGame = () => ({
  id: "blackrussia", name: "Black Russia", icon: "bolt", status: "live", link: "https://t.me/BlackRussia_A782",
  desc: L3("Black Russia ойыншыларының чаты. Ойындас тап, тәжірибеңмен бөліс!",
    "Чат игроков Black Russia. Находи напарников и делись опытом!",
    "A chat for Black Russia players. Find teammates and share tips!")
});
const VIP_TIERS = ["VIP-FREE", "VIP-PLUS", "VIP-PRO", "VIP-ULTRA"];
const VIP_META = {
  "VIP-FREE": { icon: "sparkles", color: "#8be9fd", perks: L3("7 күн ULTRA Studio|500 таңдаулы файл/ойын|9 профиль түсі және 5 жылдам сілтеме", "7 дней ULTRA Studio|До 500 избранных|9 тем и 5 быстрых ссылок", "7 days ULTRA Studio|500 saved items|9 themes and 5 shortcuts") },
  "VIP-PLUS": { icon: "star", color: "#48d5ff", perks: L3("60 таңдаулы сақта|3 профиль түсі және статус|1 жылдам сілтеме", "60 сохранённых|3 темы и статус|1 быстрый переход", "60 saved items|3 themes and status|1 quick link") },
  "VIP-PRO": { icon: "gem", color: "#b18cff", perks: L3("160 таңдаулы сақта|6 түс және профиль ұраны|3 жылдам сілтеме", "160 сохранённых|6 тем и подпись профиля|3 быстрых перехода", "160 saved items|6 themes and headline|3 shortcuts") },
  "VIP-ULTRA": { icon: "crown", color: "#ffc76d", perks: L3("500 таңдаулы сақта|9 эксклюзив түс және статус|5 жылдам сілтеме, ULTRA дизайн", "500 сохранённых|9 эксклюзивных тем и статус|5 быстрых ссылок, ULTRA стиль", "500 saved items|9 exclusive themes and status|5 shortcuts, ULTRA style") }
};
const tierOf = (plan) => VIP_TIERS.includes(plan?.tier) ? plan.tier : VIP_TIERS.includes(plan?.name?.toUpperCase()) ? plan.name.toUpperCase() : "VIP-PLUS";
const VIP_CAPS = {
  standard: { limit: 12, presets: [], shortcuts: 0 },
  "VIP-PLUS": { limit: 60, presets: ["cyan", "ocean", "mint"], shortcuts: 1 },
  "VIP-PRO": { limit: 160, presets: ["cyan", "ocean", "mint", "violet", "rose", "ember"], shortcuts: 3 },
  "VIP-ULTRA": { limit: 500, presets: ["cyan", "ocean", "mint", "violet", "rose", "ember", "gold", "aurora", "obsidian"], shortcuts: 5 }
};
const SHORTCUTS = ["home", "mc", "store", "streams", "vip", "me"];
const SITE_COPY_KEYS = [
  "seasonLabel", "homeTitle", "homeLead", "giveawayTitle", "giveawayLead",
  "reelTitle", "reelLead", "minecraftTitle", "minecraftLead",
  "streamsTitle", "streamsLead", "storeTitle", "storeLead", "premiumTitle", "premiumLead"
];
const PALETTES = ["cobalt", "aurora", "glacier"];
const VIP_MOTIFS = ["glacier", "aurora", "prism", "solstice"];
const DEFAULT_APPEARANCE = {
  palette: "cobalt", defaultTheme: "dark", snow: "light", aurora: true, motion: "enhanced",
  spinSound: true, soundVolume: 24, logoText: "A", logoImage: "", heroImage: "", copy: {}
};
const VIP_DESIGN_DEFAULTS = {
  "VIP-FREE": { title: "FREE", motif: "glacier", accent: "#83ddff", highlight: "#c6f4ff",
    description: L3("7 күнге ULTRA мүмкіндіктерін аш.", "7 дней возможностей ULTRA.", "Unlock ULTRA features for seven days.") },
  "VIP-PLUS": { title: "PLUS", motif: "aurora", accent: "#55e8bd", highlight: "#75bbff",
    description: L3("Жеке түстер, статус және сүйікті дүниелерің бір жерде.", "Свои цвета, статус и избранное в одном месте.", "Your colors, status, and saved items in one place.") },
  "VIP-PRO": { title: "PRO", motif: "prism", accent: "#bb93ff", highlight: "#ff9fd6",
    description: L3("Профиль ұранын қосып, жиі қолданатын бөлімдеріңді ретте.", "Добавь подпись профиля и настрой быстрые переходы.", "Add a profile headline and arrange your shortcuts.") },
  "VIP-ULTRA": { title: "ULTRA", motif: "solstice", accent: "#ffbd57", highlight: "#fff0ba",
    description: L3("Барлық палитра, ең үлкен таңдаулылар жинағы және бес жылдам сілтеме.", "Все палитры, самая большая коллекция и пять быстрых ссылок.", "Every palette, the largest saved collection, and five shortcuts.") }
};
const vipPublicPlan = p => ({ ...p, tier: tierOf(p), ...VIP_META[tierOf(p)] });

function seed() {
  return {
    appearance: structuredClone(DEFAULT_APPEARANCE),
    vipDesigns: structuredClone(VIP_DESIGN_DEFAULTS),
    owner: {
      name: "A782", handle: "@ibutux",
      tiktok: "https://www.tiktok.com/@ibutux", telegram: "https://t.me/ibutux",
      kaspi: "", avatar: "", banner: "",
      bio: L3("Minecraft модпактары, шейдерлер, стримдер және дизайн.", "Модпаки Minecraft, шейдеры, стримы и дизайн.", "Minecraft modpacks, shaders, streams and design.")
    },
    stream: {
      live: false,
      title: L3("Minecraft survival — жаңа маусым", "Minecraft survival — новый сезон", "Minecraft survival — new season"),
      nextAt: "2026-11-10T20:00:00+05:00",
      schedule: [
        { day: 0, time: "20:00", topic: L3("Minecraft survival", "Minecraft survival", "Minecraft survival") },
        { day: 2, time: "20:00", topic: L3("Модпак түні", "Ночь модпаков", "Modpack night") },
        { day: 5, time: "19:00", topic: L3("Дуэт және құрылыс", "Дуэт и стройка", "Duo and building") }
      ]
    },
    server: { ip: "", version: "1.20.1" },
    wheelCost: 1,
    prizes: [
      { label: L3("+50 токен", "+50 токенов", "+50 tokens"), kind: "tokens", val: 50, weight: 30 },
      { label: L3("+1 билет", "+1 билет", "+1 ticket"), kind: "tickets", val: 1, weight: 30 },
      { label: L3("+100 алмаз", "+100 алмазов", "+100 diamonds"), kind: "diamonds", val: 100, weight: 8 },
      { label: L3("Купон 10%", "Купон 10%", "10% coupon"), kind: "coupon", val: 10, weight: 20 },
      { label: L3("+250 токен", "+250 токенов", "+250 tokens"), kind: "tokens", val: 250, weight: 7 },
      { label: L3("+2 билет", "+2 билета", "+2 tickets"), kind: "tickets", val: 2, weight: 5 }
    ],
    coupons: { A782: 10, WELCOME: 5 },
    giveaways: [
      { id: "g1", icon: "gift", title: L3("100 алмаз (Free Fire)", "100 алмазов (Free Fire)", "100 diamonds (Free Fire)"),
        desc: L3("Жеңімпазға ойын ID-і арқылы беріледі.", "Победитель получит по игровому ID.", "The winner receives by game ID."),
        prize: L3("100 алмаз", "100 алмазов", "100 diamonds"), cost: 1, participants: [], winner: null },
      { id: "g2", icon: "users", title: L3("Менімен бірге Minecraft ойнау", "Игра в Minecraft со мной", "Play Minecraft with me"),
        desc: L3("2 сағат жеке серверде бірге ойнау.", "2 часа на приватном сервере вместе.", "2 hours on a private server together."),
        prize: L3("Дуэт сессиясы", "Сессия вдвоём", "Duo session"), cost: 1, participants: [], winner: null }
    ],
    products: [
      { id: "p1", cat: "over", name: L3("Стрим оверлейі", "Оверлей для стрима", "Stream overlay"),
        desc: L3("Оверлей, панельдер, сахна.", "Оверлей, панели, сцены.", "Overlay, panels, scenes."), price: 4500, img: "" },
      { id: "p2", cat: "design", name: L3("Лендинг шаблоны", "Шаблон лендинга", "Landing template"),
        desc: L3("HTML/CSS бейімделген лендинг.", "Адаптивный лендинг HTML/CSS.", "Responsive HTML/CSS landing."), price: 7900, img: "" },
      { id: "p3", cat: "pack", name: L3("Қыс текстуралары", "Зимние текстуры", "Winter textures"),
        desc: L3("16x қыс пакі.", "Пак 16x.", "16x winter pack."), price: 1500, img: "" }
    ],
    modpacks: [
      { id: "m1", cat: "rpg", title: "A782 Ultimate RPG & Shaders", version: "1.20.1", loader: "Fabric", mods: 145, sizeMb: 380,
        downloads: 1420, rating: 4.9, file: "", keyMods: ["Distant Horizons", "Iris", "Better Combat"],
        desc: L3("Жаңа әлем және шейдерлер.", "Новый мир и шейдеры.", "New world and shaders.") },
      { id: "m2", cat: "pvp", title: "Cyber PvP & FPS Boost", version: "1.20.4", loader: "Fabric", mods: 42, sizeMb: 110,
        downloads: 3890, rating: 5, file: "", keyMods: ["Sodium", "Entity Culling"],
        desc: L3("FPS арттыратын топтама.", "Сборка для роста FPS.", "Pack for higher FPS.") }
    ],
    games: [
      { id: "mc", name: "Minecraft", icon: "cube", status: "live", link: "https://t.me/Minecraft_A782",
        desc: L3("Minecraft ойыншыларының жеке чаты.", "Отдельный чат игроков Minecraft.", "A dedicated Minecraft players chat.") },
      { id: "so2", name: "Standoff 2", icon: "swords", status: "live", link: "https://t.me/Standoff_A782",
        desc: L3("Standoff 2 ойыншыларының жеке чаты.", "Отдельный чат игроков Standoff 2.", "A dedicated Standoff 2 players chat.") },
      { id: "coc", name: "Clash of Clans", icon: "shield", status: "live", link: "https://t.me/ClashOfClans_A782",
        desc: L3("Clash of Clans ойыншыларының жеке чаты.", "Отдельный чат игроков Clash of Clans.", "A dedicated Clash of Clans players chat.") },
      { id: "ff", name: "Free Fire", icon: "flame", status: "live", link: "https://t.me/FreeFire_A782",
        desc: L3("Free Fire ойыншыларының жеке чаты.", "Отдельный чат игроков Free Fire.", "A dedicated Free Fire players chat.") },
      { id: "roblox", name: "Roblox", icon: "gamepad", status: "live", link: "https://t.me/Roblox_A782",
        desc: L3("Roblox ойыншыларының жеке чаты.", "Отдельный чат игроков Roblox.", "A dedicated Roblox players chat.") },
      { id: "brawl", name: "Brawl Stars", icon: "star", status: "live", link: "https://t.me/BrawlStars_A782",
        desc: L3("Brawl Stars ойыншыларының жеке чаты.", "Отдельный чат игроков Brawl Stars.", "A dedicated Brawl Stars players chat.") },
      blackRussiaGame()
    ],
    vipPlans: [
      { id: "vip-free", tier: "VIP-FREE", name: "VIP-FREE", price: 0, durationDays: 7, active: true },
      { id: "vip-plus", tier: "VIP-PLUS", name: "VIP-PLUS", price: 0, durationDays: 30, active: true },
      { id: "vip-pro", tier: "VIP-PRO", name: "VIP-PRO", price: 0, durationDays: 30, active: true },
      { id: "vip-ultra", tier: "VIP-ULTRA", name: "VIP-ULTRA", price: 0, durationDays: 30, active: true }
    ],
    users: [], orders: [], sessions: {}
  };
}

let db = seed();
let dirty = false;
let requestQueue = Promise.resolve();
const RARITIES = ["Common", "Rare", "Epic", "Legendary", "Mythic"];

function migrateWheel() {
  if (!db.wheelRevision) db.wheelRevision = 1;
  if (!db.spinReceipts) db.spinReceipts = {};
  const weights = db.prizes.map(p => Math.max(0, Number(p.weight) || 0));
  const total = weights.reduce((a, b) => a + b, 0);
  const raw = weights.map(w => total ? w / total * 10000 : 0);
  const points = raw.map(Math.floor);
  if (total) {
    const order = raw.map((v, i) => i).sort((a, b) => (raw[b] - points[b]) - (raw[a] - points[a]));
    for (let n = 10000 - points.reduce((a, b) => a + b, 0), i = 0; i < n; i++) points[order[i % order.length]]++;
  }
  db.prizes.forEach((p, i) => {
    p.id ||= "legacy-prize-" + i;
    if (!Number.isInteger(p.chanceBps)) p.chanceBps = points[i];
    if (!RARITIES.includes(p.rarity)) p.rarity = p.chanceBps <= 100 ? "Legendary" : p.chanceBps <= 900 ? "Epic" : p.chanceBps <= 2000 ? "Rare" : "Common";
  });
}
function validChances(prizes) {
  return prizes.length > 0 && prizes.every(p => Number.isInteger(p.chanceBps) && p.chanceBps >= 0 && p.chanceBps <= 10000) &&
    prizes.reduce((a, p) => a + p.chanceBps, 0) === 10000;
}
function pickPrizeIndex(prizes, roll = crypto.randomInt(10000)) {
  for (let i = 0; i < prizes.length; i++) { roll -= prizes[i].chanceBps; if (roll < 0) return i; }
  fail(503, "invalid_chances");
}

function migrate() {
  const s = seed();
  for (const k of Object.keys(s)) if (db[k] === undefined) db[k] = s[k];
  migrateWheel();
  db.owner.name = normalizeBrand(db.owner.name);
  const storedAppearance = db.appearance && typeof db.appearance === "object" ? db.appearance : {};
  db.appearance = { ...s.appearance, ...storedAppearance };
  if (!db.appearance.copy || typeof db.appearance.copy !== "object") db.appearance.copy = {};
  const storedDesigns = db.vipDesigns && typeof db.vipDesigns === "object" ? db.vipDesigns : {};
  db.vipDesigns = Object.fromEntries(VIP_TIERS.map(tier => [tier, { ...s.vipDesigns[tier], ...storedDesigns[tier] }]));
  if (!db.owner.bio || typeof db.owner.bio !== "object") db.owner.bio = s.owner.bio;
  if (!db.stream.title || typeof db.stream.title !== "object") db.stream.title = s.stream.title;
  if (!Array.isArray(db.stream.schedule) || db.stream.schedule.some(x => typeof x.day !== "number")) db.stream.schedule = s.stream.schedule;
  if (!Array.isArray(db.vipPlans)) db.vipPlans = [];
  // Existing VIP plans and orders are retained; only missing fixed tiers are added.
  for (const template of s.vipPlans) {
    const current = db.vipPlans.find(p => p.id === template.id || p.tier === template.tier || String(p.name || "").toUpperCase() === template.tier);
    if (!current) db.vipPlans.push({ ...template });
    else {
      current.tier = template.tier; current.name = template.name;
      if (template.tier === "VIP-FREE") { current.price = 0; current.durationDays = 7; }
    }
  }
  if (!Array.isArray(db.games)) db.games = s.games;
  if (!db.gameChatLinksMigrated) {
    // Only upgrade untouched, unlinked legacy defaults. Admin edits and deletions are authoritative.
    for (const game of db.games) {
      const template = s.games.find(item => item.id === game.id);
      if (!template || game.link !== "" || game.name !== template.name || game.icon !== template.icon ||
          game.status !== (game.id === "mc" ? "live" : "soon") ||
          Object.keys(game).some(key => !Object.hasOwn(template, key)) ||
          !["kk", "ru", "en"].every(lang => game.desc?.[lang] === template.desc[lang])) continue;
      game.link = template.link;
      game.status = template.status;
    }
    db.gameChatLinksMigrated = true;
  }
  migrateSessions();
  if (!db.blackRussiaChatAdded) {
    // Added once: later admin edits and deletion are kept.
    const game = blackRussiaGame();
    if (!db.games.some(x => x.id === game.id || x.link === game.link)) db.games.push(game);
    db.blackRussiaChatAdded = true;
  }
}

async function loadDB() {
  if (FILE_STORE) {
    if (fs.existsSync(DATA_FILE)) db = JSON.parse(fs.readFileSync(DATA_FILE, "utf8"));
    migrate();
    return;
  }
  await reloadFromStore(false);
  console.log("Supabase-тен деректер жүктелді");
}
// Дерекқордан оқу → migrate → migrate өзгерістерін сақтау (іске қосу мен қалпына келтіруде бірдей жол)
async function reloadFromStore(resolvePending = true) {
  const doc = resolvePending ? await siteStore.recover() : await siteStore.load();
  db = doc;
  const loaded = structuredClone(db);
  migrate();
  if (await siteStore.commit(loaded, db)) console.log("Деректер құрылымы жаңартылды");
}
// Белгісіз/қақтығыс күйі болса — сұраныстан бұрын нақты күй (жүйеден шыққан сессия жадта қалмауы үшін де).
// Сәтсіз болса: жазу мен авторланған сұраныс → 503; ашық оқу (токенсіз GET) жадтағы күймен істей береді.
async function recoverIfStale(req) {
  if (!siteStore || !siteStore.isStale()) return;
  try { await reloadFromStore(true); }
  catch { if (req.method !== "GET" || bearer(req)) fail(503, "storage_failed"); }
}

// All API requests run through one transaction queue. Deploy ONE instance.
function saveDB() { dirty = true; }
async function saveVipNow() { dirty = true; }
async function commitDB(before) {
  if (FILE_STORE) {
    const tmp = DATA_FILE + ".tmp";
    fs.writeFileSync(tmp, JSON.stringify(db, null, 2), { mode: 0o600 });
    fs.renameSync(tmp, DATA_FILE);
    return;
  }
  // Тек өзгерген жолдар бір транзакциямен; қате тек осы сұранысқа әсер етеді
  await siteStore.commit(before, db);
}
async function transaction(req, url, body) {
  await recoverIfStale(req);
  if (req.method === "GET") return route(req, url, userFrom(req));
  const before = structuredClone(db);
  dirty = false;
  try {
    const result = await route(req, url, userFrom(req), body);
    if (dirty) await commitDB(before);
    return result;
  } catch (error) {
    db = before;
    throw error;
  } finally { dirty = false; }
}

const uid = () => crypto.randomBytes(8).toString("hex");
const randCode = () => crypto.randomBytes(3).toString("hex").toUpperCase();
const hashPw = (pw, salt) => crypto.scryptSync(pw, salt, 64).toString("hex");
const str = (v, max = 200) => String(v ?? "").trim().slice(0, max);
const tr = (b, base, max = 400) => ({ kk: str(b[base + "_kk"], max), ru: str(b[base + "_ru"], max), en: str(b[base + "_en"], max) });
function normalizeBrand(value) {
  const name = str(value, 60).replace(/\s+/g, " ");
  if (!name || /^[aа][\s_-]*782[\s_-]*digi?tal$/iu.test(name)) return "A782 DIGITAL";
  return name;
}
function translatedText(value, max) {
  return Object.fromEntries(["kk", "ru", "en"].map(lang => [lang, str(value?.[lang], max)]));
}
// Әкімші суреттері: Supabase режимінде data:image → Storage (site-media); сілтеме бұрынғыдай тексеріледі
async function adminImage(value, folder) {
  if (!FILE_STORE && typeof value === "string" && /^data:/i.test(value.trim())) {
    if (value.length > 60000) fail(400, "invalid_image_url");
    return siteImages.storeImage({ supabase, origin: process.env.SUPABASE_URL, value: value.trim(), folder });
  }
  return imageUrl(value);
}
function imageUrl(value) {
  if (typeof value === "string" && /^data:image\/(?:png|jpeg|webp);base64,[a-z0-9+/]+=*$/i.test(value) && value.length <= 60000) return value;
  if (typeof value === "string" && value.length > 500) fail(400, "invalid_image_url");
  const input = str(value, 500);
  if (!input) return "";
  try {
    const url = new URL(input);
    if (url.protocol === "https:" && !url.username && !url.password) return url.href;
  } catch {}
  fail(400, "invalid_image_url");
}
async function appearanceConfig(body) {
  if (!PALETTES.includes(body.palette) || !["dark", "light"].includes(body.defaultTheme) ||
      !["off", "light", "full"].includes(body.snow) || !["off", "soft", "enhanced"].includes(body.motion) ||
      typeof body.aurora !== "boolean" || typeof body.spinSound !== "boolean" ||
      !Number.isInteger(body.soundVolume) || body.soundVolume < 0 || body.soundVolume > 60) {
    fail(400, "invalid_appearance");
  }
  const copy = Object.fromEntries(SITE_COPY_KEYS.map(key => [
    key, translatedText(body.copy?.[key], key.endsWith("Lead") ? 320 : 100)
  ]));
  return {
    palette: body.palette, defaultTheme: body.defaultTheme, snow: body.snow, motion: body.motion,
    aurora: body.aurora, spinSound: body.spinSound, soundVolume: body.soundVolume,
    logoText: str(body.logoText, 3) || "A", logoImage: await adminImage(body.logoImage, "owner"),
    heroImage: await adminImage(body.heroImage, "owner"), copy
  };
}
function vipDesignConfig(tier, design) {
  if (!design || typeof design !== "object" || !VIP_MOTIFS.includes(design.motif) ||
      typeof design.accent !== "string" || typeof design.highlight !== "string" ||
      !/^#[0-9a-f]{6}$/i.test(design.accent) || !/^#[0-9a-f]{6}$/i.test(design.highlight)) {
    fail(400, "invalid_vip_design");
  }
  const defaults = VIP_DESIGN_DEFAULTS[tier];
  const description = translatedText(design.description, 220);
  for (const lang of ["kk", "ru", "en"]) if (!description[lang]) description[lang] = defaults.description[lang];
  return {
    title: str(design.title, 26) || defaults.title, motif: design.motif,
    accent: design.accent.toLowerCase(), highlight: design.highlight.toLowerCase(), description
  };
}
const safeUrl = v => (/^https?:\/\/\S+$/.test(str(v, 500)) ? str(v, 500) : "");
const safeImg = v => {
  const s = str(v, 70000);
  if (/^https:\/\/\S+$/.test(s)) return s;
  if (/^data:image\/(png|jpe?g|webp);base64,/.test(s)) return s;
  return "";
};
// Supabase режимінде data:image Storage-ке (site-media) жүктеліп, тек сілтеме сақталады; файл режимінде бұрынғыдай.
const imgField = async (v, folder) => {
  if (FILE_STORE) return safeImg(v);
  return siteImages.storeImage({ supabase, origin: process.env.SUPABASE_URL, value: v, folder });
};
const upsert = (arr, item) => {
  const i = arr.findIndex(x => x.id === item.id);
  if (i >= 0) arr[i] = { ...arr[i], ...item }; else arr.unshift(item);
};
function fail(status, code) { const e = new Error(code); e.status = status; e.code = code; throw e; }
const activeVip = u => {
  if (!u.vip || (u.vip.expiresAt !== null && !(Date.parse(u.vip.expiresAt) > Date.now()))) return null;
  const tier = u.vip.tier || tierOf(db.vipPlans.find(p => p.id === u.vip.planId) || { name: u.vip.name });
  return { ...u.vip, tier, visualTier: tier === "VIP-FREE" ? "VIP-ULTRA" : tier };
};
const vipCaps = u => VIP_CAPS[activeVip(u)?.visualTier || "standard"];
const publicLibrary = u => Array.isArray(u.library)
  ? u.library.filter(x => x && typeof x === "object" && ["product", "modpack", "game", "modrinth", "curseforge"].includes(x.kind) && /^[\w-]{1,80}$/.test(String(x.id || ""))).slice(0, 500)
  : [];
const pubUser = u => ({
  id: u.id, isOwner: isOwnerAccount(u), vip: activeVip(u), vipPrefs: u.vipPrefs || {}, library: publicLibrary(u),
  libraryLimit: vipCaps(u).limit,
  vipTrialUsed: !!u.vipTrialUsed || db.orders.some(o => o.type === "vip-trial" && o.userId === u.id),
  nick: u.nick, mc: u.mc, ff: u.ff, so2: u.so2, tg: u.tg, bio: u.bio,
  avatar: u.avatar, banner: u.banner, icon: u.icon,
  tickets: u.tickets, tokens: u.tokens, diamonds: u.diamonds, wins: u.wins,
  // Қай кіру жолдары байланған (тек иә/жоқ: ID-лердің өзі браузерге берілмейді)
  linked: { telegram: !!u.telegramId, google: !!u.googleSub, apple: !!u.appleSub },
  // Қонақ аккаунт: Telegram не Google байланыстырғанша билет/ұтыс/сатып алу жабық
  guest: !!u.guest
});
const pubGw = g => ({ ...g, participants: g.participants.map(p => p.nick), winner: g.winner ? { name: g.winner.name, at: g.winner.at } : null });
// Қауіпсіздік (2026-12): ашық /api/data-да Kaspi нөмірі мен промокодтар тізімі болмайды.
// Kaspi — тек кірген қолданушыға (/api/pay-info), промокодтар — тек Owner+PIN (/api/admin/coupons); жеңілдікті сервер тексереді.
const pubOwner = () => { const { kaspi, ...rest } = db.owner || {}; return { ...rest, kaspiSet: !!kaspi }; };
const pubData = () => ({
  vipPlans: db.vipPlans.filter(p => p.active && VIP_TIERS.includes(tierOf(p)) && p.tier).map(vipPublicPlan)
    .sort((a, b) => VIP_TIERS.indexOf(a.tier) - VIP_TIERS.indexOf(b.tier)),
  owner: pubOwner(), stream: db.stream, server: db.server, wheelCost: db.wheelCost,
  appearance: db.appearance, vipDesigns: db.vipDesigns, minecraftSources: minecraftCatalog.sources,
  prizes: db.prizes, wheelRevision: db.wheelRevision, demoPay: DEMO_PAY, games: db.games,
  giveaways: db.giveaways.map(pubGw), products: db.products, modpacks: db.modpacks,
  // Қай кіру батырмалары қосулы (айнымалы қойылмаса — null, батырма көрінбейді)
  auth: { google: GOOGLE_CLIENT_ID || null, apple: APPLE_CLIENT_ID || null }
});
function parseSchedule(value) {
  // Keep accepting older clients that send five pipe-delimited columns.
  const rows = Array.isArray(value) ? value : String(value ?? "").split("\n")
    .filter(line => line.trim())
    .map(line => {
      const [day, time, kk, ru, en] = line.split("|").map(part => part.trim());
      return {day, time, topic: {kk, ru, en}};
    });
  if (rows.length > 20) fail(400, "invalid_schedule_row");
  return rows.map(row => {
    if (!row || !/^[0-6]$/.test(String(row.day)) || !/^([01]\d|2[0-3]):[0-5]\d$/.test(row.time)) {
      fail(400, "invalid_schedule_row");
    }
    return {day: Number(row.day), time: row.time, topic: translatedText(row.topic, 120)};
  });
}

function readBody(req, limit) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    function finish(error, body) {
      clearTimeout(deadline);
      req.off("data", onData);
      req.off("end", onEnd);
      req.off("close", onClose);
      req.off("error", onClose);
      if (error) reject(error); else resolve(body);
    }
    function rejectBody(status, code) {
      finish(Object.assign(new Error(code), { status, code }));
    }
    function onClose() { rejectBody(400, "request_closed"); }
    function onData(chunk) {
      size += chunk.length;
      if (size > limit) {
        rejectBody(413, "too_large");
        req.resume();
        return;
      }
      chunks.push(chunk);
    }
    function onEnd() {
      if (!size) return finish(null, {});
      try {
        const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
        if (!body || typeof body !== "object" || Array.isArray(body)) return rejectBody(400, "invalid");
        finish(null, body);
      } catch { rejectBody(400, "invalid"); }
    }
    const deadline = setTimeout(() => {
      rejectBody(408, "request_timeout");
      req.resume();
    }, 10000);
    if (req.aborted || req.destroyed) return onClose();
    req.once("close", onClose);
    req.once("error", onClose);
    req.once("end", onEnd);
    req.on("data", onData);
  });
}
function send(res, status, body) {
  res.writeHead(status, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
  res.end(JSON.stringify(body));
}

// КІРУ СЕССИЯЛАРЫ
// Базада токеннің өзі емес, тек SHA-256 хэші сақталады: дерек тарап кетсе де,
// одан кіруге болмайды. Әр сессия 90 күннен кейін өшеді.
const SESSION_TTL = 90 * 864e5;
const MAX_SESSIONS_PER_USER = 20;
const sessionKey = token => "h:" + crypto.createHash("sha256").update(String(token)).digest("hex");
const bearer = req => {
  const h = String(req.headers.authorization || "");
  return h.startsWith("Bearer ") ? h.slice(7).trim() : "";
};

// Ескі (ашық мәтінмен сақталған) сессиялар хэшке ауыстырылады, адамдар шығып кетпейді
function migrateSessions() {
  if (!db.sessions || typeof db.sessions !== "object" || Array.isArray(db.sessions)) db.sessions = {};
  const now = Date.now();
  for (const [key, value] of Object.entries(db.sessions)) {
    if (key.startsWith("h:")) continue;
    delete db.sessions[key];
    if (typeof value === "string" && value) db.sessions[sessionKey(key)] = { uid: value, exp: now + SESSION_TTL };
  }
}

function createSession(user) {
  const now = Date.now();
  const mine = [];
  for (const [key, s] of Object.entries(db.sessions)) {
    if (!s || s.exp <= now) delete db.sessions[key];
    else if (s.uid === user.id) mine.push([key, s.exp]);
  }
  mine.sort((a, b) => a[1] - b[1]);
  while (mine.length >= MAX_SESSIONS_PER_USER) delete db.sessions[mine.shift()[0]];
  const token = crypto.randomBytes(32).toString("hex");
  db.sessions[sessionKey(token)] = { uid: user.id, exp: now + SESSION_TTL };
  return token;
}

function userFrom(req) {
  const tok = bearer(req);
  if (!/^[a-f0-9]{64}$/.test(tok)) return null;
  const s = db.sessions[sessionKey(tok)];
  if (!s || typeof s !== "object" || !(s.exp > Date.now())) return null;
  return db.users.find(u => u.id === s.uid) || null;
}

// СҰРАНЫС ШЕГІ (құпиясөзді таңдап көруге және жаппай тіркелуге қарсы)
function clientIp(req) {
  // Клиент сол жақ мәндерді жалған жаза алады; прокси (Render) көрген IP-ді тізімнің СОҢЫНА қосады
  const forwarded = String(req.headers["x-forwarded-for"] || "").split(",").map(x => x.trim()).filter(Boolean).pop() || "";
  return forwarded || req.socket.remoteAddress || "unknown";
}
const limits = new Map();
let limitsSweptAt = 0;
function limitEntry(key, windowMs) {
  const now = Date.now();
  let e = limits.get(key);
  if (!e || now - e.t > windowMs) {
    e = { n: 0, t: now };
    limits.set(key, e);
    if (limits.size > 20000 && now - limitsSweptAt > 60e3) {
      limitsSweptAt = now;
      for (const [k, v] of limits) if (now - v.t > 36e5) limits.delete(k);
      if (limits.size > 50000) limits.clear(); // шабуыл кезінде жад шексіз өспейді
    }
  }
  return e;
}
const tooMany = (key, max, windowMs) => limitEntry(key, windowMs).n >= max;
const count = (key, windowMs) => { limitEntry(key, windowMs).n++; };
const LOGIN_WINDOW = 15 * 60e3;
// Жалпы шек: әр сұраныс санала береді (сыртқы API квотасын, Storage-ты және базаны спамнан қорғайды)
function rateLimit(key, max, windowMs) {
  if (tooMany(key, max, windowMs)) fail(429, "too_many");
  count(key, windowMs);
}
const adminTokens = new Map();
function isAdmin(req) {
  const tok = req.headers["x-admin-token"];
  const grant = tok && adminTokens.get(tok);
  const user = userFrom(req);
  if (grant && grant.exp > Date.now() && isOwnerAccount(user) && grant.userId === user.id && grant.session === sessionKey(bearer(req))) return true;
  if (tok) adminTokens.delete(tok);
  return false;
}
const pinHits = new Map();
// PIN тек мәтін ретінде қабылданады. Хэштер салыстырылады: ұзындығы әрдайым бірдей, сондықтан кез келген таңбада қате шықпайды
// және PIN ұзындығы жауап уақытынан білінбейді.
const pinHash = v => crypto.createHash("sha256").update(v, "utf8").digest();
const samePin = v => typeof v === "string" && v.length > 0 && v.length <= 200 && crypto.timingSafeEqual(pinHash(v), pinHash(ADMIN_PIN));

const createMinecraftCatalog = (() => {
  const MODRINTH_API = "https://api.modrinth.com/v2";
  const CURSEFORGE_API = "https://api.curseforge.com/v1";
  const CURSEFORGE_MINECRAFT = 432;
  const CURSEFORGE_LIMIT = 10000;
  const PAGE_SIZE = 25;
  const TYPE_INFO = {
    mod: {classId:6, cursePath:"mc-mods"},
    resourcepack: {classId:12, cursePath:"texture-packs"},
    modpack: {classId:4471, cursePath:"modpacks"},
    shader: {classId:6552, cursePath:"shaders"}
  };
  const LOADERS = {forge:1, fabric:4, quilt:5, neoforge:6, liteloader:3, cauldron:2};
  const CURSEFORGE_SORT = {downloads:6, follows:2, newest:11, updated:3};
  const SORTS = ["relevance","downloads","follows","newest","updated"];

  function fail(status,code) {
    throw Object.assign(new Error(code),{status,code});
  }
  function text(value,max) { return typeof value==="string"?value.trim().slice(0,max):""; }
  function list(value) { return Array.isArray(value)?value:[]; }
  function count(value) { return Number.isFinite(value)?Math.max(0,Math.trunc(value)):0; }
  function validType(value) { return Object.hasOwn(TYPE_INFO,value)?value:"mod"; }
  function versionName(value) {
    return typeof value==="string"&&/^(?=.{1,40}$)(?=.*\d)[\w.+-]+$/.test(value);
  }
  function gameVersions(values) {
    return [...new Set(values.filter(versionName))].sort((a,b)=>b.localeCompare(a,"en",{numeric:true}));
  }
  function knownLoaders(values) {
    return [...new Set(values.map(value=>String(value||"").toLowerCase()).filter(value=>Object.hasOwn(LOADERS,value)))];
  }
  function httpsUrl(value,accept=()=>true) {
    if(typeof value!=="string" || !value)return "";
    try{
      const url=new URL(value);
      if(url.protocol==="https:" && !url.username && !url.password && accept(url.hostname,url))return url.href;
    }catch{}
    return "";
  }
  const onCurseForge = host=>host==="curseforge.com" || host.endsWith(".curseforge.com");
  const onForgeCDN = host=>host==="forgecdn.net" || host.endsWith(".forgecdn.net");
  const onModrinthCDN = host=>host==="cdn.modrinth.com";
  function modrinthLink(type,slug) {
    return "https://modrinth.com/"+validType(type)+"/"+encodeURIComponent(slug);
  }
  function curseForgeLink(project,type) {
    const site=httpsUrl(project.links?.websiteUrl,(host,url)=>onCurseForge(host)&&url.pathname.startsWith("/minecraft/"));
    const slug=text(project.slug,80);
    return site || (slug?"https://www.curseforge.com/minecraft/"+TYPE_INFO[validType(type)].cursePath+"/"+encodeURIComponent(slug):"");
  }
  function projectFileLink(projectUrl,fileId) {
    if(!projectUrl)return "";
    const url=new URL(projectUrl);
    url.pathname=url.pathname.replace(/\/+$/,"")+"/files/"+encodeURIComponent(fileId);
    url.search="";
    url.hash="";
    return url.href;
  }
  function normalizePage(sp,source) {
    const value=sp.get("page")||"0";
    const page=Number(value);
    if(!/^\d+$/.test(value)||!Number.isSafeInteger(page)||page>100000)fail(400,"invalid");
    if(source==="curseforge" && page*PAGE_SIZE>=CURSEFORGE_LIMIT)fail(400,"mc_page_limit");
    return page;
  }
  function pageInfo(page,total,resultCount,source) {
    const limited=source==="curseforge" && total>=CURSEFORGE_LIMIT;
    const accessible=limited?Math.min(CURSEFORGE_LIMIT,total):total;
    return {page,size:PAGE_SIZE,total,limited,hasNext:resultCount>0&&(page+1)*PAGE_SIZE<accessible};
  }
  function filters(sp,source) {
    const type=validType(sp.get("type"));
    const loader=sp.get("loader")||"";
    const game=text(sp.get("version"),40);
    if(game&&!versionName(game))fail(400,"mc_invalid_version");
    return {
      source,type,game,page:normalizePage(sp,source),
      loader:["mod","modpack"].includes(type)&&Object.hasOwn(LOADERS,loader)?loader:""
    };
  }
  function sourceName(sp) {
    const source=sp.get("source")||"modrinth";
    if(source!=="modrinth" && source!=="curseforge")fail(400,"invalid");
    return source;
  }

  function normalizeModrinthVersion(version,project) {
    const files=list(version.files).map(file=>({
      name:text(file.filename,180),size:count(file.size),
      url:httpsUrl(file.url,onModrinthCDN),primary:file.primary===true
    })).filter(file=>file.url);
    files.sort((a,b)=>Number(b.primary)-Number(a.primary));
    const id=text(version.id,64);
    return {
      id, name:text(version.name,140)||text(version.version_number,80),
      number:text(version.version_number,80), games:gameVersions(list(version.game_versions)),
      loaders:knownLoaders(list(version.loaders)), downloads:count(version.downloads),
      channel:["release","beta","alpha"].includes(version.version_type)?version.version_type:"",
      files, file:files[0]?.url||"", sourceUrl:id?project.url+"/version/"+encodeURIComponent(id):project.url
    };
  }
  function curseFileGames(file) {
    return gameVersions([
      ...list(file.gameVersions),
      ...list(file.sortableGameVersions).map(version=>version.gameVersionName||version.gameVersion)
    ]);
  }
  function normalizeCurseVersion(file,project,requestedLoader) {
    const allowed=project.allowDirect&&file.isAvailable!==false&&!file.isEarlyAccessContent;
    const url=allowed?httpsUrl(file.downloadUrl,onForgeCDN):"";
    const name=text(file.fileName,180);
    const id=String(file.id||"");
    return {
      id, name:text(file.displayName,140)||name, number:name, games:curseFileGames(file),
      loaders:knownLoaders([...list(file.gameVersions),requestedLoader]), downloads:count(file.downloadCount),
      channel:({1:"release",2:"beta",3:"alpha"})[file.releaseType]||"",
      files:url?[{name,size:count(file.fileLength),url,primary:true}]:[],
      file:url, sourceUrl:projectFileLink(project.url,id)
    };
  }

  function createMinecraftCatalog({curseForgeKey="",userAgent,fetcher=globalThis.fetch}={}) {
    const sources={modrinth:true,curseforge:!!curseForgeKey};
    const cache=new Map();
    const pending=new Map();

    async function cached(key,load,ttl=300000) {
      const hit=cache.get(key);
      if(hit && hit.expires>Date.now()){
        cache.delete(key);
        cache.set(key,hit);
        return hit.value;
      }
      if(pending.has(key))return pending.get(key);
      const job=load().then(value=>{
        cache.set(key,{value,expires:Date.now()+ttl});
        if(cache.size>96)cache.delete(cache.keys().next().value);
        return value;
      }).finally(()=>pending.delete(key));
      pending.set(key,job);
      return job;
    }

    function requireSource(source) {
      if(source==="curseforge"&&!sources.curseforge)fail(503,"mc_provider_unconfigured");
    }

    async function request(source,path,params) {
      requireSource(source);
      const url=new URL((source==="curseforge"?CURSEFORGE_API:MODRINTH_API)+path);
      if(params)url.search=new URLSearchParams(params).toString();
      const headers={"Accept":"application/json","User-Agent":userAgent||"A782DIGITAL/3.0"};
      if(source==="curseforge")headers["x-api-key"]=curseForgeKey;
      let response;
      try {
        response=await fetcher(url.toString(),{headers,signal:AbortSignal.timeout(8000),redirect:"error"});
      } catch { fail(502,"upstream"); }
      if(response.status===404)fail(404,"mc_project_missing");
      if(response.status===429)fail(503,"mc_rate_limited");
      if(source==="curseforge"&&(response.status===401||response.status===403))fail(502,"mc_provider_auth");
      if(!response.ok)fail(502,"upstream");
      try{return await response.json()}catch{fail(502,"upstream")}
    }

    async function search(sp) {
      const source=sourceName(sp);
      requireSource(source);
      const {type,game,loader,page}=filters(sp,source);
      const q=text(sp.get("q"),80);
      const requestedSort=sp.get("sort");
      const sort=SORTS.includes(requestedSort)?requestedSort:"downloads";
      const offset=page*PAGE_SIZE;
      if(source==="modrinth"){
        const facets=[["project_type:"+type]];
        if(loader)facets.push(["categories:"+loader]);
        if(game)facets.push(["versions:"+game]);
        const params={query:q,facets:JSON.stringify(facets),index:sort,limit:PAGE_SIZE,offset};
        return cached("mr-search:"+JSON.stringify(params),async()=>{
          const data=await request(source,"/search",params);
          const hits=list(data.hits).map(hit=>({
            id:String(hit.project_id),source,type,title:text(hit.title,140),author:text(hit.author,90),
            desc:text(hit.description,360),icon:httpsUrl(hit.icon_url),downloads:count(hit.downloads),
            license:text(hit.license,50),games:gameVersions(list(hit.versions)),
            loaders:knownLoaders(list(hit.categories)),url:modrinthLink(type,hit.slug||hit.project_id)
          }));
          const total=Number.isFinite(data.total_hits)?count(data.total_hits):offset+hits.length;
          return {source,hits,pagination:pageInfo(page,total,hits.length,source)};
        });
      }

      if(loader&&!game)fail(400,"mc_filter_version");
      const params={gameId:CURSEFORGE_MINECRAFT,classId:TYPE_INFO[type].classId,index:offset,pageSize:PAGE_SIZE};
      if(q)params.searchFilter=q;
      if(game)params.gameVersion=game;
      if(loader)params.modLoaderType=LOADERS[loader];
      if(CURSEFORGE_SORT[sort])Object.assign(params,{sortField:CURSEFORGE_SORT[sort],sortOrder:"desc"});
      return cached("cf-search:"+JSON.stringify(params),async()=>{
        const data=await request(source,"/mods/search",params);
        const hits=list(data.data).map(project=>({
          id:String(project.id),source,type,title:text(project.name,140),desc:text(project.summary,360),
          author:list(project.authors).map(author=>text(author.name,50)).filter(Boolean).slice(0,3).join(", "),
          icon:httpsUrl(project.logo?.thumbnailUrl||project.logo?.url),downloads:count(project.downloadCount),
          games:gameVersions(list(project.latestFilesIndexes).map(file=>file.gameVersion)),
          loaders:knownLoaders(list(project.latestFilesIndexes).map(file=>
            Object.keys(LOADERS).find(loader=>LOADERS[loader]===file.modLoader))),
          license:"",url:curseForgeLink(project,type)
        }));
        return {source,hits,pagination:pageInfo(page,count(data.pagination?.totalCount),hits.length,source)};
      });
    }

    async function projectInfo(source,id,fallbackType) {
      return cached(source+"-project:"+id+":"+fallbackType,async()=>{
        if(source==="modrinth"){
          const data=await request(source,"/project/"+encodeURIComponent(id));
          const type=validType(data.project_type||fallbackType);
          return {
            id,source,type,title:text(data.title,140),icon:httpsUrl(data.icon_url),
            downloads:count(data.downloads),games:gameVersions(list(data.game_versions)),
            loaders:knownLoaders(list(data.loaders)),url:modrinthLink(type,data.slug||id)
          };
        }
        const {data}=await request(source,"/mods/"+id);
        if(!data)fail(404,"mc_project_missing");
        const type=Object.keys(TYPE_INFO).find(key=>TYPE_INFO[key].classId===data.classId)||fallbackType;
        const index=list(data.latestFilesIndexes);
        return {
          id,source,type,title:text(data.name,140),icon:httpsUrl(data.logo?.thumbnailUrl||data.logo?.url),
          downloads:count(data.downloadCount),url:curseForgeLink(data,type),allowDirect:data.allowModDistribution!==false,
          games:gameVersions([...index.map(file=>file.gameVersion),...list(data.latestFiles).flatMap(curseFileGames)]),
          loaders:knownLoaders([...list(data.latestFiles).flatMap(file=>list(file.gameVersions)),
            ...index.map(file=>Object.keys(LOADERS).find(key=>LOADERS[key]===file.modLoader))])
        };
      });
    }

    async function versions(sp) {
      const source=sourceName(sp);
      requireSource(source);
      const id=sp.get("id")||"";
      if(!(source==="curseforge"?/^[1-9]\d{0,9}$/:/^[\w-]{1,64}$/).test(id))fail(400,"invalid");
      const {type,game,loader,page}=filters(sp,source);
      const offset=page*PAGE_SIZE;
      if(source==="modrinth"){
        const params={include_changelog:"false"};
        if(game)params.game_versions=JSON.stringify([game]);
        if(loader)params.loaders=JSON.stringify([loader]);
        const [project,all]=await Promise.all([
          projectInfo(source,id,type),
          cached("mr-versions:"+id+":"+JSON.stringify(params),async()=>{
            const values=await request(source,"/project/"+encodeURIComponent(id)+"/version",params);
            if(!Array.isArray(values))fail(502,"upstream");
            return values;
          })
        ]);
        const rows=all.slice(offset,offset+PAGE_SIZE).map(version=>normalizeModrinthVersion(version,project));
        return {project,versions:rows,pagination:pageInfo(page,all.length,rows.length,source)};
      }

      const params={index:offset,pageSize:PAGE_SIZE};
      if(game)params.gameVersion=game;
      if(loader)params.modLoaderType=LOADERS[loader];
      const [project,data]=await Promise.all([
        projectInfo(source,id,type),
        cached("cf-files:"+id+":"+JSON.stringify(params),()=>request(source,"/mods/"+id+"/files",params))
      ]);
      const rows=list(data.data).map(file=>normalizeCurseVersion(file,project,loader));
      return {project,versions:rows,pagination:pageInfo(page,count(data.pagination?.totalCount),rows.length,source)};
    }

    async function metadata(sp) {
      const source=sourceName(sp);
      requireSource(source);
      return cached(source+"-game-versions",async()=>{
        const data=source==="modrinth"
          ? await request(source,"/tag/game_version")
          : await request(source,"/games/"+CURSEFORGE_MINECRAFT+"/versions");
        const names=source==="modrinth"
          ? list(data).map(version=>version.version)
          : list(data.data).flatMap(group=>list(group.versions));
        return {source,games:gameVersions(names)};
      },12*60*60*1000);
    }

    return {sources,search,versions,metadata};
  }
  return createMinecraftCatalog;
})();
const minecraftCatalog = createMinecraftCatalog({
  curseForgeKey: String(process.env.CURSEFORGE_API_KEY || "").trim(),
  userAgent: UA
});

// Read-only bot statistics. Only the signed-in owner's own numbers leave the server.
async function telegramStats(telegramId) {
  const read = (table, columns, column, value) => supabase.from(table).select(columns)
    .eq(column, value).abortSignal(AbortSignal.timeout(8000)).maybeSingle();
  const [bot, account, cosmetic] = await Promise.all([
    read("bot_data", "data", "id", 1),
    read("users", "username", "telegram_id", telegramId),
    read("cosmetic_tokens", "balance", "telegram_id", telegramId)
  ]);
  const error = bot.error || account.error || cosmetic.error;
  if (error) {
    console.error("Telegram статистикасы:", error.message);
    fail(503, "telegram_unavailable");
  }
  const data = bot.data?.data || {};
  const list = value => Array.isArray(value) ? value : [];
  const mine = value => String(value) === telegramId;
  const activity = data.activity?.[telegramId];
  const today = new Date().toLocaleDateString("en-CA", { timeZone: "Asia/Aqtau" });
  const entries = list(data.participants).filter(x => mine(x.userId));
  return {
    linked: true,
    account: account.data?.username || telegramId,
    activityToday: activity?.date === today ? Number(activity.today) || 0 : 0,
    activityTotal: Number(activity?.total) || 0,
    referrals: list(data.referrals).filter(x => mine(x.inviterId) && x.status === "approved").length,
    contests: entries.length,
    contestsApproved: entries.filter(x => x.status === "approved").length,
    contestWins: list(data.winners).filter(x => mine(x.userId)).length,
    cosmetic: Number(cosmetic.data?.balance) || 0
  };
}

async function route(req, url, user, body) {
  const p = url.pathname, m = req.method;
  const need = () => user || fail(401, "login_required");
  // Билет, ұтыс, рулетка, VIP және сатып алу — тек нақты аккаунтқа (қонақ көп ашылып, сыйлық жинамауы үшін)
  const needFull = () => { const u = need(); if (u.guest) fail(403, "guest_limited"); return u; };

  if (m === "GET" && p === "/api/data") return [200, pubData()];
  if (m === "GET" && p.startsWith("/api/mc/")) rateLimit("mc:" + clientIp(req), 180, 10 * 60e3);
  // Аударманы тек әкімші формалары қолданады (бір сақтау — ондаған сұраныс): Owner+PIN шектелмейді
  if (m === "GET" && p === "/api/translate" && !isAdmin(req)) rateLimit("tr:" + clientIp(req), 60, 10 * 60e3);
  if (m === "GET" && p === "/api/mc/search") return [200, await minecraftCatalog.search(url.searchParams)];
  if (m === "GET" && p === "/api/mc/versions") return [200, await minecraftCatalog.versions(url.searchParams)];
  if (m === "GET" && p === "/api/mc/meta") return [200, await minecraftCatalog.metadata(url.searchParams)];
  if (m === "GET" && p === "/api/translate") {
    const from = url.searchParams.get("from"), to = url.searchParams.get("to");
    const text = (url.searchParams.get("text") || "").trim();
    const langs = ["kk", "ru", "en"];
    if (!langs.includes(from) || !langs.includes(to) || text.length > 2000) fail(400, "invalid");
    if (from === to || !text) return [200, {text}];
    try {
      return [200, {text: await translate(text, from, to)}];
    } catch {
      fail(503, "translation_failed");
    }
  }
  if (m === "GET" && p === "/api/telegram/stats") {
    const telegramId = need().telegramId;
    if (!telegramId) return [200, { linked: false }];
    if (!supabase) fail(503, "telegram_unavailable");
    return [200, await telegramStats(String(telegramId))];
  }
  // TELEGRAM AUTHORIZATION
  if (m === "POST" && p === "/api/telegram/login") {
    if (!supabase) fail(503, "telegram_unavailable");

    const identifier = str(body.identifier, 64);
    const key = str(body.key, 100).toUpperCase();

    const tgKey = "tg-login-ip:" + clientIp(req);
    if (tooMany(tgKey, 20, LOGIN_WINDOW)) fail(429, "too_many");

    if (!identifier || !/^IBX-[A-F0-9]{32}$/.test(key)) {
      count(tgKey, LOGIN_WINDOW);
      fail(400, "invalid_telegram_key");
    }

    const keyHash = crypto
      .createHash("sha256")
      .update(key)
      .digest("hex");

    const { data, error } = await supabase.rpc(
      "redeem_login_key",
      {
        p_key_hash: keyHash,
        p_identifier: identifier
      }
    );

    if (error) fail(503, "telegram_unavailable");

    const account = data?.[0];

    if (!account) {
      count(tgKey, LOGIN_WINDOW);
      fail(401, "invalid_telegram_key");
    }

    const telegramId = String(account.telegram_id);

    let u = db.users.find(
      x => String(x.telegramId || "") === telegramId
    );

    if (body.link === true) {
      const current = need();

      if (u && u.id !== current.id) {
        fail(409, "telegram_already_linked");
      }

      if (
        current.telegramId &&
        String(current.telegramId) !== telegramId
      ) {
        fail(409, "account_already_linked");
      }

      current.telegramId = telegramId;
      delete current.guest;
      u = current;
    }

    if (!u) {
      const salt = crypto.randomBytes(16).toString("hex");

      u = {
        id: uid(),
        telegramId,
        email: `${telegramId}@telegram.invalid`,
        salt,
        pass: hashPw(
          crypto.randomBytes(32).toString("hex"),
          salt
        ),
        nick: str(
          account.display_name || account.username || "Player",
          24
        ),
        mc: "",
        ff: "",
        so2: "",
        tg: "",
        bio: "",
        avatar: "",
        banner: "",
        icon: "user",
        tickets: 0,
        tokens: 0,
        diamonds: 0,
        wins: [],
        codes: {},
        lastDaily: 0
      };

      db.users.push(u);
    }

    u.tg = str(account.username || telegramId, 40);

    const token = createSession(u);

    saveDB();

    return [200, {
      token,
      user: pubUser(u)
    }];
  }

  // GOOGLE / APPLE АРҚЫЛЫ КІРУ (токен осы жерге келмей тұрып, кезектен тыс тексерілген)
  if (m === "POST" && p === "/api/auth/oidc") {
    const id = verifiedOidc.get(req);
    if (!id) fail(400, "invalid");
    const field = id.provider === "google" ? "googleSub" : "appleSub";
    let u = db.users.find(x => x[field] === id.sub);

    // Кірген ойыншы профилінен "Google байланыстыру" басса — сол аккаунтқа қосамыз
    if (body.link === true) {
      const current = need();
      if (u && u.id !== current.id) fail(409, "oidc_already_linked");       // бұл Google басқа аккаунтта
      if (current[field] && current[field] !== id.sub) fail(409, "account_already_linked"); // бұл аккаунтта басқа Google бар
      current[field] = id.sub;
      delete current.guest;
      u = current;
    }

    if (!u) {
      // Осы поштамен ескі (құпиясөзді) аккаунт бар: автоматты біріктірмейміз, өйткені ол поштаны
      // кез келген адам тіркей алған. Ойыншы алдымен сол аккаунтқа кіріп, профильден байланыстырады.
      if (id.email && db.users.some(x => x.email === id.email)) fail(409, "email_account_exists");
      const regKey = "register-ip:" + clientIp(req);
      if (tooMany(regKey, 10, 36e5) || tooMany("register-all", 200, 36e5)) fail(429, "too_many");
      count(regKey, 36e5); count("register-all", 36e5);
      const salt = crypto.randomBytes(16).toString("hex");
      u = {
        id: uid(),
        // Email өрісі — ескі құпиясөз кіруінің кілті. Google/Apple аккаунтына құпиясөз жоқ,
        // сондықтан Telegram-дағыдай ешкімге тиесілі емес адрес қоямыз (Owner құқығы да осылай берілмейді).
        email: `${id.provider}-${crypto.createHash("sha256").update(id.sub).digest("hex").slice(0, 24)}@${id.provider}.invalid`,
        [field]: id.sub,
        salt, pass: hashPw(crypto.randomBytes(32).toString("hex"), salt),
        nick: str(id.name, 24) || "Player",
        mc: "", ff: "", so2: "", tg: "", bio: "", avatar: "", banner: "", icon: "user",
        tickets: 0, tokens: 0, diamonds: 0, wins: [], codes: {}, lastDaily: 0
      };
      db.users.push(u);
    }
    // Расталған поштаны тек әкімші көмегі үшін сақтаймыз (құқық бермейді, браузерге шықпайды)
    if (id.email) u[field.replace("Sub", "Email")] = id.email;

    const token = createSession(u);
    saveDB();
    return [200, { token, user: pubUser(u) }];
  }

  // ҚОНАҚ АККАУНТ: поштасыз, құпиясөзсіз. Кейін профильден Telegram не Google байланыстырса — толық аккаунт.
  if (m === "POST" && p === "/api/auth/guest") {
    const ipKey = "guest-ip:" + clientIp(req);
    if (tooMany(ipKey, 5, 36e5) || tooMany("guest-all", 300, 36e5)) fail(429, "too_many");
    count(ipKey, 36e5); count("guest-all", 36e5);
    const salt = crypto.randomBytes(16).toString("hex");
    const tag = crypto.randomBytes(12).toString("hex");
    const u = {
      id: uid(), guest: true,
      // Ешкімге тиесілі емес адрес: ескі құпиясөз кіруі мен Owner құқығы бұл аккаунтқа ешқашан жетпейді
      email: `guest-${tag}@guest.invalid`,
      salt, pass: hashPw(crypto.randomBytes(32).toString("hex"), salt),
      nick: "Қонақ-" + String(crypto.randomInt(1000, 10000)),
      mc: "", ff: "", so2: "", tg: "", bio: "", avatar: "", banner: "", icon: "user",
      tickets: 0, tokens: 0, diamonds: 0, wins: [], codes: {}, lastDaily: 0
    };
    db.users.push(u);
    const token = createSession(u);
    saveDB();
    return [200, { token, user: pubUser(u) }];
  }

  if (m === "POST" && p === "/api/register") {
    const regKey = "register-ip:" + clientIp(req);
    if (tooMany(regKey, 10, 36e5) || tooMany("register-all", 200, 36e5)) fail(429, "too_many");
    count(regKey, 36e5); count("register-all", 36e5);
    const b = body;
    const email = str(b.email, 120).toLowerCase(), pw = String(b.password || ""), nick = str(b.nick, 24);
    if (!/^\S+@\S+\.\S+$/.test(email) || pw.length < 6 || !nick) fail(400, "invalid");
    if (db.users.some(x => x.email === email)) fail(409, "exists");
    // Reserve the configured owner address: it must have been registered before ADMIN_EMAIL is set.
    if (ADMIN_EMAIL && email === ADMIN_EMAIL) fail(403, "owner_registration_disabled");
    const salt = crypto.randomBytes(16).toString("hex");
    const u = {
      id: uid(), email, salt, pass: hashPw(pw, salt), nick, mc: "", ff: "", so2: "", tg: "", bio: "",
      avatar: "", banner: "", icon: "user", tickets: 3, tokens: 0, diamonds: 0, wins: [], codes: {}, lastDaily: 0
    };
    db.users.push(u);
    const token = createSession(u);
    saveDB();
    return [200, { token, user: pubUser(u) }];
  }
  if (m === "POST" && p === "/api/login") {
    const b = body;
    const email = str(b.email, 120).toLowerCase();
    const ipKey = "login-ip:" + clientIp(req), mailKey = "login-mail:" + email;
    if (tooMany(ipKey, 30, LOGIN_WINDOW) || tooMany(mailKey, 10, LOGIN_WINDOW)) fail(429, "too_many");
    const u = db.users.find(x => x.email === email);
    const ok = !!u && typeof u.salt === "string" && typeof u.pass === "string" && u.pass.length === 128 &&
      crypto.timingSafeEqual(Buffer.from(hashPw(String(b.password || "").slice(0, 200), u.salt), "hex"), Buffer.from(u.pass, "hex"));
    if (!ok) { count(ipKey, LOGIN_WINDOW); count(mailKey, LOGIN_WINDOW); fail(401, "bad_login"); }
    const token = createSession(u);
    saveDB();
    return [200, { token, user: pubUser(u) }];
  }
  if (m === "POST" && p === "/api/logout") {
    const key = sessionKey(bearer(req));
    if (key && db.sessions[key]) {
      delete db.sessions[key];
      for (const [t, g] of adminTokens) if (g.session === key) adminTokens.delete(t);
      saveDB();
    }
    return [200, { ok: true }];
  }
  if (m === "GET" && p === "/api/me") return [200, { user: pubUser(need()) }];
  if (m === "GET" && p === "/api/pay-info") { need(); return [200, { kaspi: db.owner?.kaspi || "" }]; }
  if (m === "PUT" && p === "/api/me") {
    const u = need();
    rateLimit("me-put:" + u.id, 30, 10 * 60e3);
    const b = body;
    u.nick = str(b.nick, 24) || u.nick;
    u.mc = str(b.mc, 32); u.ff = str(b.ff, 32); u.so2 = str(b.so2, 32); u.tg = str(b.tg, 40); u.bio = str(b.bio, 200);
    if (b.avatar !== undefined) u.avatar = b.avatar === "" ? "" : ((await imgField(b.avatar, "users/" + u.id)) || u.avatar);
    if (b.banner !== undefined) u.banner = b.banner === "" ? "" : ((await imgField(b.banner, "users/" + u.id)) || u.banner);
    if (AVATARS.includes(b.icon)) u.icon = b.icon;
    saveDB();
    return [200, { user: pubUser(u) }];
  }
  if (m === "POST" && p === "/api/me/daily") {
    const u = needFull();
    if (Date.now() - u.lastDaily < 864e5) fail(429, "daily_done");
    u.lastDaily = Date.now(); u.tickets++;
    saveDB();
    return [200, { user: pubUser(u) }];
  }
  if (m === "POST" && p === "/api/me/exchange") {
    const u = need();
    const b = body;
    if (b.kind === "ticket") {
      if (u.tokens < 50) fail(400, "not_enough");
      u.tokens -= 50; u.tickets++;
    } else if (b.kind === "coupon") {
      if (u.tokens < 100) fail(400, "not_enough");
      u.tokens -= 100;
      const code = "EX-" + randCode();
      u.codes[code] = 10;
      u.wins.unshift({ id: uid(), title: L3("Купон 10%", "Купон 10%", "10% coupon"), code, date: new Date().toLocaleDateString("en-GB") });
    } else fail(400, "invalid");
    saveDB();
    return [200, { user: pubUser(u) }];
  }
  if (m === "POST" && p === "/api/wheel/spin") {
    const u = needFull(), b = body;
    const requestId = b.requestId;
    if (typeof requestId !== "string" || !/^[a-zA-Z0-9_-]{16,100}$/.test(requestId)) fail(400, "request_id_required");
    const key = u.id + ":" + requestId;
    const old = db.spinReceipts[key];
    if (old) return [200, { ...old, user: pubUser(u), replayed: true, cooldownMs: Math.max(0, 6500 - (Date.now() - (u.lastSpinAt || 0))) }];
    if (Date.now() - (u.lastSpinAt || 0) < 6500) fail(409, "spin_busy");
    if (!validChances(db.prizes)) fail(503, "invalid_chances");
    if (u.tickets < db.wheelCost) fail(400, "no_tickets");
    const idx = pickPrizeIndex(db.prizes);
    const pz = structuredClone(db.prizes[idx]);
    if (!["tokens", "tickets", "diamonds", "coupon"].includes(pz.kind) || !Number.isFinite(pz.val) || pz.val < 0) fail(503, "invalid_prize");
    u.tickets -= db.wheelCost;
    let code = null;
    if (pz.kind === "coupon") { code = "CP-" + randCode(); (u.codes ||= {})[code] = pz.val; }
    else u[pz.kind] = (Number(u[pz.kind]) || 0) + pz.val;
    const winId = uid();
    (u.wins ||= []).unshift({ id: winId, title: pz.label, prizeId: pz.id, requestId, code: code || "", date: new Date().toLocaleDateString("en-GB") });
    u.lastSpinAt = Date.now();
    const receipt = { index: idx, prize: pz, code, winId, requestId, revision: db.wheelRevision };
    db.spinReceipts[key] = receipt;
    saveDB();
    return [200, { ...receipt, user: pubUser(u), cooldownMs: 6500 }];
  }

  const en = p.match(/^\/api\/giveaways\/([\w-]+)\/enter$/);
  if (m === "POST" && en) {
    const u = needFull();
    const g = db.giveaways.find(x => x.id === en[1]) || fail(404, "not_found");
    if (g.winner) fail(400, "ended");
    if (g.participants.some(x => x.uid === u.id)) fail(409, "already");
    if (u.tickets < g.cost) fail(400, "no_tickets");
    u.tickets -= g.cost;
    g.participants.push({ uid: u.id, nick: u.nick });
    saveDB();
    return [200, { user: pubUser(u) }];
  }

  // Library works without VIP at a smaller limit, and remains intact when VIP expires.
  if (m === "POST" && p === "/api/library") {
    const u = need(), b = body;
    const kind = str(b.kind, 20), id = str(b.id, 80);
    const collections = { product: "products", modpack: "modpacks", game: "games" };
    const dbKey = Object.hasOwn(collections, kind) ? collections[kind] : null;
    const catalog = kind === "modrinth" || kind === "curseforge";
    const validId = kind === "curseforge" ? /^[1-9]\d{0,9}$/ : /^[\w-]{1,80}$/;
    if (!validId.test(id) || (!catalog && (!dbKey || !db[dbKey].some(x => x.id === id)))) fail(400, "invalid");
    u.library = publicLibrary(u);
    const pos = u.library.findIndex(x => x.kind === kind && x.id === id);
    if (b.save === false) { if (pos >= 0) u.library.splice(pos, 1); }
    else if (pos < 0) {
      if (u.library.length >= vipCaps(u).limit) fail(403, "library_limit");
      const type = ["mod", "modpack", "resourcepack", "shader"].includes(b.type) ? b.type : "mod";
      u.library.push(catalog
        ? { kind, id, title: str(b.title, 120) || (kind === "curseforge" ? "CurseForge" : "Modrinth"), type }
        : { kind, id });
    }
    await saveVipNow();
    return [200, { user: pubUser(u) }];
  }
  if (m === "POST" && p === "/api/vip/preferences") {
    const u = need(), vip = activeVip(u);
    if (!vip) fail(403, "vip_required");
    const caps = vipCaps(u), b = body;
    const preset = str(b.preset, 24);
    if (!caps.presets.includes(preset)) fail(400, "invalid");
    const statusEmoji = str(b.statusEmoji, 24);
    if (!["✦", "⚡", "🎮", "🚀", "💎", "👑", "🌌", "🛡️", "🎨", "✨"].includes(statusEmoji)) fail(400, "invalid");
    const status = str(b.status, 32), headline = str(b.headline, 70);
    if (status.length > 32 || headline.length > 70) fail(400, "invalid");
    const shortcuts = Array.isArray(b.shortcuts) ? b.shortcuts : [];
    if (shortcuts.length > caps.shortcuts || shortcuts.some(x => !SHORTCUTS.includes(x)) || new Set(shortcuts).size !== shortcuts.length) fail(400, "invalid");
    u.vipPrefs = { preset, statusEmoji, status, headline: vip.visualTier === "VIP-PLUS" ? "" : headline, shortcuts };
    await saveVipNow();
    return [200, { user: pubUser(u) }];
  }

  if (m === "POST" && (p === "/api/vip/trial" || p === "/api/vip/orders") && !VIP_PUBLIC) fail(404, "not_found");
  if (m === "POST" && p === "/api/vip/trial") {
    const u = needFull();
    const free = db.vipPlans.find(x => tierOf(x) === "VIP-FREE" && x.active);
    if (!free) fail(400, "not_found");
    if (u.vipTrialUsed || db.orders.some(o => o.type === "vip-trial" && o.userId === u.id)) fail(409, "trial_used");
    if (activeVip(u)) fail(409, "vip_active");
    const now = Date.now();
    u.vipTrialUsed = true;
    u.vip = { planId: free.id, name: "VIP-FREE", tier: "VIP-FREE", startedAt: new Date(now).toISOString(), expiresAt: new Date(now + 7 * 86400000).toISOString(), trial: true };
    db.orders.unshift({ id: "TRIAL-" + randCode(), type: "vip-trial", userId: u.id, planId: free.id, planName: "VIP-FREE", nick: u.nick, date: new Date(now).toISOString(), total: 0, status: "paid", approvedAt: new Date(now).toISOString() });
    await saveVipNow();
    return [200, { user: pubUser(u) }];
  }
  if (m === "POST" && p === "/api/vip/orders") {
    const u = needFull();
    rateLimit("order:" + u.id, 10, 36e5);
    const b = body;
    const plan = db.vipPlans.find(x => x.id === b.planId && x.active);
    if (!plan || tierOf(plan) === "VIP-FREE") fail(404, "not_found");
    if (!(plan.price > 0)) fail(400, "price_not_set");
    const order = {
      id: "VIP-" + randCode(), type: "vip", planId: plan.id, planName: plan.name, tier: tierOf(plan),
      durationDays: plan.durationDays, userId: u.id, nick: u.nick, date: new Date().toISOString(), items: [],
      subtotal: plan.price, discount: 0, total: plan.price, method: "telegram", receipt: "", status: "pending"
    };
    db.orders.unshift(order);
    saveDB();
    return [201, { order, telegram: db.owner.telegram || "https://t.me/ibutux" }];
  }

  if (m === "GET" && p === "/api/orders") {
    const u = need();
    return [200, { orders: db.orders.filter(o => o.userId === u.id) }];
  }
  if (m === "POST" && p === "/api/orders") {
    const u = needFull();
    rateLimit("order:" + u.id, 10, 36e5);
    const b = body;
    const lines = []; let sub = 0;
    for (const it of (Array.isArray(b.items) ? b.items : []).slice(0, 30)) {
      const pr = db.products.find(x => x.id === it.id);
      if (!pr) continue;
      const q = Math.min(20, Math.max(1, parseInt(it.qty) || 1));
      lines.push({ id: pr.id, name: pr.name, qty: q, price: pr.price });
      sub += pr.price * q;
    }
    if (!lines.length) fail(400, "empty_cart");
    const code = str(b.coupon, 30).toUpperCase();
    let pct = 0, used = null;
    if (db.coupons[code]) pct = db.coupons[code];
    else if (u.codes[code]) { pct = u.codes[code]; used = code; }
    const disc = Math.round(sub * pct / 100);
    const method = ["kaspi", "telegram", "demo"].includes(b.method) ? b.method : "telegram";
    if (method === "demo" && !DEMO_PAY) fail(400, "invalid");
    const receipt = str(b.receipt, 80);
    if (method === "kaspi" && receipt.length < 3) fail(400, "receipt_required");
    const order = {
      id: "A782-" + randCode(), userId: u.id, nick: u.nick, date: new Date().toISOString(),
      items: lines, subtotal: sub, discount: disc, total: sub - disc,
      method, receipt, status: method === "demo" ? "paid" : "pending"
    };
    if (used) delete u.codes[used];
    db.orders.unshift(order);
    saveDB();
    return [201, order];
  }

  if (m === "POST" && p === "/api/admin/login") {
    if (!isOwnerAccount(user)) fail(403, "admin_required");
    const ip = "owner:" + user.id;
    const hit = pinHits.get(ip) || { n: 0, t: Date.now() };
    if (Date.now() - hit.t > 15 * 60e3) { hit.n = 0; hit.t = Date.now(); }
    if (hit.n >= 10) fail(429, "too_many");
    // Әрекет салыстырудан БҰРЫН саналады: кез келген кіріс (латын емес, бос, мәтін емес, тым ұзын) шекті айналып өтпейді
    hit.n++; pinHits.set(ip, hit);
    if (!samePin(body.pin)) fail(403, "bad_pin");
    hit.n--; // дұрыс PIN қате әрекет болып саналмайды
    const tok = crypto.randomBytes(24).toString("hex");
    adminTokens.set(tok, { userId: user.id, session: sessionKey(bearer(req)), exp: Date.now() + 12 * 3600e3 });
    return [200, { token: tok }];
  }
  if (p.startsWith("/api/admin/")) {
    if (!isAdmin(req)) fail(403, "admin_required");
    return adminRoute(req, m, p, body);
  }
  return [404, { error: "not_found" }];
}

async function adminRoute(req, m, p, body) {
  // Басшыны @username бойынша іздеу (тек Owner + PIN). Username — тек іздеу үшін; құқық сандық Telegram ID арқылы беріледі.
  if (m === "GET" && p === "/api/admin/telegram-users") {
    if (!supabase) fail(503, "telegram_unavailable");
    const name = String(new URL(req.url, "http://x").searchParams.get("q") || "").trim().replace(/^@/, "");
    if (!/^[A-Za-z0-9_]{3,32}$/.test(name)) fail(400, "invalid");
    const { data, error } = await supabase.from("users").select("telegram_id, username, display_name")
      .ilike("username", "@" + name.replace(/[\\%_]/g, "\\$&") + "%").order("username").limit(10);
    if (error) fail(503, "telegram_unavailable");
    const users = (data || []).filter(r => /^[1-9][0-9]{0,15}$/.test(String(r.telegram_id))).map(r => ({
      telegramId: String(r.telegram_id), username: str(r.username, 40), name: str(r.display_name, 60),
      siteRegistered: db.users.some(u => String(u.telegramId || "") === String(r.telegram_id))
    }));
    return [200, { users }];
  }
  // Толық сақтық көшірме: тек иесі, тек PIN-нен кейін, тек шифрланған түрде
  if (m === "POST" && p === "/api/admin/backup") {
    const key = "backup:" + clientIp(req);
    if (tooMany(key, 5, 36e5)) fail(429, "too_many");
    count(key, 36e5);
    try {
      backup.checkPassphrase(body.passphrase);
    } catch {
      fail(400, "weak_passphrase");
    }
    const file = backup.createBackup(db, body.passphrase);
    console.log("Сақтық көшірме жасалды:", file.createdAt);
    return [200, { file, summary: backup.summarize(db) }];
  }
  if (m === "PUT" && p === "/api/admin/appearance") {
    const appearance = await appearanceConfig(body);
    db.owner.name = normalizeBrand(body.name || db.owner.name);
    db.appearance = appearance;
    saveDB();
    return [200, { ok: true, appearance }];
  }
  if (m === "GET" && p === "/api/admin/coupons") return [200, { coupons: db.coupons }];
  if (m === "POST" && p === "/api/admin/coupons") {
    const code = str(body.code, 30).toUpperCase();
    if (!/^[A-Z0-9-]{2,30}$/.test(code) || /^(CP|EX)-/.test(code) ||
        !Number.isInteger(body.percent) || body.percent < 1 || body.percent > 100) {
      fail(400, "invalid_coupon");
    }
    db.coupons[code] = body.percent;
    saveDB();
    return [200, { ok: true }];
  }
  const removeCoupon = p.match(/^\/api\/admin\/coupons\/([A-Z0-9-]{2,30})$/);
  if (m === "DELETE" && removeCoupon) {
    if (!Object.hasOwn(db.coupons, removeCoupon[1])) fail(404, "not_found");
    delete db.coupons[removeCoupon[1]];
    saveDB();
    return [200, { ok: true }];
  }
  if (m === "PUT" && p === "/api/admin/wheel-chances") {
    const b = body;
    if (b.revision !== db.wheelRevision) fail(409, "chances_changed");
    if (!Array.isArray(b.prizes) || b.prizes.length !== db.prizes.length || new Set(b.prizes.map(x => x?.id)).size !== db.prizes.length) fail(400, "invalid_chances");
    const updated = db.prizes.map(pz => {
      const row = b.prizes.find(x => x?.id === pz.id);
      if (!row || typeof row.percent !== "number" || !Number.isFinite(row.percent) || row.percent < 0 || row.percent > 100 ||
          Math.abs(row.percent * 100 - Math.round(row.percent * 100)) > 1e-7 || !RARITIES.includes(row.rarity)) fail(400, "invalid_chances");
      return { ...pz, chanceBps: Math.round(row.percent * 100), rarity: row.rarity };
    });
    if (!validChances(updated)) fail(400, "chances_total");
    db.prizes = updated;
    db.wheelRevision++;
    saveDB();
    return [200, { ok: true, revision: db.wheelRevision }];
  }
  if (m === "POST" && p === "/api/admin/wheel-prizes") {
    const b = body;
    if (!["tokens", "tickets", "diamonds", "coupon"].includes(b.kind) || !Number.isInteger(b.val) || b.val < 1 || b.val > 1000000 ||
        (b.kind === "coupon" && b.val > 100) || !RARITIES.includes(b.rarity)) fail(400, "invalid_prize");
    const label = tr(b, "label", 120);
    if (!label.kk || !label.ru || !label.en) fail(400, "title_required");
    const prize = { label, kind: b.kind, val: b.val, rarity: b.rarity };
    if (b.id) {
      if (b.revision !== db.wheelRevision) fail(409, "chances_changed");
      const current = db.prizes.find(entry => entry.id === b.id);
      if (!current) fail(404, "not_found");
      Object.assign(current, prize);
    } else {
      db.prizes.push({ id: uid(), weight: 0, chanceBps: 0, ...prize });
    }
    db.wheelRevision++;
    saveDB();
    return [200, { ok: true, revision: db.wheelRevision }];
  }
  const removePrize = p.match(/^\/api\/admin\/wheel-prizes\/([\w-]+)$/);
  if (m === "DELETE" && removePrize) {
    const prize = db.prizes.find(entry => entry.id === removePrize[1]);
    if (!prize) fail(404, "not_found");
    if (prize.chanceBps !== 0) fail(400, "prize_chance_not_zero");
    db.prizes = db.prizes.filter(entry => entry.id !== prize.id);
    db.wheelRevision++;
    saveDB();
    return [200, { ok: true, revision: db.wheelRevision }];
  }

  if (m === "PUT" && p === "/api/admin/site") {
    const b = body;
    const o = db.owner, s = db.stream;
    db.owner = {
      ...o,
      name: normalizeBrand(b.name || o.name),
      handle: str(b.handle, 40) || o.handle,
      tiktok: safeUrl(b.tiktok) || o.tiktok,
      telegram: safeUrl(b.telegram) || o.telegram,
      kaspi: str(b.kaspi, 40),
      avatar: b.avatar === undefined ? o.avatar : await imgField(b.avatar, "owner"),
      banner: b.banner === undefined ? o.banner : await imgField(b.banner, "owner"),
      bio: tr(b, "bio", 200)
    };
    db.stream = {
      ...s,
      live: !!b.live,
      title: tr(b, "stitle", 120),
      nextAt: str(b.nextAt, 40) || s.nextAt,
      schedule: parseSchedule(b.sched)
    };
    db.server = { ip: str(b.ip, 80), version: str(b.version, 20) };
    db.wheelCost = Math.max(1, parseInt(b.wheelCost) || 1);
    saveDB();
    return [200, { ok: true }];
  }
  if (m === "POST" && p === "/api/admin/giveaways") {
    const b = body;
    const title = tr(b, "title", 120);
    if (!title.kk && !title.ru && !title.en) fail(400, "title_required");
    const old = db.giveaways.find(x => x.id === str(b.id, 40));
    upsert(db.giveaways, {
      id: old ? old.id : uid(),
      icon: ICONS.includes(b.icon) ? b.icon : "gift",
      title, desc: tr(b, "desc", 300), prize: tr(b, "prize", 120),
      cost: Math.max(1, parseInt(b.cost) || 1),
      participants: old ? old.participants : [], winner: old ? old.winner : null
    });
    saveDB();
    return [200, { ok: true }];
  }
  if (m === "POST" && p === "/api/admin/products") {
    const b = body;
    const name = tr(b, "name", 120);
    if (!name.kk && !name.ru && !name.en) fail(400, "title_required");
    const old = db.products.find(x => x.id === str(b.id, 40));
    upsert(db.products, {
      id: old ? old.id : uid(),
      cat: P_CATS.includes(b.cat) ? b.cat : "pack",
      name, desc: tr(b, "desc", 300),
      price: Math.max(0, parseInt(b.price) || 0),
      img: (await imgField(b.img, "products")) || (old ? old.img : "")
    });
    saveDB();
    return [200, { ok: true }];
  }
  if (m === "POST" && p === "/api/admin/modpacks") {
    const b = body;
    const title = str(b.title, 120);
    if (!title) fail(400, "title_required");
    const old = db.modpacks.find(x => x.id === str(b.id, 40));
    upsert(db.modpacks, {
      id: old ? old.id : uid(),
      cat: M_CATS.includes(b.cat) ? b.cat : "rpg",
      title,
      version: str(b.version, 20) || "1.20.1",
      loader: str(b.loader, 20) || "Fabric",
      mods: parseInt(b.mods) || 0,
      sizeMb: parseInt(b.sizeMb) || 0,
      downloads: old ? old.downloads : 0,
      rating: old ? old.rating : 5,
      file: safeUrl(b.file),
      keyMods: str(b.keys, 400).split(",").map(x => x.trim()).filter(Boolean).slice(0, 12),
      desc: tr(b, "desc", 300)
    });
    saveDB();
    return [200, { ok: true }];
  }
  if (m === "POST" && p === "/api/admin/games") {
    const b = body;
    const name = str(b.name, 40);
    if (!name) fail(400, "title_required");
    const old = db.games.find(x => x.id === str(b.id, 40));
    upsert(db.games, {
      id: old ? old.id : uid(),
      name,
      icon: ICONS.includes(b.icon) ? b.icon : "gamepad",
      status: b.status === "live" ? "live" : "soon",
      link: safeUrl(b.link),
      desc: tr(b, "desc", 200),
      order: Number.isFinite(Number(b.order)) ? Number(b.order) : (old?.order ?? 0),
      avatar: b.clearAvatar ? "" : (b.avatar !== undefined && b.avatar !== "" ? await adminImage(b.avatar, "games") : (old?.avatar || "")),
      banner: b.clearBanner ? "" : (b.banner !== undefined && b.banner !== "" ? await adminImage(b.banner, "games") : (old?.banner || ""))
    });
    saveDB();
    return [200, { ok: true }];
  }
  const del = p.match(/^\/api\/admin\/(giveaways|products|modpacks|games)\/([\w-]+)$/);
  if (m === "DELETE" && del) {
    db[del[1]] = db[del[1]].filter(x => x.id !== del[2]);
    saveDB();
    return [200, { ok: true }];
  }
  const dr = p.match(/^\/api\/admin\/giveaways\/([\w-]+)\/draw$/);
  if (m === "POST" && dr) {
    const g = db.giveaways.find(x => x.id === dr[1]) || fail(404, "not_found");
    if (!g.participants.length) fail(400, "no_participants");
    const w = g.participants[crypto.randomInt(g.participants.length)];
    g.winner = { name: w.nick, at: new Date().toISOString() };
    const wu = db.users.find(u => u.id === w.uid);
    if (wu) wu.wins.unshift({ id: uid(), title: g.title, code: "G-" + randCode(), date: new Date().toLocaleDateString("en-GB") });
    saveDB();
    return [200, { winner: g.winner }];
  }
  const bal = p.match(/^\/api\/admin\/users\/([\w-]+)\/balance$/);
  if (m === "POST" && bal) {
    const b = body;
    const u = db.users.find(x => x.id === bal[1]) || fail(404, "not_found");
    if (!["tickets", "tokens", "diamonds"].includes(b.field)) fail(400, "invalid");
    u[b.field] = Math.max(0, u[b.field] + (parseInt(b.delta) || 0));
    saveDB();
    return [200, { ok: true }];
  }
  if (m === "GET" && p === "/api/admin/vip-plans") {
    return [200, { plans: db.vipPlans.map(plan => ({ ...plan, design: db.vipDesigns[tierOf(plan)] })) }];
  }
  if (m === "POST" && p === "/api/admin/vip-plans") {
    const b = body;
    const old = db.vipPlans.find(x => x.id === b.id);
    if (!old) fail(404, "not_found");
    const tier = tierOf(old);
    if (!VIP_TIERS.includes(tier)) fail(400, "invalid");
    const price = Number(b.price), durationDays = Number(b.durationDays);
    if (!Number.isSafeInteger(price) || price < 0 || price > 10000000 || !Number.isSafeInteger(durationDays) || durationDays < 0 || durationDays > 36500) fail(400, "invalid");
    if (b.design !== undefined) db.vipDesigns[tier] = vipDesignConfig(tier, b.design);
    // The free trial keeps its existing entitlement and duration.
    old.name = tier; old.tier = tier; old.price = tier === "VIP-FREE" ? 0 : price;
    old.durationDays = tier === "VIP-FREE" ? 7 : durationDays;
    old.active = b.active !== false;
    await saveVipNow();
    return [200, { plan: { ...vipPublicPlan(old), design: db.vipDesigns[tier] } }];
  }
  const vpDel = p.match(/^\/api\/admin\/vip-plans\/([\w-]+)$/);
  if (m === "DELETE" && vpDel) {
    const plan = db.vipPlans.find(x => x.id === vpDel[1]) || fail(404, "not_found");
    plan.active = false;
    await saveVipNow();
    return [200, { ok: true }];
  }
  const vipGrant = p.match(/^\/api\/admin\/vip-orders\/([\w-]+)\/approve$/);
  if (m === "POST" && vipGrant) {
    const o = db.orders.find(x => x.id === vipGrant[1] && x.type === "vip") || fail(404, "not_found");
    const u = db.users.find(x => x.id === o.userId) || fail(404, "not_found");
    // Already approved orders are not granted twice.
    if (o.approvedAt) return [200, { ok: true, user: pubUser(u), alreadyApproved: true }];
    const days = o.durationDays;
    if (!Number.isSafeInteger(days) || days < 0 || days > 36500) fail(400, "invalid");
    const now = Date.now(), prev = activeVip(u);
    const start = prev && prev.expiresAt === null ? null : Math.max(now, prev ? Date.parse(prev.expiresAt) || now : now);
    u.vip = {
      planId: o.planId, name: o.planName,
      tier: o.tier || tierOf(db.vipPlans.find(p => p.id === o.planId) || { name: o.planName }),
      startedAt: new Date(now).toISOString(),
      expiresAt: days === 0 || start === null ? null : new Date(start + days * 86400000).toISOString()
    };
    o.status = "paid";
    o.approvedAt = new Date().toISOString();
    await saveVipNow();
    return [200, { ok: true, user: pubUser(u) }];
  }
  const ost = p.match(/^\/api\/admin\/orders\/([\w-]+)\/status$/);
  if (m === "POST" && ost) {
    const b = body;
    const o = db.orders.find(x => x.id === ost[1]) || fail(404, "not_found");
    if (!["paid", "pending"].includes(b.status)) fail(400, "invalid");
    if (o.type === "vip") fail(400, "invalid");
    o.status = b.status;
    saveDB();
    return [200, { ok: true }];
  }
  if (m === "GET" && p === "/api/admin/users") {
    return [200, { users: db.users.map(u => ({ id: u.id, email: u.email, nick: u.nick, vip: activeVip(u), tickets: u.tickets, tokens: u.tokens, diamonds: u.diamonds })) }];
  }
  if (m === "GET" && p === "/api/admin/orders") return [200, { orders: db.orders }];
  fail(404, "not_found");
}

const html = fs.readFileSync(indexFile);
const gzip = require("node:zlib").gzipSync(html);
// Дизайн жүйесінің файлдары: тек осы тізімдегі файлдар (жол сырттан алынбайды), іске қосылғанда жадқа оқылады
// Тек осы тізімдегі файлдар беріледі (іске қосылғанда жадқа оқылады). kit.* — UI кітапханаларының компоненттері.
const ASSETS = new Map([
  ["/assets/ui.css", "text/css; charset=utf-8"],
  ["/assets/kit.css", "text/css; charset=utf-8"],
  ["/assets/kit.js", "text/javascript; charset=utf-8"],
  ["/assets/vendor/rough-notation.js", "text/javascript; charset=utf-8"],
  // Сайт логотипі (жоғарғы жолақтағы аватар)
  ["/assets/brand/a782-avatar-96.webp", "image/webp"],
  ["/assets/brand/a782-avatar-192.webp", "image/webp"],
  // Ойындардың ресми иконкалары (Google Play беттерінен) — тек ойынды тану үшін, құқығы иелерінде
  ...["mc", "so2", "coc", "ff", "roblox", "brawl", "blackrussia"].flatMap(id =>
    [96, 192].map(size => [`/assets/games/${id}-${size}.webp`, "image/webp"]))
].map(([url, type]) => {
  const body = fs.readFileSync(path.join(path.dirname(indexFile), url.slice(1)));
  // Сурет онсыз да сығылған — gzip тек мәтін файлдарына
  const gz = type.startsWith("image/") ? null : require("node:zlib").gzipSync(body);
  return [url, { type, body, gz, etag: '"' + crypto.createHash("sha256").update(body).digest("hex").slice(0, 16) + '"' }];
}));
function serveAsset(req, asset, res) {
  if (req.method !== "GET" && req.method !== "HEAD") { res.writeHead(405, {Allow: "GET, HEAD"}); return res.end(); }
  if (req.headers["if-none-match"] === asset.etag) { res.writeHead(304, {ETag: asset.etag}); return res.end(); }
  const gz = !!asset.gz && /\bgzip\b/i.test(String(req.headers["accept-encoding"] || ""));
  const data = gz ? asset.gz : asset.body;
  res.writeHead(200, {"Content-Type": asset.type, "Content-Length": data.length, "Cache-Control": "no-cache", ETag: asset.etag,
    Vary: "Accept-Encoding", ...(gz ? {"Content-Encoding": "gzip"} : {})});
  res.end(req.method === "HEAD" ? undefined : data);
}
function serveSite(req, pathname, res) {
  if (ASSETS.has(pathname)) return serveAsset(req, ASSETS.get(pathname), res);
  if (!["/", "/index.html", "/public/index.html"].includes(pathname)) {
    res.writeHead(404);
    return res.end();
  }
  if (req.method !== "GET" && req.method !== "HEAD") {
    res.writeHead(405, {Allow: "GET, HEAD"});
    return res.end();
  }
  const acceptsGzip = String(req.headers["accept-encoding"] || "").split(",")
    .some(encoding => /^\s*gzip\s*(?:;\s*q=(?:1(?:\.0*)?|0?\.\d*[1-9]\d*))?\s*$/i.test(encoding));
  const data = acceptsGzip ? gzip : html;
  if (acceptsGzip) res.setHeader("Content-Encoding", "gzip");
  res.writeHead(200, {"Content-Type": "text/html; charset=utf-8", "Content-Length": data.length,
    "Cache-Control": "no-cache", Vary: "Accept-Encoding"});
  res.end(req.method === "HEAD" ? undefined : data);
}

// Telegram бот (ibutux-bot) сайтпен бір процесте: BOT_TOKEN қойылса ғана қосылады.
// Бот жүктелмесе (айнымалы жетпесе т.б.), сайт ботсыз әдеттегідей жұмыс істей береді.
let telegramBot = null;
if (process.env.BOT_TOKEN) {
  try { telegramBot = require("./bot/bot"); }
  catch (e) { console.error("Telegram бот өшірулі:", String(e && e.message || e).split(process.env.BOT_TOKEN).join("[жасырын]")); }
}

const server = http.createServer(async (req, res) => {
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader("X-Frame-Options", "DENY");
  res.setHeader("Referrer-Policy", "strict-origin-when-cross-origin");
  res.setHeader("Strict-Transport-Security", "max-age=15552000");
  // Қауіпсіздік аудиті (2026-12): inline скриптерді бұзбайтын шектеулер — плагин, <base> ауыстыру, бөтен сайтқа форма, iframe
  res.setHeader("Content-Security-Policy", "object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'");
  res.setHeader("Permissions-Policy", "camera=(), microphone=(), geolocation=(), payment=()");
  res.setHeader("Cross-Origin-Opener-Policy", "same-origin");
  let url;
  try { url = new URL(req.url, "http://localhost"); } catch { return send(res, 400, { error: "invalid" }); }
  // Telegram жаңа хабарламаларды осы адреске әкеледі (құпия белгіні бот өзі тексереді)
  if (telegramBot && url.pathname === telegramBot.WEBHOOK_PATH) return telegramBot.handleWebhook(req, res);
  // Ботның күйі: пингер не Render осы адрес арқылы тексере алады
  if (telegramBot && url.pathname === "/bot/health") {
    const ok = telegramBot.isHealthy();
    res.writeHead(ok ? 200 : 503, {"Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store"});
    return res.end(ok ? "telegram: ok" : "telegram: not connected");
  }
  if (!url.pathname.startsWith("/api/")) return serveSite(req, url.pathname, res);
  // Гильдия API: Supabase-те, JSONBin кезегінен тыс (актор тек сессиядан анықталады)
  // Гильдия API кезектен тыс: сессия күйі белгісіз болса, алдымен кезек арқылы нақты күй оқылады
  if (siteStore && siteStore.isStale() && url.pathname.match(/^\/api\/(guilds|games|tournaments|admin\/guild|owner)/)) {
    const job = requestQueue.then(() => recoverIfStale(req));
    requestQueue = job.catch(() => {});
    try { await job; } catch (e) { return send(res, e.status || 503, { error: e.code || "storage_failed" }); }
  }
  if (await guildApi.handle(req, res, url, send)) return;
  try {
    // Public catalogs never hold the database queue while waiting on a provider.
    const isCatalogRead = req.method === "GET" &&
      ["/api/mc/search", "/api/mc/versions", "/api/mc/meta", "/api/translate"].includes(url.pathname);
    if (isCatalogRead) {
      const [status, out] = await route(req, url, null);
      if (!res.destroyed) send(res, status, out);
      return;
    }

    // Waiting on Supabase must not hold the database queue either.
    if (req.method === "GET" && url.pathname === "/api/telegram/stats") {
      const [status, out] = await route(req, url, userFrom(req));
      if (!res.destroyed) send(res, status, out);
      return;
    }

    // A slow or interrupted upload must not hold the database queue.
    const body = req.method === "POST" || req.method === "PUT"
      ? await readBody(req, req.method === "PUT" && url.pathname === "/api/me" ? 150 * 1024 : 160 * 1024)
      : undefined;
    // Google/Apple токенін тексеру (олардың кілттерін жүктеу) де кезекті ұстамайды
    if (req.method === "POST" && url.pathname === "/api/auth/oidc") {
      const ipKey = "oidc-ip:" + clientIp(req);
      if (tooMany(ipKey, 30, LOGIN_WINDOW)) return send(res, 429, { error: "too_many" });
      count(ipKey, LOGIN_WINDOW);
      const provider = body.provider === "apple" ? "apple" : body.provider === "google" ? "google" : "";
      verifiedOidc.set(req, await oidcVerifier.verify(provider, body.idToken, body.nonce));
    }
    const job = requestQueue.then(() => {
      if (req.aborted || res.destroyed) return null;
      return transaction(req, url, body);
    });
    requestQueue = job.catch(() => {});
    const result = await job;
    if (result && !res.destroyed) send(res, ...result);
  } catch (e) {
    const status = e.status || 500;
    if (status === 500) console.error(e);
    if (res.destroyed) return;
    if (status === 408 || status === 413) res.setHeader("Connection", "close");
    send(res, status, { error: status === 500 ? "generic" : (e.code || e.message) });
  }
});

// Owner ойыншы атын өзгерткенде сайттағы никті де жаңарту (Supabase аккаунты мен сайт профилі бірдей болсын)
const renameSiteUser = (legacyId, name) => { const u = db.users.find(x => x.id === legacyId); if (u) { u.nick = String(name).slice(0, 24); saveDB(); } };
// Ойыншының ашық профилі (басқалар көреді): тек ойыншы өзі толтыратын өрістер. Email, Telegram ID, баланс, VIP — шықпайды.
const pubImg = v => typeof v === "string" && v.length <= 600 && (/^https:\/\/[^\s"'<>]+$/.test(v) || /^\/[A-Za-z0-9/_.-]+$/.test(v)) ? v : null;
const siteProfile = legacyId => {
  const u = db.users.find(x => x.id === legacyId); if (!u) return null;
  return { nick: str(u.nick, 24), avatar: pubImg(u.avatar), banner: pubImg(u.banner), bio: str(u.bio, 200),
    icon: AVATARS.includes(u.icon) ? u.icon : null, games: { mc: str(u.mc, 32), ff: str(u.ff, 32), so2: str(u.so2, 32) },
    tg: (/^@?([A-Za-z][A-Za-z0-9_]{3,31})$/.exec(str(u.tg, 40)) || [])[1] || null }; // ойыншы өзі ашық жазған Telegram username (тек дұрыс пішім)
};
const guildApi = createGuildApi({ supabase, supabaseUrl: process.env.SUPABASE_URL, userFrom, isAdmin, clientIp, tooMany, count, readJson: readBody, renameSiteUser, siteProfile });

// Бот қай режимде: Render сайттың сыртқы адресін RENDER_EXTERNAL_URL-ге өзі қояды,
// сондықтан онда webhook. Адрес жоқ болса (мысалы, Макта) не BOT_MODE=polling болса — polling.
function startTelegramBot() {
  if (!telegramBot) return;
  telegramBot.installErrorLogging();
  const domain = process.env.BOT_MODE === "polling" ? "" : String(process.env.BOT_WEBHOOK_URL || process.env.RENDER_EXTERNAL_URL || "").trim();
  telegramBot.start({ domain: /^https:\/\//.test(domain) ? domain : "" });
  // Render жаңа нұсқаны қосқанда ескісіне SIGTERM жібереді: бот басталған жазбаларын аяқтайды
  const shutdown = signal => {
    server.close();
    telegramBot.stop(signal).finally(() => process.exit(0));
  };
  process.once("SIGTERM", () => shutdown("SIGTERM"));
  process.once("SIGINT", () => shutdown("SIGINT"));
}

loadDB()
  .then(() => server.listen(PORT, () => { console.log(`A782 DIGITAL: порт ${PORT}`); startTelegramBot(); }))
  .catch(e => {
    console.error("Жүктеу қатесі: іске қосу тоқтатылды", e.message);
    process.exitCode = 1;
  });
