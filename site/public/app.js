// Shared behaviour for every page: the notch nav, the hire popup, copy buttons and toasts.
(() => {
  "use strict";

  // ---------- notch nav: on phones the notch grows down to show the links ----------
  const notch = document.querySelector(".notch");
  const menuBtn = document.querySelector(".nav-menu");
  if (notch && menuBtn) {
    const setOpen = (open) => { notch.classList.toggle("open", open); menuBtn.setAttribute("aria-expanded", String(open)); };
    menuBtn.addEventListener("click", () => setOpen(!notch.classList.contains("open")));
    notch.querySelectorAll(".nav-links a").forEach((a) => a.addEventListener("click", () => setOpen(false)));
    addEventListener("keydown", (e) => { if (e.key === "Escape") setOpen(false); });
  }

  // ---------- toast ----------
  let toastEl, toastTimer;
  function toast(html, ms = 5200) {
    if (!toastEl) {
      toastEl = document.createElement("div");
      toastEl.className = "toast";
      toastEl.setAttribute("role", "status");
      document.body.appendChild(toastEl);
    }
    toastEl.innerHTML = `<img src="/assets/icon/zen-64.png" alt=""><div>${html}</div>`;
    requestAnimationFrame(() => toastEl.classList.add("show"));
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toastEl.classList.remove("show"), ms);
  }
  window.PixelZen = { toast };

  // ---------- signed in? the nav's "Sign in" becomes "Account" (pz_in says only that, never who) ----------
  const signedIn = () => /(?:^|;\s*)pz_in=1/.test(document.cookie);
  if (signedIn()) document.querySelectorAll("[data-signin]").forEach((a) => { a.textContent = "Account"; a.href = "/account/"; });

  // Visit counts (analytics.pixelzen.app; off with GPC, Do Not Track or ?ml_ignore=true). Never blocks a click.
  const goal = (name, props) => { try { window.pixelzenAnalytics?.("goal", name, props); } catch {} };
  document.addEventListener("click", (e) => {
    const link = e.target.closest?.('a[href="/download"]');
    if (link) goal("download", { from: location.pathname });
  }, true);

  // ---------- hire popup ----------
  // [data-hire] opens the try-free popup; without the dialog API the link downloads PixelZen.
  // The homepage (body[data-autohire]) also offers it once per visit: after a while, or once you reach "A day with Zen".
  const hire = document.getElementById("hire");
  const canDialog = !!hire && typeof hire.showModal === "function";
  const SEEN = "pz-hire-seen";
  const markSeen = () => { try { sessionStorage.setItem(SEEN, "1"); } catch {} };
  const seen = () => { try { return sessionStorage.getItem(SEEN) === "1"; } catch { return false; } };
  // note: an optional line at the top of the popup saying why it opened.
  function openHire(note) {
    if (!canDialog || hire.open) return;
    const n = hire.querySelector("[data-hire-note]");
    if (n) { n.textContent = typeof note === "string" ? note : ""; n.hidden = !n.textContent; }
    markSeen();
    hire.showModal();
  }
  window.PixelZen.openHire = openHire;
  // [data-download]: the DMG downloads as usual (the page stays), and the popup opens as "Your download has started"
  // with the three steps that follow: open it, sign in (Google or email), meet Zen.
  function downloadStarted() {
    if (!canDialog) return;
    const set = (sel, text) => { const el = hire.querySelector(sel); if (el) el.textContent = text; };
    set("[data-try-eyebrow]", "DOWNLOADING · 3 QUICK STEPS NEXT");
    set("[data-try-title]", "Your download has started.");
    set("[data-try-btn]", "DOWNLOAD AGAIN");
    set("[data-try-sub]", "Open it from your Downloads and drag PixelZen into Applications. Then sign in with Google or your email and Zen is ready. It's free: nothing to pay, ever.");
    hire.dataset.started = "1";
    openHire();
  }
  document.addEventListener("click", (e) => {
    const a = e.target.closest("[data-download]");
    if (!a || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    setTimeout(downloadStarted, 150);
  });
  document.addEventListener("click", (e) => {
    const a = e.target.closest("[data-hire]");
    if (!a || !canDialog || e.metaKey || e.ctrlKey || e.shiftKey) return;
    e.preventDefault();
    openHire();
  });
  if (canDialog) {
    hire.addEventListener("click", (e) => { if (e.target === hire) hire.close(); }); // backdrop click
    if (location.hash === "#hire") openHire();
    else if (document.body.hasAttribute("data-autohire") && !seen()) {
      {
        let armed = true;
        const fire = () => { if (!armed || seen() || document.querySelector("dialog[open]")) return; armed = false; openHire(); };
        setTimeout(fire, 14000);
        const day = document.getElementById("day");
        if (day && "IntersectionObserver" in window) {
          const io = new IntersectionObserver((es) => { if (es.some((x) => x.isIntersecting)) { io.disconnect(); setTimeout(fire, 900); } });
          io.observe(day);
        }
      }
    }
  }

  // ---------- reveal on scroll ----------
  const reveals = document.querySelectorAll(".reveal");
  if (reveals.length && "IntersectionObserver" in window) {
    const io = new IntersectionObserver((es) => es.forEach((x) => {
      if (!x.isIntersecting) return;
      const sibs = [...x.target.parentElement.children].filter((c) => c.classList.contains("reveal"));
      x.target.style.transitionDelay = `${Math.max(0, sibs.indexOf(x.target)) * 70}ms`;
      x.target.classList.add("in");
      io.unobserve(x.target);
    }), { rootMargin: "0px 0px -8% 0px" });
    reveals.forEach((el) => io.observe(el));
  } else reveals.forEach((el) => el.classList.add("in"));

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
