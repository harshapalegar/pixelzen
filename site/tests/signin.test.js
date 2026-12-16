// bun test site/tests: signing in by email (link and code), signing in on the site, and buying a plan on the site,
// against SQLite standing in for D1.
import { describe, test, expect, beforeEach } from "bun:test";
import { Database } from "bun:sqlite";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { b64encode, b64url } from "../src/lib/crypto.js";
import {
  startSignIn, finishSignIn, exchangeCode, entitlement, startEmailSignIn, verifyEmailLink, emailCodeSignIn, webAccount,
  requireWebAccount, accountOverview, safeNext, APP_RETURN, WEB_COOKIE, WEB_FLAG,
} from "../src/lib/accounts.js";
import { HttpError } from "../src/lib/http.js";
import { signInEmail } from "../src/lib/email.js";
import { onRequestPost as emailStartEndpoint } from "../functions/api/auth/email/start.js";
import { onRequestPost as verifyEndpoint } from "../functions/api/auth/email/verify.js";
import { onRequestGet as meEndpoint } from "../functions/api/me.js";
import { onRequestPost as signOutEndpoint } from "../functions/api/auth/signout.js";
import { onRequestGet as callbackEndpoint } from "../functions/api/auth/google/callback.js";

function d1(db) {
  const stmt = (sql, args = []) => ({
    bind: (...a) => stmt(sql, a),
    first: async () => db.query(sql).get(...args) ?? null,
    all: async () => ({ results: db.query(sql).all(...args) }),
    run: async () => { const r = db.query(sql).run(...args); return { meta: { changes: r.changes } }; },
  });
  return { prepare: (sql) => stmt(sql), batch: async (list) => { const out = []; for (const s of list) out.push(await s.run()); return out; } };
}

const keys = await crypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"]);
const PRIV = b64encode(await crypto.subtle.exportKey("pkcs8", keys.privateKey));
const dev = (n) => n.toString(16).padStart(64, "0");
const DAY = 86400;
const nowS = () => Math.floor(Date.now() / 1000);
const ORIGIN = "https://pixelzen.app";
const CLIENT = "client-123.apps.googleusercontent.com";

function freshDB() {
  const db = new Database(":memory:");
  const dir = join(import.meta.dir, "../migrations");
  for (const file of readdirSync(dir).filter((f) => f.endsWith(".sql")).sort()) db.exec(readFileSync(join(dir, file), "utf8"));
  return d1(db);
}

const mails = [];
let env;
beforeEach(() => {
  mails.length = 0;
  env = {
    DB: freshDB(), LICENSE_SIGNING_KEY: PRIV, GOOGLE_CLIENT_ID: CLIENT, GOOGLE_CLIENT_SECRET: "shh",
    MAIL: { send: async (m) => { mails.push(m); return { ok: true }; }, record: async () => {} },
  };
});

const rejects = async (p, code) => {
  try { await p; } catch (e) { expect(e).toBeInstanceOf(HttpError); expect(e.code).toBe(code); return e; }
  throw new Error(`expected ${code}`);
};

/** The link's token and the code, from the last email sent. */
function lastEmail() {
  const m = mails.at(-1);
  const token = new URL(m.text.match(/https:\/\/\S+/)[0]).searchParams.get("t");
  const code = m.text.match(/(\d{3}) (\d{3})/);
  return { to: m.to, token, code: code ? code[1] + code[2] : null, mail: m };
}

/** Cookies a response set, as a "cookie" request header. */
const cookieHeader = (cookies) => cookies.map((c) => c.split(";")[0]).join("; ");
const request = (path, { method = "GET", body, cookie, origin } = {}) => new Request(ORIGIN + path, {
  method,
  headers: { ...(body ? { "content-type": "application/json" } : {}), ...(cookie ? { cookie } : {}), ...(origin ? { origin } : {}) },
  body: body ? JSON.stringify(body) : undefined,
});

const idToken = (claims) => `${b64url(new TextEncoder().encode("{}"))}.${b64url(new TextEncoder().encode(JSON.stringify({
  iss: "https://accounts.google.com", aud: CLIENT, exp: nowS() + 600, email_verified: true, ...claims,
})))}.sig`;
const google = (claims) => async () => new Response(JSON.stringify({ id_token: idToken(claims) }));

describe("where sign-in lands", () => {
  test("only a page of ours", () => {
    expect(safeNext("/pricing/?buy=solo")).toBe("/pricing/?buy=solo");
    for (const bad of ["//evil.com", "https://evil.com", "/\\evil.com", "/api/me", "/signin/", "", null, "x".repeat(400)]) {
      expect(safeNext(bad)).toBe("/account/");
    }
  });
});

describe("email sign-in on the site", () => {
  test("the link signs the browser in once, and lands where it started", async () => {
    const started = await startEmailSignIn(env, { origin: ORIGIN, email: " Ada@Example.com ", next: "/pricing/?buy=household" });
    expect(started).toEqual({ sent: true, email: "ada@example.com", expiresIn: 900, app: false });
    const { to, token, code, mail } = lastEmail();
    expect(to).toBe("ada@example.com");
    expect(code).toBeNull(); // the site gets a link only
    expect(mail.subject).toBe("Sign in to PixelZen");
    expect(mail.kind).toBe("sign_in");

    const done = await verifyEmailLink(env, { token });
    expect(done.next).toBe("/pricing/?buy=household");
    expect(done.app).toBeNull();
    expect(done.account).toEqual({ email: "ada@example.com", name: null, google: false });
    expect(done.cookies[0]).toStartWith(`${WEB_COOKIE}=`);
    expect(done.cookies[0]).toContain("HttpOnly");
    expect(done.cookies[1]).toStartWith(`${WEB_FLAG}=1`);
    expect(done.cookies[1]).not.toContain("HttpOnly");
    const account = await webAccount(env, request("/api/me", { cookie: cookieHeader(done.cookies) }));
    expect(account.email).toBe("ada@example.com");

    await rejects(verifyEmailLink(env, { token }), "expired"); // once only
  });

  test("an old link is refused", async () => {
    await startEmailSignIn(env, { origin: ORIGIN, email: "ada@example.com" });
    const { token } = lastEmail();
    await env.DB.prepare("UPDATE email_logins SET created_at = created_at - 901").run();
    await rejects(verifyEmailLink(env, { token }), "expired");
  });

  test("a bad address or a broken link says so", async () => {
    await rejects(startEmailSignIn(env, { origin: ORIGIN, email: "not-an-email" }), "bad_email");
    await rejects(verifyEmailLink(env, { token: "short" }), "bad_link");
    expect(mails).toHaveLength(0);
  });

  test("an email that couldn't be sent is an error, not a silent success", async () => {
    env.MAIL = { send: async () => ({ ok: false }) };
    env.CF_ACCOUNT_ID = "acc"; env.CF_EMAIL_TOKEN = "tok";
    const realFetch = globalThis.fetch;
    globalThis.fetch = async () => new Response("{}", { status: 500 });
    try {
      await rejects(startEmailSignIn(env, { origin: ORIGIN, email: "ada@example.com" }), "email_failed");
    } finally { globalThis.fetch = realFetch; }
  });
});

describe("email sign-in in the app", () => {
  test("the link, opened on the Mac that asked, hands it a code that works only there", async () => {
    const started = await startEmailSignIn(env, { origin: ORIGIN, email: "ada@example.com", device: dev(1) });
    expect(started.app).toBe(true);
    const { token, code, mail } = lastEmail();
    expect(code).toMatch(/^\d{6}$/);
    expect(mail.subject).toBe(`Your PixelZen sign-in code: ${code.slice(0, 3)} ${code.slice(3)}`);
    const done = await verifyEmailLink(env, { token });
    expect(done.app).toStartWith(`${APP_RETURN}?code=`);
    expect(done.next).toBeNull();
    const appCode = new URL(done.app).searchParams.get("code");
    await rejects(exchangeCode(env, { code: appCode, device: dev(2) }), "other_mac");
    const fresh = await startEmailSignIn(env, { origin: ORIGIN, email: "ada@example.com", device: dev(1) });
    expect(fresh.app).toBe(true);
    const again = new URL((await verifyEmailLink(env, { token: lastEmail().token })).app).searchParams.get("code");
    const { session, account } = await exchangeCode(env, { code: again, device: dev(1) });
    expect(account.email).toBe("ada@example.com");
    expect((await entitlement(env, { session, device: dev(1) })).status).toBe("active");
  });

  test("the 6-digit code works once, on that Mac, even after the link was opened on a phone", async () => {
    await startEmailSignIn(env, { origin: ORIGIN, email: "ada@example.com", device: dev(1) });
    const { token, code } = lastEmail();
    await verifyEmailLink(env, { token }); // opened on a phone: that browser is signed in, the Mac still needs the code
    await rejects(emailCodeSignIn(env, { email: "ada@example.com", code, device: dev(2) }), "expired"); // another Mac
    const { session, account } = await emailCodeSignIn(env, { email: "ADA@example.com", code: `${code.slice(0, 3)} ${code.slice(3)}`, device: dev(1) });
    expect(account.email).toBe("ada@example.com");
    expect((await entitlement(env, { session, device: dev(1) })).status).toBe("active");
    await rejects(emailCodeSignIn(env, { email: "ada@example.com", code, device: dev(1) }), "expired"); // used
  });

  test("five wrong codes and that email's code stops working", async () => {
    await startEmailSignIn(env, { origin: ORIGIN, email: "ada@example.com", device: dev(1) });
    const { code } = lastEmail();
    const wrong = code === "000000" ? "111111" : "000000";
    for (let i = 0; i < 5; i++) await rejects(emailCodeSignIn(env, { email: "ada@example.com", code: wrong, device: dev(1) }), "wrong_code");
    await rejects(emailCodeSignIn(env, { email: "ada@example.com", code, device: dev(1) }), "too_many_tries");
  });
});

describe("one email, one account", () => {
  test("Google and an email link for the same address are the same account, with the same plan", async () => {
    await env.DB.prepare(`INSERT INTO licenses (id, license_key, email, plan, max_devices, updates_until, status, created_at, paid_until)
      VALUES ('lic_g', 'PZ-AAAAA-BBBBB-CCCCC-DDDDD', 'ada@example.com', 'household', 3, ?, 'active', 0, ?)`).bind(nowS() + 300 * DAY, nowS() + 300 * DAY).run();
    // Email link first, in the app.
    await startEmailSignIn(env, { origin: ORIGIN, email: "ada@example.com", device: dev(1) });
    const { session } = await emailCodeSignIn(env, { email: "ada@example.com", code: lastEmail().code, device: dev(1) });
    expect((await entitlement(env, { session, device: dev(1) })).status).toBe("active");
    // Then Google with the same address, on another Mac.
    const url = new URL(await startSignIn(env, { origin: ORIGIN, device: dev(2) }));
    const back = await finishSignIn(env, { origin: ORIGIN, code: "c", state: url.searchParams.get("state") }, google({ sub: "g-1", email: "ada@example.com", name: "Ada" }));
    const exchanged = await exchangeCode(env, { code: new URL(back.location).searchParams.get("code"), device: dev(2) });
    expect(exchanged.account).toEqual({ email: "ada@example.com", name: "Ada", google: true });
    expect((await entitlement(env, { session: exchanged.session, device: dev(2) })).key).toBe("PZ-AAAAA-BBBBB-CCCCC-DDDDD");
    const { n } = await env.DB.prepare("SELECT COUNT(*) AS n FROM accounts").first();
    expect(n).toBe(1);
  });

  test("Google first, then an email link: still one account", async () => {
    const url = new URL(await startSignIn(env, { origin: ORIGIN, device: dev(1) }));
    await finishSignIn(env, { origin: ORIGIN, code: "c", state: url.searchParams.get("state") }, google({ sub: "g-1", email: "Ada@Example.com" }));
    await startEmailSignIn(env, { origin: ORIGIN, email: "ada@example.com" });
    const done = await verifyEmailLink(env, { token: lastEmail().token });
    expect(done.account.google).toBe(true);
    const { n } = await env.DB.prepare("SELECT COUNT(*) AS n FROM accounts").first();
    expect(n).toBe(1);
  });
});

describe("Google sign-in on the site", () => {
  test("comes back to the page it started on, signed in", async () => {
    const url = new URL(await startSignIn(env, { origin: ORIGIN, web: true, next: "/pricing/?buy=solo" }));
    const back = await finishSignIn(env, { origin: ORIGIN, code: "c", state: url.searchParams.get("state") }, google({ sub: "g-1", email: "ada@example.com" }));
    expect(back.location).toBe("/pricing/?buy=solo");
    expect(back.cookies).toHaveLength(2);
    expect((await webAccount(env, request("/", { cookie: cookieHeader(back.cookies) }))).email).toBe("ada@example.com");
  });

  test("cancelled at Google goes back to the site's sign-in page, not the app", async () => {
    const url = new URL(await startSignIn(env, { origin: ORIGIN, web: true, next: "/account/" }));
    const back = await finishSignIn(env, { origin: ORIGIN, error: "access_denied", state: url.searchParams.get("state") });
    expect(back.location).toBe("/signin/?error=cancelled&next=%2Faccount%2F");
  });

  test("the callback endpoint sets both cookies", async () => {
    const url = new URL(await startSignIn(env, { origin: ORIGIN, web: true, next: "/account/" }));
    const realFetch = globalThis.fetch;
    globalThis.fetch = google({ sub: "g-1", email: "ada@example.com" });
    try {
      const res = await callbackEndpoint({ request: request(`/api/auth/google/callback?code=c&state=${url.searchParams.get("state")}`), env });
      expect(res.status).toBe(302);
      expect(res.headers.get("location")).toBe("/account/");
      expect(res.headers.getSetCookie()).toHaveLength(2);
    } finally { globalThis.fetch = realFetch; }
  });
});

describe("the site's endpoints", () => {
  async function signedIn(email = "ada@example.com") {
    await startEmailSignIn(env, { origin: ORIGIN, email });
    const res = await verifyEndpoint({ request: request("/api/auth/email/verify", { method: "POST", body: { token: lastEmail().token } }), env });
    expect(res.status).toBe(200);
    return cookieHeader(res.headers.getSetCookie());
  }

  test("email/start rate-limits each address", async () => {
    for (let i = 0; i < 5; i++) {
      const res = await emailStartEndpoint({ request: request("/api/auth/email/start", { method: "POST", body: { email: "ada@example.com" } }), env });
      expect(res.status).toBe(200);
    }
    const res = await emailStartEndpoint({ request: request("/api/auth/email/start", { method: "POST", body: { email: "ada@example.com" } }), env });
    expect(res.status).toBe(429);
    expect(mails).toHaveLength(5);
  });

  test("a bot that fills the hidden field gets no email", async () => {
    const res = await emailStartEndpoint({ request: request("/api/auth/email/start", { method: "POST", body: { email: "ada@example.com", website: "x" } }), env });
    expect(res.status).toBe(200);
    expect(mails).toHaveLength(0);
  });

  test("/api/me: signed out, then the account and its plan", async () => {
    expect(await (await meEndpoint({ request: request("/api/me"), env })).json()).toEqual({ signedIn: false });
    const stale = await meEndpoint({ request: request("/api/me", { cookie: "pz_session=garbage; pz_in=1" }), env });
    expect(stale.headers.getSetCookie().every((c) => c.includes("Max-Age=0"))).toBe(true);
    const cookie = await signedIn();
    const me = await (await meEndpoint({ request: request("/api/me", { cookie }), env })).json();
    expect(me).toMatchObject({ signedIn: true, account: { email: "ada@example.com" }, plan: { plan: "free", free: true }, macs: [] });
    expect(me.trialAvailable).toBeUndefined();
    const out = await signOutEndpoint({ request: request("/api/auth/signout", { method: "POST", cookie }), env });
    expect(out.headers.getSetCookie()).toHaveLength(2);
  });

  test("a change asked for from another site is refused", async () => {
    const cookie = await signedIn();
    await rejects(requireWebAccount(env, request("/api/me", { method: "POST", cookie, origin: "https://evil.example" })), "bad_origin");
    await rejects(requireWebAccount(env, request("/api/me", { method: "POST" })), "signed_out"); // no cookie: sign in first
  });
});

describe("the emails", () => {
  test("sign-in: the link, and the code only when the app asked", () => {
    const app = signInEmail({ link: "https://pixelzen.app/signin/email/?t=abc", code: "123456" });
    expect(app.html).toContain("123 456");
    expect(app.html).toContain("https://pixelzen.app/signin/email/?t=abc");
    const site = signInEmail({ link: "https://pixelzen.app/signin/email/?t=abc" });
    expect(site.text).not.toMatch(/\d{3} \d{3}/);
  });

});
