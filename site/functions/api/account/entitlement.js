// POST /api/account/entitlement { session, device, deviceName?, appVersion?, move? }: what this Mac may do.
// { status: "active", key, token, … } activates it on the account's license; { status: "none", trialAvailable } doesn't.
import { handle, json, readJSON } from "../../../src/lib/http.js";
import { entitlement } from "../../../src/lib/accounts.js";

export const onRequestPost = handle(async (context) => {
  const { request, env } = context;
  return json(await entitlement(env, await readJSON(request), { defer: (work) => context.waitUntil(work) }));
});
