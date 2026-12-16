// POST /api/auth/email/verify { token } → { account, app?, next? }: the sign-in link's page, after "Sign in" is pressed
// (a press, not the page load, so a mail scanner that opens links can't use it up). Signs this browser in; for a link
// the app asked for, `app` is the pixelzen://signed-in link that hands that Mac its code.
import { handle, json, readJSON, withCookies } from "../../../../src/lib/http.js";
import { verifyEmailLink } from "../../../../src/lib/accounts.js";

export const onRequestPost = handle(async ({ request, env }) => {
  const { cookies, ...result } = await verifyEmailLink(env, await readJSON(request));
  return withCookies(json(result), cookies);
});
