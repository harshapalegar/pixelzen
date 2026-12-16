// POST /api/auth/email/start { email, device?, next? } → { sent, email, expiresIn, app }: emails a sign-in link. From the
// app (`device`), the email also has a 6-digit code to type in. A handful an hour per address and per network.
import { handle, json, readJSON, clientIP, HttpError } from "../../../../src/lib/http.js";
import { startEmailSignIn } from "../../../../src/lib/accounts.js";
import { takeSlot, takeVisitorSlot } from "../../../../src/lib/email-log.js";

const PER_NETWORK = 20;
const PER_ADDRESS = 5;

export const onRequestPost = handle(async ({ request, env }) => {
  const body = await readJSON(request);
  if (typeof body.website === "string" && body.website) return json({ sent: true }); // a bot filled the hidden field
  if (!(await takeVisitorSlot(env.DB, { ip: clientIP(request), kind: "signin_email", limit: PER_NETWORK, seconds: 3600 }))) {
    throw new HttpError(429, "slow_down", "Too many sign-in emails from your network. Try again in a little while.");
  }
  const address = typeof body.email === "string" ? body.email.trim().toLowerCase() : "";
  if (address && !(await takeSlot(env.DB, { email: address, kind: "signin_email", limit: PER_ADDRESS, seconds: 3600 }))) {
    throw new HttpError(429, "slow_down", "We've sent this address a few sign-in emails already. Check your inbox (and spam), or try again in an hour.");
  }
  const origin = new URL(request.url).origin;
  return json(await startEmailSignIn(env, { origin, email: body.email, device: body.device, next: body.next }));
});
