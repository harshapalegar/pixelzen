// GET /api/auth/google/callback: Google sends the person back here. From the app, they go on to it with a one-time
// code; from the site, back to the page they started on, signed in.
import { handle, redirect } from "../../../../src/lib/http.js";
import { finishSignIn } from "../../../../src/lib/accounts.js";

export const onRequestGet = handle(async ({ request, env }) => {
  const url = new URL(request.url);
  const q = url.searchParams;
  const { location, cookies } = await finishSignIn(env, { origin: url.origin, code: q.get("code"), state: q.get("state"), error: q.get("error") });
  return redirect(location, cookies);
});
