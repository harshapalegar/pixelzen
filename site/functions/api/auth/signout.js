// POST /api/auth/signout: signs this browser out of the site (the app keeps its own sign-in).
import { handle, json, withCookies } from "../../../src/lib/http.js";
import { signOutCookies } from "../../../src/lib/accounts.js";

export const onRequestPost = handle(async () => withCookies(json({ signedOut: true }), signOutCookies()));
