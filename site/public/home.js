// The homepage: the desktop you can mess up, the headline that skydives, the ribbon of folders and the scroll story.
(() => {
"use strict";
const { Zen, REDUCED, whileVisible, fitCanvas, COLORS } = window.ZenKit;
const { say, commands } = window.PixelZen;
const $ = (s, el = document) => el.querySelector(s);
const $$ = (s, el = document) => [...el.querySelectorAll(s)];
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
const desk = $("[data-desk]");

/* ---------- the dotted desktop: dots grow into coloured pixels around the pointer, and ripple when you click ---------- */
(() => {
  const cv = $("[data-dots]");
  const GAP = 28;
  let ctx, w, h, dot = "", mouse = null, heat = new Map(), ripples = [], raf = 0;
  const css = () => { dot = getComputedStyle(document.documentElement).getPropertyValue("--dot").trim(); };
  function size() { ({ ctx, w, h } = fitCanvas(cv)); css(); draw(performance.now()); }
  function draw(now) {
    ctx.clearRect(0, 0, w, h);
    const ox = (w / 2) % GAP;
    if (mouse) {
      const R = 120, c0 = Math.floor((mouse.x - R - ox) / GAP), c1 = Math.ceil((mouse.x + R - ox) / GAP), r0 = Math.max(0, Math.floor((mouse.y - R) / GAP)), r1 = Math.ceil((mouse.y + R) / GAP);
      for (let r = r0; r <= r1; r++) for (let c = c0; c <= c1; c++) {
        const k = 1 - Math.hypot(c * GAP + ox - mouse.x, r * GAP + GAP / 2 - mouse.y) / R;
        if (k > 0) { const id = c + r * 1000; heat.set(id, Math.max(heat.get(id) || 0, k)); }
      }
    }
    ripples = ripples.filter((p) => now - p.t < 1100);
    let busy = ripples.length > 0;
    ctx.fillStyle = dot;
    const hot = [];
    for (let r = 0; r * GAP < h; r++) for (let c = -1; c * GAP < w + GAP; c++) {
      const id = c + r * 1000, x = c * GAP + ox, y = r * GAP + GAP / 2;
      let k = heat.get(id) || 0;
      for (const p of ripples) { const d = Math.abs(Math.hypot(x - p.x, y - p.y) - (now - p.t) * .62); if (d < 34) k = Math.max(k, (1 - d / 34) * (1 - (now - p.t) / 1100)); }
      if (k > .04) hot.push([x, y, k, c, r]); else ctx.fillRect(x - 1, y - 1, 2, 2);
    }
    for (const [x, y, k, c, r] of hot) {
      const s = 2 + Math.round(k * 4) * 2;
      ctx.globalAlpha = .35 + k * .65;
      ctx.fillStyle = COLORS[Math.abs(c + r) % COLORS.length];
      ctx.fillRect(Math.round(x - s / 2), Math.round(y - s / 2), s, s);
    }
    ctx.globalAlpha = 1;
    for (const [id, k] of heat) { const n = k * .9; if (n < .04) heat.delete(id); else { heat.set(id, n); busy = true; } }
    raf = busy ? requestAnimationFrame(draw) : 0;
  }
  const wake = () => { if (!raf) raf = requestAnimationFrame(draw); };
  const at = (e) => { const r = cv.getBoundingClientRect(); return { x: e.clientX - r.left, y: e.clientY - r.top }; };
  if (!REDUCED) {
    desk.addEventListener("pointermove", (e) => { if (e.pointerType === "touch") return; mouse = at(e); wake(); clearTimeout(desk._t); desk._t = setTimeout(() => { mouse = null; }, 60); }, { passive: true });
    desk.addEventListener("pointerdown", (e) => { ripples.push({ ...at(e), t: performance.now() }); wake(); }, { passive: true });
  }
  new ResizeObserver(size).observe(cv);
  addEventListener("pz-night", size);
})();

/* ---------- flying pixels: anything that breaks up goes through here ---------- */
function shatter(rect, colors, to, count = 160) {
  if (REDUCED) return;
  const cv = document.createElement("canvas"); cv.className = "overlay"; document.body.append(cv);
  const { ctx } = fitCanvas(cv);
  const S = clamp(Math.sqrt(rect.width * rect.height / count), 4, 16), bits = [];
  for (let y = rect.top; y < rect.bottom; y += S) for (let x = rect.left; x < rect.right; x += S) {
    bits.push({ x, y, vx: (Math.random() - .5) * .5, vy: -Math.random() * .5, d: Math.random() * 160, k: colors((x - rect.left) / rect.width, (y - rect.top) / rect.height) });
  }
  const t0 = performance.now(), LIFE = 820;
  const step = (now) => {
    ctx.clearRect(0, 0, innerWidth, innerHeight);
    let alive = false;
    for (const b of bits) {
      const t = now - t0 - b.d, k = clamp(t / LIFE);
      if (k >= 1) continue;
      alive = true;
      const e = k * k, fx = b.x + b.vx * t * (1 - e), fy = b.y + b.vy * t * (1 - e) + (to ? 0 : .0011 * t * t);
      const x = to ? fx + (to.x - fx) * e : fx, y = to ? fy + (to.y - fy) * e : fy, s = Math.max(2, S * (1 - e * .7));
      ctx.globalAlpha = to ? 1 : 1 - e; ctx.fillStyle = b.k;
      ctx.fillRect(Math.round(x), Math.round(y), s, s);
    }
    if (alive) requestAnimationFrame(step); else cv.remove();
  };
  requestAnimationFrame(step);
}
// Colours for a shattering element: its clip's current frame, or Zen's own.
function colorsOf(el) {
  const v = $("video", el);
  const pick = () => COLORS[(Math.random() * COLORS.length) | 0];
  if (!v || v.readyState < 2) return pick;
  try {
    const c = document.createElement("canvas"); c.width = 24; c.height = 16;
    const x = c.getContext("2d", { willReadFrequently: true }); x.drawImage(v, 0, 0, 24, 16);
    const d = x.getImageData(0, 0, 24, 16).data;
    return (u, w) => { const i = (clamp(w * 16 | 0, 0, 15) * 24 + clamp(u * 24 | 0, 0, 23)) * 4; return `rgb(${d[i]},${d[i + 1]},${d[i + 2]})`; };
  } catch { return pick; }
}

/* ---------- things on the desktop: drag them, close them, bin them, or ask Zen to tidy ---------- */
(() => {
  const things = $$("[data-thing]", desk), trash = $("[data-trash]", desk);
  const shown = (el) => el.offsetParent !== null && getComputedStyle(el).display !== "none";
  things.forEach((el, i) => {
    el.pos = { x: 0, y: 0 }; el.rot = el.style.getPropertyValue("--r") || "0deg";
    if (!REDUCED) { el.style.setProperty("--in", 80 + i * 45 + "ms"); el.classList.add("in"); el.addEventListener("animationend", (e) => { if (e.target === el) el.classList.remove("in"); }); }
  });
  const place = (el, x, y, r = el.rot) => { el.pos = { x, y }; el.style.setProperty("--dx", x + "px"); el.style.setProperty("--dy", y + "px"); el.style.setProperty("--r", r); };
  const settle = (el) => { el.classList.add("settle"); setTimeout(() => el.classList.remove("settle"), 650); };
  const middle = (el) => { const r = el.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; };

  function bin(el) {
    if (el === trash || el.classList.contains("gone")) return;
    shatter(el.getBoundingClientRect(), colorsOf(el), shown(trash) ? middle(trash) : null);
    el.classList.add("gone"); $("video", el)?.pause();
    setTimeout(() => { trash.classList.add("full"); setTimeout(() => trash.classList.remove("full"), 420); }, 760);
    say("It's in the Trash.<small>Click the trash to put it back.</small>", { ms: 2600 });
  }
  function restore() {
    const gone = things.filter((el) => el.classList.contains("gone"));
    if (!gone.length) { say("The trash is empty.<small>Drag something in. I dare you.</small>", { ms: 2600 }); return; }
    gone.forEach((el, i) => setTimeout(() => { place(el, 0, 0); el.classList.remove("gone"); el.style.setProperty("--in", "0ms"); if (!REDUCED) el.classList.add("in"); $("video", el)?.play().catch(() => {}); }, i * 70));
    say("All back.<small>That's how I delete things on your Mac, too.</small>", { ms: 3200 });
  }

  let z = 5;
  things.forEach((el) => {
    let from = null, moved = false;
    el.addEventListener("pointerdown", (e) => {
      if (e.button !== 0) return;
      e.preventDefault();
      from = { x: e.clientX - el.pos.x, y: e.clientY - el.pos.y }; moved = false;
      el.setPointerCapture(e.pointerId); el.style.zIndex = ++z;
    });
    el.addEventListener("pointermove", (e) => {
      if (!from) return;
      const x = e.clientX - from.x, y = e.clientY - from.y;
      if (!moved && Math.hypot(x - el.pos.x, y - el.pos.y) < 4) return;
      moved = true; el.classList.add("drag"); place(el, x, y);
      if (el !== trash) { const t = middle(trash); trash.classList.toggle("over", shown(trash) && Math.hypot(e.clientX - t.x, e.clientY - t.y) < 60); }
    });
    const drop = (e) => {
      if (!from) return;
      from = null; el.classList.remove("drag");
      if (trash.classList.contains("over")) { trash.classList.remove("over"); bin(el); return; }
      if (!moved && e.type === "pointerup") {
        const hit = document.elementsFromPoint(e.clientX, e.clientY).some((n) => n.hasAttribute?.("data-shut") && el.contains(n));
        if (hit) bin(el); else if (el === trash) restore();
      }
    };
    el.addEventListener("pointerup", drop); el.addEventListener("pointercancel", drop);
  });

  // Tidy: windows line up down each side, icons in a row beside them. Asked again, the mess comes back.
  let tidy = false;
  async function tidyUp() {
    if (scrollY > innerHeight * .4) { scrollTo({ top: 0, behavior: REDUCED ? "auto" : "smooth" }); await sleep(REDUCED ? 0 : 700); }
    tidy = !tidy;
    const live = things.filter((el) => shown(el) && !el.classList.contains("gone"));
    live.forEach(settle);
    if (!tidy) { live.forEach((el) => place(el, 0, 0)); return; }
    const box = $("[data-things]", desk).getBoundingClientRect();
    const home = (el) => { const r = el.getBoundingClientRect(); return { x: r.left - el.pos.x - box.left, y: r.top - el.pos.y - box.top, w: r.width, h: r.height }; };
    const wins = live.filter((el) => el.dataset.thing === "win"), icons = live.filter((el) => el.dataset.thing === "icon").sort((a, b) => (a === trash) - (b === trash));
    const spots = new Map(live.map((el) => [el, home(el)]));
    for (const left of [true, false]) {
      let y = 64;
      wins.filter((el) => (spots.get(el).x + spots.get(el).w / 2 < box.width / 2) === left).sort((a, b) => spots.get(a).y - spots.get(b).y).forEach((el) => {
        const s = spots.get(el); place(el, (left ? 24 : box.width - 24 - s.w) - s.x, y - s.y, "0deg"); y += s.h + 14;
      });
    }
    const gap = Math.min(92, (box.width - 24) / icons.length), x0 = (box.width - icons.length * gap) / 2;
    icons.forEach((el, i) => { const s = spots.get(el); place(el, x0 + (i + .5) * gap - s.w / 2 - s.x, 128 - s.h - s.y, "0deg"); });
  }
  commands.unshift(
    { ask: "tidy up this desktop.", when: () => !tidy, step: "lining up the windows", run: tidyUp, done: "Done. Tidy." },
    { ask: "actually, mess it up again.", when: () => tidy, step: "un-tidying", run: tidyUp, done: "As you were." },
  );
  commands.push({ ask: "show me the code.", step: "scrolling to the open-source part", run: async () => { $("#free").scrollIntoView({ behavior: REDUCED ? "auto" : "smooth" }); await sleep(900); }, done: "Here. Every line of it." });
})();

/* ---------- the headline: "skydive" is struck out, falls apart, and its pixels build "use pixelzen" ---------- */
const heroEl = $("#heroZen");
const hero = new Zen($(".bob", heroEl));
(() => {
  const h1 = $("[data-strike]"), was = $(".was", h1), s = $("s", was), now = $(".now", h1), cutter = $(".cutter", h1), chute = $(".chute", heroEl);
  let playing = false;
  // Where a word's ink is, as cells of a grid, measured letter by letter so it matches the page's own text.
  function cellsOf(el, box, cell) {
    const cs = getComputedStyle(el), cv = document.createElement("canvas");
    cv.width = Math.ceil(box.width); cv.height = Math.ceil(box.height);
    const x = cv.getContext("2d", { willReadFrequently: true });
    x.font = `${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`; x.textBaseline = "alphabetic";
    const node = el.firstChild, range = document.createRange(), m = x.measureText("pk");
    for (let i = 0; i < node.length; i++) {
      range.setStart(node, i); range.setEnd(node, i + 1);
      const r = range.getBoundingClientRect();
      const base = r.top + (r.height - m.fontBoundingBoxAscent - m.fontBoundingBoxDescent) / 2 + m.fontBoundingBoxAscent;
      x.fillText(node.data[i], r.left - box.left, base - box.top);
    }
    const d = x.getImageData(0, 0, cv.width, cv.height).data, out = [];
    for (let py = cell / 2; py < cv.height; py += cell) for (let px = cell / 2; px < cv.width; px += cell)
      if (d[((py | 0) * cv.width + (px | 0)) * 4 + 3] > 110) out.push({ x: px - cell / 2, y: py - cell / 2 });
    return out;
  }
  async function play() {
    if (playing || REDUCED) return;
    playing = true; h1.classList.add("playing");
    h1.getAnimations({ subtree: true }).forEach((a) => a.cancel());
    const hr = h1.getBoundingClientRect(), pad = 60;
    const box = { left: hr.left - pad, top: hr.top - pad, width: hr.width + 2 * pad, height: hr.height + 2 * pad };
    const cell = Math.max(3, Math.round(parseFloat(getComputedStyle(h1).fontSize) / 24));
    const src = cellsOf(s, box, cell), dst = cellsOf(now, box, cell);
    await sleep(650);
    cutter.style.visibility = "visible";
    // 1. Zen's pointer drags the line through the word.
    const wr = was.getBoundingClientRect(), x0 = wr.left - hr.left - 18, x1 = wr.right - hr.left + 6, y = wr.top - hr.top + wr.height * .52;
    const CUT = 520, ease = "steps(16)";
    cutter.animate([{ opacity: 1, transform: `translate(${x0 - 120}px,${y + 90}px)` }, { opacity: 1, transform: `translate(${x0}px,${y + 8}px)` }], { duration: 320, easing: "ease-out", fill: "forwards" });
    await sleep(380);
    cutter.animate([{ opacity: 1, transform: `translate(${x0}px,${y + 8}px)` }, { opacity: 1, transform: `translate(${x1}px,${y - 6}px)` }], { duration: CUT, easing: ease, fill: "forwards" });
    $(".cut", was).animate([{ clipPath: "inset(0 100% 0 0)" }, { clipPath: "inset(0 0% 0 0)" }], { duration: CUT, easing: ease, fill: "forwards" });
    await sleep(CUT);
    was.animate([{ transform: "none" }, { transform: "translate(5px,-3px)" }, { transform: "translate(-4px,2px)" }, { transform: "none" }], { duration: 220, easing: "steps(4)" });
    cutter.animate([{ opacity: 1, transform: `translate(${x1}px,${y - 6}px)` }, { opacity: 0, transform: `translate(${x1 + 90}px,${y - 60}px)` }], { duration: 420, easing: "ease-in", fill: "forwards" });
    await sleep(200);
    // 2. The word's pixels let go, fall, and land as the new one.
    const cv = document.createElement("canvas"); cv.className = "burst";
    cv.style.cssText = `left:${-pad}px;top:${-pad}px;width:${box.width}px;height:${box.height}px`;
    h1.append(cv);
    const { ctx } = fitCanvas(cv);
    const ink = getComputedStyle(h1).color;
    const bits = dst.map((to) => {
      const a = src.length ? src[(Math.random() * src.length) | 0] : to;
      return { a, to, d: (to.x / box.width) * 420 + Math.random() * 420, dur: 620 + Math.random() * 320, sway: (Math.random() - .5) * 60, k: COLORS[(Math.random() * 5) | 0] };
    });
    was.style.cssText = "color:var(--ink-4)!important;opacity:.62!important";
    const t0 = performance.now(), END = 420 + 420 + 940;
    const landed = land(900);
    await new Promise((done) => {
      const step = (t) => {
        const el = t - t0;
        ctx.clearRect(0, 0, box.width, box.height);
        for (const b of bits) {
          const k = clamp((el - b.d) / b.dur);
          if (k <= 0) continue;
          const drop = k < .78 ? Math.pow(k / .78, 2) : 1 - Math.sin((k - .78) / .22 * Math.PI) * .05;
          const px = b.a.x + (b.to.x - b.a.x) * (1 - Math.pow(1 - k, 2)) + Math.sin(k * Math.PI) * b.sway, py = b.a.y + (b.to.y - b.a.y) * drop;
          ctx.fillStyle = el > b.d + b.dur + 180 ? ink : b.k;
          ctx.fillRect(Math.round(px), Math.round(py), cell, cell);
        }
        if (el < END + 200) requestAnimationFrame(step); else done();
      };
      requestAnimationFrame(step);
    });
    // 3. The blocks sharpen into type.
    h1.classList.remove("playing"); was.style.cssText = "";
    now.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 220 });
    const fade = cv.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 260, fill: "forwards" });
    await fade.finished.catch(() => {});
    cv.remove(); $(".cut", was).getAnimations().forEach((a) => a.cancel()); cutter.style.visibility = "hidden"; cutter.getAnimations().forEach((a) => a.cancel());
    await landed; playing = false;
  }
  // Zen comes down under a parachute and lands on the end of the headline.
  async function land(delay) {
    const H = Math.min(520, heroEl.getBoundingClientRect().top + 160);
    hero.set("speak", { squash: false });
    chute.style.opacity = 1;
    const fall = heroEl.animate([
      { opacity: 1, transform: `translate(60px,${-H}px) rotate(9deg)` }, { transform: `translate(-26px,${-H * .62}px) rotate(-8deg)`, offset: .36 },
      { transform: `translate(20px,${-H * .28}px) rotate(6deg)`, offset: .7 }, { opacity: 1, transform: "none" }],
      { duration: 2100, delay, easing: "ease-in-out", fill: "both" });
    await fall.finished.catch(() => {});
    fall.cancel(); heroEl.style.opacity = 1;
    hero.set("happy"); hero.hop();
    chute.animate([{ opacity: 1, transform: "translateX(-50%)" }, { opacity: 1, transform: "translateX(-20%) scaleY(.5) rotate(20deg)", offset: .6 }, { opacity: 0, transform: "translateX(10%) scaleY(.1) rotate(40deg)" }], { duration: 520, easing: "ease-in" }).finished.then(() => { chute.style.opacity = 0; }, () => {});
    await sleep(1500);
    hero.set("idle", { squash: false }); heroEl.style.opacity = "";
  }
  was.addEventListener("click", play);
  if (document.hidden) document.addEventListener("visibilitychange", play, { once: true }); else play();
})();

// Zen on the headline: watches the pointer, and likes being booped.
(() => {
  const LINES = [["Boop!", "That tickles."], ["Hi again!", "Hold ⌥ and I'll do something."], ["I live up here, in the notch.", "Rent free. I'm free, too."], ["Okay okay!", "Scroll down, I'll show you."]];
  let boops = 0, timer;
  heroEl.addEventListener("click", () => {
    const [a, b] = LINES[boops++ % LINES.length];
    say(`${a}<small>${b}</small>`, { ms: 2600 });
    hero.set("happy"); if (!REDUCED) hero.hop();
    clearTimeout(timer); timer = setTimeout(() => hero.set("idle", { squash: false }), 1600);
  });
  if (!REDUCED) addEventListener("pointermove", (e) => {
    const r = heroEl.getBoundingClientRect();
    if (r.bottom < 0) return;
    const dx = e.clientX - (r.left + r.width / 2), dy = e.clientY - (r.top + r.height / 2);
    hero.lookAt(Math.abs(dx) < r.width * .3 ? 0 : Math.sign(dx), Math.abs(dy) < r.height * .4 ? 0 : Math.sign(dy));
  }, { passive: true });
})();

/* ---------- the ribbon: a hundred folders walking a wave, every colour of Zen ---------- */
(() => {
  const cv = $("[data-ribbon]");
  const ART = ["..dddd......", ".dddddd.....", ".dddddddddd.", "hhhhhhhhhhhh", "mmmmmmmmmmmm", "mmmmmmmmmmmm", "mmmmmmmmmmmm", "mmmmmmmmmmmm", "dddddddddddd"];
  const HUES = 48, sprites = [];
  for (let i = 0; i < HUES; i++) {
    const c = document.createElement("canvas"); c.width = 12; c.height = 9;
    const x = c.getContext("2d"), hue = 195 + i / HUES * 360;
    const tone = { d: `hsl(${hue} 70% 62%)`, h: `hsl(${hue} 90% 86%)`, m: `hsl(${hue} 84% 74%)` };
    ART.forEach((row, r) => [...row].forEach((k, q) => { if (tone[k]) { x.fillStyle = tone[k]; x.fillRect(q, r, 1, 1); } }));
    sprites.push(c);
  }
  let ctx, w, h, t = 0, last = 0;
  function draw() {
    ctx.clearRect(0, 0, w, h); ctx.imageSmoothingEnabled = false;
    const S = w < 700 ? 4 : 6, step = w < 700 ? 24 : 38, n = Math.ceil(w / step) + 4;
    const off = (t * 20) % step, first = Math.floor(t * 20 / step);
    for (let i = -2; i < n; i++) {
      const x = i * step - off, id = i + first;
      const y = h / 2 + Math.sin(id * .125 + t * .25) * h * .33 + Math.sin(id * .31) * h * .05;
      ctx.drawImage(sprites[((id % HUES) + HUES) % HUES], Math.round(x - S * 6), Math.round((y - S * 5) / 2) * 2, 12 * S, 9 * S);
    }
  }
  const size = () => { ({ ctx, w, h } = fitCanvas(cv)); draw(); };
  new ResizeObserver(size).observe(cv); size();
  if (!REDUCED) whileVisible(cv, (now) => { t += Math.min(.05, (now - last) / 1000 || 0); last = now; draw(); });
})();

/* =====================================================================
   Scroll story: the real notch island, as the app draws it.
   Hold Option → listening → working (the files really move) → reply.
   ===================================================================== */
const story = $("[data-story]");
if (story) {
  const screen = $("[data-screen]", story);
  const island = $("[data-island]", story), inner = $(".in", island);
  const right = $("[data-right]", story), main = $("[data-main]", story), foot = $("[data-foot]", story);
  const key = $("[data-key]", story), keyLabel = $("[data-keylabel]", story);
  const folder = $("[data-folder]", story);
  const beats = [...story.querySelectorAll(".beat")];
  const files = [...story.querySelectorAll(".file")];
  const mini = new Zen($("[data-mini]", story));
  const N = files.length;
  const ASK = "Put the screenshots on my desktop into a folder called Screenshots.";
  const WAVE = Array.from({ length: 14 }, (_, i) => COLORS[Math.floor(i / 3)]);
  const waveHTML = `<span class="i-wave">${WAVE.map((c, i) => `<b style="background:${c};animation-delay:${-(i * 137) % 900}ms"></b>`).join("")}</span>`;
  const COL = 86, ROW = 76;
  // Desktop icons stack in columns from the top-right corner, like Finder arranges them.
  // On a narrow screen the open island covers the top, so the icons start below it.
  const narrow = () => screen.clientWidth < 600;
  const top0 = () => (narrow() ? 160 : 42);
  const slot = (i) => ({ left: `calc(100% - ${(Math.floor(i / 4) + 1) * COL + 8}px)`, top: `${top0() + (i % 4) * (narrow() ? 64 : ROW)}px` });
  const spare = () => slot(narrow() ? 8 : 10); // clear of the open notch
  let folderSlot = spare();
  function placeFolder() { folderSlot = spare(); folder.style.left = folderSlot.left; folder.style.top = folderSlot.top; folder.style.right = "auto"; }
  placeFolder();

  function placeFiles(moved) {
    files.forEach((f, i) => {
      const gone = i < moved;
      const p = gone ? folderSlot : slot(i);
      f.style.left = p.left; f.style.top = p.top;
      f.classList.toggle("gone", gone);
    });
  }
  function fit() { island.style.height = island.classList.contains("open") ? inner.scrollHeight + "px" : ""; }
  function show(open, r = "", m = "", f = "") {
    island.classList.toggle("open", open);
    right.innerHTML = r; main.innerHTML = m; foot.innerHTML = f;
    foot.hidden = !f;
    fit();
  }

  let beat = -2, lastMoved = -1, typed = -1;
  function render(p) {
    const t = (p - .06) / .94;
    const b = p < .06 ? -1 : Math.min(3, Math.floor(t * 4));
    const sub = b < 0 ? 0 : Math.min(1, t * 4 - b);
    beats.forEach((el, i) => { el.classList.toggle("on", i === b); el.classList.toggle("done", i < b); });
    const holding = b === 0 || b === 1;
    key.classList.toggle("down", holding);
    keyLabel.textContent = holding ? "RELEASE TO SEND" : "HOLD OPTION";

    if (b !== beat) {
      beat = b; typed = -1;
      if (b < 0) { mini.set("sleep", { squash: false }); show(false); }
      if (b === 0) { mini.set("listen"); show(true, waveHTML, "<em>Listening…</em>", "<b>LISTENING</b><span>Release to send</span>"); }
      if (b === 1) { mini.set("listen", { squash: false }); show(true, waveHTML, "", "<b>LISTENING</b><span>Release to send</span>"); }
      if (b === 2) { mini.set("work"); }
      if (b === 3) {
        mini.set("happy");
        show(true, `<span class="said">${ASK}</span>`, `Done. ${N} screenshots are in Desktop/Screenshots.`, "");
        folder.classList.add("bump"); setTimeout(() => folder.classList.remove("bump"), 400);
        if (!REDUCED) setTimeout(() => { if (beat === 3) { mini.talk(); setTimeout(() => { if (beat === 3) mini.set("happy", { squash: false }); }, 1500); } }, 400);
      }
    }
    if (b === 1) {
      const n = Math.max(1, Math.round(ASK.length * Math.min(1, sub * 1.3)));
      if (n !== typed) { typed = n; main.innerHTML = n < ASK.length ? `${ASK.slice(0, n)}<em>${ASK.slice(n, n + 8)}…</em>` : ASK; fit(); }
    }
    folder.classList.toggle("show", b >= 2);
    const moved = b < 2 ? 0 : b === 3 ? N : Math.round(Math.min(1, Math.max(0, sub * 1.25 - .1)) * N);
    if (b === 2) {
      const step = moved === 0 ? 1 : moved < N ? 2 : 3;
      const s = `${moved === 0 ? "Making a folder on the Desktop" : `Moving ${N} screenshots to Desktop/Screenshots`}`;
      const d = moved === 0 ? `Found ${N} files` : `Found ${N} files · Created folder · <span style="color:#46E0A0">${moved}/${N}</span>`;
      const html = `STEP ${step} · 0:0${2 + step}<span class="i-stop"></span>`;
      if (right.innerHTML !== html || lastMoved !== moved || !island.classList.contains("open")) show(true, html, s, `<span>${d}</span>`);
    }
    if (moved !== lastMoved) { lastMoved = moved; placeFiles(moved); }
  }
  function progress() {
    const r = story.getBoundingClientRect();
    const total = story.offsetHeight - innerHeight;
    return total > 0 ? Math.min(1, Math.max(0, -r.top / total)) : 0;
  }
  let queued = false;
  const update = () => { queued = false; render(progress()); };
  addEventListener("scroll", () => { if (!queued) { queued = true; requestAnimationFrame(update); } }, { passive: true });
  addEventListener("resize", () => { placeFolder(); lastMoved = -1; fit(); update(); });
  beats.forEach((el, i) => el.addEventListener("click", () => {
    const total = story.offsetHeight - innerHeight;
    const top = story.getBoundingClientRect().top + scrollY + total * (.06 + .94 * ((i + .5) / 4));
    scrollTo({ top, behavior: REDUCED ? "auto" : "smooth" });
  }));
  mini.set("sleep", { squash: false });
  placeFiles(0);
  update();
}
})();
