// POST /api/license/deactivate (see src/lib/licensing.js)
import { handle, json, readJSON } from "../../../src/lib/http.js";
import { deactivate } from "../../../src/lib/licensing.js";

export const onRequestPost = handle(async ({ request, env }) => {
  const body = await readJSON(request);
  return json(await deactivate(env, body));
});
