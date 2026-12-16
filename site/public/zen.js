// Zen, drawn in the browser: the mascot's sprite engine, shared by the notch on every page and the homepage.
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

// Runs `tick` on animation frames only while `el` is on screen and the tab is showing.
function whileVisible(el, tick, margin = "0px") {
  let raf = 0, on = false;
  const loop = (t) => { if (!on) return; tick(t); raf = requestAnimationFrame(loop); };
  new IntersectionObserver(([e]) => {
    on = e.isIntersecting;
    cancelAnimationFrame(raf);
    if (on) raf = requestAnimationFrame(loop);
  }, { rootMargin: margin }).observe(el);
}
// Sizes a canvas to its box for crisp drawing and returns its context, width and height in CSS pixels.
function fitCanvas(cv) {
  const d = Math.min(2, devicePixelRatio || 1), w = cv.clientWidth, h = cv.clientHeight;
  cv.width = Math.round(w * d); cv.height = Math.round(h * d);
  const ctx = cv.getContext("2d");
  ctx.setTransform(d, 0, 0, d, 0, 0);
  return { ctx, w, h };
}
window.ZenKit = { Zen, REDUCED, whileVisible, fitCanvas, COLORS: ["#5CCCF9", "#7FAEF8", "#B9A3F0", "#E694D9", "#FF76BA"] };
})();
