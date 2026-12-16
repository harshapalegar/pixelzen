(() => {
"use strict";

/* =====================================================================
   Zen sprite engine. The body is the same six-circle cloud as the app
   icon; the face is a 14-column pixel grid, so every mood is a sprite.
   ===================================================================== */
const PX = 3.2, FX = 27.6, FY = 31.2;
const C = { W: "#FFFFFF", K: "#141A33", P: "#FF6FB5" };
let uid = 0;

function cloudSVG() {
  const id = "z" + (++uid);
  return `<svg viewBox="0 0 100 100" aria-hidden="true">
  <defs>
    <radialGradient id="${id}s" cx=".5" cy=".5" r=".5"><stop offset="0" stop-color="#9A7BE8" stop-opacity=".45"/><stop offset="1" stop-color="#FF7FC4" stop-opacity="0"/></radialGradient>
    <radialGradient id="${id}b" cx="38" cy="28" r="72" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#C9F3FF"/><stop offset=".22" stop-color="#5CCCF9"/><stop offset=".5" stop-color="#7FAEF8"/><stop offset=".72" stop-color="#C9A3F0"/><stop offset="1" stop-color="#FF72B8"/></radialGradient>
    <radialGradient id="${id}h" cx="43" cy="24" r="13" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#fff" stop-opacity=".75"/><stop offset="1" stop-color="#fff" stop-opacity="0"/></radialGradient>
  </defs>
  <ellipse class="shadow" cx="50" cy="95" rx="30" ry="3" fill="url(#${id}s)"/>
  <g class="body" fill="url(#${id}b)">
    <circle cx="50" cy="34" r="22"/><circle cx="29" cy="47" r="19"/><circle cx="71" cy="45" r="20"/>
    <circle cx="33" cy="70" r="20"/><circle cx="65" cy="71" r="21"/><circle cx="50" cy="56" r="26"/>
  </g>
  <circle cx="43" cy="24" r="13" fill="url(#${id}h)"/>
  <g class="face" shape-rendering="crispEdges"></g>
</svg>`;
}

// One eye: an 6-wide oval of white with a pupil that can look around.
function eye(grid, col0, opt) {
  const h = opt.tall ? 9 : 8, top = opt.tall ? -1 : 0;
  for (let r = 0; r < h; r++) for (let c = 0; c < 6; c++) {
    const corner = (r === 0 || r === h - 1) && (c === 0 || c === 5);
    if (!corner) grid.push([col0 + c, top + r, "W"]);
  }
  const ph = opt.tall ? 5 : 4;
  const pc = 1 + opt.dx, pr = 2 + opt.dy + (opt.tall ? -1 : 0);
  for (let r = 0; r < ph; r++) for (let c = 0; c < 4; c++) {
    const corner = (r === 0 || r === ph - 1) && (c === 0 || c === 3);
    if (!corner) grid.push([col0 + pc + c, pr + r, "K"]);
  }
  grid.push([col0 + pc + 2, pr + 1, "W"]); // catchlight
  if (opt.lid) { // focused: flat lid over the top
    for (let c = 0; c < 6; c++) grid.push([col0 + c, top, "K"]);
  }
}
const both = (fn) => { const g = []; fn(g, 0); fn(g, 8); return g; };
const MOUTH = [
  [],
  [[6, 9, "K"], [7, 9, "K"]],
  [[5, 9, "K"], [6, 9, "K"], [7, 9, "K"], [8, 9, "K"], [6, 10, "K"], [7, 10, "K"]],
  [[6, 9, "K"], [7, 9, "K"], [6, 10, "K"], [7, 10, "K"]],
];
function sprite(mood, look = { dx: 0, dy: 0 }, mouth = 0) {
  const d = { dx: look.dx, dy: look.dy };
  let g;
  switch (mood) {
    case "sleep": g = both((g, o) => { g.push([o, 3, "K"], [o + 5, 3, "K"]); for (let c = 1; c < 5; c++) g.push([o + c, 4, "K"]); }); break;
    case "blink": g = both((g, o) => { for (let c = 0; c < 6; c++) g.push([o + c, 4, "K"]); }); break;
    case "happy": g = both((g, o) => { g.push([o + 2, 2, "K"], [o + 3, 2, "K"], [o + 1, 3, "K"], [o + 4, 3, "K"], [o, 4, "K"], [o + 5, 4, "K"]); });
      g.push([-2, 7, "P"], [-1, 7, "P"], [0, 7, "P"], [13, 7, "P"], [14, 7, "P"], [15, 7, "P"]); break;
    case "listen": g = both((g, o) => eye(g, o, { ...d, tall: true })); break;
    case "think": g = both((g, o) => eye(g, o, { dx: 1, dy: -1 })); break;
    case "work": g = both((g, o) => eye(g, o, { ...d, lid: true })); break;
    case "confused": g = []; eye(g, 0, { dx: -1, dy: 0 });
      g.push([10, 3, "K"], [11, 3, "K"], [9, 4, "K"], [10, 4, "K"], [11, 4, "K"], [12, 4, "K"], [10, 5, "K"], [11, 5, "K"]); break;
    case "error": g = []; for (const o of [0, 9]) for (let i = 0; i < 5; i++) g.push([o + i, 1 + i, "K"], [o + 4 - i, 1 + i, "K"]); break;
    default: g = both((g, o) => eye(g, o, d)); // idle / speak
  }
  return g.concat(MOUTH[mouth] || []);
}
function paint(svgEl, cells) {
  const face = svgEl.querySelector(".face");
  let out = "";
  for (const [c, r, k] of cells) {
    out += `<rect x="${(FX + c * PX).toFixed(2)}" y="${(FY + r * PX).toFixed(2)}" width="${PX + .04}" height="${PX + .04}" fill="${C[k]}"/>`;
  }
  face.innerHTML = out;
}

class Zen {
  constructor(host, { tracks = false, tag = null, perch = null } = {}) {
    host.innerHTML = cloudSVG();
    this.host = host; this.svg = host.querySelector("svg");
    this.tag = tag; this.perch = perch;
    this.mood = "idle"; this.look = { dx: 0, dy: 0 }; this.mouth = 0;
    this.tracks = tracks; this.blinking = false;
    this.render();
    this.scheduleBlink();
  }
  render() {
    const m = this.blinking && ["idle", "listen", "speak", "work"].includes(this.mood) ? "blink" : this.mood;
    paint(this.svg, sprite(m, this.look, this.mood === "speak" ? this.mouth : 0));
  }
  set(mood, { squash = true } = {}) {
    if (mood === this.mood) return;
    this.mood = mood;
    if (this.perch) this.perch.dataset.mood = mood;
    if (this.tag) this.tag.textContent = TAGS[mood] || "";
    if (mood !== "speak") this.stopTalking();
    this.render();
    if (squash && !REDUCED) this.host.animate(
      [{ transform: "scale(1,1)" }, { transform: "scale(1.08,.9)" }, { transform: "scale(.96,1.05)" }, { transform: "scale(1,1)" }],
      { duration: 420, easing: "cubic-bezier(.34,1.36,.64,1)" }
    );
  }
  lookAt(dx, dy) {
    if (dx === this.look.dx && dy === this.look.dy) return;
    this.look = { dx, dy }; this.render();
  }
  talk() {
    if (this.talkTimer) return;
    this.set("speak", { squash: false });
    let i = 0; const seq = [2, 1, 3, 0, 2, 3, 1, 2, 0];
    this.talkTimer = setInterval(() => { this.mouth = seq[i++ % seq.length]; this.render(); }, 110);
  }
  stopTalking() { clearInterval(this.talkTimer); this.talkTimer = null; this.mouth = 0; }
  scheduleBlink() {
    setTimeout(() => {
      if (!this.host.isConnected) { this.stopTalking(); return; }
      this.blinking = true; this.render();
      setTimeout(() => { this.blinking = false; this.render(); this.scheduleBlink(); }, 130);
    }, 2400 + Math.random() * 2600);
  }
  wiggle() {
    this.host.animate(
      [{ transform: "rotate(0)" }, { transform: "rotate(-8deg)" }, { transform: "rotate(7deg)" }, { transform: "rotate(-4deg)" }, { transform: "rotate(0)" }],
      { duration: 520, easing: "ease-out" });
  }
  hop() {
    this.host.animate(
      [{ transform: "translateY(0) scale(1,1)" }, { transform: "translateY(4%) scale(1.12,.86)" },
       { transform: "translateY(-26%) scale(.92,1.1)" }, { transform: "translateY(0) scale(1.08,.9)" }, { transform: "translateY(0) scale(1,1)" }],
      { duration: 700, easing: "cubic-bezier(.3,.7,.4,1)" });
  }
}
const TAGS = { blink: "WAKING UP", sleep: "SLEEPING", idle: "WAITING", listen: "LISTENING", think: "THINKING", work: "WORKING", speak: "TALKING", happy: "DONE!", confused: "HUH?", error: "OOPS" };
const REDUCED = matchMedia("(prefers-reduced-motion: reduce)").matches;

/* =====================================================================
   Hero: a big Zen that watches your cursor and likes being booped.
   ===================================================================== */
const $ = (s, el = document) => el.querySelector(s);
const heroEl = $("#heroZen");
if (heroEl) {
  const hero = new Zen($(".bob", heroEl), { tracks: true });
  hero.set("idle", { squash: false });
  const bubble = $("#heroBubble");
  const LINES = [
    ["Boop!", "That tickles."],
    ["Hi again!", "Hold ⌥ and I'll get to work."],
    ["I live in your notch.", "Rent free. Literally: I'm free."],
    ["Okay okay!", "Scroll down, I'll show you."],
  ];
  let boops = 0, moodTimer;
  const say = (b, s) => { bubble.innerHTML = `<b>${b}</b><span>${s}</span>`; };
  window.PixelZenHero = { zen: hero, el: heroEl, bubble, say };
  heroEl.addEventListener("click", () => {
    let [b, s] = LINES[boops++ % LINES.length];
    say(b, s);
    hero.set("happy");
    if (!REDUCED) hero.hop();
    clearTimeout(moodTimer);
    moodTimer = setTimeout(() => hero.set("idle", { squash: false }), 1600);
  });
  // Eyes follow the pointer.
  if (!REDUCED) {
    addEventListener("pointermove", (e) => {
      const r = heroEl.getBoundingClientRect();
      const dx = e.clientX - (r.left + r.width / 2), dy = e.clientY - (r.top + r.height / 2);
      const nx = Math.abs(dx) < r.width * .2 ? 0 : Math.sign(dx);
      const ny = Math.abs(dy) < r.height * .25 ? 0 : Math.sign(dy);
      hero.lookAt(nx, ny);
    }, { passive: true });
    // As you scroll away, Zen shrinks a little and drifts up, as if heading back to the notch.
    const wrap = $(".hero-zen-wrap");
    let queued = false;
    addEventListener("scroll", () => {
      if (queued) return;
      queued = true;
      requestAnimationFrame(() => {
        queued = false;
        const k = Math.min(1, Math.max(0, scrollY / (innerHeight * .9)));
        heroEl.style.transform = `translateY(${-k * 18}%) scale(${1 - k * .35})`;
        wrap.style.opacity = String(1 - k * .6);
      });
    }, { passive: true });
  }
}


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
  const WAVE = ["#5CCCF9", "#64C6F9", "#6FBEF9", "#7BB4F8", "#88AEF7", "#97AAF5", "#A8A6F3", "#B9A4F1", "#C9A3F0", "#D99CE6", "#E694D9", "#F088CC", "#F97FC2", "#FF76BA"];
  const waveHTML = `<span class="i-wave">${WAVE.map((c, i) => `<b style="background:${c};animation-delay:${-(i * 137) % 900}ms"></b>`).join("")}</span>`;
  const COL = 86, ROW = 76;
  // Desktop icons stack in columns from the top-right corner, like Finder arranges them.
  // On a narrow screen the open island covers the top, so the icons start below it.
  const narrow = () => screen.clientWidth < 600;
  const top0 = () => (narrow() ? 160 : 42);
  const slot = (i) => ({ left: `calc(100% - ${(Math.floor(i / 4) + 1) * COL + 8}px)`, top: `${top0() + (i % 4) * (narrow() ? 64 : ROW)}px` });
  let folderSlot = slot(8);
  function placeFolder() { folderSlot = slot(8); folder.style.left = folderSlot.left; folder.style.top = folderSlot.top; folder.style.right = "auto"; }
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
        show(true, `<span class="ask">${ASK}</span>`, `Done. ${N} screenshots are in Desktop/Screenshots.`, "");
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
      const d = moved === 0 ? `Found ${N} files` : `Found ${N} files · Created folder · <span style="color:var(--mint)">${moved}/${N}</span>`;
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
