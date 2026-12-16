// pixelzen.app/go/<name>: campaign links made in PixelZen Analytics (analytics.pixelzen.app → Campaigns).
// The analytics Worker counts the click (a per-day total, nothing about the person) and answers with a redirect
// to the page, tagged with the link's source, medium and campaign. Reached over the ANALYTICS service binding.
const SLUG_RE = /^[a-z0-9][a-z0-9-]{0,47}$/;

export async function onRequest({ request, env, params }) {
  if (request.method !== "GET" && request.method !== "HEAD") return new Response(null, { status: 405 });
  const slug = String(params.slug ?? "").toLowerCase();
  if (!SLUG_RE.test(slug)) return Response.redirect(new URL("/", request.url).toString(), 302);
  try {
    if (env.ANALYTICS) {
      const res = await env.ANALYTICS.fetch(
        new Request(`https://analytics.pixelzen.app/api/go/pixelzen-web/${slug}`, { method: request.method, headers: request.headers, redirect: "manual" }),
      );
      const to = res.headers.get("location");
      if (res.status >= 300 && res.status < 400 && to && /^https:\/\/(www\.)?pixelzen\.app\//.test(to)) {
        return new Response(null, { status: 302, headers: { location: to, "cache-control": "no-store" } });
      }
    }
  } catch (error) {
    console.error("campaign link", slug, error?.message);
  }
  // Analytics unreachable: still land on the site, credited to the link by name.
  return new Response(null, { status: 302, headers: { location: `/?ref=${slug}`, "cache-control": "no-store" } });
}
