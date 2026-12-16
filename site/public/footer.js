// The footer on every page: a pixel band dissolving into the footer, the PIXELZEN wordmark that assembles itself
// out of pixels, and a little runner game where Zen hops over pop-up windows and collects hearts.
(() => {
  "use strict";
  const REDUCED = matchMedia("(prefers-reduced-motion: reduce)").matches;
  const DPR = () => Math.min(2, window.devicePixelRatio || 1);
  const ZEN = ["#6CCBF7", "#8FB4F8", "#B9A3F0", "#E69ADB", "#FF86C2"];

  // Runs `tick` on animation frames only while `el` is on screen.
  function whileVisible(el, tick) {
    let raf = 0, on = false;
    const loop = (t) => { if (!on) return; tick(t); raf = requestAnimationFrame(loop); };
    const io = new IntersectionObserver(([e]) => {
      on = e.isIntersecting;
      cancelAnimationFrame(raf);
      if (on) raf = requestAnimationFrame(loop);
    });
    io.observe(el);
  }

  // ---------------------------------------------------------------- dissolve band
  const band = document.querySelector("[data-dissolve]");
  if (band) {
    const ctx = band.getContext("2d");
    let cols = 0, rows = 0, cell = 8, grid = [];
    const roll = (r) => {
      const t = r / rows;                       // 0 at the top, 1 at the bottom
      const p = Math.pow(Math.max(0, 1 - t * 1.18), 1.7);
      if (Math.random() >= p) return null;
      // Mostly ink; a few of Zen's colours sparkle in the fraying edge.
      return t > .22 && Math.random() < .14 ? ZEN[(Math.random() * ZEN.length) | 0] : "#000";
    };
    function build() {
      const w = band.clientWidth, h = band.clientHeight, d = DPR();
      cell = w < 600 ? 6 : 8;
      band.width = Math.round(w * d); band.height = Math.round(h * d);
      ctx.setTransform(d, 0, 0, d, 0, 0);
      cols = Math.ceil(w / cell); rows = Math.ceil(h / cell);
      grid = Array.from({ length: rows }, (_, r) => Array.from({ length: cols }, () => roll(r)));
      draw();
    }
    function draw() {
      ctx.clearRect(0, 0, band.width, band.height);
      for (let r = 0; r < rows; r++) for (let c = 0; c < cols; c++) {
        const k = grid[r][c];
        if (k) { ctx.fillStyle = k; ctx.fillRect(c * cell, r * cell, cell, cell); }
      }
    }
    build();
    let rw = band.clientWidth;
    addEventListener("resize", () => { if (band.clientWidth !== rw) { rw = band.clientWidth; build(); } });
    if (!REDUCED) {
      let last = 0;
      whileVisible(band, (t) => {
        if (t - last < 110) return;
        last = t;
        // Re-roll a handful of cells in the fraying part so the edge shimmers.
        for (let i = 0; i < cols / 3; i++) {
          const r = Math.floor(rows * (.25 + Math.random() * .75)), c = (Math.random() * cols) | 0;
          grid[r][c] = roll(r);
        }
        draw();
      });
    }
  }

  // ---------------------------------------------------------------- pixel wordmark
  const mark = document.querySelector("[data-wordmark]");
  if (mark) {
    (() => {
      // PIXELZEN on a 5×7 pixel font; each pixel is drawn as a block.
      const FONT = {
        P: ["XXXX.", "X...X", "X...X", "XXXX.", "X....", "X....", "X...."],
        I: ["XXXXX", "..X..", "..X..", "..X..", "..X..", "..X..", "XXXXX"],
        X: ["X...X", "X...X", ".X.X.", "..X..", ".X.X.", "X...X", "X...X"],
        E: ["XXXXX", "X....", "X....", "XXXX.", "X....", "X....", "XXXXX"],
        L: ["X....", "X....", "X....", "X....", "X....", "X....", "XXXXX"],
        Z: ["XXXXX", "....X", "...X.", "..X..", ".X...", "X....", "XXXXX"],
        N: ["X...X", "XX..X", "X.X.X", "X..XX", "X...X", "X...X", "X...X"],
      };
      const cells = [];
      [..."PIXELZEN"].forEach((ch, i) => FONT[ch].forEach((row, y) => [...row].forEach((k, x) => {
        if (k === "X") cells.push({ x: i * 6 + x, y, d: Math.random() });
      })));
      const tw = 8 * 6 - 1, minY = 0;
      const S = 7, PAD = 2, H = 7;
      const W = tw * S, HH = (H + PAD * 2) * S, d = DPR();
      mark.width = W * d; mark.height = HH * d;
      mark.style.aspectRatio = `${W} / ${HH}`;
      const ctx = mark.getContext("2d");
      ctx.setTransform(d, 0, 0, d, 0, 0);
      mark.closest(".foot-brand").classList.add("ready");
      // Black and blue, dithered: more blue at the top, more black at the bottom, and it keeps shimmering.
      const BLUE = ["#1F4BFF", "#3D6BFF"];
      const roll = (y) => (Math.random() < 1.05 - (y / (H - 1)) * 1.1 ? BLUE[Math.random() < .8 ? 0 : 1] : "#000");
      cells.forEach((c) => (c.k = roll(c.y)));
      const lit = new Set(cells.map((c) => c.x + "," + c.y));
      const strays = []; // loose pixels around the letters that blink in and out, like the band above
      for (let y = -PAD; y < H + PAD; y++) for (let x = 0; x < tw; x++) if (!lit.has(x + "," + y)) strays.push({ x, y, on: false, k: "#000" });
      const color = (c) => c.k;
      let start = 0, pointer = null;
      const ease = (t) => 1 - Math.pow(1 - t, 3);
      function draw(t) {
        ctx.clearRect(0, 0, W, HH);
        const el = start ? t - start : 1e9;
        let busy = false;
        for (const c of cells) {
          const k = REDUCED ? 1 : Math.min(1, Math.max(0, (el - c.d * 700 - (c.x / tw) * 500) / 520));
          if (k < 1) busy = true;
          let ox = 0, oy = (1 - ease(k)) * -(30 + c.d * 40);
          if (pointer) {
            const dx = c.x * S - pointer.x, dy = (c.y - minY + PAD) * S - pointer.y, dist = Math.hypot(dx, dy);
            if (dist < 46) { const f = (46 - dist) / 46; ox += (dx / (dist || 1)) * f * 8; oy += (dy / (dist || 1)) * f * 8; busy = true; }
          }
          ctx.globalAlpha = k <= 0 ? 0 : Math.min(1, .25 + k);
          ctx.fillStyle = color(c);
          ctx.fillRect(Math.round(c.x * S + ox), Math.round((c.y - minY + PAD) * S + oy), S, S);
        }
        ctx.globalAlpha = 1;
        if (el > 1600) for (const p of strays) if (p.on) { ctx.fillStyle = p.k; ctx.fillRect(p.x * S, (p.y + PAD) * S, S, S); }
        return busy;
      }
      draw(0);
      const io = new IntersectionObserver(([e]) => {
        if (!e.isIntersecting || start) return;
        io.disconnect();
        start = performance.now();
        const loop = (t) => { if (draw(t)) requestAnimationFrame(loop); };
        requestAnimationFrame(loop);
      }, { threshold: .4 });
      io.observe(mark);
      if (!REDUCED) {
        let last = 0;
        whileVisible(mark, (t) => {
          if (!start || t - last < 140) return;
          last = t;
          for (let i = 0; i < 10; i++) { const c = cells[(Math.random() * cells.length) | 0]; c.k = roll(c.y); }
          for (const p of strays) {
            if (p.on && Math.random() < .25) p.on = false;
            else if (!p.on && Math.random() < .006) { p.on = true; p.k = Math.random() < .6 ? BLUE[0] : "#000"; }
          }
          if (!ticking) draw(t);
        });
      }
      let ticking = false;
      const kick = () => { if (ticking) return; ticking = true; const loop = (t) => { if (draw(t) || pointer) requestAnimationFrame(loop); else ticking = false; }; requestAnimationFrame(loop); };
      mark.addEventListener("pointermove", (e) => {
        if (REDUCED) return;
        const r = mark.getBoundingClientRect();
        pointer = { x: (e.clientX - r.left) * (W / r.width), y: (e.clientY - r.top) * (HH / r.height) };
        kick();
      });
      mark.addEventListener("pointerleave", () => { pointer = null; kick(); });
    })();
  }

  // ---------------------------------------------------------------- Zen runner
  const game = document.querySelector("[data-game]");
  if (!game) return;
  const cv = game.querySelector("canvas"), ctx = cv.getContext("2d");
  const scoreEl = game.querySelector("[data-score]"), hintEl = game.querySelector("[data-hint]");
  const H = 150, GROUND = 132, PX = 3;
  const PAL = { a: "#6CCBF7", h: "#D9F5FF", b: "#A9A7F2", c: "#F59AC9", w: "#FFFFFF", k: "#141A33", g: "#E2E2DD", G: "#BDBDB7", t: "#CFCFC9", r: "#FF5A3C", p: "#F38DC0", y: "#FFB224", m: "#46E0A0" };
  const BODY = [
    "......aaaa......",
    "....ahhaaaaa....",
    "..aaahhaaaaaaa..",
    ".aaaaaaaaaaaaaa.",
    ".aawwwaaaawwwaa.",
    "aaawkkaaaawkkaaa",
    "aaawkkaaaawkkaaa",
    "bbbbbbbbbbbbbbbb",
    "bbbbbbbbbbbbbbbb",
    ".bbbbbbbbbbbbbb.",
    ".cccccccccccccc.",
    "..ccccc..ccccc..",
  ];
  const DEAD = [".aak.kaaaak.kaa.", "aaaakaaaaaakaaaa", "aaak.kaaaak.kaaa"];
  const FEET = ["...kk......kk...", ".....kk..kk.....", "................"];
  const ITEMS = {
    p: [".pp..pp.", "pppppppp", "pppppppp", ".pppppp.", "..pppp..", "...pp..."],
    y: ["....yy..", "...yy...", "..yy....", ".yyyyy..", "...yy...", "..yy....", ".yy....."],
    m: ["mmmmmmmm", "mwmmwmmw", "mmmmmmmm", "mm......", "m......."],
  };
  function sprite(rows) {
    const c = document.createElement("canvas");
    c.width = rows[0].length * PX; c.height = rows.length * PX;
    const x = c.getContext("2d");
    rows.forEach((row, r) => [...row].forEach((k, i) => { if (PAL[k]) { x.fillStyle = PAL[k]; x.fillRect(i * PX, r * PX, PX, PX); } }));
    return c;
  }
  const zen = {
    run: [sprite([...BODY, FEET[0]]), sprite([...BODY, FEET[1]])],
    jump: sprite([...BODY, FEET[2]]),
    dead: sprite([...BODY.slice(0, 4), ...DEAD, ...BODY.slice(7), FEET[2]]),
  };
  const items = Object.fromEntries(Object.entries(ITEMS).map(([k, v]) => [k, sprite(v)]));
  function windowSprite(w, h) { // a grey pop-up window to jump over
    const cols = Math.round(w / PX), rows = Math.round(h / PX), out = [];
    for (let r = 0; r < rows; r++) {
      let s = "";
      for (let c = 0; c < cols; c++) {
        const edge = c === 0 || c === cols - 1 || r === 0;
        s += edge ? "G" : r < 4 ? (c === 2 && r === 2 ? "r" : "t") : "g";
      }
      out.push(s);
    }
    return sprite(out);
  }

  let W = 600, state = "idle", zy = 0, vy = 0, speed = 0, dist = 0, bonus = 0, obstacles = [], pickups = [], nextGap = 0, last = 0, frame = 0, sparks = [];
  let best = 0;
  try { best = Number(localStorage.getItem("pz-runner-best")) || 0; } catch {}
  const ZX = 36, ZW = 16 * PX, ZH = 13 * PX, G = .0024, JUMP = -.62;

  function size() {
    const d = DPR();
    W = cv.clientWidth || 600;
    cv.width = Math.round(W * d); cv.height = Math.round(H * d);
    ctx.setTransform(d, 0, 0, d, 0, 0);
    ctx.imageSmoothingEnabled = false;
    if (state === "idle") scene();
    draw();
  }
  function scene() { // the still life before you press start, like the screenshot
    obstacles = [{ x: W * .32, w: 30, h: 36 }, { x: W * .62, w: 27, h: 27 }].map((o) => ({ ...o, img: windowSprite(o.w, o.h) }));
    pickups = [{ x: W * .14, y: GROUND - 74, k: "p" }, { x: W * .47, y: GROUND - 92, k: "y" }, { x: W * .8, y: GROUND - 80, k: "m" }];
  }
  const pad = (n) => String(Math.floor(n)).padStart(5, "0");
  const score = () => dist / 12 + bonus;
  function hud() { scoreEl.textContent = `HI ${pad(best)}  ${pad(score())}`; }

  function start() {
    state = "run"; zy = 0; vy = 0; speed = .34; dist = 0; bonus = 0; obstacles = []; pickups = []; nextGap = 260; sparks = [];
    hintEl.textContent = "SPACE OR TAP TO JUMP";
    jump();
  }
  function jump() { if (zy === 0) vy = JUMP; }
  function over() {
    state = "over";
    const s = Math.floor(score());
    if (s > best) { best = s; try { localStorage.setItem("pz-runner-best", String(best)); } catch {} }
    hintEl.textContent = "OOPS! A POP-UP GOT YOU · SPACE TO TRY AGAIN";
    hud(); draw();
  }
  function press() { if (state === "run") jump(); else start(); }

  function step(dt) {
    frame += dt;
    if (state !== "run") return;
    speed = Math.min(.8, speed + dt * .000012);
    const dx = speed * dt;
    dist += dx;
    vy += G * dt; zy += vy * dt;
    if (zy > 0) { zy = 0; vy = 0; }
    obstacles.forEach((o) => (o.x -= dx));
    pickups.forEach((p) => (p.x -= dx));
    sparks.forEach((s) => { s.x -= dx * .4; s.y += s.vy * dt; s.life -= dt; });
    obstacles = obstacles.filter((o) => o.x + o.w > -10);
    pickups = pickups.filter((p) => p.x > -30 && !p.got);
    sparks = sparks.filter((s) => s.life > 0);
    nextGap -= dx;
    if (nextGap <= 0) {
      const h = [24, 30, 36, 45][(Math.random() * 4) | 0], w = [24, 30, 36][(Math.random() * 3) | 0];
      obstacles.push({ x: W + 10, w, h, img: windowSprite(w, h) });
      if (Math.random() < .6) pickups.push({ x: W + 10 + 90 + Math.random() * 120, y: GROUND - 60 - Math.random() * 40, k: "pym"[(Math.random() * 3) | 0] });
      nextGap = 230 + Math.random() * 320 + speed * 160;
    }
    // Collisions, with a few pixels of mercy.
    const zTop = GROUND - ZH + zy, zl = ZX + 6, zr = ZX + ZW - 6;
    for (const o of obstacles) if (zr > o.x + 3 && zl < o.x + o.w - 3 && zTop + ZH - 4 > GROUND - o.h) return over();
    for (const p of pickups) {
      if (!p.got && zr > p.x && zl < p.x + 24 && zTop < p.y + 20 && zTop + ZH > p.y) {
        p.got = true; bonus += 25;
        for (let i = 0; i < 6; i++) sparks.push({ x: p.x + 12, y: p.y + 8, vy: -.05 - Math.random() * .08, life: 400, k: PAL[p.k] });
      }
    }
    hud();
  }
  function draw() {
    ctx.clearRect(0, 0, W, H);
    ctx.fillStyle = "#CFCFCA";
    ctx.fillRect(0, GROUND, W, 1);
    for (let x = (-(dist * .999) % 64 + 64) % 64; x < W; x += 64) { ctx.fillRect(x, GROUND + 6, 6, 1); ctx.fillRect(x + 30, GROUND + 11, 3, 1); }
    for (const o of obstacles) ctx.drawImage(o.img, Math.round(o.x), GROUND - o.h);
    for (const p of pickups) ctx.drawImage(items[p.k], Math.round(p.x), Math.round(p.y + Math.sin((frame + p.x * 9) / 260) * 3));
    for (const s of sparks) { ctx.fillStyle = s.k; ctx.fillRect(Math.round(s.x + (400 - s.life) * .02 * (s.x % 3 - 1)), Math.round(s.y), PX, PX); }
    const img = state === "over" ? zen.dead : zy < 0 ? zen.jump : zen.run[REDUCED && state === "idle" ? 0 : Math.floor(frame / 110) % 2];
    ctx.drawImage(img, ZX, Math.round(GROUND - ZH + zy));
  }
  function tick(t) {
    const dt = Math.min(40, last ? t - last : 16);
    last = t;
    if (state !== "over") { step(dt); draw(); }
  }

  let visible = false;
  new IntersectionObserver(([e]) => { visible = e.intersectionRatio > .4; }, { threshold: [0, .4, 1] }).observe(game);
  addEventListener("keydown", (e) => {
    if (!(e.code === "Space" || e.key === "ArrowUp")) return;
    if (!(visible || document.activeElement === game) || e.target.closest("input, textarea, button, a, summary, select, dialog")) return;
    e.preventDefault();
    press();
  });
  game.addEventListener("pointerdown", (e) => { if (e.button === 0) { e.preventDefault(); game.focus({ preventScroll: true }); press(); } });
  addEventListener("resize", size);
  size(); hud();
  whileVisible(game, (t) => { if (state === "run" || !REDUCED) tick(t); else last = t; });
})();
