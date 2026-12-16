// Small crypto helpers shared by the API: ids, license keys, signed tokens and HMAC sessions.
// Everything uses WebCrypto, so it runs the same in Cloudflare Workers, Bun and Node.

const enc = new TextEncoder();
const dec = new TextDecoder();

// ---------- base64 ----------
export function b64encode(bytes) {
  let s = "";
  for (const b of new Uint8Array(bytes)) s += String.fromCharCode(b);
  return btoa(s);
}
export function b64decode(str) {
  const s = atob(str);
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
  return out;
}
export const b64url = (bytes) => b64encode(bytes).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
export function b64urlDecode(str) {
  const s = str.replace(/-/g, "+").replace(/_/g, "/");
  return b64decode(s + "=".repeat((4 - (s.length % 4)) % 4));
}

// ---------- ids and keys ----------
const CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"; // no I, L, O, U: easy to read aloud and type

export async function sha256Hex(text) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(String(text)));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export function randomId(bytes = 16) {
  return b64url(crypto.getRandomValues(new Uint8Array(bytes)));
}

/** PZ-XXXXX-XXXXX-XXXXX-XXXXX: 100 random bits in Crockford base32. */
export function generateLicenseKey() {
  const rand = crypto.getRandomValues(new Uint8Array(20));
  let chars = "";
  for (let i = 0; i < 20; i++) chars += CROCKFORD[rand[i] & 31];
  return `PZ-${chars.slice(0, 5)}-${chars.slice(5, 10)}-${chars.slice(10, 15)}-${chars.slice(15, 20)}`;
}

/** Accepts what people paste (lowercase, spaces, O for 0, missing dashes) and returns the canonical key, or null. */
export function normalizeLicenseKey(input) {
  if (typeof input !== "string") return null;
  let s = input.toUpperCase().replace(/[^0-9A-Z]/g, "");
  // Only a whole key's PZ: 1 key in 1,024 itself starts with PZ, and pasted without the prefix it lost them.
  if (s.length === 22 && s.startsWith("PZ")) s = s.slice(2);
  s = s.replace(/O/g, "0").replace(/[IL]/g, "1");
  if (s.length !== 20 || [...s].some((c) => !CROCKFORD.includes(c))) return null;
  return `PZ-${s.slice(0, 5)}-${s.slice(5, 10)}-${s.slice(10, 15)}-${s.slice(15, 20)}`;
}

// ---------- constant-time compare ----------
export function safeEqual(a, b) {
  const x = typeof a === "string" ? enc.encode(a) : a;
  const y = typeof b === "string" ? enc.encode(b) : b;
  if (x.length !== y.length) return false;
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}

// ---------- Ed25519 license tokens ----------
// A token is base64url(JSON payload) + "." + base64url(Ed25519 signature over the first part).
// The app checks it offline with the public key compiled into it.

export async function importSigningKey(pkcs8Base64) {
  return crypto.subtle.importKey("pkcs8", b64decode(pkcs8Base64), { name: "Ed25519" }, false, ["sign"]);
}
export async function importVerifyKey(rawBase64) {
  return crypto.subtle.importKey("raw", b64decode(rawBase64), { name: "Ed25519" }, false, ["verify"]);
}
export async function signToken(payload, privateKey) {
  const body = b64url(enc.encode(JSON.stringify(payload)));
  const sig = await crypto.subtle.sign({ name: "Ed25519" }, privateKey, enc.encode(body));
  return `${body}.${b64url(sig)}`;
}
export async function verifyToken(token, publicKey) {
  const [body, sig] = String(token).split(".");
  if (!body || !sig) return null;
  const ok = await crypto.subtle.verify({ name: "Ed25519" }, publicKey, b64urlDecode(sig), enc.encode(body));
  return ok ? JSON.parse(dec.decode(b64urlDecode(body))) : null;
}

// ---------- short-lived HMAC tokens (account sessions) ----------
export async function hmacToken(secret, payload) {
  const body = b64url(enc.encode(JSON.stringify(payload)));
  const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = await crypto.subtle.sign("HMAC", key, enc.encode(body));
  return `${body}.${b64url(mac)}`;
}
export async function readHmacToken(secret, token, now = Date.now() / 1000) {
  const [body, mac] = String(token || "").split(".");
  if (!body || !mac) return null;
  const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const expected = b64url(await crypto.subtle.sign("HMAC", key, enc.encode(body)));
  if (!safeEqual(mac, expected)) return null;
  const payload = JSON.parse(dec.decode(b64urlDecode(body)));
  if (typeof payload.exp !== "number" || payload.exp < now) return null;
  return payload;
}
