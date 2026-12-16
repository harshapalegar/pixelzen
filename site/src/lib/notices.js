// Emails about a plan's Macs, sent because of an activation: "Zen moved in on a new Mac" and "Zen's desk is taken".
// They're a courtesy on top of the activation, so they never throw and the endpoints send them after responding.
import { emailReady, sendEmail, newMacEmail, macsFullEmail } from "./email.js";
import { takeSlot, returnSlot } from "./email-log.js";
import { shortDate } from "./email-kit.js";

const DAY = 86400;
export const NEW_MAC_PER_DAY = 5;    // a team setting up 50 Macs doesn't get 50 emails
export const MACS_FULL_PER_DAY = 1;  // a Mac that keeps trying doesn't get an email each time

/** Sends at most `limit` a day of a kind for a plan; one that didn't go out doesn't count. */
async function sendLimited(env, license, kind, limit, mail) {
  const slot = await takeSlot(env.DB, { email: license.email, kind: `${kind}:${license.id}`, limit, seconds: DAY });
  if (slot == null) return false;
  const { sent } = await sendEmail(env, { to: license.email, ...mail, kind, ref: `license:${license.id}` });
  if (!sent) await returnSlot(env.DB, slot);
  return sent;
}

async function quietly(what, fn) {
  try {
    return await fn();
  } catch (err) {
    console.error(`${what} notice failed`, err && err.stack ? err.stack : err);
    return false;
  }
}

/** A Mac took a slot. The plan's first ever Mac is the buyer setting up: no notice. */
export const newMacNotice = (env, license, { activationId, deviceName, at }) => quietly("new Mac", async () => {
  if (!emailReady(env)) return false;
  const earlier = await env.DB.prepare("SELECT 1 AS n FROM activations WHERE license_id = ? AND id <> ? AND created_at <= ? LIMIT 1")
    .bind(license.id, activationId, at).first();
  if (!earlier) return false;
  const { results } = await env.DB.prepare(
    "SELECT id, device_name, created_at FROM activations WHERE license_id = ? AND deactivated_at IS NULL ORDER BY (id = ?) DESC, last_seen_at DESC"
  ).bind(license.id, activationId).all();
  const devices = (results || []).map((a) => {
    const isNew = a.id === activationId;
    return { name: a.device_name, isNew, detail: isNew ? "Just now" : `Since ${shortDate(a.created_at)}` };
  });
  return sendLimited(env, license, "new_mac", NEW_MAC_PER_DAY, newMacEmail(license, { deviceName, devices, at }));
});

/** A Mac couldn't activate: every slot is taken. `live`: the Macs on the plan, the one seen longest ago last. */
export const macsFullNotice = (env, license, { deviceName, live }) => quietly("Macs full", async () => {
  if (!emailReady(env)) return false;
  const oldest = live[live.length - 1]?.device_name;
  return sendLimited(env, license, "macs_full", MACS_FULL_PER_DAY, macsFullEmail(license, { deviceName, oldest }));
});
