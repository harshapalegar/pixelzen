// The emails an activation or a refund sends, against the same in-memory D1 stand-in as licensing.test.js.
import { describe, test, expect, beforeEach, afterEach } from "bun:test";
import { Database } from "bun:sqlite";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { b64encode } from "../src/lib/crypto.js";
import { activate, deactivate } from "../src/lib/licensing.js";
import { NEW_MAC_PER_DAY } from "../src/lib/notices.js";

function d1(db) {
  const stmt = (sql, args = []) => ({
    bind: (...a) => stmt(sql, a),
    first: async () => db.query(sql).get(...args) ?? null,
    all: async () => ({ results: db.query(sql).all(...args) }),
    run: async () => ({ meta: { changes: db.query(sql).run(...args).changes } }),
  });
  return { prepare: (sql) => stmt(sql), batch: async (list) => Promise.all(list.map((s) => s.run())) };
}

const keys = await crypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"]);
const PRIV = b64encode(await crypto.subtle.exportKey("pkcs8", keys.privateKey));
const dev = (n) => n.toString(16).padStart(64, "0");
const realFetch = globalThis.fetch;
let env, sent, isEmailDown;

beforeEach(() => {
  const db = new Database(":memory:");
  const dir = join(import.meta.dir, "../migrations");
  for (const f of readdirSync(dir).filter((f) => f.endsWith(".sql")).sort()) db.exec(readFileSync(join(dir, f), "utf8"));
  env = { DB: d1(db), LICENSE_SIGNING_KEY: PRIV, EMAIL_TEST: "1", CF_ACCOUNT_ID: "a", CF_EMAIL_TOKEN: "t" };
  sent = [];
  isEmailDown = false;
  globalThis.fetch = async (url, init) => {
    expect(String(url)).toContain("/email/sending/send"); // nothing else may leave a test
    if (isEmailDown) return new Response("busy", { status: 503 });
    sent.push(JSON.parse(init.body));
    return Response.json({ success: true, result: { queued: ["x"] } });
  };
});
afterEach(() => { globalThis.fetch = realFetch; });

async function license(plan = "household", max = 3) {
  const t = Math.floor(Date.now() / 1000);
  const key = `PZ-${crypto.randomUUID().replace(/[^a-f2-9]/g, "").toUpperCase().padEnd(20, "A").slice(0, 20).match(/.{5}/g).join("-")}`;
  const id = crypto.randomUUID();
  await env.DB.prepare("INSERT INTO licenses (id, license_key, email, name, plan, max_devices, updates_until, created_at, paid_until) VALUES (?, ?, 'ada@example.com', 'Ada', ?, ?, ?, ?, ?)")
    .bind(id, key, plan, max, t + 365 * 86400, t, t + 365 * 86400).run();
  return env.DB.prepare("SELECT * FROM licenses WHERE id = ?").bind(id).first();
}
const on = (l, n, extra = {}, options) => activate(env, l, { device: dev(n), deviceName: `Mac ${n}`, ...extra }, options);
const code = async (p) => p.then(() => null, (e) => e.code);
const subjects = () => sent.map((m) => m.subject);

describe("new Mac", () => {
  test("the first Mac is quiet, the second is announced to the buyer, checking in again is quiet", async () => {
    const l = await license();
    await on(l, 1);
    expect(sent).toHaveLength(0);
    await on(l, 2);
    expect(subjects()).toEqual(["Zen moved in on Mac 2"]);
    expect(sent[0].to).toBe("ada@example.com");
    expect(sent[0].html).toContain("2 / 3");
    await on(l, 2);
    expect(sent).toHaveLength(1);
  });

  test("a move, and a freed Mac coming back, are announced", async () => {
    const l = await license("solo", 1);
    await on(l, 1);
    await on(l, 2, { move: true });
    await deactivate(env, { key: l.license_key, device: dev(2) });
    await on(l, 2);
    expect(subjects()).toEqual(["Zen moved in on Mac 2", "Zen moved in on Mac 2"]);
  });

  test("a team rollout gets a few emails a day, and a long list is cut short", async () => {
    const l = await license("team", 40);
    for (let n = 1; n <= 20; n++) await on(l, n);
    expect(sent).toHaveLength(NEW_MAC_PER_DAY);
    await env.DB.prepare("UPDATE email_log SET sent_at = sent_at - 90000").run();
    await on(l, 21);
    expect(sent.at(-1).html).toContain("and 15 more");
    expect(sent.at(-1).html).toContain("NEW");
  });

  test("one key's emails don't use up another's", async () => {
    const a = await license("solo", 1), b = await license("solo", 1);
    for (const l of [a, b]) { await on(l, 1); await code(on(l, 2)); }
    expect(subjects()).toEqual(["Zen's desk is taken", "Zen's desk is taken"]);
  });
});

describe("every Mac in use", () => {
  test("says which Mac holds the seat, once a day, however often it's tried", async () => {
    const l = await license("solo", 1);
    await on(l, 1);
    for (let i = 0; i < 4; i++) expect(await code(on(l, 2))).toBe("limit_reached");
    expect(await code(on(l, 3))).toBe("limit_reached");
    expect(subjects()).toEqual(["Zen's desk is taken"]);
    expect(sent[0].text).toContain("Mac 2");
    expect(sent[0].text).toContain("Mac 1");
  });

  test("tries at the same moment send one", async () => {
    const l = await license("solo", 1);
    await on(l, 1);
    await Promise.all([2, 3, 4, 5].map((n) => code(on(l, n))));
    expect(sent).toHaveLength(1);
  });

  test("a revoked plan emails nobody", async () => {
    const l = await license();
    await env.DB.prepare("UPDATE licenses SET status = 'revoked' WHERE id = ?").bind(l.id).run();
    expect(await code(on({ ...l, status: "revoked" }, 1))).toBe("revoked");
    expect(sent).toHaveLength(0);
  });
});

describe("email trouble never touches an activation", () => {
  test("the email service down: activations and refusals answer as usual, and the slot is given back", async () => {
    const l = await license("solo", 1);
    isEmailDown = true;
    expect((await on(l, 1)).token).toBeString();
    expect(await code(on(l, 2))).toBe("limit_reached");
    expect((await on(l, 2, { move: true })).token).toBeString();
    isEmailDown = false;
    expect(await code(on(l, 3))).toBe("limit_reached");
    expect(subjects()).toEqual(["Zen's desk is taken"]);
  });

  test("email not set up, or the log broken: still activates", async () => {
    const l = await license();
    await on(l, 1);
    expect((await activate({ ...env, CF_EMAIL_TOKEN: undefined }, l, { device: dev(2) })).token).toBeString();
    await env.DB.prepare("DROP TABLE email_log").run();
    expect((await on(l, 3)).token).toBeString();
    expect(sent).toHaveLength(0);
  });

  test("the answer comes before the email goes out (entitlement hands the email to waitUntil)", async () => {
    const l = await license("solo", 1);
    await on(l, 1);
    const waiting = [];
    let release;
    const gate = new Promise((r) => { release = r; });
    const fetchNow = globalThis.fetch;
    globalThis.fetch = async (...args) => { await gate; return fetchNow(...args); };
    const err = await on(l, 2, { deviceName: "Two" }, { defer: (work) => { waiting.push(work); } }).then(() => null, (e) => e);
    expect(err).toMatchObject({ code: "limit_reached", maxDevices: 1 });
    expect(sent).toHaveLength(0);
    release();
    await Promise.all(waiting);
    expect(subjects()).toEqual(["Zen's desk is taken"]);
  });
});
