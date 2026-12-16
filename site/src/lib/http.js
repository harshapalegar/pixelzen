// JSON responses and request parsing for the API.
import { recordOpsEvent } from "./people-log.js";

export function json(data, status = 200, headers = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", ...headers },
  });
}

/** An error the app and site can show as-is: { error: code, message }. */
export function fail(status, code, message) {
  return json({ error: code, message }, status);
}

export class HttpError extends Error {
  constructor(status, code, message) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

/** Parses a small JSON body; rejects anything else so handlers can trust the shape. */
export async function readJSON(request, maxBytes = 16 * 1024) {
  const type = request.headers.get("content-type") || "";
  if (!type.includes("application/json")) throw new HttpError(415, "bad_request", "Send JSON.");
  const text = await request.text();
  if (text.length > maxBytes) throw new HttpError(413, "bad_request", "That request is too large.");
  try {
    const value = JSON.parse(text);
    if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error();
    return value;
  } catch {
    throw new HttpError(400, "bad_request", "That isn't valid JSON.");
  }
}

/** Wraps a handler so thrown HttpErrors become JSON errors and anything else a logged 500. */
export function handle(fn) {
  return async (context) => {
    try {
      return await fn(context);
    } catch (err) {
      const known = err instanceof HttpError;
      if (!known) console.error("api error", err && err.stack ? err.stack : err);
      noteFailure(context, known ? err.status : 500, known ? err.code : "server_error", known ? null : err?.message);
      if (known) {
        const { devices, maxDevices, plan } = err;
        return json({ error: err.code, message: err.message, devices, maxDevices, plan }, err.status);
      }
      return fail(500, "server_error", "Something went wrong on our side. Please try again.");
    }
  };
}

/** Keeps a failed call for people.pixelzen.app's Operations page, after the response when the runtime allows it. */
function noteFailure(context, status, code, message) {
  const db = context?.env?.DB;
  if (!db) return;
  let route = "?";
  try { route = new URL(context.request.url).pathname; } catch { /* no request: a test calling the handler bare */ }
  const work = recordOpsEvent(db, { route, status, code, message });
  if (typeof context.waitUntil === "function") context.waitUntil(work);
}

export const now = () => Math.floor(Date.now() / 1000);

/** Where a request came from, as Cloudflare saw it. */
export const clientIP = (request) => request.headers.get("cf-connecting-ip") || "";

/** The network an address is in: an IPv4 address whole, an IPv6 one's /64 (a Mac changes the rest of it every day). */
export function network(ip) {
  const s = String(ip || "").trim().toLowerCase();
  if (!s.includes(":")) return s;
  const [head, tail] = s.split("::");
  const front = head ? head.split(":") : [], back = tail ? tail.split(":") : [];
  const groups = tail == null ? front : [...front, ...Array(Math.max(0, 8 - front.length - back.length)).fill("0"), ...back];
  return groups.slice(0, 4).map((g) => g.replace(/^0+(?=.)/, "")).join(":");
}

export function isEmail(value) {
  return typeof value === "string" && value.length <= 254 && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);
}

export function cleanText(value, max = 120) {
  if (typeof value !== "string") return null;
  const s = value.replace(/[\u0000-\u001f\u007f]/g, "").trim();
  return s ? s.slice(0, max) : null;
}

/** The response with each Set-Cookie value added (a header that can repeat, so never folded into one). */
export function withCookies(response, cookies = []) {
  for (const c of cookies) response.headers.append("set-cookie", c);
  return response;
}

/** A redirect that's never cached, with cookies. */
export const redirect = (location, cookies = []) =>
  withCookies(new Response(null, { status: 302, headers: { location, "cache-control": "no-store" } }), cookies);
