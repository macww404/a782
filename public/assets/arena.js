/* A782 · FROST ARENA — анимациялық компоненттер (таза JS, тәуелділіксіз).
   Үлгілер: React Bits (Aurora, DecryptedText, SpotlightCard, ClickSpark, BlurText), Magic UI (NumberTicker).
   Сайт React емес, сондықтан әр эффект осы файлда қысқа vanilla JS ретінде жазылды.
   FA.mount(root) әр бет салынғаннан кейін шақырылады. Жеңіл режим (data-perf="lite") мен
   prefers-reduced-motion кезінде қозғалыс өшеді, бәрі бірден соңғы күйінде көрінеді. */
(() => {
  "use strict";
  const root = document.documentElement;
  const calm = () => root.dataset.perf === "lite" || matchMedia("(prefers-reduced-motion: reduce)").matches || root.dataset.motion === "off";
  const fine = matchMedia("(pointer: fine)");

  /* ---------- 1. Aurora: hero фонындағы WebGL жарығы ---------- */
  const VERT = "attribute vec2 p;void main(){gl_Position=vec4(p,0.,1.);}";
  const FRAG = `precision mediump float;uniform vec2 r;uniform float t;
  float h(vec2 p){return fract(sin(dot(p,vec2(127.1,311.7)))*43758.5453);}
  float n(vec2 p){vec2 i=floor(p),f=fract(p);f=f*f*(3.-2.*f);return mix(mix(h(i),h(i+vec2(1,0)),f.x),mix(h(i+vec2(0,1)),h(i+vec2(1,1)),f.x),f.y);}
  float fbm(vec2 p){float v=0.,a=.5;for(int i=0;i<5;i++){v+=a*n(p);p=p*2.03+vec2(1.7,9.2);a*=.5;}return v;}
  void main(){vec2 uv=gl_FragCoord.xy/r;vec2 p=uv*vec2(r.x/r.y,1.);float tt=t*.05;
    float f=fbm(p*1.6+vec2(tt,-tt*.6));float g=fbm(p*2.4-vec2(tt*.8,tt)+f);
    float band=smoothstep(.35,.95,g)*smoothstep(1.1,.2,abs(uv.y-.62+.18*sin(p.x*1.4+t*.15)));
    vec3 c1=vec3(.03,.06,.14),c2=vec3(.18,.55,1.),c3=vec3(.5,.91,1.),c4=vec3(.24,.36,1.);
    vec3 col=c1+c2*band*.65+c3*pow(band,3.)*.55+c4*smoothstep(.55,1.,f)*.18;
    float s=step(.9965,h(floor(gl_FragCoord.xy/2.)+floor(t*.5)))*smoothstep(.3,1.,uv.y);col+=vec3(.7,.9,1.)*s*.6;
    col*=smoothstep(0.,.35,uv.y)*.6+.4;gl_FragColor=vec4(col,1.);}`;
  const auroras = new Set();
  function aurora(canvas) {
    if (canvas.__fa) return; canvas.__fa = 1;
    let gl = null;
    try { gl = canvas.getContext("webgl", { antialias: false, alpha: false, powerPreference: "low-power" }); } catch (e) { gl = null; }
    if (!gl) { canvas.remove(); return; }
    const sh = (type, src) => { const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s); return s; };
    const pr = gl.createProgram(); gl.attachShader(pr, sh(gl.VERTEX_SHADER, VERT)); gl.attachShader(pr, sh(gl.FRAGMENT_SHADER, FRAG)); gl.linkProgram(pr);
    if (!gl.getProgramParameter(pr, gl.LINK_STATUS)) { canvas.remove(); return; }
    gl.useProgram(pr);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    const loc = gl.getAttribLocation(pr, "p"); gl.enableVertexAttribArray(loc); gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
    const ur = gl.getUniformLocation(pr, "r"), ut = gl.getUniformLocation(pr, "t");
    const small = matchMedia("(max-width: 860px)").matches;
    const scale = small ? .5 : Math.min(devicePixelRatio || 1, 1.5) * .75;
    const step = small ? 1000 / 30 : 1000 / 60;
    let vis = true, raf = 0, last = 0;
    const size = () => { const b = canvas.getBoundingClientRect(); canvas.width = Math.max(1, b.width * scale | 0); canvas.height = Math.max(1, b.height * scale | 0); gl.viewport(0, 0, canvas.width, canvas.height); gl.uniform2f(ur, canvas.width, canvas.height); };
    const draw = now => { gl.uniform1f(ut, now / 1000 + 40); gl.drawArrays(gl.TRIANGLES, 0, 3); };
    const loop = now => { raf = 0; if (!canvas.isConnected) { stop(); return; } if (vis && !document.hidden && !calm()) { if (now - last >= step) { last = now; draw(now); } raf = requestAnimationFrame(loop); } };
    const go = () => { if (!raf) raf = requestAnimationFrame(loop); };
    const io = new IntersectionObserver(e => { vis = e[0].isIntersecting; if (vis) go(); });
    const ro = new ResizeObserver(() => { size(); draw(performance.now()); });
    function stop() { cancelAnimationFrame(raf); io.disconnect(); ro.disconnect(); auroras.delete(go); }
    io.observe(canvas); ro.observe(canvas); size(); draw(performance.now()); go();
    auroras.add(go);
  }
  document.addEventListener("visibilitychange", () => { if (!document.hidden) auroras.forEach(f => f()); });

  /* ---------- 2. DecryptedText: әріптер шифрдан ашылады ---------- */
  const GLYPHS = "A78201X3KZQ5";
  function decrypt(el) {
    const final = el.dataset.faDecrypt || el.textContent;
    const paint = (shown, done) => {
      el.replaceChildren(...[...final].map((ch, i) => {
        const s = document.createElement("span");
        s.className = i < done ? "fa-ch" : "fa-ch scr"; s.setAttribute("aria-hidden", "true");
        s.textContent = i < done ? ch : shown[i];
        return s;
      }));
    };
    // Әр әріптің енін соңғы күйінен өлшеп бекітеміз, сонда шифр кезінде сөз секірмейді
    paint([...final], final.length);
    let widths = [];
    const measure = () => { [...el.children].forEach(c => { c.style.width = ""; }); widths = [...el.children].map(c => c.getBoundingClientRect().width + "px"); };
    const paintFixed = (shown, done) => { paint(shown, done); [...el.children].forEach((c, i) => { c.style.width = widths[i]; }); };
    let busy = false;
    const run = () => {
      if (busy) return;
      paint([...final], final.length); measure();
      if (calm()) { paintFixed([...final], final.length); return; }
      busy = true;
      let frame = 0; const total = final.length * 5 + 8;
      const tick = () => {
        if (!el.isConnected) { busy = false; return; }
        const done = Math.max(0, Math.floor((frame - 8) / 5));
        paintFixed([...final].map(() => GLYPHS[Math.random() * GLYPHS.length | 0]), done);
        if (++frame <= total) setTimeout(tick, 42); else { paintFixed([...final], final.length); busy = false; }
      };
      tick();
    };
    (document.fonts ? document.fonts.ready : Promise.resolve()).then(() => { if (el.isConnected) run(); });
    if (!el.__faHover) { el.__faHover = 1; el.addEventListener("pointerenter", () => { if (fine.matches) run(); }); }
    const again = setInterval(() => { if (!el.isConnected) return clearInterval(again); if (!document.hidden) run(); }, 9000);
  }

  /* ---------- 3. Spotlight: тінтуір ізімен жарық ---------- */
  document.addEventListener("pointermove", e => {
    if (e.pointerType !== "mouse") return;
    const card = e.target.closest && e.target.closest(".fa-spot");
    if (!card) return;
    const b = card.getBoundingClientRect();
    card.style.setProperty("--mx", (e.clientX - b.left) + "px");
    card.style.setProperty("--my", (e.clientY - b.top) + "px");
  }, { passive: true });

  /* ---------- 4. Tilt: карточка тінтуірге қарай аздап еңкейеді ---------- */
  document.addEventListener("pointermove", e => {
    if (e.pointerType !== "mouse" || calm()) return;
    const card = e.target.closest && e.target.closest(".fa-tilt");
    if (!card) return;
    const b = card.getBoundingClientRect(), x = (e.clientX - b.left) / b.width - .5, y = (e.clientY - b.top) / b.height - .5;
    card.style.transform = `perspective(900px) rotateX(${(-y * 5).toFixed(2)}deg) rotateY(${(x * 7).toFixed(2)}deg) translateY(-4px)`;
  }, { passive: true });
  document.addEventListener("pointerout", e => {
    const card = e.target.closest && e.target.closest(".fa-tilt");
    if (card && !card.contains(e.relatedTarget)) card.style.transform = "";
  }, { passive: true });

  /* ---------- 5. ClickSpark: басқанда ұшқын шашырайды ---------- */
  document.addEventListener("click", e => {
    if (calm()) return;
    const btn = e.target.closest && e.target.closest(".fa-btn,.btn,.gd-btn,.fa-arena-links a");
    if (!btn || btn.disabled) return;
    const host = document.createElement("span");
    host.setAttribute("aria-hidden", "true");
    host.style.cssText = `position:fixed;left:${e.clientX}px;top:${e.clientY}px;width:0;height:0;pointer-events:none;z-index:9999`;
    const col = getComputedStyle(btn).getPropertyValue("--c").trim() || getComputedStyle(root).getPropertyValue("--acc").trim() || "#7fe7ff";
    for (let i = 0; i < 8; i++) {
      const s = document.createElement("i"), a = i / 8 * Math.PI * 2;
      s.style.cssText = `position:absolute;left:-1px;top:-6px;width:2px;height:10px;border-radius:2px;background:${col};transform-origin:1px 6px`;
      s.animate([{ transform: `rotate(${a}rad) translateY(0) scaleY(1)`, opacity: 1 }, { transform: `rotate(${a}rad) translateY(-22px) scaleY(.2)`, opacity: 0 }],
        { duration: 420, easing: "cubic-bezier(.2,.8,.2,1)", fill: "forwards" });
      host.appendChild(s);
    }
    document.body.appendChild(host); setTimeout(() => host.remove(), 460);
  }, { passive: true });

  /* ---------- 6. Сандар 0-ден өсіп шығады ---------- */
  const fmt = n => new Intl.NumberFormat(root.lang === "en" ? "en" : root.lang === "ru" ? "ru" : "kk").format(n);
  function count(el) {
    const to = Number(el.dataset.faCount); if (!Number.isFinite(to)) return;
    if (calm() || to === 0) { el.textContent = fmt(to); return; }
    const t0 = performance.now(), dur = 1400 + Math.min(900, to * 4);
    const tick = now => { const k = Math.max(0, Math.min(1, (now - t0) / dur)), e = 1 - Math.pow(1 - k, 4); el.textContent = fmt(Math.round(to * e)); if (k < 1 && el.isConnected) requestAnimationFrame(tick); };
    requestAnimationFrame(tick);
  }

  /* ---------- 7. Көрінгенде пайда болу ---------- */
  const seen = new IntersectionObserver(entries => {
    for (const e of entries) {
      if (!e.isIntersecting) continue;
      seen.unobserve(e.target);
      if (e.target.classList.contains("fa-reveal")) e.target.classList.add("in");
      if (e.target.dataset.faCount != null) count(e.target);
    }
  }, { rootMargin: "0px 0px -8% 0px" });

  function mount(scope) {
    const r = scope || document;
    r.querySelectorAll("canvas[data-fa-aurora]").forEach(c => { if (calm()) c.remove(); else aurora(c); });
    r.querySelectorAll("[data-fa-decrypt]:not([data-fa-on])").forEach(el => { el.dataset.faOn = "1"; decrypt(el); });
    r.querySelectorAll(".fa-reveal:not(.in), [data-fa-count]:not([data-fa-seen])").forEach(el => {
      if (el.dataset.faCount != null) el.dataset.faSeen = "1";
      if (calm()) { el.classList.add("in"); if (el.dataset.faCount != null) count(el); } else seen.observe(el);
    });
  }
  window.FA = { mount, count };
})();
