import { describe, expect, test } from "bun:test";
import * as mail from "../src/lib/email-templates.js";
import { sendEmail } from "../src/lib/email.js";
import { existsSync } from "node:fs";

const at = Date.UTC(2026, 11, 3) / 1000;
const license = (extra = {}) => ({
  plan: "household", max_devices: 3, name: "Priya Example", license_key: "PZ-AAAAA-BBBBB-CCCCC-DDDDD", status: "active",
  created_at: at, ...extra,
});
const unsubscribeUrl = "https://pixelzen.app/u/x";
const release = { version: "1.0.16", title: "T", changes: ["A <b> & c"] };
const all = () => ({
  newMac: mail.newMacEmail(license(), { deviceName: "M", devices: [{ name: "M", isNew: true }] }),
  full: mail.macsFullEmail(license({ plan: "solo", max_devices: 1 }), { deviceName: "M" }),
  day1: mail.dayOneEmail({ unsubscribeUrl }),
  hey: mail.heyZenEmail({ unsubscribeUrl }),
  release: mail.releaseEmail(license(), { release, unsubscribeUrl }),
});

describe("emails", () => {
  test("all 5 have a subject, a plain-text version and no holes, and none mentions a key", () => {
    const mails = all();
    expect(Object.keys(mails).length).toBe(5);
    for (const [name, m] of Object.entries(mails)) {
      for (const part of [m.subject, m.html, m.text]) {
        expect(part.length, name).toBeGreaterThan(10);
        expect(part, name).not.toMatch(/undefined|NaN|\[object|Invalid Date/);
      }
      expect(m.subject, name).not.toMatch(/[\r\n]/);
      expect(m.html, name).not.toContain("<svg");
      expect(m.html.length, name).toBeLessThan(100_000); // Gmail clips at 102 KB
      expect(m.text, name).not.toMatch(/license key|PZ-|updates until|renew|Manage my Macs|refund|subscri|free day|\$\d/i);
      expect(m.html, name).not.toMatch(/PZ-AAAAA|\/account\/|\/activate\/|\/dl\//);
    }
  });

  test("every image exists on the site", () => {
    for (const m of Object.values(all())) {
      for (const [, path] of m.html.matchAll(/src="https:\/\/pixelzen\.app(\/[^"]+)"/g)) {
        expect(existsSync(`${import.meta.dir}/../public${path}`), path).toBe(true);
      }
    }
  });

  test("names, Macs and notes from outside can't add markup", () => {
    const bad = '<img src=x onerror=1>"';
    const mails = [
      mail.newMacEmail(license(), { deviceName: bad, devices: [{ name: bad, detail: bad, isNew: true }] }),
      mail.macsFullEmail(license(), { deviceName: bad, oldest: bad }),
      mail.releaseEmail(license(), { release: { version: "1", title: bad, changes: [bad] }, unsubscribeUrl }),
    ];
    for (const m of mails) expect(m.html).not.toContain("<img src=x");
  });

  test("tips, release notes and reminders need a way out", () => {
    expect(() => mail.dayOneEmail()).toThrow("unsubscribe");
    expect(() => mail.heyZenEmail()).toThrow("unsubscribe");
    expect(() => mail.releaseEmail(license(), { release })).toThrow("unsubscribe");
  });

  test("email.js still sends", async () => {
    expect(await sendEmail({}, { to: "a@b.co", ...mail.dayOneEmail({ unsubscribeUrl }) })).toEqual({ sent: false, reason: "not_configured" });
  });

  describe("through PixelZen Mail", () => {
    const code = () => ({ to: "a@b.co", ...mail.dayOneEmail({ unsubscribeUrl }), kind: "day_one", ref: "x" });
    const cfEnv = { CF_ACCOUNT_ID: "acct", CF_EMAIL_TOKEN: "tok" };
    const realFetch = globalThis.fetch;
    let fetched;
    const stubFetch = (ok = true) => {
      fetched = [];
      globalThis.fetch = async (url, init) => {
        fetched.push({ url: String(url), body: JSON.parse(init.body) });
        return Response.json({ success: ok, result: { delivered: ok ? ["a@b.co"] : [] } }, { status: ok ? 200 : 500 });
      };
    };
    const restore = () => { globalThis.fetch = realFetch; };

    test("goes to the mail service, with what it needs to label and send it", async () => {
      stubFetch();
      const calls = [];
      const MAIL = { send: async (m) => (calls.push(m), { ok: true, id: 1 }), record: async () => ({ ok: true }) };
      try {
        expect(await sendEmail({ ...cfEnv, MAIL, EMAIL_FROM: "licenses@pixelzen.app" }, code())).toEqual({ sent: true });
      } finally { restore(); }
      expect(fetched.length).toBe(0); // no Cloudflare send
      expect(calls[0]).toMatchObject({ kind: "day_one", ref: "x", to: "a@b.co", from: "licenses@pixelzen.app", fromName: "PixelZen", replyTo: "hello@pixelzen.app", test: false });
      expect(calls[0].html).toContain("Three things");
    });

    for (const [why, send] of [["says no", async () => ({ ok: false, error: "x" })], ["is unreachable", async () => { throw new Error("down"); }]]) {
      test(`falls back to Cloudflare when the mail service ${why}, and keeps a copy there`, async () => {
        stubFetch();
        const records = [];
        const MAIL = { send, record: async (m) => (records.push(m), { ok: true }) };
        try {
          expect(await sendEmail({ ...cfEnv, MAIL }, code())).toEqual({ sent: true });
        } finally { restore(); }
        expect(fetched.length).toBe(1);
        expect(fetched[0].body.from.address).toBe("licenses@mail.pixelzen.app");
        expect(records[0]).toMatchObject({ kind: "day_one", via: "cloudflare", from: "licenses@mail.pixelzen.app" });
      });
    }

    test("a failed fallback is still a failure, and nothing is recorded", async () => {
      stubFetch(false);
      const records = [];
      const MAIL = { send: async () => ({ ok: false }), record: async (m) => records.push(m) };
      try {
        expect((await sendEmail({ ...cfEnv, MAIL }, code())).sent).toBe(false);
      } finally { restore(); }
      expect(records.length).toBe(0);
    });

    test("EMAIL_FORCE_FALLBACK forces Cloudflare fallback only in test mode and is ignored in production", async () => {
      stubFetch();
      const sent = [];
      const records = [];
      const MAIL = { send: async (m) => (sent.push(m), { ok: true, id: 1 }), record: async (m) => (records.push(m), { ok: true }) };
      try {
        // Test mode: skips MAIL.send, goes through Cloudflare, records copy with via 'cloudflare'.
        expect(await sendEmail({ ...cfEnv, MAIL, EMAIL_TEST: "1", EMAIL_FORCE_FALLBACK: "1" }, code())).toEqual({ sent: true });
        expect(sent.length).toBe(0);
        expect(fetched.length).toBe(1);
        expect(fetched[0].body.from.address).toBe("licenses@mail.pixelzen.app");
        expect(records[0]).toMatchObject({ kind: "day_one", via: "cloudflare", from: "licenses@mail.pixelzen.app", test: true });

        // Production mode: ignores EMAIL_FORCE_FALLBACK and sends through MAIL (SES).
        expect(await sendEmail({ ...cfEnv, MAIL, EMAIL_FORCE_FALLBACK: "1" }, code())).toEqual({ sent: true });
        expect(sent.length).toBe(1);
        expect(fetched.length).toBe(1);
      } finally { restore(); }
    });
  });
});
