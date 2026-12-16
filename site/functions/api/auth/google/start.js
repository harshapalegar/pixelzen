// GET /api/auth/google/start?device=<hash>: the app's browser sheet starts here, and is sent on to Google.
// GET /api/auth/google/start?web=1&next=/account/: "Continue with Google" on the site, back to `next` signed in.
import { handle, clientIP, HttpError, redirect } from "../../../../src/lib/http.js";
import { startSignIn } from "../../../../src/lib/accounts.js";
import { takeVisitorSlot } from "../../../../src/lib/email-log.js";

const SIGNINS_PER_HOUR = 60;

export const onRequestGet = handle(async ({ request, env }) => {
  const url = new URL(request.url);
  if (!(await takeVisitorSlot(env.DB, { ip: clientIP(request), kind: "signin", limit: SIGNINS_PER_HOUR, seconds: 3600 }))) {
    throw new HttpError(429, "slow_down", "Too many sign-ins from your network. Try again in a little while.");
  }
  const q = url.searchParams;
  return redirect(await startSignIn(env, { origin: url.origin, device: q.get("device"), web: q.get("web") === "1", next: q.get("next") }));
});
