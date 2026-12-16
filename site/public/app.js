// Every page: the menu bar, Zen in its notch, the lights, the download popup, clips, the pixel sky and copy buttons.
(() => {
  "use strict";
  const { Zen, REDUCED, whileVisible, fitCanvas, COLORS } = window.ZenKit;
  const root = document.documentElement;
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

  // ---------- menu bar ----------
  const bar = document.querySelector(".menubar"), menuBtn = document.querySelector(".nav-menu");
  const setMenu = (open) => { bar.classList.toggle("open", open); menuBtn.setAttribute("aria-expanded", String(open)); };
  menuBtn.addEventListener("click", () => setMenu(!bar.classList.contains("open")));
  bar.querySelectorAll(".nav-links a").forEach((a) => a.addEventListener("click", () => setMenu(false)));
  addEventListener("keydown", (e) => { if (e.key === "Escape") setMenu(false); });
  document.addEventListener("click", (e) => { if (!e.target.closest(".menubar")) setMenu(false); });
  const clock = document.querySelector("[data-clock]");
  const tick = () => { clock.textContent = new Date().toLocaleTimeString([], { weekday: "short", hour: "numeric", minute: "2-digit" }).replace(",", ""); };
  tick(); setInterval(tick, 10000);

  // ---------- the notch: Zen lives here ----------
  const notch = document.getElementById("notch");
  const nz = new Zen(notch.querySelector("[data-notch-zen]"));
  const nRight = notch.querySelector("[data-notch-right]"), nBody = notch.querySelector("[data-notch-body]");
  const nLive = document.querySelector("[data-notch-live]");
  const WAVE = `<span class="i-wave">${Array.from({ length: 14 }, (_, i) => `<b style="background:${COLORS[Math.floor(i / 3)]};animation-delay:${-(i * 137) % 900}ms"></b>`).join("")}</span>`;
  let closeTimer;
  // Opens the notch with a line (html), an optional right-hand side and a mood. It folds away after ms; 0 keeps it open.
  function say(html, { mood = "happy", right = "", ms = 3600, announce = true } = {}) {
    clearTimeout(closeTimer);
    nz.set(mood); nRight.innerHTML = right; nBody.innerHTML = html;
    notch.classList.add("open");
    notch.style.height = 54 + nBody.offsetHeight + "px";
    if (announce) nLive.textContent = nBody.textContent;
    if (ms) closeTimer = setTimeout(hush, ms);
  }
  function hush() {
    clearTimeout(closeTimer);
    notch.classList.remove("open", "listening"); notch.style.height = "";
    nRight.innerHTML = ""; nz.set("idle", { squash: false });
  }
  if (!REDUCED) addEventListener("pointermove", (e) => {
    const r = notch.getBoundingClientRect(), dx = e.clientX - (r.left + 30), dy = e.clientY - 20;
    nz.lookAt(Math.abs(dx) < 60 ? 0 : Math.sign(dx), dy < 50 ? 0 : 1);
  }, { passive: true });

  // ---------- the lights: day and night, crossed over in pixels ----------
  const lamp = document.querySelector("[data-lamp]");
  const isNight = () => "night" in root.dataset;
  const showLamp = () => { lamp.setAttribute("aria-pressed", String(isNight())); document.querySelector('meta[name="theme-color"]').content = isNight() ? "#101218" : "#F5F5F3"; };
  showLamp();
  function setNight(on) {
    if (on) root.dataset.night = ""; else delete root.dataset.night;
    try { localStorage.setItem("pz-night", on ? "1" : "0"); } catch {}
    showLamp(); dispatchEvent(new Event("pz-night"));
  }
  let wiping = false;
  async function toggleNight() {
    if (wiping) return;
    const to = !isNight();
    if (REDUCED) { setNight(to); return; }
    wiping = true;
    const cv = document.createElement("canvas"); cv.className = "overlay"; document.body.append(cv);
    const { ctx, w, h } = fitCanvas(cv);
    const S = Math.max(28, Math.round(w / 40)), cells = [];
    const far = Math.hypot(w / 2, h);
    for (let y = 0; y < h; y += S) for (let x = 0; x < w; x += S) cells.push({ x, y, t: Math.hypot(x + S / 2 - w / 2, y) / far * .75 + Math.random() * .25 });
    const fill = to ? "#101218" : "#F5F5F3";
    const pass = (dur, cover) => new Promise((done) => {
      const t0 = performance.now();
      const step = (now) => {
        const k = Math.min(1, (now - t0) / dur);
        ctx.clearRect(0, 0, w, h);
        for (const c of cells) if (cover ? c.t <= k : c.t > k) {
          ctx.fillStyle = Math.abs(c.t - k) < .045 ? COLORS[(c.x / S + c.y / S) % 5 | 0] : fill;
          ctx.fillRect(c.x, c.y, S + 1, S + 1);
        }
        if (k < 1) requestAnimationFrame(step); else done();
      };
      requestAnimationFrame(step);
    });
    await pass(420, true); setNight(to); await pass(420, false);
    cv.remove(); wiping = false;
  }
  lamp.addEventListener("click", toggleNight);

  // ---------- hold Option (or press the notch) and Zen does something to this page ----------
  // Pages add their own: { ask, steps, run, done }. home.js puts "tidy up" first.
  const commands = [
    { ask: "turn off the lights.", when: () => !isNight(), step: "finding the switch", run: toggleNight, done: "Lights off. Cosy." },
    { ask: "turn the lights back on.", when: isNight, step: "finding the switch", run: toggleNight, done: "Good morning!" },
  ];
  let turn = 0, busy = false, held = 0, holdTimer;
  const nextCommand = () => { for (let i = 0; i < commands.length; i++) { const c = commands[turn++ % commands.length]; if (!c.when || c.when()) return c; } };
  async function listen(isHeld) {
    if (busy) return;
    busy = true;
    const c = nextCommand(), foot = `<small>${isHeld ? "let go to send" : "listening"}</small>`;
    root.classList.add("holding"); notch.classList.add("listening");
    say(`<span data-said></span>${foot}`, { mood: "listen", right: WAVE, ms: 0, announce: false });
    const words = c.ask.split(" ");
    for (let i = 1; i <= words.length; i++) {
      const el = nBody.querySelector("[data-said]");
      if (el) el.textContent = words.slice(0, i).join(" ");
      if (!isHeld || held) await sleep(REDUCED ? 0 : 170);
    }
    while (isHeld && held) await sleep(40);
    root.classList.remove("holding"); notch.classList.remove("listening");
    say(`${esc(c.step)}<small>“${esc(c.ask)}”</small>`, { mood: "work", right: "STEP 1", ms: 0, announce: false });
    await sleep(650);
    await c.run();
    say(`${esc(c.done)}<small>On your Mac, I do this with real work.</small>`, { ms: 3400 });
    busy = false;
  }
  addEventListener("keydown", (e) => {
    if (e.key !== "Alt") { clearTimeout(holdTimer); return; }
    if (e.repeat || held || e.target.closest?.("input, textarea, dialog")) return;
    holdTimer = setTimeout(() => { held = 1; listen(true); }, 220);
  });
  addEventListener("keyup", (e) => { if (e.key === "Alt") { clearTimeout(holdTimer); held = 0; } });
  addEventListener("blur", () => { clearTimeout(holdTimer); held = 0; });
  notch.addEventListener("click", () => listen(false));
  document.querySelector("[data-psst]")?.addEventListener("click", () => listen(false));

  window.PixelZen = { toast: (html, ms = 5200) => say(html, { ms }), say, hush, commands, toggleNight, isNight };

  // ---------- signed in? the nav's "Sign in" becomes "Account" (pz_in says only that, never who) ----------
  const signedIn = () => /(?:^|;\s*)pz_in=1/.test(document.cookie);
  if (signedIn()) document.querySelectorAll("[data-signin]").forEach((a) => { a.textContent = "account"; a.href = "/account/"; });

  // Visit counts (analytics.pixelzen.app; off with GPC, Do Not Track or ?ml_ignore=true). Never blocks a click.
  const goal = (name, props) => { try { window.pixelzenAnalytics?.("goal", name, props); } catch {} };
  document.addEventListener("click", (e) => {
    const link = e.target.closest?.('a[href="/download"]');
    if (link) goal("download", { from: location.pathname });
  }, true);

  // ---------- the download popup ----------
  // [data-hire] opens it; a download ([data-download]) starts as usual and opens it as "your download has started".
  const hire = document.getElementById("hire");
  const canDialog = !!hire && typeof hire.showModal === "function";
  // note: an optional line at the top saying why it opened.
  function openHire(note) {
    if (!canDialog || hire.open) return;
    const n = hire.querySelector("[data-hire-note]");
    n.textContent = typeof note === "string" ? note : ""; n.hidden = !n.textContent;
    hire.showModal();
  }
  window.PixelZen.openHire = openHire;
  function downloadStarted() {
    if (!canDialog) return;
    const set = (sel, text) => { hire.querySelector(sel).textContent = text; };
    set("[data-try-eyebrow]", "DOWNLOADING · 3 QUICK STEPS NEXT");
    set("[data-try-title]", "your download has started.");
    set("[data-try-btn]", "download again");
    set("[data-try-sub]", "Open it from your Downloads, then these three steps. Nothing to pay, ever.");
    hire.dataset.started = "1";
    openHire();
  }
  document.addEventListener("click", (e) => {
    if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    if (e.target.closest("[data-download]")) { setTimeout(downloadStarted, 150); return; }
    if (e.target.closest("[data-hire]") && canDialog) { e.preventDefault(); openHire(); }
  });
  if (canDialog) {
    hire.addEventListener("click", (e) => { if (e.target === hire) hire.close(); }); // backdrop click
    if (location.hash === "#hire") openHire();
  }

  // ---------- copy buttons ----------
  document.querySelectorAll("[data-copy]").forEach((b) => b.addEventListener("click", async () => {
    try { await navigator.clipboard.writeText(b.dataset.copy); b.textContent = "copied"; say("Copied.<small>Paste it into Terminal.</small>", { ms: 2400 }); }
    catch { b.textContent = "select it by hand"; }
    setTimeout(() => { b.textContent = "copy"; }, 2400);
  }));

  // ---------- things that wake when they come into view ----------
  const onSeen = (els, fn, opts) => {
    const io = new IntersectionObserver((es) => es.forEach((x) => { if (x.isIntersecting) { io.unobserve(x.target); fn(x.target); } }), opts);
    els.forEach((el) => io.observe(el));
  };
  if (!REDUCED) {
    const reveals = [...document.querySelectorAll(".reveal")].filter((el) => el.getBoundingClientRect().top > innerHeight);
    reveals.forEach((el) => el.classList.add("wait"));
    onSeen(reveals, (el) => { setTimeout(() => el.classList.remove("wait"), Math.random() * 180); }, { rootMargin: "0px 0px -6% 0px" });

    // Requests type themselves next to the clip that answers them.
    document.querySelectorAll("[data-type]").forEach((el) => el.classList.add("typing"));
    onSeen(document.querySelectorAll("[data-type]"), async (el) => {
      const text = el.querySelector(".ask-full").textContent, live = el.querySelector(".ask-live"), host = el.closest("[data-demo]");
      host?.classList.add("talking");
      for (let i = 1; i <= text.length; i++) { live.textContent = text.slice(0, i); await sleep(text[i - 1] === "," ? 240 : 34); }
      await sleep(500);
      el.classList.remove("typing"); live.textContent = ""; host?.classList.remove("talking");
    }, { threshold: 1, rootMargin: "0px 0px -18% 0px" });
  }

  // Clips play only on screen (and never by themselves with reduced motion).
  if (!REDUCED) {
    const io = new IntersectionObserver((es) => es.forEach(({ target: v, isIntersecting }) => { if (isIntersecting) v.play().catch(() => {}); else v.pause(); }), { rootMargin: "80px" });
    document.querySelectorAll("[data-clip]").forEach((v) => { v.muted = true; io.observe(v); });
  }
  const film = document.querySelector("[data-film]"), playBtn = document.querySelector("[data-play]");
  if (film) {
    playBtn.addEventListener("click", () => { film.controls = true; playBtn.hidden = true; film.play().catch(() => {}); film.focus(); });
    film.addEventListener("ended", () => { film.controls = false; playBtn.hidden = false; film.load(); });
  }

  // ---------- pixel sky ----------
  // Clouds are value noise cut into steps and drawn one canvas pixel per cell; CSS scales them up crisp.
  const hash = (x, y) => { let n = Math.imul(x, 374761393) + Math.imul(y, 668265263); n = Math.imul(n ^ (n >>> 13), 1274126177); return ((n ^ (n >>> 16)) >>> 0) / 4294967296; };
  const smooth = (t) => t * t * (3 - 2 * t);
  function noise(x, y) {
    const xi = Math.floor(x), yi = Math.floor(y), u = smooth(x - xi), v = smooth(y - yi);
    const a = hash(xi, yi), b = hash(xi + 1, yi), c = hash(xi, yi + 1), d = hash(xi + 1, yi + 1);
    return (a + (b - a) * u) * (1 - v) + (c + (d - c) * u) * v;
  }
  const calm = (u, px) => smooth(Math.max(0, 1 - Math.hypot((u - .5) / .42, (px - 190) / 210) ** 2));
  const SKIES = { day: [[28, 92, 190], [126, 184, 245]], dusk: [[74, 96, 186], [240, 176, 212]], night: [[9, 13, 34], [44, 52, 108]] };
  document.querySelectorAll("[data-sky]").forEach((cv) => {
    const ctx = cv.getContext("2d");
    let W = 0, H = 0, img, shift = Math.random() * 400;
    const size = () => {
      const cell = cv.clientWidth < 700 ? 6 : 9;
      W = Math.max(1, Math.ceil(cv.clientWidth / cell)); H = Math.max(1, Math.ceil(cv.clientHeight / cell));
      cv.width = W; cv.height = H; img = ctx.createImageData(W, H);
      draw();
    };
    function draw() {
      const night = isNight(), [top, low] = SKIES[night ? "night" : cv.dataset.sky || "day"], d = img.data;
      for (let y = 0; y < H; y++) {
        const k = Math.round(y / H * 14) / 14;
        for (let x = 0; x < W; x++) {
          const n = noise((x + shift) / 26, y / 11) * .6 + noise((x + shift * 1.4) / 11 + 40, y / 5) * .28 + noise((x + shift) / 4, y / 3) * .12;
          let a = n > .66 ? .92 : n > .6 ? .68 : n > .545 ? .38 : n > .5 ? .14 : 0;
          if (night) a *= .16;
          else if (cv.dataset.sky !== "dusk") a *= 1 - .86 * calm(x / W, y * cv.clientWidth / W); // open sky behind the headline
          const star = night && a === 0 && hash(x + 7, y + 3) > .993 ? .8 : 0;
          a = Math.round(a * 9) / 9;
          const i = (y * W + x) * 4, m = Math.max(a, star);
          for (let c = 0; c < 3; c++) { const base = top[c] + (low[c] - top[c]) * k; d[i + c] = base + (255 - base) * m; }
          d[i + 3] = 255;
        }
      }
      ctx.putImageData(img, 0, 0);
    }
    size();
    new ResizeObserver(size).observe(cv);
    addEventListener("pz-night", draw);
    let last = 0;
    if (!REDUCED) whileVisible(cv, (t) => { if (t - last < 90) return; last = t; shift += .22; draw(); });
  });

  // Zen's notes signup in the footer: posts to mail.pixelzen.app, which emails a confirm link (double opt-in).
  document.querySelectorAll("[data-notes]").forEach((form) => {
    const msg = form.querySelector("[data-notes-msg]");
    form.addEventListener("submit", async (e) => {
      e.preventDefault();
      const email = form.querySelector("input[type=email]");
      if (!email.value || !email.checkValidity()) { msg.textContent = "That email doesn't look right."; email.focus(); return; }
      const button = form.querySelector("button");
      button.disabled = true;
      try {
        const res = await fetch("https://mail.pixelzen.app/api/subscribe", { method: "POST", body: new FormData(form) });
        const data = await res.json().catch(() => ({}));
        if (res.ok) { form.classList.add("done"); msg.textContent = data.already ? "You're already on the list. Thanks!" : "Almost there: tap the link we just emailed you."; }
        else msg.textContent = res.status === 429 ? "Too many tries. Give it a few minutes." : "That didn't go through. Try again?";
      } catch { msg.textContent = "That didn't go through. Try again?"; }
      button.disabled = false;
    });
  });
})();
