// bun test site/tests: what people.pixelzen.app reads (migrations/0010_people.sql, src/lib/people-log.js).
import { test, expect, beforeEach } from "bun:test";
import { Database } from "bun:sqlite";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { b64encode, generateLicenseKey } from "../src/lib/crypto.js";
import { activate, validate } from "../src/lib/licensing.js";
import { handle, HttpError } from "../src/lib/http.js";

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
const dev = (n) => n.toString(16).padStart(64, "0");

let env, raw;
beforeEach(() => {
  raw = new Database(":memory:");
  const dir = join(import.meta.dir, "../migrations");
  for (const f of readdirSync(dir).filter((f) => f.endsWith(".sql")).sort()) raw.exec(readFileSync(join(dir, f), "utf8"));
  env = { DB: d1(raw), LICENSE_SIGNING_KEY: PRIV };
});

async function aLicense() {
  const key = generateLicenseKey();
  raw.query(`INSERT INTO licenses (id, license_key, email, plan, max_devices, updates_until, created_at, paid_until)
    VALUES ('lic_1', ?, 'ada@example.com', 'household', 3, 9999999999, 0, 9999999999)`).run(key);
  return key;
}

test("activating and checking in keep one row per Mac per day, with the newest version", async () => {
  const key = await aLicense();
  const license = raw.query("SELECT * FROM licenses WHERE id = 'lic_1'").get();
  await activate(env, license, { device: dev(1), deviceName: "Ada's MacBook", appVersion: "1.4.0" });
  await validate(env, { key, device: dev(1), appVersion: "1.4.1" });
  await activate(env, license, { device: dev(2), appVersion: "1.4.0" });
  const rows = raw.query("SELECT device_hash, license_id, app_version, day FROM checkins ORDER BY device_hash").all();
  expect(rows.length).toBe(2);
  expect(rows[0]).toMatchObject({ device_hash: dev(1), license_id: "lic_1", app_version: "1.4.1" });
  expect(rows[0].day).toBe(new Date().toISOString().slice(0, 10));
});

test("a check-in still works when the table isn't there yet", async () => {
  const key = await aLicense();
  raw.exec("DROP TABLE checkins");
  const r = await validate(env, { key, device: dev(1) }).catch((e) => e);
  expect(r.code).toBe("deactivated"); // the check-in's own answer, not a database error
  const a = await activate(env, raw.query("SELECT * FROM licenses WHERE id = 'lic_1'").get(), { device: dev(1) });
  expect(a.token).toBeTruthy();
});

test("failed API calls are kept with their route and code, never their body", async () => {
  const waits = [];
  const ctx = (path) => ({ request: new Request(`https://pixelzen.app${path}`, { method: "POST", body: "secret" }), env, waitUntil: (p) => waits.push(p) });
  const r1 = await handle(async () => { throw new HttpError(409, "limit_reached", "Full."); })(ctx("/api/license/activate"));
  const r2 = await handle(async () => { throw new Error("boom"); })(ctx("/api/account/entitlement"));
  await Promise.all(waits);
  expect(r1.status).toBe(409);
  expect(r2.status).toBe(500);
  const rows = raw.query("SELECT route, status, code, message FROM ops_events ORDER BY id").all();
  expect(rows).toEqual([
    { route: "/api/license/activate", status: 409, code: "limit_reached", message: null },
    { route: "/api/account/entitlement", status: 500, code: "server_error", message: "boom" },
  ]);
});

