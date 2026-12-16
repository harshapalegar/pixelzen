// Visit counts, served from pixelzen.app itself. Blocklists such as EasyPrivacy drop requests to analytics.*
// hosts and paths named "event" or "collect", which silently hid every visitor using uBlock Origin, AdGuard or
// Brave. These neutral first-party paths go over the ANALYTICS service binding to the pixelzen-analytics
// Worker (analytics/), with the visitor's own headers, so location, browser and owner exclusion still work.
const PATHS = { "/zen/z.js": "/js/script.js", "/zen/p": "/api/event" };
const ORIGIN = "https://analytics.pixelzen.app";

export async function onRequest({ request, env }) {
  const target = PATHS[new URL(request.url).pathname];
  if (!target) return new Response("Not found", { status: 404 });
  const isScript = target.endsWith(".js");
  if (isScript ? request.method !== "GET" && request.method !== "HEAD" : request.method !== "POST") {
    return new Response(null, { status: 405 });
  }
  const forwarded = new Request(ORIGIN + target, request);
  try {
    if (env.ANALYTICS) return await env.ANALYTICS.fetch(forwarded);
  } catch (error) {
    console.error("analytics proxy", target, error?.message);
  }
  // Without the binding (a preview, or the Worker briefly down) the page keeps working: no script, no count.
  return isScript
    ? new Response("/* visit counts unavailable */", { headers: { "content-type": "text/javascript", "cache-control": "no-store" } })
    : new Response(null, { status: 202 });
}
