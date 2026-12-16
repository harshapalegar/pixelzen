// What people.pixelzen.app reads (migrations/0010_people.sql): check-ins and failed API calls.
// Each write is a nicety: it never fails the request it rides on (a missing table, a busy database), it only logs.

// Before migration 0008 is applied (and in tests that load older migrations) the tables aren't there: quiet.
const complain = (what, err) => { if (!/no such table/i.test(err?.message || "")) console.error(what, err?.message); };

const day = (t) => new Date(t * 1000).toISOString().slice(0, 10);

/** One row per Mac per day it checked in. */
export async function recordCheckin(db, { licenseId, device, appVersion, at }) {
  try {
    await db.prepare(
      `INSERT INTO checkins (device_hash, day, license_id, app_version, first_at) VALUES (?, ?, ?, ?, ?)
       ON CONFLICT(device_hash, day) DO UPDATE SET app_version = COALESCE(excluded.app_version, app_version), license_id = excluded.license_id`
    ).bind(device, day(at), licenseId, appVersion ?? null, at).run();
  } catch (err) {
    complain("checkin not kept", err);
  }
}

/** A failed API call: the route and code only. */
export async function recordOpsEvent(db, { route, status, code, message, at = Math.floor(Date.now() / 1000) }) {
  if (!db) return;
  try {
    await db.prepare("INSERT INTO ops_events (at, route, status, code, message) VALUES (?, ?, ?, ?, ?)")
      .bind(at, String(route).slice(0, 120), status, String(code || "error").slice(0, 60), message ? String(message).slice(0, 300) : null).run();
  } catch (err) {
    complain("ops event not kept", err);
  }
}
