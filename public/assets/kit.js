/* =====================================================================
   A782 UI KIT — дайын UI кітапханаларының компоненттері, таза JS-ке көшірілген.
   Сайт React емес (бір беттік vanilla SPA), сондықтан әр компоненттің эффектісі
   бастапқы кодтан осында дәл қайталанды; React/motion орнына WAAPI мен rAF-серіппе.

   Дереккөздер мен лицензиялар:
   - Aurora — React Bits, src/content/Backgrounds/Aurora/Aurora.jsx
     Copyright (c) 2026 David Haz. MIT + Commons Clause License Condition v1.0:
     сайт/қолданба ішінде еркін қолдануға болады; компоненттің өзін бөлек сатуға,
     қайта таратуға болмайды. Толық мәтін: https://github.com/DavidHDev/react-bits/blob/main/LICENSE.md
   - BlurText — React Bits, src/content/TextAnimations/BlurText (сол лицензия).
   - Text 3D Flip, Number Ticker, Highlighter, Marquee, Shimmer Button — Magic UI
     (github.com/magicuidesign/magicui, MIT, Copyright (c) Magic UI).
   - Animated List, Animated Badge, Animated Shiny Button — Eldora UI
     (github.com/karthikmudunuri/eldoraui, MIT, Copyright (c) Mudunuri Bhaskara Karthikeya Varma).
   - Counter — Animata (github.com/codse/animata, MIT, Copyright (c) Animata).
   - Highlighter сызуы — rough-notation 0.5.1 (MIT, Copyright (c) 2020 Preet Shihn),
     /assets/vendor/rough-notation.js, тек керек кезде жүктеледі.
   - Bento Grid, Feature Section (CSS-те) — Aceternity UI тегін компоненттері,
     Aceternity License: сайт ішінде қолдануға болады, бастапқы файлдарды бөлек таратуға болмайды.
   Pro (ақылы) компоненттер қолданылған жоқ.

   Қозғалыс ережесі: prefers-reduced-motion, сайттағы «Анимация» баптауы және
   жеңіл режим (data-perf="lite") қосулы болса — бәрі бірден соңғы күйінде көрінеді.
   Телефонда Aurora кіші ажыратымдылықпен және 30 кадр/с-пен салынады.
   ===================================================================== */
(() => {
  "use strict";
  if (window.__A782KIT) return;
  window.__A782KIT = true;

  const root = document.documentElement;
  const mqReduce = matchMedia("(prefers-reduced-motion: reduce)");
  const mqFine = matchMedia("(hover: hover) and (pointer: fine)");
  const mqSmall = matchMedia("(max-width: 760px)");
  const userMotion = () => { try { return typeof motionEnabled === "function" ? motionEnabled() : true; } catch { return true; } };
  const still = () => mqReduce.matches || root.dataset.perf === "lite" || document.body.classList.contains("calm") || !userMotion();
  const live = new Set(); // белсенді компоненттер: {el, destroy}
  const track = (el, destroy) => { const item = { el, destroy }; live.add(item); return item; };

  /* ---------------- Серіппе (motion/react spring-ке тең: mass=1) ---------------- */
  // WAAPI үшін серіппе қисығын linear() easing-ке айналдырады.
  const LINEAR_OK = typeof CSS !== "undefined" && CSS.supports?.("animation-timing-function", "linear(0, 1)");
  const springCache = new Map();
  function spring(stiffness, damping, mass = 1) {
    const key = stiffness + "/" + damping + "/" + mass;
    if (springCache.has(key)) return springCache.get(key);
    const dt = 1 / 240;
    let x = 0, v = 0, t = 0;
    const samples = [0];
    for (let i = 1; i < 240 * 8; i++) {
      const a = (-stiffness * (x - 1) - damping * v) / mass;
      v += a * dt; x += v * dt; t += dt;
      if (i % 4 === 0) samples.push(x);
      if (Math.abs(1 - x) < 0.001 && Math.abs(v) < 0.01) break;
    }
    samples[samples.length - 1] = 1;
    const duration = Math.max(0.1, t) * 1000;
    const step = Math.max(1, Math.ceil(samples.length / 80));
    const pts = samples.filter((_, i) => i % step === 0 || i === samples.length - 1);
    const easing = LINEAR_OK ? `linear(${pts.map(p => +p.toFixed(4)).join(", ")})` : "cubic-bezier(.22,1,.36,1)";
    const out = { easing, duration };
    springCache.set(key, out);
    return out;
  }
  // Сандарға арналған серіппе (Number Ticker / Counter): rAF-пен мән қуады
  function springValue({ to, from = 0, stiffness, damping, onUpdate, onDone }) {
    let x = from, v = 0, last = 0, raf = 0, stopped = false;
    const frame = now => {
      if (stopped) return;
      const dt = last ? Math.min(0.064, (now - last) / 1000) : 1 / 60;
      last = now;
      const steps = Math.ceil(dt / (1 / 240));
      const h = dt / steps;
      for (let i = 0; i < steps; i++) { const a = -stiffness * (x - to) - damping * v; v += a * h; x += v * h; }
      if (Math.abs(to - x) < 0.5 && Math.abs(v) < 1) { onUpdate(to); onDone?.(); return; }
      onUpdate(x);
      raf = requestAnimationFrame(frame);
    };
    raf = requestAnimationFrame(frame);
    return () => { stopped = true; cancelAnimationFrame(raf); };
  }
  const graphemes = text => {
    if (typeof Intl !== "undefined" && Intl.Segmenter) return Array.from(new Intl.Segmenter("kk", { granularity: "grapheme" }).segment(text), s => s.segment);
    return Array.from(text);
  };
  const once = (el, fn, rootMargin = "0px") => {
    const io = new IntersectionObserver(entries => {
      if (entries.some(e => e.isIntersecting)) { io.disconnect(); fn(); }
    }, { rootMargin });
    io.observe(el);
    return () => io.disconnect();
  };

  /* ============================ React Bits · Aurora ============================ */
  const MAX_STOPS = 5, MAX_LAYERS = 3, INTRO_SECONDS = 2.4;
  const AURORA_VERTEX = `#version 300 es
in vec2 aPosition;
void main() {
  gl_Position = vec4(aPosition, 0.0, 1.0);
}`;
  const AURORA_FRAGMENT = `#version 300 es
precision highp float;
precision highp int;
uniform vec2 uResolution;
uniform float uTime;
uniform vec3 uStops[${MAX_STOPS}];
uniform int uStopCount;
uniform float uAmplitude;
uniform float uBlend;
uniform float uHeight;
uniform float uScale;
uniform float uGlow;
uniform float uBrightness;
uniform int uLayers;
uniform float uFlip;
uniform vec3 uPointer;
uniform float uReveal;
uniform float uOpacity;
uniform float uLightMode;
out vec4 outColor;

vec3 permute(vec3 x) {
  return mod(((x * 34.0) + 1.0) * x, 289.0);
}

float snoise(vec2 v) {
  const vec4 C = vec4(0.211324865405187, 0.366025403784439, -0.577350269189626, 0.024390243902439);
  vec2 i = floor(v + dot(v, C.yy));
  vec2 x0 = v - i + dot(i, C.xx);
  vec2 i1 = (x0.x > x0.y) ? vec2(1.0, 0.0) : vec2(0.0, 1.0);
  vec4 x12 = x0.xyxy + C.xxzz;
  x12.xy -= i1;
  i = mod(i, 289.0);
  vec3 p = permute(permute(i.y + vec3(0.0, i1.y, 1.0)) + i.x + vec3(0.0, i1.x, 1.0));
  vec3 m = max(0.5 - vec3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
  m = m * m;
  m = m * m;
  vec3 x = 2.0 * fract(p * C.www) - 1.0;
  vec3 h = abs(x) - 0.5;
  vec3 ox = floor(x + 0.5);
  vec3 a0 = x - ox;
  m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
  vec3 g;
  g.x = a0.x * x0.x + h.x * x0.y;
  g.yz = a0.yz * x12.xz + h.yz * x12.yw;
  return 130.0 * dot(m, g);
}

float smootherstep(float edge0, float edge1, float x) {
  float t = clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0);
  return t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
}

vec3 oklabToLinear(vec3 c) {
  float l = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z;
  float m = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z;
  float s = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z;
  l = l * l * l;
  m = m * m * m;
  s = s * s * s;
  return vec3(
    4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
  );
}

vec3 toSrgb(vec3 c) {
  c = clamp(c, 0.0, 1.0);
  return mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(0.0031308, c));
}

vec3 ramp(float t) {
  float x = clamp(t, 0.0, 1.0) * float(uStopCount - 1);
  int i = int(min(floor(x), float(uStopCount - 2)));
  float f = x - float(i);
  f = f * f * (3.0 - 2.0 * f);
  vec3 lch = mix(uStops[i], uStops[i + 1], f);
  lch.x = mix(lch.x, min(lch.x, 0.7), uLightMode);
  return toSrgb(oklabToLinear(vec3(lch.x, lch.y * cos(lch.z), lch.y * sin(lch.z))));
}

float hash(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}

void main() {
  vec2 frag = gl_FragCoord.xy;
  float y = 1.0 - frag.y / uResolution.y;
  y = mix(y, 1.0 - y, uFlip);
  float u = frag.x / uResolution.x;
  float X = (frag.x - uResolution.x * 0.5) / uResolution.y;
  float t = uTime;
  float reach = uPointer.z * exp(-pow((X - uPointer.x) / 0.38, 2.0));

  vec3 glow = vec3(0.0);
  float cover = 0.0;
  for (int k = 0; k < ${MAX_LAYERS}; k++) {
    if (k >= uLayers) break;
    float layer = float(k);
    float seed = layer * 13.7;
    float pace = t * (1.0 - layer * 0.18);
    float warp = snoise(vec2(X * 0.45 * uScale + pace * 0.02 + seed, pace * 0.05 + seed));
    float wave = snoise(vec2(X * 0.75 * uScale + warp * 0.35 - pace * 0.03 + seed, pace * 0.07 - seed)) * 0.72
      + snoise(vec2(X * 1.6 * uScale + warp * 0.5 + pace * 0.04 - seed, pace * 0.1 + seed * 0.5)) * 0.28;
    float hem = uHeight + layer * 0.07 + wave * 0.15 * uAmplitude;
    hem += reach * 0.08 * (layer < 0.5 ? 1.0 : 0.4);
    hem = mix(-0.25, hem, uReveal);

    float soft = (0.04 + uBlend * 0.16) * (1.0 + layer * 0.9);
    float rise = hem - y;
    float low = -soft - uGlow * 0.14;
    float high = 0.26 + soft * 0.6;
    float body = pow(smootherstep(low, high, rise), 1.5 + uGlow * 0.6);
    float lobes = 0.86 + 0.14 * snoise(vec2(X * 0.9 * uScale - pace * 0.025 + seed, y * 0.3 + pace * 0.04));
    float alpha = body * lobes * (layer < 0.5 ? 1.0 : 0.32 / layer);
    alpha = clamp(alpha * (1.0 + reach * 0.25 * smootherstep(0.9, 0.0, abs(y - hem))), 0.0, 1.0);

    vec3 tint = ramp(u + 0.05 * sin(pace * 0.08 + layer * 2.3) + layer * 0.1 + max(rise, 0.0) * 0.05);
    glow = 1.0 - (1.0 - glow) * (1.0 - tint * alpha);
    cover = 1.0 - (1.0 - cover) * (1.0 - alpha);
  }

  float fade = smootherstep(0.0, 0.7, uReveal) * uOpacity;
  float strength = clamp(uBrightness, 0.0, 2.0);
  glow *= fade * min(strength, 1.0);
  cover *= fade * min(strength, 1.0);
  glow = 1.0 - pow(1.0 - glow, vec3(max(strength, 1.0)));
  float dither = (hash(frag) - 0.5) / 255.0;

  if (uLightMode > 0.5) {
    vec3 tint = cover > 0.0001 ? glow / cover : vec3(0.0);
    cover *= smootherstep(0.0, 0.25, cover);
    float alpha = cover * 0.7;
    outColor = vec4(tint * alpha + dither, clamp(alpha + dither, 0.0, 1.0));
    return;
  }
  outColor = vec4(glow + dither, clamp(cover + dither, 0.0, 1.0));
}`;
  const clamp = (value, min, max) => Math.min(max, Math.max(min, value));
  const toOklch = rgb => {
    const [r, g, b] = rgb.map(c => (c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4)));
    const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
    const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
    const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
    const lab = [
      0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
      1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
      0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s
    ];
    return [lab[0], Math.hypot(lab[1], lab[2]), Math.atan2(lab[2], lab[1])];
  };
  const unwrapHues = stops => {
    const known = stops.findIndex(stop => stop[1] > 0.02);
    const anchor = known === -1 ? 0 : stops[known][2];
    let previous = anchor;
    return stops.map(stop => {
      let hue = stop[1] > 0.02 ? stop[2] : previous;
      while (hue - previous > Math.PI) hue -= Math.PI * 2;
      while (hue - previous < -Math.PI) hue += Math.PI * 2;
      previous = hue;
      return [stop[0], stop[1], hue];
    });
  };
  const hexRgb = hex => { const h = hex.replace("#", ""); return [0, 2, 4].map(i => parseInt(h.slice(i, i + 2), 16) / 255); };
  function glCompile(gl, type, source) {
    const shader = gl.createShader(type);
    if (!shader) return null;
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    if (gl.getShaderParameter(shader, gl.COMPILE_STATUS)) return shader;
    gl.deleteShader(shader);
    return null;
  }
  function glLink(gl) {
    const vertex = glCompile(gl, gl.VERTEX_SHADER, AURORA_VERTEX);
    const fragment = glCompile(gl, gl.FRAGMENT_SHADER, AURORA_FRAGMENT);
    const program = gl.createProgram();
    if (!vertex || !fragment || !program) return null;
    gl.attachShader(program, vertex);
    gl.attachShader(program, fragment);
    gl.bindAttribLocation(program, 0, "aPosition");
    gl.linkProgram(program);
    gl.deleteShader(vertex);
    gl.deleteShader(fragment);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) { gl.deleteProgram(program); return null; }
    const uniforms = {};
    const count = gl.getProgramParameter(program, gl.ACTIVE_UNIFORMS);
    for (let i = 0; i < count; i++) {
      const info = gl.getActiveUniform(program, i);
      if (info) uniforms[info.name.replace("[0]", "")] = gl.getUniformLocation(program, info.name);
    }
    return { program, uniforms };
  }
  function aurora(container) {
    if (container.__kit) return;
    container.__kit = true;
    const ds = container.dataset;
    const s = {
      stops: (ds.stops || "#FF6A1A,#5A1C00,#FF6A1A").split(",").slice(0, MAX_STOPS),
      amplitude: +ds.amplitude || 1, blend: clamp(+(ds.blend ?? 0.5), 0, 1), speed: +(ds.speed ?? 1),
      height: clamp(+(ds.height ?? 0.45), 0, 1), scale: Math.max(0.1, +(ds.scale ?? 1)), glow: +(ds.glow ?? 0.6),
      brightness: +(ds.brightness ?? 1), layers: clamp(+(ds.layers ?? 1), 1, MAX_LAYERS), flip: ds.direction === "bottom" ? 1 : 0,
      opacity: clamp(+(ds.opacity ?? 1), 0, 1), lightMode: false
    };
    const small = mqSmall.matches || !mqFine.matches;
    const quiet = still();
    if (root.dataset.perf === "lite") { container.classList.add("is-static"); return; } // әлсіз телефон: тек CSS градиент
    const canvas = document.createElement("canvas");
    canvas.className = "k-aurora-canvas";
    canvas.setAttribute("aria-hidden", "true");
    const gl = canvas.getContext("webgl2", { alpha: true, premultipliedAlpha: true, antialias: false, depth: false, stencil: false, powerPreference: "low-power" });
    if (!gl) { container.classList.add("is-static"); return; }
    const program = glLink(gl);
    if (!program) { container.classList.add("is-static"); return; }
    container.appendChild(canvas);
    const u = program.uniforms;
    const buffer = gl.createBuffer();
    const vao = gl.createVertexArray();
    gl.bindVertexArray(vao);
    gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);
    const palette = new Float32Array(MAX_STOPS * 3);
    unwrapHues(s.stops.map(v => toOklch(hexRgb(v)))).forEach((stop, i) => palette.set(stop, i * 3));
    const view = { width: 1, height: 1 };
    const pointer = { x: 0, y: 0, inside: false };
    const state = { clock: 7, px: 0, py: 0.5, reach: 0, reveal: quiet ? 1 : 0 };
    const minFrame = small ? 1000 / 30 : 0; // телефонда 30 кадр/с
    let raf = 0, last = 0, lastDraw = 0, visible = true, dead = false;
    const render = () => {
      gl.viewport(0, 0, canvas.width, canvas.height);
      gl.useProgram(program.program);
      gl.bindVertexArray(vao);
      gl.uniform2f(u.uResolution, canvas.width, canvas.height);
      gl.uniform1f(u.uTime, state.clock);
      gl.uniform3fv(u.uStops, palette);
      gl.uniform1i(u.uStopCount, s.stops.length);
      gl.uniform1f(u.uAmplitude, s.amplitude);
      gl.uniform1f(u.uBlend, s.blend);
      gl.uniform1f(u.uHeight, s.height);
      gl.uniform1f(u.uScale, s.scale);
      gl.uniform1f(u.uGlow, s.glow);
      gl.uniform1f(u.uBrightness, s.brightness);
      gl.uniform1i(u.uLayers, s.layers);
      gl.uniform1f(u.uFlip, s.flip);
      gl.uniform3f(u.uPointer, state.px, state.py, state.reach);
      gl.uniform1f(u.uReveal, 1 - Math.pow(1 - state.reveal, 3));
      gl.uniform1f(u.uOpacity, s.opacity);
      gl.uniform1f(u.uLightMode, 0);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
    };
    const frame = now => {
      raf = 0;
      if (dead || !visible || document.hidden) return;
      if (!container.isConnected) return destroy();
      if (minFrame && now - lastDraw < minFrame - 2) { raf = requestAnimationFrame(frame); return; }
      lastDraw = now;
      const dt = last ? clamp((now - last) / 1000, 0.0005, 0.05) : 1 / 60;
      last = now;
      state.clock += dt * s.speed;
      const engaged = pointer.inside && mqFine.matches;
      const follow = 1 - Math.exp(-dt / 0.6);
      if (engaged) {
        const tx = (pointer.x - view.width / 2) / view.height;
        const ty = s.flip ? 1 - pointer.y / view.height : pointer.y / view.height;
        state.px += (tx - state.px) * follow;
        state.py += (ty - state.py) * follow;
      }
      state.reach += ((engaged ? 1 : 0) - state.reach) * (1 - Math.exp(-dt / (engaged ? 0.9 : 1.4)));
      if (state.reveal < 1) state.reveal = Math.min(1, state.reveal + dt / INTRO_SECONDS);
      render();
      raf = requestAnimationFrame(frame);
    };
    const wake = () => { if (!quiet && !raf && visible && !document.hidden && !dead) raf = requestAnimationFrame(frame); };
    const resize = () => {
      const width = Math.max(1, container.clientWidth), height = Math.max(1, container.clientHeight);
      // Аврора жұмсақ, сондықтан телефонда жартылай ажыратымдылық жеткілікті
      const ratio = small ? 0.5 : Math.min(window.devicePixelRatio || 1, 1.5);
      view.width = width; view.height = height;
      canvas.width = Math.max(1, Math.round(width * ratio));
      canvas.height = Math.max(1, Math.round(height * ratio));
      render();
      wake();
    };
    const onPointerMove = event => {
      const rect = container.getBoundingClientRect();
      pointer.x = event.clientX - rect.left;
      pointer.y = event.clientY - rect.top;
      const wasInside = pointer.inside;
      pointer.inside = pointer.x >= 0 && pointer.y >= 0 && pointer.x <= rect.width && pointer.y <= rect.height;
      if (pointer.inside && !wasInside) {
        state.px = (pointer.x - rect.width / 2) / Math.max(1, rect.height);
        state.py = s.flip ? 1 - pointer.y / Math.max(1, rect.height) : pointer.y / Math.max(1, rect.height);
      }
      wake();
    };
    const onVisibility = () => { last = 0; wake(); };
    const resizeObserver = new ResizeObserver(resize);
    resizeObserver.observe(container);
    const intersection = new IntersectionObserver(entries => {
      visible = entries.some(entry => entry.isIntersecting);
      if (visible) { last = 0; wake(); }
    });
    intersection.observe(container);
    if (mqFine.matches) window.addEventListener("pointermove", onPointerMove, { passive: true });
    document.addEventListener("visibilitychange", onVisibility);
    resize();
    requestAnimationFrame(() => container.classList.add("is-on"));
    function destroy() {
      if (dead) return;
      dead = true;
      cancelAnimationFrame(raf);
      resizeObserver.disconnect();
      intersection.disconnect();
      window.removeEventListener("pointermove", onPointerMove);
      document.removeEventListener("visibilitychange", onVisibility);
      gl.deleteProgram(program.program);
      gl.deleteBuffer(buffer);
      gl.deleteVertexArray(vao);
      gl.getExtension("WEBGL_lose_context")?.loseContext();
    }
    track(container, destroy);
  }

  /* ======================= Magic UI · Text 3D Flip ======================= */
  // rotateDirection "top": әр әріп — екі беті бар куб; екінші беті қызғылт сары.
  function text3dFlip(el) {
    if (el.__kit) return;
    el.__kit = true;
    const text = el.textContent.trim();
    const stagger = +(el.dataset.stagger || 0.05) * 1000;
    const sp = spring(+(el.dataset.stiffness || 300), +(el.dataset.damping || 30));
    el.textContent = "";
    const sr = document.createElement("span");
    sr.className = "k-sr";
    sr.textContent = text;
    el.appendChild(sr);
    const chars = [];
    text.split(" ").forEach((word, wi, words) => {
      const w = document.createElement("span");
      w.className = "k-flip-word";
      w.setAttribute("aria-hidden", "true");
      for (const ch of graphemes(word)) {
        const box = document.createElement("span");
        box.className = "k-flip-char";
        const front = document.createElement("span");
        front.className = "k-flip-face";
        front.textContent = ch;
        const back = document.createElement("span");
        back.className = "k-flip-face k-flip-back";
        back.textContent = ch;
        box.append(front, back);
        w.appendChild(box);
        chars.push(box);
      }
      el.appendChild(w);
      if (wi < words.length - 1) el.appendChild(document.createTextNode(" "));
    });
    let flipped = false, busy = null, timer = 0, loop = 0;
    const turn = to => {
      if (still()) return Promise.resolve();
      const from = flipped ? 90 : 0;
      flipped = to === 90;
      // Бастапқы кодтағы translateZ(-0.5lh): жол биіктігінің жартысы, px-пен (WAAPI-де lh әр браузерде бірдей емес)
      const cs = getComputedStyle(el);
      const lh = parseFloat(cs.lineHeight) || parseFloat(cs.fontSize) * 1.1;
      const z = `translateZ(${(-lh / 2).toFixed(2)}px)`;
      busy = Promise.all(chars.map((box, i) => box.animate(
        [{ transform: `${z} rotateX(${from}deg)` }, { transform: `${z} rotateX(${to}deg)` }],
        { duration: sp.duration, easing: sp.easing, delay: i * stagger, fill: "forwards" }
      ).finished.catch(() => {})));
      return busy;
    };
    const swap = async () => {
      if (busy) return;
      await turn(90);
      timer = setTimeout(async () => { await turn(0); busy = null; }, 1500);
    };
    const enter = async () => { if (busy || flipped) return; await turn(90); busy = null; };
    const leave = async () => { if (!flipped) return; await busy; await turn(0); busy = null; };
    if (mqFine.matches) { el.addEventListener("mouseenter", enter); el.addEventListener("mouseleave", leave); }
    else el.addEventListener("click", swap);
    if (!still()) {
      timer = setTimeout(swap, +(el.dataset.delay || 900));
      loop = setInterval(() => { if (!document.hidden && el.isConnected && !el.matches(":hover")) swap(); }, 7000);
    }
    track(el, () => { clearTimeout(timer); clearInterval(loop); });
  }

  /* ================== Magic UI · Number Ticker / Animata · Counter ================== */
  const fmtNum = (n, d = 0) => Intl.NumberFormat("en-US", { minimumFractionDigits: d, maximumFractionDigits: d }).format(Number(n.toFixed(d)));
  function numberTicker(el) {
    if (el.__kit) return;
    const to = Number(el.dataset.value);
    if (!Number.isFinite(to)) return;
    el.__kit = true;
    // Animata Counter: stiffness 80, Magic UI Number Ticker: stiffness 100 (екеуінде де damping 60)
    const stiffness = el.dataset.kind === "counter" ? 80 : 100;
    const delay = +(el.dataset.delay || 0) * 1000;
    if (still() || to === 0) { el.textContent = fmtNum(to); return; }
    // Нақты сан қасындағы .k-sr ішінде тұр, бұл span aria-hidden — экран оқушы санауды естімейді
    el.textContent = fmtNum(0);
    let stop = () => {}, t = 0;
    const off = once(el, () => {
      t = setTimeout(() => {
        stop = springValue({ to, stiffness, damping: 60, onUpdate: v => { el.textContent = fmtNum(Math.max(0, v)); } });
      }, delay);
    });
    track(el, () => { off(); stop(); clearTimeout(t); });
  }

  /* ========================= React Bits · BlurText ========================= */
  // effect "blur", direction "top": blur(10px)→0, opacity 0→1, y -50→0 (spring bounce .35), сөзбе-сөз 200 мс
  function blurText(el) {
    if (el.__kit || still()) return;
    el.__kit = true;
    const text = el.textContent;
    el.setAttribute("aria-label", text.replace(/\s+/g, " ").trim());
    const words = text.trim().split(/\s+/);
    el.textContent = "";
    const pieces = words.map((word, i) => {
      const span = document.createElement("span");
      span.className = "k-blur-word";
      span.setAttribute("aria-hidden", "true");
      span.textContent = word;
      el.appendChild(span);
      if (i < words.length - 1) el.appendChild(document.createTextNode(" "));
      return span;
    });
    const light = mqSmall.matches; // телефонда filter: blur салмақты — тек opacity/transform
    pieces.forEach(p => { p.style.opacity = "0"; p.style.transform = "translateY(-50px)"; if (!light) p.style.filter = "blur(10px)"; });
    // Серіппе: bounce .35, visualDuration .35s ≈ stiffness/damping
    const move = spring(320, 15);
    const off = once(el, () => {
      pieces.forEach((p, i) => {
        const delay = i * 200;
        p.animate([{ transform: "translateY(-50px)" }, { transform: "translateY(0)" }], { duration: move.duration, easing: move.easing, delay, fill: "forwards" });
        const fade = p.animate(light ? [{ opacity: 0 }, { opacity: 1 }] : [{ opacity: 0, filter: "blur(10px)" }, { opacity: .5, filter: "blur(5px)" }, { opacity: 1, filter: "blur(0px)" }],
          { duration: 700, easing: "linear", delay, fill: "forwards" });
        fade.finished.then(() => { p.style.opacity = ""; p.style.filter = ""; }).catch(() => {});
      });
    }, "0px 0px -10% 0px");
    track(el, off);
  }

  /* ========================= Eldora UI · Animated List ========================= */
  // Фазалар: idle → forming_column → scrolling_down → resetting → idle (бастапқы кодтағыдай)
  function animatedList(box) {
    if (box.__kit) return;
    box.__kit = true;
    const list = box.querySelector(".k-alist-track");
    const items = [...box.querySelectorAll(".k-alist-item")];
    const n = items.length;
    if (!list || !n) return;
    if (still()) { box.classList.add("is-static"); return; }
    box.classList.add("is-live");
    const stackGap = +(box.dataset.stackGap || 20), columnGap = +(box.dataset.columnGap || 85);
    const scaleFactor = +(box.dataset.scale || 0.05), scrollDown = +(box.dataset.scroll || 5) * 1000, formation = 1000;
    const visibleCount = 4, lastOffset = (n - 1) * columnGap, total = n * columnGap;
    const stagger = +(box.dataset.stagger || 0) * 1000;
    const EASE = "cubic-bezier(0.4, 0, 0.2, 1)";
    const itemReset = spring(120, 20), listReset = spring(100, 25);
    const stackPose = i => ({ transform: `translateY(${(n - 1 - i) * stackGap}px) scale(${1 + i * scaleFactor})`, opacity: n - 1 - i < visibleCount ? 1 : 0 });
    const columnPose = i => ({ transform: `translateY(${i * columnGap - lastOffset}px) scale(1)`, opacity: 1 });
    items.forEach((it, i) => Object.assign(it.style, stackPose(i)));
    let dead = false, paused = false, visible = false, running = false;
    const wait = ms => new Promise(r => setTimeout(r, ms));
    const go = (el, from, to, opts) => el.animate([from, to], { fill: "forwards", ...opts }).finished.catch(() => {});
    const until = async () => { while (!dead && (paused || !visible || document.hidden)) await wait(250); };
    async function cycle() {
      if (running) return;
      running = true;
      while (!dead) {
        await until(); if (dead) break;
        await wait(100); // loopPauseDuration
        await until(); if (dead) break;
        box.dataset.phase = "column";
        // data-stagger: бағанға жайылу әр карточка үшін сәл кешігеді — хабарламалар біртіндеп шығады
        await Promise.all(items.map((it, i) => go(it, stackPose(i), columnPose(i), { duration: formation, easing: EASE, delay: (n - 1 - i) * stagger })));
        if (dead) break;
        await until(); if (dead) break;
        box.dataset.phase = "scroll";
        await go(list, { transform: "translateY(0)" }, { transform: `translateY(${total}px)` }, { duration: scrollDown, easing: EASE });
        if (dead) break;
        box.dataset.phase = "reset";
        await Promise.all([
          go(list, { transform: `translateY(${total}px)` }, { transform: "translateY(0)" }, { duration: listReset.duration, easing: listReset.easing }),
          ...items.map((it, i) => go(it, columnPose(i), stackPose(i), { duration: itemReset.duration, easing: itemReset.easing }))
        ]);
        box.dataset.phase = "idle";
      }
    }
    // Тышқан тізімде болса — қозғалыс тоқтайды (сілтемені басу оңай болу үшін)
    const hold = () => { paused = true; box.getAnimations({ subtree: true }).forEach(a => a.pause()); };
    const resume = () => { if (box.matches(":hover")) return; paused = false; box.getAnimations({ subtree: true }).forEach(a => a.play()); };
    const stop = () => { dead = true; io.disconnect(); box.getAnimations({ subtree: true }).forEach(a => a.cancel()); };
    // Пернетақтамен кірсе — тізім қозғалмайтын қарапайым тізімге айналады, фокус көрінбей қалмайды
    const settle = () => {
      if (dead) return;
      stop();
      items.forEach(it => { it.style.transform = ""; it.style.opacity = ""; });
      box.classList.remove("is-live");
      box.classList.add("is-static");
    };
    box.addEventListener("pointerenter", hold);
    box.addEventListener("pointerleave", resume);
    box.addEventListener("focusin", settle);
    const io = new IntersectionObserver(entries => { visible = entries.some(e => e.isIntersecting); if (visible) cycle(); });
    io.observe(box);
    track(box, stop);
  }

  /* ========================= Magic UI · Highlighter ========================= */
  let roughLoading = null;
  const loadRough = () => roughLoading || (roughLoading = new Promise((resolve, reject) => {
    if (window.RoughNotation) return resolve(window.RoughNotation);
    const s = document.createElement("script");
    s.src = "/assets/vendor/rough-notation.js";
    s.async = true;
    s.onload = () => window.RoughNotation ? resolve(window.RoughNotation) : reject(new Error("rough-notation"));
    s.onerror = () => { roughLoading = null; reject(new Error("rough-notation")); };
    document.head.appendChild(s);
  }));
  function highlighter(el) {
    if (el.__kit) return;
    el.__kit = true;
    let annotation = null, ro = null;
    // Magic UI-дегідей элемент «relative inline-block» қорапқа оралады; SVG сол қораптың ішінде тұрады
    const box = document.createElement("span");
    box.className = "k-hl-box";
    el.before(box);
    box.appendChild(el);
    const off = once(el, async () => {
      try {
        const { annotate } = await loadRough();
        if (!el.isConnected) return;
        annotation = annotate(el, {
          type: el.dataset.action || "highlight",
          color: el.dataset.color || "rgba(255,106,26,.38)",
          strokeWidth: +(el.dataset.stroke || 1.5),
          animationDuration: 600, iterations: 2, padding: +(el.dataset.padding || 2), multiline: true,
          animate: !still()
        });
        annotation.show();
        let first = true;
        ro = new ResizeObserver(() => {
          if (first) { first = false; return; }
          annotation.animate = false; // өлшем өзгергенде сызық қайта салынады, анимациясыз
          annotation.hide(); annotation.show();
        });
        ro.observe(box);
      } catch { el.classList.add("k-hl-fallback"); } // кітапхана жүктелмесе — CSS асты сызу
    }, "-10% 0px -10% 0px");
    track(el, () => { off(); ro?.disconnect(); annotation?.remove(); });
  }

  /* ============================ Іске қосу ============================ */
  const SELECTORS = [
    [".k-aurora", aurora],
    ["[data-k-flip]", text3dFlip],
    ["[data-k-ticker]", numberTicker],
    ["[data-k-blur]", blurText],
    [".k-alist", animatedList],
    ["[data-k-hl]", highlighter]
  ];
  function sweep() {
    for (const item of [...live]) if (!item.el.isConnected) { try { item.destroy(); } catch {} live.delete(item); }
  }
  function scan(scope = document) {
    if (root.dataset.ui !== "pro") return;
    sweep();
    for (const [sel, fn] of SELECTORS) scope.querySelectorAll(sel).forEach(el => { try { fn(el); } catch (e) { console.warn("A782 kit:", e); } });
  }
  window.A782Kit = { scan, refresh: scan };
  const main = document.getElementById("main");
  let pending = 0;
  const schedule = () => { if (!pending) pending = requestAnimationFrame(() => { pending = 0; scan(main || document); }); };
  if (main) new MutationObserver(schedule).observe(main, { childList: true, subtree: true });
  scan(main || document);
})();
