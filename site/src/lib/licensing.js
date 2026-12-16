// License rules: activating, checking and freeing Macs on an account's plan.
// All state is in D1 (env.DB). The app never trusts anything but a token signed with LICENSE_SIGNING_KEY.
//
// PixelZen is free. Every license belongs to an account (accounts.js) and is its free plan, made the first time the
// account signs in on a Mac (freeLicenseFor); paid_until is FOREVER. The license key is an internal credential only:
// entitlement hands it to the Mac with its first token, and the Mac checks in with it. Nobody types, buys or sees a key.

import { importSigningKey, signToken, normalizeLicenseKey, generateLicenseKey, randomId } from "./crypto.js";
import { recordCheckin } from "./people-log.js";
import { HttpError, now, cleanText } from "./http.js";
import { PLANS, FREE_PLAN, FREE_MAX_DEVICES, FOREVER, TOKEN_TTL_DAYS, STALE_DAYS, MOVES_PER_YEAR, GRACE_DAYS } from "./plans.js";
import { newMacNotice, macsFullNotice } from "./notices.js";

const DAY = 86400;
const DEVICE_RE = /^[a-f0-9]{64}$/;
/**
 * What the token's `upd` says: every plan covers every update. Builds up to 1.4.0 still read it (they only
 * installed updates released before it), so it stays in the token.
 */
export const EVERY_UPDATE = 4102444800; // 1 Jan 2100

/**
 * The account's free plan, made now if it has none. Two Macs signing in at once could both make one: whichever row
 * comes first is the plan (accounts.js accountLicense picks the oldest working one), and the other is never used.
 */
export async function freeLicenseFor(db, account) {
  const t = now();
  const id = randomId();
  await db.prepare(
    `INSERT INTO licenses (id, license_key, email, name, plan, max_devices, updates_until, status, created_at, account_id, paid_until)
     SELECT ?, ?, ?, ?, ?, ?, ?, 'active', ?, ?, ?
     WHERE NOT EXISTS (SELECT 1 FROM licenses WHERE account_id = ? AND status = 'active')`
  ).bind(id, generateLicenseKey(), account.email, account.name ?? null, FREE_PLAN, FREE_MAX_DEVICES, FOREVER, t, account.id, FOREVER, account.id).run();
}

export async function revokeLicense(db, licenseId, reason) {
  const t = now();
  await db.batch([
    db.prepare("UPDATE licenses SET status = 'revoked', revoked_reason = ? WHERE id = ?").bind(reason, licenseId),
    db.prepare("UPDATE activations SET deactivated_at = ?, deactivated_why = 'revoked' WHERE license_id = ? AND deactivated_at IS NULL")
      .bind(t, licenseId),
  ]);
}

// ---------- lookups ----------

/** The license behind the key a Mac checks in with. */
export async function licenseByKey(db, key) {
  const canonical = normalizeLicenseKey(key);
  const license = canonical ? await db.prepare("SELECT * FROM licenses WHERE license_key = ?").bind(canonical).first() : null;
  if (!license) throw new HttpError(401, "signed_out", "Sign in to PixelZen again with Google.");
  return license;
}

function checkDevice(device) {
  if (typeof device !== "string" || !DEVICE_RE.test(device)) {
    throw new HttpError(400, "bad_device", "This Mac sent an invalid device id. Update PixelZen and try again.");
  }
}

/**
 * When a license stops: never for a free plan (paid_until is FOREVER). Rows from before PixelZen went free kept their
 * end dates until migration 0012; the rule stays for any row with a real one: paid_until plus a grace, or ends_at.
 * A license without a paid_until has stopped.
 */
export const paidThrough = (license) => {
  if (license.paid_until == null) return 0;
  const grace = license.paid_until + GRACE_DAYS * DAY;
  return license.ends_at == null ? grace : Math.min(license.ends_at, grace);
};

function assertUsable(license, t = now()) {
  if (license.status === "lapsed" || (license.status === "active" && paidThrough(license) <= t)) {
    throw new HttpError(402, "lapsed", "Your PixelZen plan has ended. Sign in again to keep using it.");
  }
  if (license.status !== "active") {
    throw new HttpError(403, "revoked", "This plan was refunded or revoked. Email hello@pixelzen.app if that's a mistake.");
  }
}

async function freeStale(db, licenseId, t) {
  await db.prepare(
    `UPDATE activations SET deactivated_at = ?, deactivated_why = 'stale'
     WHERE license_id = ? AND deactivated_at IS NULL AND last_seen_at < ?`
  ).bind(t, licenseId, t - STALE_DAYS * DAY).run();
}

export async function liveActivations(db, licenseId) {
  const { results } = await db.prepare(
    `SELECT id, device_hash, device_name, app_version, created_at, last_seen_at
     FROM activations WHERE license_id = ? AND deactivated_at IS NULL ORDER BY last_seen_at DESC`
  ).bind(licenseId).all();
  return results || [];
}

export const publicDevice = (a, currentDevice) => ({
  id: a.id,
  name: a.device_name || "Mac",
  appVersion: a.app_version || null,
  activatedAt: a.created_at,
  lastSeenAt: a.last_seen_at,
  thisMac: currentDevice ? a.device_hash === currentDevice : undefined,
});

export function licenseSummary(license) {
  return {
    plan: license.plan,
    planName: PLANS[license.plan]?.name || license.plan,
    email: license.email,
    maxDevices: license.max_devices,
    status: license.status,
    free: true,
  };
}

// ---------- tokens ----------

let cachedKey = null;
async function signingKey(env) {
  if (!env.LICENSE_SIGNING_KEY) throw new Error("LICENSE_SIGNING_KEY is not set");
  if (!cachedKey || cachedKey.source !== env.LICENSE_SIGNING_KEY) {
    cachedKey = { source: env.LICENSE_SIGNING_KEY, key: await importSigningKey(env.LICENSE_SIGNING_KEY) };
  }
  return cachedKey.key;
}

export async function issueToken(env, license, device) {
  const t = now();
  const payload = {
    v: 1,
    lic: license.id,
    plan: license.plan,
    email: license.email,
    dev: device,
    upd: EVERY_UPDATE,
    iat: t,
    // A plan with an end date: the token never outlives it.
    exp: Math.min(t + TOKEN_TTL_DAYS * DAY, paidThrough(license)),
  };
  return { token: await signToken(payload, await signingKey(env)), expiresAt: payload.exp };
}

// ---------- activate / validate / deactivate ----------

/**
 * Activates this Mac on an account's license (entitlement). When every slot is taken it refuses with the list of Macs,
 * unless `move` is set: then the Mac that checked in longest ago gives up its slot (a few times a year without asking
 * support). `defer` takes the emails about it, to send once the app has its answer (the endpoints pass waitUntil).
 */
export async function activate(env, license, { device, deviceName, appVersion, move = false }, { defer = (work) => work } = {}) {
  checkDevice(device);
  const db = env.DB;
  assertUsable(license);
  const t = now();
  await freeStale(db, license.id, t);
  const name = cleanText(deviceName, 80);
  const version = cleanText(appVersion, 32);
  const live = await liveActivations(db, license.id);

  const mine = live.find((a) => a.device_hash === device);
  if (mine) {
    await db.prepare("UPDATE activations SET last_seen_at = ?, app_version = COALESCE(?, app_version), device_name = COALESCE(?, device_name) WHERE id = ?")
      .bind(t, version, name, mine.id).run();
  } else {
    if (live.length >= license.max_devices) {
      if (!move) {
        await defer(macsFullNotice(env, license, { deviceName: name, live }));
        throw limitReached(license, live);
      }
      const { moves } = await db.prepare(
        "SELECT COUNT(*) AS moves FROM activations WHERE license_id = ? AND deactivated_why = 'moved' AND deactivated_at > ?"
      ).bind(license.id, t - 365 * DAY).first();
      if (moves >= MOVES_PER_YEAR * license.max_devices) {
        throw new HttpError(429, "too_many_moves",
          "This plan has moved between Macs a lot this year. Email hello@pixelzen.app and we'll sort it out.");
      }
      const oldest = live[live.length - 1];
      await db.prepare("UPDATE activations SET deactivated_at = ?, deactivated_why = 'moved' WHERE id = ?").bind(t, oldest.id).run();
    }
    // The slot is checked and taken in one statement: two Macs activating at once could both see the last free
    // slot and both take it. OR IGNORE: this same Mac activating twice at once is one activation, not an error.
    const activationId = randomId();
    const taken = await db.prepare(
      `INSERT OR IGNORE INTO activations (id, license_id, device_hash, device_name, app_version, created_at, last_seen_at)
       SELECT ?, ?, ?, ?, ?, ?, ?
       WHERE (SELECT COUNT(*) FROM activations WHERE license_id = ? AND deactivated_at IS NULL) < ?`
    ).bind(activationId, license.id, device, name, version, t, t, license.id, license.max_devices).run();
    if (!taken.meta.changes) {
      const current = await liveActivations(db, license.id);
      if (!current.some((a) => a.device_hash === device)) {
        await defer(macsFullNotice(env, license, { deviceName: name, live: current }));
        throw limitReached(license, current);
      }
    } else {
      await defer(newMacNotice(env, license, { activationId, deviceName: name, at: t }));
    }
  }
  const { token, expiresAt } = await issueToken(env, license, device);
  await recordCheckin(db, { licenseId: license.id, device, appVersion: version, at: t });
  return { token, expiresAt, license: licenseSummary(license) };
}

function limitReached(license, live) {
  return Object.assign(
    new HttpError(409, "limit_reached",
      license.max_devices === 1
        ? "PixelZen is already active on another Mac. Move it to this one?"
        : `PixelZen is signed in on ${license.max_devices} Macs already. Move it to this one?`),
    { devices: live.map((a) => publicDevice(a)), maxDevices: license.max_devices, plan: license.plan }
  );
}

/** The app's daily check-in: a fresh token while this Mac still holds a slot. */
export async function validate(env, { key, device, appVersion }) {
  checkDevice(device);
  const db = env.DB;
  const license = await licenseByKey(db, key);
  assertUsable(license);
  const active = await db.prepare(
    "SELECT id FROM activations WHERE license_id = ? AND device_hash = ? AND deactivated_at IS NULL"
  ).bind(license.id, device).first();
  if (!active) {
    throw new HttpError(410, "deactivated", "This Mac was removed from your plan. Sign in again to keep using PixelZen.");
  }
  const t = now();
  const version = cleanText(appVersion, 32);
  await db.prepare("UPDATE activations SET last_seen_at = ?, app_version = COALESCE(?, app_version) WHERE id = ?")
    .bind(t, version, active.id).run();
  await recordCheckin(db, { licenseId: license.id, device, appVersion: version, at: t });
  const { token, expiresAt } = await issueToken(env, license, device);
  return { token, expiresAt, license: licenseSummary(license) };
}

/** Frees this Mac's slot (Settings → License → Turn off on this Mac). */
export async function deactivate(env, { key, device }) {
  checkDevice(device);
  const license = await licenseByKey(env.DB, key);
  const res = await env.DB.prepare(
    "UPDATE activations SET deactivated_at = ?, deactivated_why = 'user' WHERE license_id = ? AND device_hash = ? AND deactivated_at IS NULL"
  ).bind(now(), license.id, device).run();
  return { ok: true, freed: (res.meta?.changes || 0) > 0 };
}
