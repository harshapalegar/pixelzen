// GET /api/me → { signedIn: false } or { signedIn: true, account, plan, macs }: the account page and the nav.
// A stale cookie is cleared.
import { handle, json, withCookies } from "../../src/lib/http.js";
import { webAccount, accountOverview, signOutCookies } from "../../src/lib/accounts.js";

export const onRequestGet = handle(async ({ request, env }) => {
  const account = await webAccount(env, request);
  if (!account) {
    const stale = /(?:^|;\s*)pz_(?:session|in)=/.test(request.headers.get("cookie") || "");
    return withCookies(json({ signedIn: false }), stale ? signOutCookies() : []);
  }
  return json({ signedIn: true, ...(await accountOverview(env, account)) });
});
