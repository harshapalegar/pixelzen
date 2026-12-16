import { test, expect } from "bun:test";
import { onRequest as go } from "../functions/go/[slug].js";
import { onRequest as zen } from "../functions/zen/[[path]].js";

const req = (path, init) => new Request("https://pixelzen.app" + path, init);

test("campaign links forward to analytics and pass on its redirect to pixelzen.app", async () => {
  let asked = null;
  const env = { ANALYTICS: { fetch: async (r) => { asked = r; return new Response(null, { status: 302, headers: { location: "https://pixelzen.app/pricing/?utm_source=x&ref=launch-x" } }); } } };
  const res = await go({ request: req("/go/launch-x", { headers: { "user-agent": "Mozilla/5.0 Chrome/131" } }), env, params: { slug: "Launch-X" } });
  expect(asked.url).toBe("https://analytics.pixelzen.app/api/go/pixelzen-web/launch-x");
  expect(asked.headers.get("user-agent")).toBe("Mozilla/5.0 Chrome/131");
  expect(res.status).toBe(302);
  expect(res.headers.get("location")).toBe("https://pixelzen.app/pricing/?utm_source=x&ref=launch-x");
});

test("campaign links never redirect off the site, and still land when analytics is down", async () => {
  const offsite = { ANALYTICS: { fetch: async () => new Response(null, { status: 302, headers: { location: "https://evil.example/" } }) } };
  expect((await go({ request: req("/go/a"), env: offsite, params: { slug: "a" } })).headers.get("location")).toBe("/?ref=a");
  const down = { ANALYTICS: { fetch: async () => { throw new Error("down"); } } };
  expect((await go({ request: req("/go/a"), env: down, params: { slug: "a" } })).headers.get("location")).toBe("/?ref=a");
  expect((await go({ request: req("/go/a"), env: {}, params: { slug: "a" } })).headers.get("location")).toBe("/?ref=a");
  expect((await go({ request: req("/go/..%2F"), env: down, params: { slug: "../" } })).headers.get("location")).toBe("https://pixelzen.app/");
});

test("the first-party tracker paths forward only the script and the visit endpoint", async () => {
  const seen = [];
  const env = { ANALYTICS: { fetch: async (r) => { seen.push(r.method + " " + new URL(r.url).pathname); return new Response("ok"); } } };
  expect((await zen({ request: req("/zen/z.js"), env })).status).toBe(200);
  expect((await zen({ request: req("/zen/p", { method: "POST", body: "{}" }), env })).status).toBe(200);
  expect((await zen({ request: req("/zen/p"), env })).status).toBe(405);
  expect((await zen({ request: req("/zen/other"), env })).status).toBe(404);
  expect(seen).toEqual(["GET /js/script.js", "POST /api/event"]);
  expect((await zen({ request: req("/zen/p", { method: "POST", body: "{}" }), env: {} })).status).toBe(202);
});
