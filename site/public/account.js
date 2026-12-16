// The site's own account pages: /signin/ (Google, or an emailed link), /signin/email/ (the link's page), /account/
// (the free plan and its Macs) and /welcome/ (the download and how to start).
(() => {
  "use strict";
  const $ = (s) => document.querySelector(s);
  const path = location.pathname;
  const params = new URLSearchParams(location.search);
  const toast = (html) => window.PixelZen?.toast?.(html);
  const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const post = async (url, body) => {
    const r = await fetch(url, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body || {}) });
    const d = await r.json().catch(() => ({}));
    return { ok: r.ok, status: r.status, ...d };
  };
  const me = async () => {
    try { const r = await fetch("/api/me", { cache: "no-store" }); return await r.json(); } catch { return null; }
  };
  const date = (u) => new Date(u * 1000).toLocaleDateString(undefined, { year: "numeric", month: "long", day: "numeric" });
  const signedInFlag = () => /(?:^|;\s*)pz_in=1/.test(document.cookie);
  // Where to land once signed in: only a page of ours (the server checks too).
  const safeNext = (n) => (typeof n === "string" && n.startsWith("/") && !n.startsWith("//") && !n.startsWith("/\\") && !n.startsWith("/signin") ? n : "/account/");

  // ---------- /signin/ ----------
  if (path === "/signin/" || path === "/signin") {
    const next = safeNext(params.get("next"));
    if (signedInFlag()) { me().then((d) => { if (d?.signedIn) location.replace(next); }); }
    $("#si-google").href = `/api/auth/google/start?web=1&next=${encodeURIComponent(next)}`;
    const errors = { cancelled: "Google sign-in was cancelled.", unverified_email: "That Google account's email isn't verified. Use your email below instead.", expired: "That took too long. Try again." };
    const err = params.get("error");
    if (err) { $("#si-msg").textContent = errors[err] || "Google didn't finish the sign-in. Try again, or use your email."; $("#si-msg").className = "msg err"; }
    const form = $("#si-form");
    form.addEventListener("submit", async (e) => {
      e.preventDefault();
      const email = $("#si-email");
      const msg = $("#si-msg");
      if (!email.value || !email.checkValidity()) { msg.textContent = "That email doesn't look right."; msg.className = "msg err"; email.focus(); return; }
      const button = form.querySelector("button");
      button.disabled = true;
      msg.textContent = "Sending…"; msg.className = "msg";
      try {
        const d = await post("/api/auth/email/start", { email: email.value, next, website: form.website.value });
        if (d.ok) {
          $("#si-to").textContent = d.email || email.value;
          $("#si-panel").hidden = true;
          $("#si-sent").hidden = false;
          $("#si-sent").scrollIntoView({ block: "nearest" });
        } else { msg.textContent = d.message || "That didn't go through. Try again?"; msg.className = "msg err"; }
      } catch { msg.textContent = "That didn't go through. Check your connection and try again."; msg.className = "msg err"; }
      button.disabled = false;
    });
    $("#si-again").addEventListener("click", (e) => { e.preventDefault(); $("#si-sent").hidden = true; $("#si-panel").hidden = false; $("#si-email").select(); $("#si-msg").textContent = ""; });
  }

  // ---------- /signin/email/: the emailed link ----------
  // Signing in waits for the press: mail scanners open links on their own, and would use it up.
  if (path === "/signin/email/" || path === "/signin/email") {
    const token = params.get("t");
    // The token leaves the address bar (and so the history) once it's read.
    history.replaceState(null, "", "/signin/email/");
    const go = $("#se-go");
    if (!token) { $("#se-msg").innerHTML = 'This link is missing its code. <a href="/signin/">Ask for a new one</a>.'; go.hidden = true; }
    go.addEventListener("click", async () => {
      go.disabled = true;
      $("#se-msg").textContent = "Signing you in…";
      try {
        const d = await post("/api/auth/email/verify", { token });
        if (!d.ok) {
          $("#se-title").textContent = d.error === "expired" ? "This link has run out" : "That didn't work";
          $("#se-msg").innerHTML = `${esc(d.message || "Something went wrong.")} <a href="/signin/">Get a new link</a>, or in PixelZen, ask for another email.`;
          go.hidden = true;
          return;
        }
        if (d.app) {
          // Asked for by the app: hand this Mac its code. (On a phone nothing opens: the email's code is for that.)
          $("#se-title").textContent = "You're signed in.";
          $("#se-panel").hidden = true;
          $("#se-app").hidden = false;
          $("#se-open").href = d.app;
          location.href = d.app;
          return;
        }
        location.replace(safeNext(d.next));
      } catch {
        $("#se-msg").textContent = "That didn't go through. Check your connection and press again.";
        go.disabled = false;
      }
    });
  }

  // ---------- /account/ ----------
  if (path === "/account/" || path === "/account") {
    (async () => {
      const d = await me();
      if (!d) { $("#ac-wait").innerHTML = '<p style="margin:0">Couldn\'t load your account. <a href="/account/">Try again</a>.</p>'; return; }
      if (!d.signedIn) { location.replace("/signin/?next=%2Faccount%2F"); return; }
      $("#ac-wait").hidden = true;
      $("#ac-email").textContent = d.account.email;
      $("#ac-who").textContent = d.account.name ? `Hi ${d.account.name.split(/\s+/)[0]}.` : "";
      const p = d.plan;
      $("#ac-plan").hidden = false;
      $("#ac-plan-name").textContent = "PixelZen · Free";
      $("#ac-plan-when").innerHTML = `Every feature, on up to ${p.maxDevices} Macs. Nothing to pay, ever.`;
      const list = $("#ac-macs");
      $("#ac-macs-head").textContent = `Macs on this plan · ${d.macs.length} of ${p.maxDevices}`;
      list.innerHTML = d.macs.length
        ? d.macs.map((m) => `<li><span class="dev-icon" aria-hidden="true"><svg class="pixel-icon" viewBox="0 0 8 8"><path d="M1 1h6v1H1zM1 2h1v3H1zM6 2h1v3H6zM1 5h6v1H1zM0 6h8v1H0z"/></svg></span><span class="dev-meta"><b>${esc(m.name)}</b><span>Last seen ${esc(date(m.lastSeenAt))}${m.appVersion ? ` · PixelZen ${esc(m.appVersion)}` : ""}</span></span></li>`).join("")
        : '<li><span class="dev-meta"><b>No Mac yet</b><span>Download PixelZen, open it and sign in with this account.</span></span></li>';
      $("#ac-macs-help").innerHTML = `New Mac? Open PixelZen there and sign in as <b>${esc(d.account.email)}</b>. To free a Mac, open PixelZen on it: Settings → License → Turn off on this Mac. A Mac you stop using frees itself after 90 days.`;
    })();
    $("#ac-signout").addEventListener("click", async () => {
      await post("/api/auth/signout").catch(() => null);
      location.replace("/");
    });
  }

  // ---------- /welcome/: the download and how to start ----------
  if (path === "/welcome/" || path === "/welcome") {
    // The download starts by itself, once: a reload or coming back doesn't start another.
    const KEY = "pz-welcome-dl";
    let started = false;
    try { started = sessionStorage.getItem(KEY) === "1"; } catch {}
    if (!started) {
      try { sessionStorage.setItem(KEY, "1"); } catch {}
      setTimeout(() => { location.href = "/download"; }, 600);
    } else {
      $("#wl-lede").textContent = "Four steps and Zen is in your notch.";
    }
    me().then((d) => {
      if (d?.signedIn) $("#wl-who").innerHTML = `As <b>${esc(d.account.email)}</b>, with Google or an email link. Zen unlocks by itself.`;
    });
    $("#wl-again").addEventListener("click", () => toast("Downloading PixelZen…"));
  }
})();
