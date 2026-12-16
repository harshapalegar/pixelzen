// bun test site/tests: every way someone signs in to and uses PixelZen, end to end through the real HTTP handlers, with a
// fake Google token endpoint standing in for the network. PixelZen is free: every account gets a plan on its first
// sign-in, and a plan from before it went free (migration 0012) carries on.
import { describe, test, expect, beforeEach, afterEach } from "bun:test";
import { Database } from "bun:sqlite";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { b64encode, b64url, importVerifyKey, verifyToken, sha256Hex, hmacToken, generateLicenseKey } from "../src/lib/crypto.js";
import { TOKEN_TTL_DAYS, FOREVER, FREE_MAX_DEVICES } from "../src/lib/plans.js";

import { onRequestPost as validateEndpoint } from "../functions/api/license/validate.js";
import { onRequestPost as deactivateEndpoint } from "../functions/api/license/deactivate.js";
import { onRequestGet as startEndpoint } from "../functions/api/auth/google/start.js";
import { onRequestGet as callbackEndpoint } from "../functions/api/auth/google/callback.js";
import { onRequestPost as exchangeEndpoint } from "../functions/api/auth/exchange.js";
import { onRequestPost as entitlementEndpoint } from "../functions/api/account/entitlement.js";

// ---------- D1 over bun:sqlite ----------
function d1(db) {
  const stmt = (sql, args = []) => ({
    bind: (...a) => stmt(sql, a),
    first: async () => db.query(sql).get(...args) ?? null,
    all: async () => ({ results: db.query(sql).all(...args) }),
    run: async () => { const r = db.query(sql).run(...args); return { meta: { changes: r.changes } }; },
  });
  return { prepare: (sql) => stmt(sql), batch: async (list) => { const out = []; for (const s of list) out.push(await s.run()); return out; } };
}
function freshDB() {
  const db = new Database(":memory:");
  const dir = join(import.meta.dir, "../migrations");
  for (const f of readdirSync(dir).filter((f) => f.endsWith(".sql")).sort()) db.exec(readFileSync(join(dir, f), "utf8"));
  return d1(db);
}

const keys = await crypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"]);
const PRIV = b64encode(await crypto.subtle.exportKey("pkcs8", keys.privateKey));
const PUB = await importVerifyKey(b64encode(await crypto.subtle.exportKey("raw", keys.publicKey)));
const CLIENT = "client-1.apps.googleusercontent.com";
const SITE = "https://pixelzen.app";
const PREVIEW = "https://preview.pixelzen.app";
const DAY = 86400;
const nowS = () => Math.floor(Date.now() / 1000);
const mac = (n) => n.toString(16).padStart(64, "0");

// ---------- fake Google ----------
let google; // what the fake Google answers
const realFetch = globalThis.fetch;
let env;
let ipCounter = 0;

function resetFakes() {
  google = { identity: null, status: 200, raw: null };
  globalThis.fetch = async (url, init = {}) => {
    const u = new URL(String(url));
    if (u.href === "https://oauth2.googleapis.com/token") {
      if (google.status !== 200) return Response.json({ error: "invalid_grant" }, { status: google.status });
      return Response.json({ id_token: google.raw ?? idToken(google.identity) });
    }
    throw new Error(`unexpected fetch ${u.href}`);
  };
}

const idToken = (identity) => {
  const part = (o) => b64url(new TextEncoder().encode(JSON.stringify(o)));
  return `${part({ alg: "RS256" })}.${part({
    iss: "https://accounts.google.com", aud: CLIENT, exp: nowS() + 600, email_verified: true, ...identity,
  })}.sig`;
};

beforeEach(() => {
  resetFakes();
  env = {
    DB: freshDB(), LICENSE_SIGNING_KEY: PRIV, GOOGLE_CLIENT_ID: CLIENT, GOOGLE_CLIENT_SECRET: "secret",
  };
  ipCounter++;
});
afterEach(() => { globalThis.fetch = realFetch; });

// ---------- HTTP helpers ----------
const ctx = (request) => ({ request, env, waitUntil: () => {} });
const ip = () => `203.0.113.${ipCounter % 250}`;
async function post(handler, path, body, { from = ip() } = {}) {
  const res = await handler(ctx(new Request(`${SITE}${path}`, {
    method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": from }, body: JSON.stringify(body),
  })));
  return { status: res.status, body: await res.json() };
}
async function get(handler, url, { from = ip() } = {}) {
  const res = await handler(ctx(new Request(url, { headers: { "cf-connecting-ip": from } })));
  return { status: res.status, location: res.headers.get("location"), body: res.status >= 400 ? await res.json() : null };
}

const one = (sql, ...a) => env.DB.prepare(sql).bind(...a).first();
const tokenOf = (raw) => verifyToken(raw, PUB);

// ---------- journeys ----------

/**
 * A plan from before PixelZen went free, as migration 0012 left it (free, never ends), waiting under its owner's email
 * until they sign in.
 */
async function grant({ plan = "free", email = "Ada@Example.com", paidUntil = FOREVER, status = "active", maxDevices = FREE_MAX_DEVICES } = {}) {
  const license = { id: crypto.randomUUID(), license_key: generateLicenseKey(), email, plan, max_devices: maxDevices };
  await env.DB.prepare(`INSERT INTO licenses (id, license_key, email, name, plan, max_devices, updates_until, status, created_at, paid_until)
    VALUES (?, ?, ?, 'Ada', ?, ?, ?, ?, ?, ?)`).bind(license.id, license.license_key, email, plan, license.max_devices, paidUntil ?? 0,
    status, nowS(), paidUntil).run();
  return license;
}

/** Google sign-in on `device`, as the app does it: start → Google → callback → exchange. Returns the session. */
async function signIn({ device = mac(1), sub = "g-ada", email = "ada@example.com", name = "Ada" } = {}) {
  const start = await get(startEndpoint, `${SITE}/api/auth/google/start?device=${device}`);
  expect(start.status).toBe(302);
  const state = new URL(start.location).searchParams.get("state");
  google.identity = { sub, email, name };
  const back = await get(callbackEndpoint, `${SITE}/api/auth/google/callback?code=g-code&state=${state}`);
  const url = new URL(back.location);
  expect(url.protocol).toBe("pixelzen:");
  const code = url.searchParams.get("code");
  expect(code).toBeTruthy();
  const ex = await post(exchangeEndpoint, "/api/auth/exchange", { code, device });
  expect(ex.status).toBe(200);
  return ex.body.session;
}

const entitle = (session, device = mac(1), extra = {}) =>
  post(entitlementEndpoint, "/api/account/entitlement", { session, device, deviceName: `Mac ${device.slice(-2)}`, appVersion: "1.4.0", ...extra });
const validateKey = (key, device = mac(1)) => post(validateEndpoint, "/api/license/validate", { key, device, appVersion: "1.4.0" });

// =====================================================================================================================
// =====================================================================================================================
describe("free plans, end to end", () => {
  test("a new person signs in with Google: a free plan, this Mac on it, check-ins keep it going", async () => {
    const session = await signIn();
    const ent = await entitle(session);
    expect(ent.status).toBe(200);
    expect(ent.body).toMatchObject({ status: "active" });
    expect(ent.body.license).toMatchObject({ plan: "free", maxDevices: FREE_MAX_DEVICES, free: true });
    const t = await tokenOf(ent.body.token);
    expect(t.exp).toBeGreaterThan(nowS() + (TOKEN_TTL_DAYS - 1) * DAY);
    expect((await validateKey(ent.body.key)).status).toBe(200);
  });

  test("a plan from before PixelZen went free joins the account (email in another case) and this Mac runs on it", async () => {
    const granted = await grant({ email: "Ada@Example.COM" });
    const ent = await entitle(await signIn({ email: "ada@example.com" }));
    expect(ent.body).toMatchObject({ status: "active", key: granted.license_key });
    expect((await one("SELECT COUNT(*) AS n FROM licenses")).n).toBe(1);
    expect((await one("SELECT account_id FROM licenses")).account_id).toBeTruthy();
  });

  test("signing in again on the same Mac is the same activation", async () => {
    const s1 = await signIn({ device: mac(1) });
    const first = await entitle(s1, mac(1));
    const again = await entitle(await signIn({ device: mac(1) }), mac(1));
    expect(again.body.key).toBe(first.body.key);
    expect((await one("SELECT COUNT(*) AS n FROM activations WHERE deactivated_at IS NULL")).n).toBe(1);
  });

  test("a different email is a different account, with its own free plan", async () => {
    const ada = await entitle(await signIn({ device: mac(1) }), mac(1));
    const work = await entitle(await signIn({ device: mac(1), sub: "g-other", email: "work@corp.com" }), mac(1));
    expect(work.body.status).toBe("active");
    expect(work.body.key).not.toBe(ada.body.key);
  });

  test("turning a Mac off frees it; signing in again brings it back", async () => {
    const session = await signIn();
    const ent = await entitle(session);
    expect((await post(deactivateEndpoint, "/api/license/deactivate", { key: ent.body.key, device: mac(1) })).body.freed).toBe(true);
    expect((await validateKey(ent.body.key)).body.error).toBe("deactivated");
    expect((await entitle(session)).body.status).toBe("active");
  });

  test("a revoked plan stops its Macs, and signing in again gives a fresh free plan", async () => {
    const granted = await grant();
    await entitle(await signIn(), mac(1));
    await env.DB.prepare("UPDATE licenses SET status = 'revoked', revoked_reason = 'abuse' WHERE id = ?").bind(granted.id).run();
    expect((await validateKey(granted.license_key)).body.error).toBe("revoked");
    const fresh = await entitle(await signIn(), mac(1));
    expect(fresh.body.status).toBe("active");
    expect(fresh.body.key).not.toBe(granted.license_key);
  });

  test("the payment endpoints are gone", async () => {
    for (const file of ["account/subscribe.js", "account/manage.js", "webhooks/dodo.js", "cron/reminders.js"]) {
      expect(() => readFileSync(join(import.meta.dir, "../functions/api", file))).toThrow();
    }
  });
});

// =====================================================================================================================
describe("Google sign-in", () => {
  test("start sends the browser to Google with PKCE, the callback on this origin, and only a hash of the state kept", async () => {
    const res = await get(startEndpoint, `${SITE}/api/auth/google/start?device=${mac(1)}`);
    const url = new URL(res.location);
    expect(url.origin + url.pathname).toBe("https://accounts.google.com/o/oauth2/v2/auth");
    const q = url.searchParams;
    expect(q.get("client_id")).toBe(CLIENT);
    expect(q.get("redirect_uri")).toBe(`${SITE}/api/auth/google/callback`);
    expect(q.get("response_type")).toBe("code");
    expect(q.get("scope")).toBe("openid email profile");
    expect(q.get("code_challenge_method")).toBe("S256");
    expect(q.get("code_challenge")).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(q.get("prompt")).toBe("select_account");
    const state = q.get("state");
    expect(await one("SELECT 1 AS n FROM auth_states WHERE state_hash = ?", state)).toBeNull();
    expect(await one("SELECT device_hash FROM auth_states WHERE state_hash = ?", await sha256Hex(state))).toEqual({ device_hash: mac(1) });
    const preview = new URL((await get(startEndpoint, `${PREVIEW}/api/auth/google/start?device=${mac(1)}`)).location);
    expect(preview.searchParams.get("redirect_uri")).toBe(`${PREVIEW}/api/auth/google/callback`);
  });

  test("the code Google's token call gets is the verifier for the challenge it was sent", async () => {
    const start = new URL((await get(startEndpoint, `${SITE}/api/auth/google/start?device=${mac(1)}`)).location);
    let sent;
    const fake = globalThis.fetch;
    globalThis.fetch = async (url, init) => { if (String(url).includes("oauth2")) sent = Object.fromEntries(new URLSearchParams(init.body)); return fake(url, init); };
    google.identity = { sub: "g", email: "a@b.co" };
    await get(callbackEndpoint, `${SITE}/api/auth/google/callback?code=abc&state=${start.searchParams.get("state")}`);
    const challenge = b64url(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(sent.code_verifier)));
    expect(challenge).toBe(start.searchParams.get("code_challenge"));
    expect(sent).toMatchObject({ code: "abc", grant_type: "authorization_code", client_secret: "secret", redirect_uri: `${SITE}/api/auth/google/callback` });
  });

  test("no device on start: its code works on whichever Mac trades it", async () => {
    const start = new URL((await get(startEndpoint, `${SITE}/api/auth/google/start?device=nonsense`)).location);
    google.identity = { sub: "g", email: "a@b.co" };
    const back = new URL((await get(callbackEndpoint, `${SITE}/api/auth/google/callback?code=c&state=${start.searchParams.get("state")}`)).location);
    expect((await post(exchangeEndpoint, "/api/auth/exchange", { code: back.searchParams.get("code"), device: mac(5) })).status).toBe(200);
  });

  const callback = async (query) => new URL((await get(callbackEndpoint, `${SITE}/api/auth/google/callback?${query}`)).location);
  const freshState = async () => new URL((await get(startEndpoint, `${SITE}/api/auth/google/start?device=${mac(1)}`)).location).searchParams.get("state");

  test("callback errors all go back to the app, never anywhere else", async () => {
    expect((await callback("")).href).toBe("pixelzen://signed-in?error=bad_request");
    expect((await callback("code=x&state=unknown")).href).toBe("pixelzen://signed-in?error=expired");
    expect((await callback("error=access_denied")).href).toBe("pixelzen://signed-in?error=cancelled");
    expect((await callback("error=server_error")).href).toBe("pixelzen://signed-in?error=google");
    // A state that sat 10 minutes.
    const old = await freshState();
    await env.DB.prepare("UPDATE auth_states SET created_at = created_at - 601").run();
    expect((await callback(`code=x&state=${old}`)).searchParams.get("error")).toBe("expired");
    // Replayed.
    const s = await freshState();
    google.identity = { sub: "g", email: "a@b.co" };
    expect((await callback(`code=x&state=${s}`)).searchParams.get("code")).toBeTruthy();
    expect((await callback(`code=x&state=${s}`)).searchParams.get("error")).toBe("expired");
  });

  test("Google refusing the code, a token for another app, an unverified email", async () => {
    google.status = 400;
    expect((await callback(`code=x&state=${await freshState()}`)).searchParams.get("error")).toBe("google_unavailable");
    google.status = 200;
    google.raw = idToken({ sub: "g", email: "a@b.co", aud: "someone-else" });
    expect((await callback(`code=x&state=${await freshState()}`)).searchParams.get("error")).toBe("bad_google");
    google.raw = idToken({ sub: "g", email: "a@b.co", iss: "https://evil.example" });
    expect((await callback(`code=x&state=${await freshState()}`)).searchParams.get("error")).toBe("bad_google");
    google.raw = idToken({ sub: "g", email: "a@b.co", exp: nowS() - 5 });
    expect((await callback(`code=x&state=${await freshState()}`)).searchParams.get("error")).toBe("bad_google");
    google.raw = idToken({ sub: "g", email: "a@b.co", email_verified: false });
    expect((await callback(`code=x&state=${await freshState()}`)).searchParams.get("error")).toBe("unverified_email");
    google.raw = "not-a-jwt";
    expect((await callback(`code=x&state=${await freshState()}`)).searchParams.get("error")).toBe("bad_google");
    expect((await one("SELECT COUNT(*) AS n FROM accounts")).n).toBe(0);
  });

  test("the app's code: once, within 10 minutes, on the Mac that started", async () => {
    const s = await freshState();
    google.identity = { sub: "g", email: "a@b.co" };
    const code = (await callback(`code=x&state=${s}`)).searchParams.get("code");
    expect((await post(exchangeEndpoint, "/api/auth/exchange", { code, device: mac(2) })).body.error).toBe("other_mac");
    expect((await post(exchangeEndpoint, "/api/auth/exchange", { code: "short", device: mac(1) })).body.error).toBe("bad_code");
    expect((await post(exchangeEndpoint, "/api/auth/exchange", { code, device: "x" })).body.error).toBe("bad_device");
    expect((await post(exchangeEndpoint, "/api/auth/exchange", { code, device: mac(1) })).status).toBe(410); // spent by the other_mac try
    const s2 = await freshState();
    const code2 = (await callback(`code=x&state=${s2}`)).searchParams.get("code");
    await env.DB.prepare("UPDATE auth_codes SET created_at = created_at - 601").run();
    expect((await post(exchangeEndpoint, "/api/auth/exchange", { code: code2, device: mac(1) })).status).toBe(410);
    const s3 = await freshState();
    const code3 = (await callback(`code=x&state=${s3}`)).searchParams.get("code");
    expect((await post(exchangeEndpoint, "/api/auth/exchange", { code: code3, device: mac(1) })).status).toBe(200);
    expect((await post(exchangeEndpoint, "/api/auth/exchange", { code: code3, device: mac(1) })).status).toBe(410);
  });

  test("same Google person, new email: one account, email updated, plans under the new email join it", async () => {
    await signIn({ sub: "g-1", email: "old@example.com" });
    await grant({ email: "new@example.com" });
    const session = await signIn({ sub: "g-1", email: "new@example.com" });
    expect((await one("SELECT COUNT(*) AS n FROM accounts")).n).toBe(1);
    expect((await one("SELECT email FROM accounts")).email).toBe("new@example.com");
    expect((await entitle(session)).body.status).toBe("active");
  });

  test("sessions: forged, for another Mac, expired, or for a deleted account are signed out", async () => {
    const session = await signIn();
    expect((await entitle(session + "x")).body.error).toBe("signed_out");
    expect((await entitle(session, mac(2))).body.error).toBe("signed_out");
    expect((await entitle("garbage")).body.error).toBe("signed_out");
    const acc = await one("SELECT id FROM accounts");
    const expired = await hmacToken(`account:v1:${PRIV}`, { acc: acc.id, dev: mac(1), exp: nowS() - 1 });
    expect((await entitle(expired)).status).toBe(401);
    const otherKey = await hmacToken("account:v1:not-the-key", { acc: acc.id, dev: mac(1), exp: nowS() + 99 });
    expect((await entitle(otherKey)).status).toBe(401);
    await env.DB.prepare("DELETE FROM accounts").run();
    expect((await entitle(session)).status).toBe(401);
  });

  test("60 sign-ins an hour from one network, then slow down; another network is unaffected", async () => {
    for (let i = 0; i < 60; i++) expect((await get(startEndpoint, `${SITE}/api/auth/google/start`, { from: "198.51.100.1" })).status).toBe(302);
    expect((await get(startEndpoint, `${SITE}/api/auth/google/start`, { from: "198.51.100.1" })).status).toBe(429);
    expect((await get(startEndpoint, `${SITE}/api/auth/google/start`, { from: "198.51.100.2" })).status).toBe(302);
  });

  test("not configured: start says so instead of sending anyone to a broken Google page", async () => {
    delete env.GOOGLE_CLIENT_SECRET;
    const res = await get(startEndpoint, `${SITE}/api/auth/google/start`);
    expect(res.status).toBe(503);
    expect(res.body.error).toBe("signin_offline");
  });
});

// =====================================================================================================================
// =====================================================================================================================
// =====================================================================================================================
