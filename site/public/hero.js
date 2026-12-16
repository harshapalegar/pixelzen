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

// The Meet Zen section reuses the same sprites.
document.querySelectorAll("[data-face]").forEach((el) => {
  const z = new Zen(el);
  z.set(el.dataset.face, { squash: false });
  el.closest(".mood")?.addEventListener("pointerenter", () => z.hop());
});

/* =====================================================================
   Scene plumbing
   ===================================================================== */
const $ = (s) => document.querySelector(s);
const perch = $("#perch");
const big = new Zen($("#bigZen"), { tracks: true, tag: $("#moodTag"), perch });
big.set("sleep", { squash: false });
const island = $("#island");
const desk = $("#desk");
const keycap = $("#keycap");
const trash = $("#trash");

class Cancelled extends Error {}
let token = { dead: false };
const wait = (ms, t) => new Promise((res, rej) => {
  const id = setTimeout(() => (t.dead ? rej(new Cancelled()) : res()), ms);
  t.timers = (t.timers || []); t.timers.push(id);
});
const check = (t) => { if (t.dead) throw new Cancelled(); };

let mini = null;
function islandShow(html, { w, h, pill = false, radius } = {}) {
  const old = island.querySelector(".content");
  const next = document.createElement("div");
  next.className = "content out" + (pill ? " pill" : "");
  next.style.width = w + "px";
  next.innerHTML = html;
  island.appendChild(next);
  const height = h || next.offsetHeight;
  island.style.width = w + "px";
  island.style.height = height + "px";
  island.style.borderRadius = radius || (pill ? "0 0 19px 19px" : "0 0 32px 32px");
  island.classList.add("open");
  if (old) { old.classList.add("out"); setTimeout(() => old.remove(), 260); }
  requestAnimationFrame(() => requestAnimationFrame(() => next.classList.remove("out")));
  const m = next.querySelector(".mini");
  mini = m ? new Zen(m) : null;
  return next;
}
function islandClose() {
  const old = island.querySelector(".content");
  if (old) { old.classList.add("out"); setTimeout(() => old.remove(), 260); }
  island.style.width = "196px"; island.style.height = "34px";
  island.style.borderRadius = "0 0 14px 14px";
  island.classList.remove("open");
  mini = null;
}
const both2 = (mood) => { big.set(mood); if (mini) mini.set(mood, { squash: false }); };

function waveHTML() {
  const cols = ["#8FD8FF", "#8FD8FF", "#9CC8FF", "#B4B0F6", "#C9A3F0", "#E297D6", "#F38DC0"];
  let s = "";
  for (let i = 0; i < 18; i++) {
    const c = cols[Math.floor(i / 18 * cols.length)];
    s += `<i style="background:${c};animation-duration:${(.45 + Math.random() * .5).toFixed(2)}s;animation-delay:-${(Math.random()).toFixed(2)}s"></i>`;
  }
  return `<div class="wave">${s}</div>`;
}
const head = (engine, right = "") =>
  `<div class="irow"><div class="mini"></div><span class="dot ${engine}"></span><span class="grow"></span>${right}</div>`;
const CHECK = `<svg width="11" height="9" viewBox="0 0 11 9"><path d="M1 4.5 4 7.5 10 1" fill="none" stroke="#000" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>`;

async function typeInto(el, text, perChar, t, { caret = true, ghostFrom = -1 } = {}) {
  for (let i = 1; i <= text.length; i++) {
    check(t);
    const shown = text.slice(0, i);
    el.innerHTML = escapeHTML(shown) + (caret ? '<span class="caret"></span>' : "");
    const box = el.closest(".content");
    if (box && box.parentNode === island) island.style.height = box.offsetHeight + "px";
    await wait(perChar, t);
  }
  el.innerHTML = escapeHTML(text);
}
const escapeHTML = (s) => s.replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

/* ---------- Listening (shared by every scene and by the real ⌥ key) ---------- */
let held = false;        // user is physically holding Option
let liveListen = null;   // { prompt, typed, done }

async function listen(scene, t, { live = false } = {}) {
  big.set("listen");
  const node = islandShow(
    head(scene.engine, waveHTML()) +
    `<div class="zt big" data-t></div>
     <div class="foot"><span class="zt label" style="color:var(--sky)">LISTENING</span><span class="zt small">Let go of ⌥ to send</span></div>`,
    { w: 580 });
  if (mini) mini.set("listen", { squash: false });
  const tx = node.querySelector("[data-t]");
  tx.innerHTML = '<span class="caret"></span>';
  islandFit(node);
  if (!live) {
    keyDown(true);
    await wait(500, t);
    await typeInto(tx, scene.prompt, 34, t);
    islandFit(node);
    await wait(500, t);
    keyDown(false);
  } else {
    // Type while the key is held; finish the sentence once it's released.
    for (let i = 1; i <= scene.prompt.length; i++) {
      check(t);
      tx.innerHTML = escapeHTML(scene.prompt.slice(0, i)) + '<span class="caret"></span>';
      if (i % 8 === 0) islandFit(node);
      await wait(held ? 52 : 12, t);
    }
    tx.innerHTML = escapeHTML(scene.prompt);
    islandFit(node);
    while (held) { await wait(60, t); }
  }
}
function islandFit(node) { island.style.height = node.offsetHeight + "px"; }

async function think(scene, t, ms = 1100) {
  both2("think");
  islandShow(head(scene.engine, `<span class="zt label" style="color:var(--dial-dim)">THINKING<span class="thinkdots"><span>.</span><span>.</span><span>.</span></span></span>`) +
    `<div class="zt small" style="max-width:380px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">“${escapeHTML(scene.prompt)}”</div>`, { w: 440 });
  if (mini) mini.set("think", { squash: false });
  await wait(ms, t);
}

async function reply(scene, text, t, { hold = 1800 } = {}) {
  const node = islandShow(head(scene.engine, `<span class="zt small">${escapeHTML(scene.echo)}</span>`) + `<div class="zt big" data-t></div>`, { w: 580 });
  big.talk(); if (mini) mini.talk();
  await typeInto(node.querySelector("[data-t]"), text, 30, t);
  islandFit(node);
  big.stopTalking(); if (mini) mini.stopTalking();
  both2("happy");
  await wait(hold, t);
}

async function settle(t) {
  islandClose();
  big.set("idle");
  await wait(700, t);
}

/* ---------- Desktop props ---------- */
function layShots(n = 12) {
  desk.innerHTML = "";
  const shots = [];
  for (let i = 0; i < n; i++) {
    const col = i % 3, row = Math.floor(i / 3);
    const x = 870 + col * 86 - (row % 2) * 6, y = 56 + row * 68;
    const s = document.createElement("div");
    s.className = "shot";
    s.style.left = x + "px"; s.style.top = y + "px";
    s.innerHTML = `<div class="thumb"></div><span>Screenshot ${String(9 + i).padStart(2, "0")}.41</span>`;
    s._x = x; s._y = y;
    desk.appendChild(s); shots.push(s);
  }
  const f = document.createElement("div");
  f.className = "folder";
  f.style.left = "640px"; f.style.top = "330px";
  f.innerHTML = `<svg width="78" height="62" viewBox="0 0 78 62" aria-hidden="true"><path d="M3 8a5 5 0 0 1 5-5h20l6 6h36a5 5 0 0 1 5 5v40a5 5 0 0 1-5 5H8a5 5 0 0 1-5-5z" fill="#5AB3F5"/><path d="M3 18h72v36a5 5 0 0 1-5 5H8a5 5 0 0 1-5-5z" fill="#7CC6FA"/></svg><span>Screenshots</span><div class="count">0</div>`;
  desk.appendChild(f);
  return { shots, folder: f };
}

/* =====================================================================
   The four scenes
   ===================================================================== */
const SCENES = [
  {
    key: "files", label: "Moves your files", engine: "amber",
    prompt: "Move every screenshot on my desktop into a folder called Screenshots",
    echo: "Screenshots → folder",
    async run(t) {
      const { shots, folder } = this.props || layShots(12);
      await think(this, t);
      both2("work");
      const node = islandShow(head(this.engine, `<span class="zt label" style="color:var(--dial-dim)" data-timer>STEP 1 · 0:00</span>`) +
        `<div class="zt mid">Tidying your desktop</div>
         <div class="steps">
           <div class="step" data-s><span class="tick">${CHECK}</span>Found 12 screenshots</div>
           <div class="step" data-s><span class="tick">${CHECK}</span>Created Desktop/Screenshots</div>
           <div class="step" data-s><span class="tick">${CHECK}</span><span data-move>Moving 0 of 12</span></div>
         </div>`, { w: 520 });
      if (mini) mini.set("work", { squash: false });
      const steps = node.querySelectorAll("[data-s]");
      const timer = node.querySelector("[data-timer]");
      let sec = 0; const tick = setInterval(() => { sec++; timer.textContent = `STEP ${Math.min(3, 1 + Math.floor(sec / 1))} · 0:0${sec}`; }, 1000);
      try {
        steps[0].classList.add("active");
        shots.forEach((s, i) => s.animate([{ transform: "translateY(0)" }, { transform: "translateY(-6px)" }, { transform: "translateY(0)" }], { duration: 400, delay: i * 40 }));
        await wait(800, t); steps[0].className = "step done";
        steps[1].classList.add("active");
        await wait(400, t); folder.classList.add("show");
        await wait(500, t); steps[1].className = "step done";
        steps[2].classList.add("active");
        const mv = node.querySelector("[data-move]");
        const count = folder.querySelector(".count");
        count.classList.add("show");
        for (let i = 0; i < shots.length; i++) {
          check(t);
          const s = shots[i];
          s.style.transform = `translate(${652 - s._x}px, ${336 - s._y}px) scale(.3) rotate(${(i % 2 ? 1 : -1) * 18}deg)`;
          s.style.opacity = "0";
          await wait(110, t);
          setTimeout(() => { folder.classList.remove("gulp"); void folder.offsetWidth; folder.classList.add("gulp"); count.textContent = String(i + 1); mv.textContent = `Moving ${i + 1} of 12`; }, 600);
        }
        await wait(800, t);
        steps[2].className = "step done";
      } finally { clearInterval(tick); }
      await wait(400, t);
      await reply(this, "Done. 12 screenshots are in Desktop/Screenshots.", t);
      await settle(t);
    },
    reset() { desk.innerHTML = ""; }
  },
  {
    key: "confirm", label: "Asks before anything risky", engine: "mint",
    prompt: "Clear out my old downloads",
    echo: "Clear old downloads",
    async run(t) {
      trash.classList.add("show");
      await think(this, t, 900);
      both2("work");
      const work = islandShow(head(this.engine, `<span class="zt label" style="color:var(--dial-dim)">STEP 1 · 0:01</span>`) +
        `<div class="steps" style="margin-top:2px"><div class="step active"><span class="tick">${CHECK}</span>Looking in Downloads…</div></div>`, { w: 480 });
      if (mini) mini.set("work", { squash: false });
      await wait(1000, t);
      work.querySelector(".step").className = "step done";
      work.querySelector(".step").lastChild.textContent = "Found 23 files older than 90 days";
      await wait(700, t);
      big.set("listen"); big.lookAt(0, 1);
      const node = islandShow(head(this.engine, `<span class="zt label" style="color:var(--amber)">NEEDS YOUR OK</span>`) +
        `<div class="zt big">Move 23 old downloads to the Trash?</div>
         <div class="zt small" style="margin-top:4px">1.2 GB · You can put them back from the Trash.</div>
         <div class="btns"><div class="ibtn skip">Skip</div><div class="ibtn allow">Allow ↵</div></div>`, { w: 540 });
      if (mini) mini.set("listen", { squash: false });
      await wait(1900, t);
      const allow = node.querySelector(".allow");
      allow.classList.add("press"); await wait(160, t);
      allow.classList.remove("press"); allow.classList.add("flash");
      await wait(350, t);
      big.lookAt(0, 0);
      trash.classList.remove("gulp"); void trash.offsetWidth; trash.classList.add("gulp");
      await reply(this, "Moved 23 files to the Trash. You got 1.2 GB back.", t);
      await settle(t);
    },
    reset() { trash.classList.remove("show", "gulp"); }
  },
  {
    key: "answer", label: "Answers out loud", engine: "amber",
    prompt: "What's using my CPU right now?",
    echo: "What's using my CPU?",
    async run(t) {
      await think(this, t, 1200);
      await reply(this, "Chrome, about 38% across 22 tabs. Everything else is under 5%. Want me to close the idle tabs?", t, { hold: 2200 });
      await settle(t);
    },
    reset() {}
  },
  {
    key: "background", label: "Works in the background", engine: "mint",
    prompt: "Make a Keynote deck from my Q4 notes",
    echo: "Q4 deck",
    async run(t) {
      await think(this, t, 900);
      both2("work");
      islandShow(head(this.engine, `<span class="zt label" style="color:var(--dial-dim)">STEP 1 · 0:01</span>`) +
        `<div class="zt mid">Reading Q4 notes.md and planning 5 slides</div>`, { w: 520 });
      if (mini) mini.set("work", { squash: false });
      await wait(1500, t);
      // Fold into a live activity so you can keep working.
      big.set("idle");
      const pill = islandShow(`<div class="mini" style="width:28px;height:28px"></div><span class="dot ${this.engine}" style="margin:0 10px 0 8px"></span>
        <span class="zt mid" style="flex:1">Q4 Keynote deck <span style="color:var(--sky)" data-n>1/5</span></span><span class="pbar"><i data-p></i></span>`,
        { w: 360, h: 38, pill: true });
      if (mini) mini.set("work", { squash: false });
      const n = pill.querySelector("[data-n]"), p = pill.querySelector("[data-p]");
      for (let i = 1; i <= 5; i++) {
        n.textContent = `${i}/5`; p.style.width = (i / 5 * 100) + "%";
        if (i === 3) { big.lookAt(1, 1); }
        await wait(700, t);
      }
      big.lookAt(0, 0);
      both2("happy");
      islandShow(`<div class="mini" style="width:28px;height:28px"></div><span class="dot ${this.engine}" style="margin:0 10px 0 8px"></span>
        <span class="zt mid" style="flex:1">Deck ready</span><span class="zt mid" style="color:var(--mint)">Open ↵</span>`,
        { w: 300, h: 38, pill: true });
      if (mini) mini.set("happy", { squash: false });
      big.hop();
      await wait(1800, t);
      islandClose();
      await wait(500, t);
      big.set("sleep");
      await wait(1400, t);
    },
    reset() {}
  },
];

/* ---------- Tabs ---------- */
const tabs = $("#tabs");
SCENES.forEach((s, i) => {
  const b = document.createElement("button");
  b.className = "tab"; b.setAttribute("role", "tab"); b.dataset.engine = s.engine;
  b.innerHTML = `<i></i>${s.label.toUpperCase()}<span class="fill"></span>`;
  b.addEventListener("click", () => play(i));
  tabs.appendChild(b);
});
let fillAnim = null;
function markTab(i, ms) {
  [...tabs.children].forEach((b, j) => b.setAttribute("aria-selected", String(i === j)));
  if (fillAnim) fillAnim.cancel();
  const fill = tabs.children[i].querySelector(".fill");
  fillAnim = fill.animate([{ width: "0%" }, { width: "100%" }], { duration: ms, fill: "forwards", easing: "linear" });
}
const EST = [12500, 11500, 9000, 12500];

/* ---------- Director ---------- */
let current = 0;
function cancelAll() {
  token.dead = true;
  (token.timers || []).forEach(clearTimeout);
  SCENES.forEach((s) => s.reset());
  big.stopTalking();
  keyDown(held);
}
async function play(i, { live = false } = {}) {
  cancelAll();
  const t = (token = { dead: false });
  current = i;
  markTab(i, EST[i]);
  try {
    const s = SCENES[i];
    if (s.key === "files") s.props = layShots(12);
    if (s.key === "confirm") trash.classList.add("show");
    await listen(s, t, { live });
    await s.run(t);
    if (!t.dead) play((i + 1) % SCENES.length);
  } catch (e) {
    if (!(e instanceof Cancelled)) console.error(e);
  }
}

/* ---------- Real input: hold ⌥, or press the keycap ---------- */
function keyDown(on) { keycap.classList.toggle("down", on); }
function startHold() {
  if (held) return;
  held = true; keyDown(true);
  $("#keylabel").innerHTML = "KEEP HOLDING…<br>THEN LET GO";
  play(current, { live: true });
}
function endHold() {
  if (!held) return;
  held = false; keyDown(false);
  $("#keylabel").innerHTML = "HOLD <em>⌥</em> ON YOUR<br>KEYBOARD TO TRY";
}
const typing = (e) => e.target instanceof HTMLElement && e.target.closest("input, textarea, select, [contenteditable]");
addEventListener("keydown", (e) => { if (e.key === "Alt" && !e.repeat && !typing(e) && stageVisible) { e.preventDefault(); startHold(); } });
addEventListener("keyup", (e) => { if (e.key === "Alt") endHold(); });
addEventListener("blur", endHold);
keycap.addEventListener("pointerdown", (e) => { e.preventDefault(); keycap.setPointerCapture(e.pointerId); startHold(); });
keycap.addEventListener("pointerup", endHold);
keycap.addEventListener("pointercancel", endHold);
keycap.addEventListener("keydown", (e) => { if ((e.key === " " || e.key === "Enter") && !e.repeat) { e.preventDefault(); startHold(); } });
keycap.addEventListener("keyup", (e) => { if (e.key === " " || e.key === "Enter") endHold(); });

/* ---------- Zen watches your cursor (pixel-snapped) ---------- */
addEventListener("pointermove", (e) => {
  const r = perch.getBoundingClientRect();
  const cx = r.left + r.width / 2, cy = r.top + r.height * .45;
  const dx = e.clientX - cx, dy = e.clientY - cy;
  const sx = Math.abs(dx) < r.width * .6 ? 0 : Math.sign(dx);
  const sy = Math.abs(dy) < r.height * .5 ? 0 : Math.sign(dy);
  if (["idle", "listen", "work", "speak"].includes(big.mood)) big.lookAt(sx, sy);
}, { passive: true });

/* ---------- Boop ---------- */
const hint = $("#hint");
let boops = 0;
perch.addEventListener("pointerenter", () => hint.classList.add("show"));
perch.addEventListener("pointerleave", () => hint.classList.remove("show"));
perch.addEventListener("click", () => {
  hint.classList.remove("show");
  const prev = big.mood;
  boops++;
  if (boops % 5 === 0) { big.set("confused"); big.wiggle(); }
  else { big.set("happy"); big.hop(); }
  clearTimeout(perch._t);
  perch._t = setTimeout(() => { if (["happy", "confused"].includes(big.mood)) big.set(prev === "sleep" ? "idle" : prev); }, 1100);
});

/* ---------- Scale the Mac to fit ---------- */
const scaleBox = $("#stageScale"), mac = $("#mac");
function fit() {
  const k = scaleBox.clientWidth / 1200;
  mac.style.transform = `scale(${k})`;
  scaleBox.style.height = 640 * k + "px";
}
new ResizeObserver(fit).observe(scaleBox); fit();

/* ---------- Pause when the Mac is off screen ---------- */
let stageVisible = true, paused = false;
new IntersectionObserver(([entry]) => {
  stageVisible = entry.isIntersecting;
  if (!stageVisible && !held) { cancelAll(); paused = true; islandClose(); if (fillAnim) fillAnim.pause(); }
  else if (stageVisible && paused && !REDUCED) { paused = false; play(current); }
}, { threshold: 0.15 }).observe(scaleBox);

/* ---------- Go ---------- */
if (REDUCED) {
  big.set("listen", { squash: false });
  islandShow(head("amber", "") + `<div class="zt big">${escapeHTML(SCENES[0].prompt)}</div>`, { w: 580 });
  markTab(0, 1);
} else {
  // Zen wakes up, stretches, then the first demo starts.
  setTimeout(() => { big.set("blink"); }, 900);
  setTimeout(() => { big.set("idle"); big.hop(); }, 1150);
  setTimeout(() => { if (stageVisible) play(0); else paused = true; }, 2000);
}
})();
