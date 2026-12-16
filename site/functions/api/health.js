// GET /api/health: deploy smoke test. Says which integrations are configured, never their values.
import { json } from "../../src/lib/http.js";
import { emailReady } from "../../src/lib/email.js";
import { signInReady } from "../../src/lib/accounts.js";

export async function onRequestGet({ env }) {
  let db = false;
  try { db = Boolean(await env.DB.prepare("SELECT 1 AS ok").first()); } catch { db = false; }
  return json({
    ok: db,
    db,
    signing: Boolean(env.LICENSE_SIGNING_KEY),
    google: signInReady(env),
    email: emailReady(env),
  });
}
