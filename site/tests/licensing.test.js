// bun test site/tests: Macs on an account's plan (activation, check-ins, moves), against an in-memory SQLite stand-in
// for D1. Sign-in and the free plan every account gets are in accounts.test.js.
import { describe, test, expect, beforeEach } from "bun:test";
import { Database } from "bun:sqlite";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import {
  generateLicenseKey, normalizeLicenseKey, importVerifyKey, verifyToken, b64encode,
} from "../src/lib/crypto.js";
import { activate, validate, deactivate, paidThrough, licenseSummary, EVERY_UPDATE } from "../src/lib/licensing.js";
import { GRACE_DAYS } from "../src/lib/plans.js";
import { HttpError, network } from "../src/lib/http.js";

// ---- a D1-shaped wrapper over bun:sqlite ----
function d1(db) {
  const stmt = (sql, args = []) => ({
    bind: (...a) => stmt(sql, a),
    first: async () => db.query(sql).get(...args) ?? null,
    all: async () => ({ results: db.query(sql).all(...args) }),
    run: async () => { const r = db.query(sql).run(...args); return { meta: { changes: r.changes } }; },
  });
  return { prepare: (sql) => stmt(sql), batch: async (list) => Promise.all(list.map((s) => s.run())) };
}

const keys = await crypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"]);
const PRIV = b64encode(await crypto.subtle.exportKey("pkcs8", keys.privateKey));
const PUB = b64encode(await crypto.subtle.exportKey("raw", keys.publicKey));
const dev = (n) => n.toString(16).padStart(64, "0");
const DAY = 86400;
const nowS = () => Math.floor(Date.now() / 1000);

function freshDB() {
  const db = new Database(":memory:");
  const dir = join(import.meta.dir, "../migrations");
  for (const file of readdirSync(dir).filter((f) => f.endsWith(".sql")).sort()) db.exec(readFileSync(join(dir, file), "utf8"));
  return d1(db);
}

let env;
beforeEach(() => {
  env = { DB: freshDB(), LICENSE_SIGNING_KEY: PRIV };
});

const MACS = { solo: 1, household: 3, team: 5 };

/** A plan on an account: granted (no subscription) unless `subscription` names one. Runs a year unless told. */
async function plan(name = "solo", { paidUntil = nowS() + 365 * DAY, subscription = null, maxDevices = MACS[name], status = "active" } = {}) {
  const license = {
    id: crypto.randomUUID(), license_key: generateLicenseKey(), email: "ada@example.com", name: "Ada", plan: name,
    max_devices: maxDevices, updates_until: paidUntil ?? 0, status, created_at: nowS(), subscription_id: subscription,
    paid_until: paidUntil,
  };
  await env.DB.prepare(
    `INSERT INTO licenses (id, license_key, email, name, plan, max_devices, updates_until, status, created_at, subscription_id, paid_until)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
  ).bind(license.id, license.license_key, license.email, license.name, license.plan, license.max_devices, license.updates_until,
    license.status, license.created_at, license.subscription_id, license.paid_until).run();
  return license;
}

const reread = (license) => env.DB.prepare("SELECT * FROM licenses WHERE id = ?").bind(license.id).first();
const live = async (license) =>
  (await env.DB.prepare("SELECT COUNT(*) AS n FROM activations WHERE license_id = ? AND deactivated_at IS NULL").bind(license.id).first()).n;

const rejects = async (p, code) => {
  try { await p; } catch (e) { expect(e).toBeInstanceOf(HttpError); expect(e.code).toBe(code); return e; }
  throw new Error(`expected ${code}`);
};

describe("the internal key", () => {
  test("generated keys normalize to themselves", () => {
    for (let i = 0; i < 50; i++) { const k = generateLicenseKey(); expect(normalizeLicenseKey(k)).toBe(k); }
    expect(normalizeLicenseKey("PZ-123")).toBeNull();
    expect(normalizeLicenseKey(42)).toBeNull();
  });
});

describe("activation", () => {
  test("solo: one Mac, a signed token for it, re-activation is idempotent", async () => {
    const license = await plan("solo");
    const a = await activate(env, license, { device: dev(1), deviceName: "Ada's MacBook Pro", appVersion: "1.4.1" });
    const payload = await verifyToken(a.token, await importVerifyKey(PUB));
    expect(payload.dev).toBe(dev(1));
    expect(payload.plan).toBe("solo");
    expect(payload.exp - payload.iat).toBe(60 * DAY);
    // Builds up to 1.4.0 read upd: every plan covers every update.
    expect(payload.upd).toBe(EVERY_UPDATE);
    await activate(env, license, { device: dev(1) });
    expect(await live(license)).toBe(1);
  });

  test("what the app hears about the plan: no key, no updates date", async () => {
    const license = await plan("household");
    const { license: summary } = await activate(env, license, { device: dev(1) });
    expect(summary).toMatchObject({ plan: "household", planName: "Household", maxDevices: 3, free: true });
    expect(summary.keyHint).toBeUndefined();
    expect(summary.updatesUntil).toBeUndefined();
    expect(licenseSummary(license).paidUntil).toBeUndefined();
  });

  test("solo: a second Mac is refused with the device list, then moved with move:true", async () => {
    const license = await plan("solo");
    await activate(env, license, { device: dev(1), deviceName: "Old Mac" });
    const err = await rejects(activate(env, license, { device: dev(2) }), "limit_reached");
    expect(err.devices[0].name).toBe("Old Mac");
    expect(err.message).not.toContain("key");
    await activate(env, license, { device: dev(2), move: true });
    await rejects(validate(env, { key: license.license_key, device: dev(1) }), "deactivated");
    expect((await validate(env, { key: license.license_key, device: dev(2) })).token).toBeTruthy();
  });

  test("moves are limited per year", async () => {
    const license = await plan("solo");
    await activate(env, license, { device: dev(0) });
    for (let i = 1; i <= 3; i++) await activate(env, license, { device: dev(i), move: true });
    await rejects(activate(env, license, { device: dev(9), move: true }), "too_many_moves");
  });

  test("household: three Macs, turning one off frees its slot", async () => {
    const license = await plan("household");
    for (let i = 1; i <= 3; i++) await activate(env, license, { device: dev(i) });
    await rejects(activate(env, license, { device: dev(4) }), "limit_reached");
    expect((await deactivate(env, { key: license.license_key, device: dev(2) })).freed).toBe(true);
    expect((await deactivate(env, { key: license.license_key, device: dev(2) })).freed).toBe(false);
    await activate(env, license, { device: dev(4) });
    expect(await live(license)).toBe(3);
  });

  test("Macs unseen for 90 days free their slot", async () => {
    const license = await plan("solo");
    await activate(env, license, { device: dev(1) });
    await env.DB.prepare("UPDATE activations SET last_seen_at = 0").run();
    await activate(env, license, { device: dev(2) });
  });

  test("two Macs activating a one-Mac plan at the same moment: only one gets it", async () => {
    const license = await plan("solo");
    const tries = await Promise.allSettled([1, 2].map((n) => activate(env, license, { device: dev(n) })));
    expect(tries.filter((t) => t.status === "fulfilled")).toHaveLength(1);
    expect(tries.find((t) => t.status === "rejected").reason.code).toBe("limit_reached");
    expect(await live(license)).toBe(1);
  });

  test("the same Mac activating twice at once is one activation", async () => {
    const license = await plan("household");
    const both = await Promise.all([1, 1].map((n) => activate(env, license, { device: dev(n) })));
    expect(both.every((b) => b.token)).toBe(true);
    expect(await live(license)).toBe(1);
  });

  test("a bad device id is refused clearly", async () => {
    await rejects(activate(env, await plan("solo"), { device: "raw-uuid" }), "bad_device");
  });
});

describe("check-ins", () => {
  test("a check-in renews the token and records the version", async () => {
    const license = await plan("household");
    await activate(env, license, { device: dev(1), appVersion: "1.4.0" });
    const { token } = await validate(env, { key: license.license_key.toLowerCase(), device: dev(1), appVersion: "1.4.1" });
    expect((await verifyToken(token, await importVerifyKey(PUB))).upd).toBe(EVERY_UPDATE);
    const row = await env.DB.prepare("SELECT app_version FROM activations WHERE license_id = ?").bind(license.id).first();
    expect(row.app_version).toBe("1.4.1");
  });

  test("an unknown or malformed key is signed out, which the app treats as a problem on our side", async () => {
    await rejects(validate(env, { key: generateLicenseKey(), device: dev(1) }), "signed_out");
    await rejects(validate(env, { key: "nope", device: dev(1) }), "signed_out");
    await rejects(deactivate(env, { key: "nope", device: dev(1) }), "signed_out");
  });

  test("a granted plan works to its end and stops there, with no grace", async () => {
    const t = nowS();
    const license = await plan("household", { paidUntil: t + 10 * DAY });
    expect(paidThrough(license)).toBe(t + 10 * DAY + GRACE_DAYS * DAY);
    const { expiresAt } = await activate(env, license, { device: dev(1) });
    expect(expiresAt).toBe(t + 10 * DAY + GRACE_DAYS * DAY);
    await env.DB.prepare("UPDATE licenses SET paid_until = ? WHERE id = ?").bind(t - 4 * DAY, license.id).run();
    await rejects(validate(env, { key: license.license_key, device: dev(1) }), "lapsed");
  });

  test("a key nobody moved to an account (no paid_until) no longer works", async () => {
    const license = await plan("solo", { paidUntil: null });
    expect(paidThrough(license)).toBe(0);
    await rejects(activate(env, license, { device: dev(1) }), "lapsed");
  });

  test("a revoked plan says so", async () => {
    const license = await plan("solo");
    await activate(env, license, { device: dev(1) });
    await env.DB.prepare("UPDATE licenses SET status = 'revoked' WHERE id = ?").bind(license.id).run();
    const err = await rejects(validate(env, { key: license.license_key, device: dev(1) }), "revoked");
    expect(err.message).not.toContain("license");
  });
});

describe("retiring keys (migration 0009)", () => {
  test("a working key becomes a granted plan that ends when its updates would have", async () => {
    const db = new Database(":memory:");
    const dir = join(import.meta.dir, "../migrations");
    const files = readdirSync(dir).filter((f) => f.endsWith(".sql")).sort();
    for (const file of files.filter((f) => f < "0009")) db.exec(readFileSync(join(dir, file), "utf8"));
    const insert = db.query(`INSERT INTO licenses (id, license_key, email, plan, max_devices, updates_until, status, created_at, subscription_id, paid_until)
      VALUES (?, ?, 'a@b.co', 'household', 3, ?, ?, 0, ?, ?)`);
    insert.run("key", generateLicenseKey(), 2111045083, "active", null, null);
    insert.run("refunded", generateLicenseKey(), 2111045083, "revoked", null, null);
    insert.run("sub", generateLicenseKey(), 1, "active", "sub_1", 1234);
    for (const file of files.filter((f) => f >= "0009" && f < "0012")) db.exec(readFileSync(join(dir, file), "utf8"));
    const rows = Object.fromEntries(db.query("SELECT id, paid_until FROM licenses").all().map((r) => [r.id, r.paid_until]));
    expect(rows).toEqual({ key: 2111045083, refunded: null, sub: 1234 });
    expect(db.query("SELECT name FROM sqlite_master WHERE name = 'download_codes'").get()).toBeNull();
  });
});

describe("going free (migration 0012)", () => {
  test("every plan becomes a free plan that never ends, with room for 10 Macs; ended and refunded ones work again", async () => {
    const db = new Database(":memory:");
    const dir = join(import.meta.dir, "../migrations");
    const files = readdirSync(dir).filter((f) => f.endsWith(".sql")).sort();
    for (const file of files.filter((f) => f < "0012")) db.exec(readFileSync(join(dir, file), "utf8"));
    const insert = db.query(`INSERT INTO licenses (id, license_key, email, plan, max_devices, updates_until, status, created_at, subscription_id, paid_until, ends_at)
      VALUES (?, ?, 'a@b.co', ?, ?, 0, ?, 0, ?, ?, ?)`);
    const t = nowS();
    insert.run("solo", generateLicenseKey(), "solo", 1, "active", "sub_1", t + 300 * DAY, null);
    insert.run("cancelled", generateLicenseKey(), "household", 3, "active", "sub_2", t + 9 * DAY, t + 9 * DAY);
    insert.run("lapsed", generateLicenseKey(), "solo", 1, "lapsed", "sub_3", t - 40 * DAY, null);
    insert.run("refunded", generateLicenseKey(), "team", 25, "revoked", "sub_4", t + 100 * DAY, null);
    for (const file of files.filter((f) => f >= "0012")) db.exec(readFileSync(join(dir, file), "utf8"));
    for (const row of db.query("SELECT * FROM licenses").all()) {
      expect(row).toMatchObject({ plan: "free", status: "active", paid_until: EVERY_UPDATE, ends_at: null });
      expect(row.max_devices).toBe(row.id === "refunded" ? 25 : 10);
      expect(paidThrough(row)).toBeGreaterThan(t + 50 * 365 * DAY);
    }
  });
});

test("the network an address is in", () => {
  expect(network("203.0.113.7")).toBe("203.0.113.7");
  expect(network("2001:DB8:12:a0:1:2:3:4")).toBe("2001:db8:12:a0");
  expect(network("2001:db8::5")).toBe("2001:db8:0:0");
  expect(network("2001:db8:0000:0000::5")).toBe(network("2001:db8::5"));
  expect(network("::1")).toBe("0:0:0:0");
  expect(network(undefined)).toBe("");
});
