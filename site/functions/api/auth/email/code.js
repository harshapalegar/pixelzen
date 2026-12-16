// POST /api/auth/email/code { email, code, device } → { session, account }: the 6-digit code from the email, typed into
// the app on the Mac that asked for it.
import { handle, json, readJSON } from "../../../../src/lib/http.js";
import { emailCodeSignIn } from "../../../../src/lib/accounts.js";

export const onRequestPost = handle(async ({ request, env }) => json(await emailCodeSignIn(env, await readJSON(request))));
