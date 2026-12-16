// The email_log table: what was sent to (or asked for by) someone lately, so nobody's inbox is flooded.
import { now, network } from "./http.js";
import { sha256Hex } from "./crypto.js";

/**
 * Takes one of the `limit` slots `email` has for `kind` within the last `seconds`; null when they're all taken. The slot
 * is taken in the statement that checks for it: counted first and logged after the send, requests at the same moment
 * all found one free, and each sent its email.
 */
export async function takeSlot(db, { email, kind, limit, seconds }) {
  const t = now();
  const taken = await db.prepare(
    `INSERT INTO email_log (email, kind, sent_at) SELECT ?, ?, ?
     WHERE (SELECT COUNT(*) FROM email_log WHERE email = ? AND kind = ? AND sent_at > ?) < ? RETURNING rowid AS id`
  ).bind(email, kind, t, email, kind, t - seconds, limit).first();
  return taken?.id ?? null;
}

/**
 * Takes one of a visitor's slots for `kind` (looking emails up, starting checkouts); whether there was one. Who it was
 * is a hash of their network, forgotten once it no longer counts (it used to be kept for good): the rest of an IPv6
 * address changes at will, so each of them used to have slots of its own.
 */
export async function takeVisitorSlot(db, { ip, kind, limit, seconds }) {
  await db.prepare("DELETE FROM email_log WHERE kind = ? AND sent_at <= ?").bind(kind, now() - seconds).run();
  const visitor = `ip:${await sha256Hex(`visitor:${network(ip)}`)}`;
  return (await takeSlot(db, { email: visitor, kind, limit, seconds })) != null;
}

/** Nothing was sent after all: the slot is free again. */
export const returnSlot = (db, id) => db.prepare("DELETE FROM email_log WHERE rowid = ?").bind(id).run();
