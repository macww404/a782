// A782: негізгі ойындардың баптаулары (бір жерде).
// Дерекқордағы `games` кестесі ойындар тізімін сақтайды; мұнда әр ойынның команда өлшемі,
// ойын ID-інің атауы, чаты және сайттағы түсі тұр. Жаңа ойын қосу үшін осы тізімге бір жол жазу жеткілікті.
"use strict";

const L3 = (kk, ru, en) => ({ kk, ru, en });

// featured: true — басты бетте және гильдиялар бөлімінде бірінші тұратын, толық дайын ойындар.
const PRESETS = Object.freeze({
  "free-fire": {
    short: "FF", accent: "#FF8A3D", chat: "ff", profileKey: "ff", featured: true, order: 1,
    roster: { min: 4, max: 4, subs: 2 },
    mode: L3("Отряд 4×4 · Clash Squad", "Отряд 4×4 · Clash Squad", "Squad 4v4 · Clash Squad"),
    idLabel: L3("Free Fire UID", "Free Fire UID", "Free Fire UID"),
    idHint: L3("Тек сандар, мысалы 123456789", "Только цифры, например 123456789", "Digits only, e.g. 123456789"),
    idPattern: "^[0-9]{6,13}$"
  },
  "standoff-2": {
    short: "SO2", accent: "#FF4D6A", chat: "so2", profileKey: "so2", featured: true, order: 2,
    roster: { min: 5, max: 5, subs: 1 },
    mode: L3("5×5 · Бомба (Defuse)", "5×5 · Закладка бомбы (Defuse)", "5v5 · Defuse"),
    idLabel: L3("Standoff 2 ID", "Standoff 2 ID", "Standoff 2 ID"),
    idHint: L3("Профильдегі сандық ID", "Цифровой ID из профиля", "Numeric ID from your profile"),
    idPattern: "^[0-9]{5,12}$"
  },
  "brawl-stars": {
    short: "BS", accent: "#FFD23F", chat: "brawl", profileKey: "bs", featured: true, order: 3,
    roster: { min: 3, max: 3, subs: 1 },
    mode: L3("3×3 · Gem Grab / Brawl Ball", "3×3 · Захват кристаллов / Броулбол", "3v3 · Gem Grab / Brawl Ball"),
    idLabel: L3("Brawl Stars тегі", "Тег Brawl Stars", "Brawl Stars tag"),
    idHint: L3("# белгісімен, мысалы #2PPLQ8Y", "С решёткой, например #2PPLQ8Y", "With #, e.g. #2PPLQ8Y"),
    idPattern: "^#?[0289PYLQGRJCUVpylqgrjcuv]{3,12}$"
  }
});

const preset = slug => Object.prototype.hasOwnProperty.call(PRESETS, slug) ? PRESETS[slug] : null;

// /api/games жауабына қосылатын ашық мәліметтер (құпия ештеңе жоқ)
function publicPreset(slug) {
  const p = preset(slug);
  if (!p) return { featured: false };
  return { featured: !!p.featured, order: p.order, short: p.short, accent: p.accent, chat: p.chat, profileKey: p.profileKey,
    roster: { ...p.roster }, mode: { ...p.mode }, idLabel: { ...p.idLabel }, idHint: { ...p.idHint }, idPattern: p.idPattern };
}

// Ойындар тізімі: негізгі ойындар бірінші (өз ретімен), қалғаны дерекқордағы ретімен
function decorateGames(list) {
  const rows = (Array.isArray(list) ? list : []).map(g => ({ ...g, ...publicPreset(g && g.slug) }));
  return rows.map((g, i) => [g, i]).sort((a, b) => {
    const fa = a[0].featured ? 0 : 1, fb = b[0].featured ? 0 : 1;
    if (fa !== fb) return fa - fb;
    if (fa === 0) return a[0].order - b[0].order;
    return a[1] - b[1];
  }).map(x => x[0]);
}

// Турнир құрғанда команда өлшемі берілмесе, ойынның өз форматы қойылады
function rosterDefaults(slug) {
  const p = preset(slug);
  return p ? { ...p.roster } : null;
}

module.exports = { PRESETS, preset, publicPreset, decorateGames, rosterDefaults };
