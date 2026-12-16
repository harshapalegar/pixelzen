// The footer on every page: the pixelzen wordmark built out of little folders, and a runner game where Zen hops over
// pop-up windows and collects hearts.
(() => {
  "use strict";
  const { REDUCED, whileVisible, fitCanvas } = window.ZenKit;
  const DPR = () => Math.min(2, window.devicePixelRatio || 1);

  // ---------------------------------------------------------------- wordmark
  const mark = document.querySelector("[data-wordmark]");
  if (mark) {
    const FONT = { // x-height 5, two rows above for l and the dot of i, two below for p
      p: ["", "", "XXXX.", "X...X", "X...X", "X...X", "XXXX.", "X....", "X...."], i: ["X", "", "X", "X", "X", "X", "X", "", ""],
      x: ["", "", "X...X", ".X.X.", "..X..", ".X.X.", "X...X", "", ""], e: ["", "", ".XXX.", "X...X", "XXXXX", "X....", ".XXXX", "", ""],
      l: ["X", "X", "X", "X", "X", "X", "X", "", ""], z: ["", "", "XXXXX", "...X.", "..X..", ".X...", "XXXXX", "", ""], n: ["", "", "XXXX.", "X...X", "X...X", "X...X", "X...X", "", ""],
    };
    const tiles = [];
    let cols = 0;
    for (const ch of "pixelzen") {
      const rows = FONT[ch], w = Math.max(...rows.map((r) => r.length));
      rows.forEach((row, y) => [...row].forEach((k, x) => { if (k === "X") tiles.push({ x: cols + x, y, ox: 0, oy: 0, vx: 0, vy: 0, d: Math.random() }); }));
      cols += w + 1;
    }
    cols -= 1;
    const ART = [".ddd....", "dddddddd", "hhhhhhhh", "mmmmmmmm", "mmmmmmmm", "mmmmmmmm", "dddddddd"];
    const sprites = Array.from({ length: cols }, (_, i) => {
      const c = document.createElement("canvas"); c.width = 8; c.height = 7;
      const x = c.getContext("2d"), hue = 197 + i / cols * 135; // Zen's own sweep: sky, violet, pink
      const tone = { d: `hsl(${hue} 74% 62%)`, h: `hsl(${hue} 92% 87%)`, m: `hsl(${hue} 86% 74%)` };
      ART.forEach((row, r) => [...row].forEach((k, q) => { if (tone[k]) { x.fillStyle = tone[k]; x.fillRect(q, r, 1, 1); } }));
      return c;
    });
    let ctx, w = 0, cell = 0, started = REDUCED ? -1e9 : 0, pointer = null, calm = 0;
    const size = () => {
      w = mark.clientWidth; cell = w / cols;
      mark.style.height = Math.ceil(cell * 9.6) + "px";
      ({ ctx } = fitCanvas(mark)); draw(performance.now());
    };
    function draw(now) {
      ctx.clearRect(0, 0, w, mark.clientHeight); ctx.imageSmoothingEnabled = false;
      for (const t of tiles) {
        // Falls in from above, column by column, with one small bounce.
        const k = started ? Math.min(1, Math.max(0, (now - started - t.x / cols * 700 - t.d * 260 + t.y * -24 + 200) / 620)) : 0;
        if (k <= 0) continue;
        const fall = k < .7 ? 1 - Math.pow(k / .7, 2) : Math.sin((k - .7) / .3 * Math.PI) * .06;
        ctx.drawImage(sprites[t.x], t.x * cell + t.ox - cell * .06, t.y * cell + cell * .3 - fall * cell * 12 + t.oy, cell * 1.12, cell * .98);
      }
    }
    new ResizeObserver(() => { if (mark.clientWidth !== w) size(); }).observe(mark);
    size();
    if (!REDUCED) {
      const io = new IntersectionObserver(([e]) => { if (e.isIntersecting) { started = performance.now(); io.disconnect(); } }, { threshold: .35 });
      io.observe(mark);
      whileVisible(mark, (now) => {
        let busy = now - started < 2200;
        for (const t of tiles) {
          if (pointer) {
            const dx = (t.x + .5) * cell + t.ox - pointer.x, dy = (t.y + .8) * cell + t.oy - pointer.y, dist = Math.hypot(dx, dy) || 1, R = cell * 2.6;
            if (dist < R) { const f = (1 - dist / R) * 2.4; t.vx += dx / dist * f; t.vy += dy / dist * f; }
          }
          t.vx = (t.vx - t.ox * .06) * .84; t.vy = (t.vy - t.oy * .06) * .84; t.ox += t.vx; t.oy += t.vy;
          if (Math.abs(t.vx) + Math.abs(t.vy) + Math.abs(t.ox) + Math.abs(t.oy) > .1) busy = true;
        }
        if (busy) calm = now;
        if (started && now - calm < 200) draw(now);
      });
      mark.addEventListener("pointermove", (e) => { const r = mark.getBoundingClientRect(); pointer = { x: e.clientX - r.left, y: e.clientY - r.top }; });
      mark.addEventListener("pointerleave", () => { pointer = null; });
    }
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
