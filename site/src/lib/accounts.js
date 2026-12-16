// Accounts: signing in (Google, or a link emailed to you), in the app and on pixelzen.app, and what an account is
// entitled to on a Mac.
//
// In the app: the license window opens /api/auth/google/start in a browser sheet. Google sends the person back to
// /api/auth/google/callback, which finds or makes their account and hands the app a one-time code
// (pixelzen://signed-in?code=…). Or the app asks /api/auth/email/start for an email: its link, opened on that Mac, hands
// the app the same kind of code, and its 6-digit code works typed into the app (/api/auth/email/code). The app trades a
// code at /api/auth/exchange for a session, and asks /api/account/entitlement to activate this Mac: PixelZen is free,
// so every account has a plan (made on its first sign-in), and the Mac gets a signed token for it.
//
// On the site: the same two ways in, ending in a cookie (pz_session, HttpOnly) instead of a code, for /account/.
//
// An account is its email: Google and an email link for the same address are one account, whichever came first.
// Env: GOOGLE_CLIENT_ID (var), GOOGLE_CLIENT_SECRET (secret). Sessions are HMAC'd with keys derived from
// LICENSE_SIGNING_KEY.

import { randomId, sha256Hex, b64url, b64urlDecode, hmacToken, readHmacToken } from "./crypto.js";
import { HttpError, now, cleanText, isEmail } from "./http.js";
import { activate, freeLicenseFor, paidThrough, liveActivations, publicDevice, licenseSummary } from "./licensing.js";
import { sendEmail, signInEmail } from "./email.js";

const DAY = 86400;
const DEVICE_RE = /^[a-f0-9]{64}$/;
const CODE_RE = /^[A-Za-z0-9_-]{32,64}$/;
const STATE_TTL = 600;                       // a sign-in has 10 minutes to come back from Google
const CODE_TTL = 600;                        // the app has 10 minutes to trade its code
const SESSION_TTL = 365 * DAY;               // the app stays signed in for a year (it signs in again after)
export const WEB_TTL = 30 * DAY;             // the site keeps you signed in for 30 days
export const EMAIL_TTL = 900;                // an emailed link (and its code) works for 15 minutes
const CODE_TRIES = 5;                        // wrong 6-digit codes before that email's code stops working
const GOOGLE_AUTH = "https://accounts.google.com/o/oauth2/v2/auth";
const GOOGLE_TOKEN = "https://oauth2.googleapis.com/token";
const GOOGLE_ISSUERS = ["https://accounts.google.com", "accounts.google.com"];
export const APP_RETURN = "pixelzen://signed-in";
export const WEB_COOKIE = "pz_session";
/** Readable by the site's scripts, so the nav can say "Account" without asking: says nothing but "signed in". */
export const WEB_FLAG = "pz_in";

const sessionSecret = (env) => {
  if (!env.LICENSE_SIGNING_KEY) throw new Error("LICENSE_SIGNING_KEY is not set");
  return `account:v1:${env.LICENSE_SIGNING_KEY}`;
};
const webSecret = (env) => `web:v1:${sessionSecret(env)}`;

export const signInReady = (env) => Boolean(env.GOOGLE_CLIENT_ID && env.GOOGLE_CLIENT_SECRET && env.LICENSE_SIGNING_KEY && env.DB);
const emailSignInReady = (env) => Boolean(env.LICENSE_SIGNING_KEY && env.DB);

const cleanDevice = (device) => (typeof device === "string" && DEVICE_RE.test(device) ? device : null);

function checkDevice(device) {
  if (!cleanDevice(device)) throw new HttpError(400, "bad_device", "This Mac sent an invalid device id. Update PixelZen and try again.");
}

/** Where on the site to land after signing in: a path of ours, never another site. */
export function safeNext(next, fallback = "/account/") {
  if (typeof next !== "string" || next.length > 300) return fallback;
  if (!next.startsWith("/") || next.startsWith("//") || next.startsWith("/\\") || /[\u0000-\u001f]/.test(next)) return fallback;
  if (next.startsWith("/api/") || next.startsWith("/signin")) return fallback;
  return next;
}

const callbackURL = (origin) => `${origin}/api/auth/google/callback`;

// ---------- Google ----------

/**
 * Where to send the browser to sign in with Google. `device`: the Mac asking, so its code only works there.
 * `web`: a sign-in on the site itself, landing on `next` with a cookie instead of handing an app a code.
 */
export async function startSignIn(env, { origin, device, web = false, next }) {
  if (!signInReady(env)) throw new HttpError(503, "signin_offline", "Sign-in isn't available right now. Please try again later.");
  const t = now();
  const state = randomId(24);
  const verifier = randomId(32);
  const challenge = b64url(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier)));
  await env.DB.batch([
    env.DB.prepare("DELETE FROM auth_states WHERE created_at <= ?").bind(t - STATE_TTL),
    env.DB.prepare("INSERT INTO auth_states (state_hash, verifier, device_hash, web_next, created_at) VALUES (?, ?, ?, ?, ?)")
      .bind(await sha256Hex(state), verifier, web ? null : cleanDevice(device), web ? safeNext(next) : null, t),
  ]);
  const url = new URL(GOOGLE_AUTH);
  url.search = new URLSearchParams({
    client_id: env.GOOGLE_CLIENT_ID,
    redirect_uri: callbackURL(origin),
    response_type: "code",
    scope: "openid email profile",
    state,
    code_challenge: challenge,
    code_challenge_method: "S256",
    prompt: "select_account",
  }).toString();
  return url.toString();
}

/**
 * Reads Google's ID token. It came straight from Google's token endpoint over TLS, so (OpenID Connect Core 3.1.3.7)
 * its signature needn't be checked; who it's for, who issued it and when it runs out still are.
 */
export function readIdToken(env, idToken, t = now()) {
  const [, body] = String(idToken || "").split(".");
  let claims;
  try { claims = JSON.parse(new TextDecoder().decode(b64urlDecode(body || ""))); } catch { claims = null; }
  if (!claims || !GOOGLE_ISSUERS.includes(claims.iss) || claims.aud !== env.GOOGLE_CLIENT_ID || !(claims.exp > t)) {
    throw new HttpError(401, "bad_google", "Google's sign-in didn't check out. Please try again.");
  }
  if (claims.email_verified !== true || typeof claims.email !== "string" || typeof claims.sub !== "string") {
    throw new HttpError(403, "unverified_email", "Your Google account's email isn't verified, so it can't sign in to PixelZen.");
  }
  return { sub: claims.sub, email: claims.email.toLowerCase(), name: cleanText(claims.name, 120) };
}

/** Swaps Google's code for the person's identity. `fetchImpl`: for tests. */
async function googleIdentity(env, { code, verifier, origin }, fetchImpl = fetch) {
  const res = await fetchImpl(GOOGLE_TOKEN, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      code, code_verifier: verifier, client_id: env.GOOGLE_CLIENT_ID, client_secret: env.GOOGLE_CLIENT_SECRET,
      redirect_uri: callbackURL(origin), grant_type: "authorization_code",
    }).toString(),
  });
  const body = await res.json().catch(() => null);
  if (!res.ok || !body?.id_token) {
    console.error("google token error", res.status, body?.error);
    throw new HttpError(502, "google_unavailable", "Google didn't finish the sign-in. Please try again.");
  }
  return readIdToken(env, body.id_token);
}

/**
 * Finds or makes the account for a verified email: from Google (`sub`, its stable id) or from an email link (no
 * `sub`). One email is one account: Google joins an account made by email link, and the other way round. A plan made
 * for its email before it signed in (from before PixelZen went free) becomes its own.
 */
export async function accountFor(db, { sub = null, email, name = null }) {
  const t = now();
  email = String(email).trim().toLowerCase();
  let account = sub ? await db.prepare("SELECT * FROM accounts WHERE google_sub = ?").bind(sub).first() : null;
  if (!account) account = await db.prepare("SELECT * FROM accounts WHERE email = ?").bind(email).first();
  if (account) {
    // Google's email for this person changed: the account follows it, unless another account has that address.
    const moves = sub && account.google_sub === sub && account.email !== email
      && !(await db.prepare("SELECT 1 AS n FROM accounts WHERE email = ?").bind(email).first());
    await db.prepare("UPDATE accounts SET google_sub = COALESCE(google_sub, ?), name = COALESCE(?, name), email = ?, last_login_at = ? WHERE id = ?")
      .bind(sub, name, moves ? email : account.email, t, account.id).run();
  } else {
    // Two sign-ins for a new address at once: one makes the account, both use it.
    await db.prepare(
      "INSERT INTO accounts (id, google_sub, email, name, created_at, last_login_at) VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING"
    ).bind(randomId(), sub, email, name, t, t).run();
  }
  account = (await db.prepare("SELECT * FROM accounts WHERE email = ?").bind(email).first())
    || (sub && (await db.prepare("SELECT * FROM accounts WHERE google_sub = ?").bind(sub).first()));
  if (!account) throw new Error("account vanished");
  // Licenses made for this email before it signed in are this account's.
  await db.prepare("UPDATE licenses SET account_id = ? WHERE lower(email) = ? AND account_id IS NULL").bind(account.id, email).run();
  return db.prepare("SELECT * FROM accounts WHERE id = ?").bind(account.id).first();
}

/** A one-time code for the app on `device` (null: any Mac), handed over at pixelzen://signed-in. */
async function appCodeFor(env, account, device) {
  const t = now();
  const appCode = randomId(32);
  await env.DB.batch([
    env.DB.prepare("DELETE FROM auth_codes WHERE created_at <= ?").bind(t - CODE_TTL),
    env.DB.prepare("INSERT INTO auth_codes (code_hash, account_id, device_hash, created_at) VALUES (?, ?, ?, ?)")
      .bind(await sha256Hex(appCode), account.id, device, t),
  ]);
  return `${APP_RETURN}?${new URLSearchParams({ code: appCode })}`;
}

/**
 * Google's callback. Returns where to send the browser: the app with its one-time code, or (a sign-in on the site)
 * the page it started from, with `cookies` to set.
 */
export async function finishSignIn(env, { origin, code, state, error }, fetchImpl) {
  const back = (params) => ({ location: `${APP_RETURN}?${new URLSearchParams(params)}`, cookies: [] });
  const webBack = (reason, next) => ({ location: `/signin/?${new URLSearchParams({ error: reason, next: safeNext(next) })}`, cookies: [] });
  const t = now();
  const pending = typeof state === "string"
    ? await env.DB.prepare("DELETE FROM auth_states WHERE state_hash = ? AND created_at > ? RETURNING *").bind(await sha256Hex(state), t - STATE_TTL).first()
    : null;
  const web = pending?.web_next != null;
  const failed = (reason) => (web ? webBack(reason, pending.web_next) : back({ error: reason }));
  if (error) return failed(error === "access_denied" ? "cancelled" : "google");
  if (typeof code !== "string" || typeof state !== "string") return back({ error: "bad_request" });
  if (!pending) return back({ error: "expired" });
  let identity;
  try {
    identity = await googleIdentity(env, { code, verifier: pending.verifier, origin }, fetchImpl);
  } catch (err) {
    if (err instanceof HttpError) return failed(err.code);
    throw err;
  }
  const account = await accountFor(env.DB, identity);
  if (web) return { location: safeNext(pending.web_next), cookies: await webCookies(env, account), account };
  return { location: await appCodeFor(env, account, pending.device_hash), cookies: [], account };
}

// ---------- email links ----------

/** Six digits, from a uniform random number (rejection sampling: no digit is likelier than another). */
function sixDigits() {
  const buf = new Uint32Array(1);
  for (;;) {
    crypto.getRandomValues(buf);
    if (buf[0] < 4294000000) return String(buf[0] % 1000000).padStart(6, "0");
  }
}

/**
 * Emails a sign-in link to `email`. From the app (`device`): the link hands that Mac its code, and the email carries a
 * 6-digit code to type instead (an email opened on a phone). From the site: the link signs that browser in and lands
 * on `next`. The caller rate-limits; this says the same whether or not the address has an account.
 */
export async function startEmailSignIn(env, { origin, email, device, next }, { send = sendEmail } = {}) {
  if (!emailSignInReady(env)) throw new HttpError(503, "signin_offline", "Sign-in isn't available right now. Please try again later.");
  const address = typeof email === "string" ? email.trim().toLowerCase() : "";
  if (!isEmail(address)) throw new HttpError(400, "bad_email", "That email doesn't look right.");
  const mac = device == null || device === "" ? null : cleanDevice(device);
  if (device && !mac) checkDevice(device);
  const t = now();
  const token = randomId(32);
  const code = mac ? sixDigits() : null;
  await env.DB.batch([
    env.DB.prepare("DELETE FROM email_logins WHERE created_at <= ?").bind(t - EMAIL_TTL),
    env.DB.prepare("INSERT INTO email_logins (token_hash, email, code_hash, device_hash, next, created_at) VALUES (?, ?, ?, ?, ?, ?)")
      .bind(await sha256Hex(token), address, code ? await sha256Hex(`${address}:${code}`) : null, mac, mac ? null : safeNext(next), t),
  ]);
  const link = `${origin}/signin/email/?${new URLSearchParams({ t: token })}`;
  const mail = signInEmail({ link, code, minutes: EMAIL_TTL / 60 });
  const result = await send(env, { to: address, ...mail, kind: "sign_in" });
  if (result?.sent === false && result.reason !== "not_configured") {
    throw new HttpError(502, "email_failed", "We couldn't send the email just now. Try again in a minute, or use Google.");
  }
  return { sent: true, email: address, expiresIn: EMAIL_TTL, app: Boolean(mac) };
}

/**
 * Someone opened their sign-in link and pressed Sign in. The link works once. The browser is signed in (`cookies`);
 * asked for by the app, `app` is the pixelzen://signed-in link that hands that Mac its code.
 */
export async function verifyEmailLink(env, { token }) {
  if (typeof token !== "string" || !CODE_RE.test(token)) throw new HttpError(400, "bad_link", "This sign-in link is broken. Ask for a new one.");
  const t = now();
  const row = await env.DB.prepare(
    "UPDATE email_logins SET used_at = ? WHERE token_hash = ? AND used_at IS NULL AND created_at > ? RETURNING *"
  ).bind(t, await sha256Hex(token), t - EMAIL_TTL).first();
  if (!row) throw new HttpError(410, "expired", "This sign-in link has expired or was used already. Ask for a new one.");
  const account = await accountFor(env.DB, { email: row.email });
  return {
    account: publicAccount(account),
    cookies: await webCookies(env, account),
    app: row.device_hash ? await appCodeFor(env, account, row.device_hash) : null,
    next: row.device_hash ? null : safeNext(row.next),
  };
}

/** The 6-digit code from the email, typed into the app on the Mac that asked: a session, like auth/exchange. */
export async function emailCodeSignIn(env, { email, code, device }) {
  checkDevice(device);
  const address = typeof email === "string" ? email.trim().toLowerCase() : "";
  const digits = typeof code === "string" ? code.replace(/\D/g, "") : "";
  if (!isEmail(address) || digits.length !== 6) throw new HttpError(400, "bad_code", "Type the 6-digit code from the email.");
  const t = now();
  const row = await env.DB.prepare(
    `SELECT * FROM email_logins WHERE email = ? AND device_hash = ? AND code_hash IS NOT NULL AND created_at > ?
     ORDER BY created_at DESC, rowid DESC LIMIT 1`
  ).bind(address, device, t - EMAIL_TTL).first();
  if (!row) throw new HttpError(410, "expired", "That code has expired. Ask for a new email.");
  if (row.attempts >= CODE_TRIES) throw new HttpError(429, "too_many_tries", "Too many wrong codes. Ask for a new email.");
  if (row.code_hash !== (await sha256Hex(`${address}:${digits}`))) {
    await env.DB.prepare("UPDATE email_logins SET attempts = attempts + 1 WHERE token_hash = ?").bind(row.token_hash).run();
    const left = CODE_TRIES - row.attempts - 1;
    throw new HttpError(401, "wrong_code", left > 0 ? "That code isn't right. Check the email and try again." : "Too many wrong codes. Ask for a new email.");
  }
  // Used once: whoever types it next finds nothing.
  const taken = await env.DB.prepare("UPDATE email_logins SET code_hash = NULL WHERE token_hash = ? AND code_hash IS NOT NULL").bind(row.token_hash).run();
  if (!taken?.meta?.changes) throw new HttpError(410, "expired", "That code was used already. Ask for a new email.");
  const account = await accountFor(env.DB, { email: address });
  return appSession(env, account, device);
}

// ---------- app sessions ----------

async function appSession(env, account, device) {
  const session = await hmacToken(sessionSecret(env), { acc: account.id, dev: device, exp: now() + SESSION_TTL });
  return { session, account: publicAccount(account) };
}

/** The app trades its one-time code for a session, on the Mac that started the sign-in. */
export async function exchangeCode(env, { code, device }) {
  checkDevice(device);
  if (typeof code !== "string" || !CODE_RE.test(code)) throw new HttpError(400, "bad_code", "This sign-in link is invalid. Sign in again.");
  const t = now();
  const row = await env.DB.prepare(
    "UPDATE auth_codes SET used_at = ? WHERE code_hash = ? AND used_at IS NULL AND created_at > ? RETURNING *"
  ).bind(t, await sha256Hex(code), t - CODE_TTL).first();
  if (!row) throw new HttpError(410, "expired", "This sign-in has expired. Sign in again.");
  if (row.device_hash && row.device_hash !== device) throw new HttpError(403, "other_mac", "This sign-in was started on another Mac. Sign in again here.");
  const account = await env.DB.prepare("SELECT * FROM accounts WHERE id = ?").bind(row.account_id).first();
  return appSession(env, account, device);
}

const publicAccount = (account) => ({ email: account.email, name: account.name || null, google: account.google_sub != null });

/** The account behind an app session, on the Mac it was made for. */
export async function sessionAccount(env, { session, device }) {
  checkDevice(device);
  const payload = await readHmacToken(sessionSecret(env), session).catch(() => null);
  if (!payload || payload.dev !== device) throw new HttpError(401, "signed_out", "You've been signed out. Sign in again.");
  const account = await env.DB.prepare("SELECT * FROM accounts WHERE id = ?").bind(payload.acc).first();
  if (!account) throw new HttpError(401, "signed_out", "You've been signed out. Sign in again.");
  return account;
}

// ---------- site sessions ----------

const cookie = (name, value, { httpOnly = true, maxAge = WEB_TTL } = {}) =>
  `${name}=${value}; Path=/; Max-Age=${maxAge}; Secure; SameSite=Lax${httpOnly ? "; HttpOnly" : ""}`;

/** Set-Cookie values that sign this browser in to `account` for WEB_TTL. */
export async function webCookies(env, account) {
  const token = await hmacToken(webSecret(env), { acc: account.id, exp: now() + WEB_TTL });
  return [cookie(WEB_COOKIE, token), cookie(WEB_FLAG, "1", { httpOnly: false })];
}

/** Set-Cookie values that sign this browser out. */
export const signOutCookies = () => [cookie(WEB_COOKIE, "", { maxAge: 0 }), cookie(WEB_FLAG, "", { httpOnly: false, maxAge: 0 })];

function readCookie(request, name) {
  const header = request.headers.get("cookie") || "";
  for (const part of header.split(";")) {
    const i = part.indexOf("=");
    if (i > 0 && part.slice(0, i).trim() === name) return part.slice(i + 1).trim();
  }
  return null;
}

/** The account this browser is signed in to, or null. */
export async function webAccount(env, request) {
  const token = readCookie(request, WEB_COOKIE);
  if (!token || !env.LICENSE_SIGNING_KEY) return null;
  const payload = await readHmacToken(webSecret(env), token).catch(() => null);
  if (!payload?.acc) return null;
  return env.DB.prepare("SELECT * FROM accounts WHERE id = ?").bind(payload.acc).first();
}

/**
 * The signed-in account, for a site call that changes something. Cookies only ride along on same-site requests
 * (SameSite=Lax), and these take JSON only, which a form on another site can't send; a request that says it came
 * from another site is refused anyway.
 */
export async function requireWebAccount(env, request) {
  const origin = request.headers.get("origin");
  if (origin && origin !== new URL(request.url).origin) throw new HttpError(403, "bad_origin", "That request came from another site.");
  const account = await webAccount(env, request);
  if (!account) throw new HttpError(401, "signed_out", "Sign in to continue.");
  return account;
}

// ---------- entitlement ----------

/** The license an account's Macs run on: its oldest working plan (two made at once: the first one counts). */
export async function accountLicense(db, accountId, t = now()) {
  const { results } = await db.prepare(
    "SELECT * FROM licenses WHERE account_id = ? AND status = 'active' ORDER BY created_at ASC, rowid ASC"
  ).bind(accountId).all();
  return (results || []).find((l) => paidThrough(l) > t) || null;
}

/** The account's plan, made now if it has none: PixelZen is free, so every account has one. */
export async function ensureLicense(db, account) {
  const license = await accountLicense(db, account.id);
  if (license) return license;
  await freeLicenseFor(db, account);
  const made = await accountLicense(db, account.id);
  if (!made) throw new Error("free license vanished");
  return made;
}

/**
 * Activates this Mac on the account's plan (made now on its first sign-in): it gets the license's internal key and a
 * token, and checks in with the key from then on. Every Mac slot taken: 409 limit_reached, unless `move`.
 */
export async function entitlement(env, { session, device, deviceName, appVersion, move = false }, options) {
  const account = await sessionAccount(env, { session, device });
  const license = await ensureLicense(env.DB, account);
  const activated = await activate(env, license, { device, deviceName, appVersion, move }, options);
  return { status: "active", account: publicAccount(account), key: license.license_key, ...activated };
}

/** The account page: who's signed in, their (free) plan and its Macs. */
export async function accountOverview(env, account) {
  const license = await ensureLicense(env.DB, account);
  const macs = (await liveActivations(env.DB, license.id)).map((a) => publicDevice(a));
  return { account: publicAccount(account), plan: licenseSummary(license), macs };
}
