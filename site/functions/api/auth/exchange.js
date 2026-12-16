// POST /api/auth/exchange { code, device } → { session, account }: the app trades its one-time sign-in code.
import { handle, json, readJSON } from "../../../src/lib/http.js";
import { exchangeCode } from "../../../src/lib/accounts.js";

export const onRequestPost = handle(async ({ request, env }) => json(await exchangeCode(env, await readJSON(request))));
