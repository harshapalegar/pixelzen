// bun test site/tests: Google sign-in and entitlement (the free plan every account gets), against SQLite standing in
// for D1.
import { describe, test, expect, beforeEach } from "bun:test";
import { Database } from "bun:sqlite";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { b64encode, b64url, importVerifyKey, verifyToken } from "../src/lib/crypto.js";
import { startSignIn, finishSignIn, exchangeCode, entitlement, accountOverview, readIdToken, APP_RETURN } from "../src/lib/accounts.js";
import { validate } from "../src/lib/licensing.js";
import { HttpError } from "../src/lib/http.js";
import { FOREVER, FREE_MAX_DEVICES } from "../src/lib/plans.js";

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
const PUB = b64encode(await crypto.subtle.exportKey("raw", keys.publicKey));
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

let env;
beforeEach(() => {
  env = { DB: freshDB(), LICENSE_SIGNING_KEY: PRIV, GOOGLE_CLIENT_ID: CLIENT, GOOGLE_CLIENT_SECRET: "shh" };
});

const idToken = (claims) => `${b64url(new TextEncoder().encode("{}"))}.${b64url(new TextEncoder().encode(JSON.stringify({
  iss: "https://accounts.google.com", aud: CLIENT, exp: nowS() + 600, email_verified: true, ...claims,
})))}.sig`;

const rejects = async (p, code) => {
  try { await p; } catch (e) { expect(e).toBeInstanceOf(HttpError); expect(e.code).toBe(code); return e; }
  throw new Error(`expected ${code}`);
};

/** Signs in through Google (faked) on `device`; returns the session. */
async function signIn({ device = dev(1), sub = "g-1", email = "Ada@Example.com", name = "Ada" } = {}) {
  const google = new URL(await startSignIn(env, { origin: ORIGIN, device }));
  expect(google.searchParams.get("code_challenge_method")).toBe("S256");
  expect(google.searchParams.get("redirect_uri")).toBe(`${ORIGIN}/api/auth/google/callback`);
  let sent;
  const fakeFetch = async (url, init) => {
    sent = Object.fromEntries(new URLSearchParams(init.body));
    return new Response(JSON.stringify({ id_token: idToken({ sub, email, name }) }), { status: 200 });
  };
  const back = new URL((await finishSignIn(env, { origin: ORIGIN, code: "google-code", state: google.searchParams.get("state") }, fakeFetch)).location);
  expect(back.protocol).toBe("pixelzen:");
  expect(sent.code_verifier).toBeTruthy();
  const { session, account } = await exchangeCode(env, { code: back.searchParams.get("code"), device });
  expect(account.email).toBe(email.toLowerCase());
  return session;
}

describe("Google sign-in", () => {
  test("ID token checks", () => {
    expect(readIdToken(env, idToken({ sub: "s", email: "A@B.co" })).email).toBe("a@b.co");
    expect(() => readIdToken(env, idToken({ sub: "s", email: "a@b.co", aud: "other" }))).toThrow();
    expect(() => readIdToken(env, idToken({ sub: "s", email: "a@b.co", iss: "https://evil" }))).toThrow();
    expect(() => readIdToken(env, idToken({ sub: "s", email: "a@b.co", exp: nowS() - 1 }))).toThrow();
    expect(() => readIdToken(env, idToken({ sub: "s", email: "a@b.co", email_verified: false }))).toThrow();
  });

  test("the code works once, only on the Mac that signed in", async () => {
    const google = new URL(await startSignIn(env, { origin: ORIGIN, device: dev(1) }));
    const fakeFetch = async () => new Response(JSON.stringify({ id_token: idToken({ sub: "g", email: "a@b.co" }) }));
    const back = new URL((await finishSignIn(env, { origin: ORIGIN, code: "c", state: google.searchParams.get("state") }, fakeFetch)).location);
    const code = back.searchParams.get("code");
    await rejects(exchangeCode(env, { code, device: dev(2) }), "other_mac");
    // A state can't be replayed either.
    const again = (await finishSignIn(env, { origin: ORIGIN, code: "c", state: google.searchParams.get("state") }, fakeFetch)).location;
    expect(again).toBe(`${APP_RETURN}?error=expired`);
  });

  test("cancelled at Google goes back to the app", async () => {
    expect((await finishSignIn(env, { origin: ORIGIN, error: "access_denied" })).location).toBe(`${APP_RETURN}?error=cancelled`);
  });

  test("a session is bound to its Mac", async () => {
    const session = await signIn();
    await rejects(entitlement(env, { session, device: dev(9) }), "signed_out");
  });
});

describe("entitlement: PixelZen is free", () => {
  test("a new account gets a free plan on its first sign-in, and this Mac runs on it", async () => {
    const session = await signIn();
    const res = await entitlement(env, { session, device: dev(1), deviceName: "Ada's Mac", appVersion: "1.5.0" });
    expect(res).toMatchObject({ status: "active", account: { email: "ada@example.com" } });
    expect(res.license).toMatchObject({ plan: "free", planName: "Free", maxDevices: FREE_MAX_DEVICES, free: true });
    expect(res.trialAvailable).toBeUndefined();
    expect(res.subscription).toBeUndefined();
    const payload = await verifyToken(res.token, await importVerifyKey(PUB));
    expect(payload).toMatchObject({ plan: "free", dev: dev(1), email: "ada@example.com" });
    // Good for the usual 60 days offline, and the check-in keeps it going.
    expect(payload.exp).toBeGreaterThan(nowS() + 59 * DAY);
    const again = await validate(env, { key: res.key, device: dev(1) });
    expect(again.token).toBeTruthy();
  });

  test("one plan per account, however many Macs sign in, or sign in at once", async () => {
    const session1 = await signIn({ device: dev(1) });
    const session2 = await signIn({ device: dev(2) });
    const [a, b] = await Promise.all([
      entitlement(env, { session: session1, device: dev(1) }),
      entitlement(env, { session: session2, device: dev(2) }),
    ]);
    expect(a.key).toBe(b.key);
    const { n } = await env.DB.prepare("SELECT COUNT(*) AS n FROM licenses").first();
    expect(n).toBe(1);
    const row = await env.DB.prepare("SELECT * FROM licenses").first();
    expect(row).toMatchObject({ plan: "free", paid_until: FOREVER, status: "active", subscription_id: null });
  });

  test("signing in again on the same Mac is the same activation", async () => {
    const session = await signIn();
    const first = await entitlement(env, { session, device: dev(1) });
    const second = await entitlement(env, { session, device: dev(1) });
    expect(second.key).toBe(first.key);
    const { n } = await env.DB.prepare("SELECT COUNT(*) AS n FROM activations WHERE deactivated_at IS NULL").first();
    expect(n).toBe(1);
  });

  test("a plan made for the same email before PixelZen went free is the one it signs in to", async () => {
    await env.DB.prepare(`INSERT INTO licenses (id, license_key, email, plan, max_devices, updates_until, status, created_at, paid_until)
      VALUES ('lic_old', 'PZ-AAAAA-BBBBB-CCCCC-DDDDD', 'ada@example.com', 'free', 10, ?, 'active', 0, ?)`).bind(FOREVER, FOREVER).run();
    const session = await signIn();
    const res = await entitlement(env, { session, device: dev(1) });
    expect(res.key).toBe("PZ-AAAAA-BBBBB-CCCCC-DDDDD");
    expect((await verifyToken(res.token, await importVerifyKey(PUB))).lic).toBe("lic_old");
  });

  test("a revoked plan isn't used: the account gets a fresh free one", async () => {
    await env.DB.prepare(`INSERT INTO licenses (id, license_key, email, plan, max_devices, updates_until, status, created_at, paid_until)
      VALUES ('lic_bad', 'PZ-AAAAA-BBBBB-CCCCC-DDDDD', 'ada@example.com', 'free', 10, ?, 'revoked', 0, ?)`).bind(FOREVER, FOREVER).run();
    const session = await signIn();
    const res = await entitlement(env, { session, device: dev(1) });
    expect(res.status).toBe("active");
    expect(res.key).not.toBe("PZ-AAAAA-BBBBB-CCCCC-DDDDD");
  });

  test("past the Mac limit: refused with the Macs listed, then moved", async () => {
    const session = await signIn({ device: dev(100) });
    for (let i = 0; i < FREE_MAX_DEVICES; i++) {
      const s = await signIn({ device: dev(i + 1) });
      await entitlement(env, { session: s, device: dev(i + 1) });
    }
    const err = await rejects(entitlement(env, { session, device: dev(100) }), "limit_reached");
    expect(err.devices).toHaveLength(FREE_MAX_DEVICES);
    expect((await entitlement(env, { session, device: dev(100), move: true })).status).toBe("active");
  });

  test("the account page shows the free plan and its Macs", async () => {
    const session = await signIn();
    await entitlement(env, { session, device: dev(1), deviceName: "Ada's Mac" });
    const account = await env.DB.prepare("SELECT * FROM accounts").first();
    const overview = await accountOverview(env, account);
    expect(overview.plan).toMatchObject({ plan: "free", free: true });
    expect(overview.macs.map((m) => m.name)).toEqual(["Ada's Mac"]);
    expect(overview.subscription).toBeUndefined();
  });
});
