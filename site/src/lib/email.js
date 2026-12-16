// Transactional email. Each one goes to PixelZen Mail (the pixelzen-mail Worker, over the MAIL service binding), which
// keeps it, adds an open pixel and tracked links, sends it through Amazon SES from EMAIL_FROM, and follows its
// delivery, opens and clicks at mail.pixelzen.app. If that can't send it, Cloudflare Email Sending does, from
// EMAIL_FALLBACK_FROM (the address onboarded there), and Mail keeps an untracked copy. Without the binding (tests,
// preview) it's Cloudflare alone, and without CF_ACCOUNT_ID/CF_EMAIL_TOKEN too the send is skipped and logged. What the emails say: email-templates.js.

export * from "./email-templates.js";

const cloudflareReady = (env) => Boolean(env.CF_ACCOUNT_ID && env.CF_EMAIL_TOKEN);
export const emailReady = (env) => Boolean(env.MAIL) || cloudflareReady(env);

/** `kind` names the email in the dashboard (sign_in, new_mac, …); `ref` ties it to a record. */
export async function sendEmail(env, { to, subject, html, text, kind = "other", ref = "" }) {
  const message = {
    kind, ref: String(ref ?? ""), to, subject, html, text,
    from: env.EMAIL_FROM || "licenses@pixelzen.app", fromName: "PixelZen", replyTo: env.EMAIL_REPLY_TO || "hello@pixelzen.app",
    test: env.EMAIL_TEST === "1",
  };
  const forceFallback = env.EMAIL_TEST === "1" && env.EMAIL_FORCE_FALLBACK === "1";
  if (env.MAIL && !forceFallback) {
    try {
      const r = await env.MAIL.send(message);
      if (r?.ok) return { sent: true };
      console.error("mail service didn't send", kind, r?.error);
    } catch (err) {
      console.error("mail service unreachable", kind, err?.message);
    }
  }
  const result = await sendCloudflare(env, message);
  if (result.sent && env.MAIL) {
    try { await env.MAIL.record({ ...message, from: fallbackFrom(env), via: "cloudflare" }); } catch { /* the email went out; the copy is a nicety */ }
  }
  return result;
}

const fallbackFrom = (env) => env.EMAIL_FALLBACK_FROM || "licenses@mail.pixelzen.app";

async function sendCloudflare(env, { to, subject, html, text, replyTo }) {
  if (!cloudflareReady(env)) return { sent: false, reason: "not_configured" };
  try {
    const res = await fetch(`https://api.cloudflare.com/client/v4/accounts/${env.CF_ACCOUNT_ID}/email/sending/send`, {
      method: "POST",
      headers: { authorization: `Bearer ${env.CF_EMAIL_TOKEN}`, "content-type": "application/json" },
      body: JSON.stringify({ to, from: { address: fallbackFrom(env), name: "PixelZen" }, reply_to: replyTo, subject, html, text }),
    });
    const data = await res.json().catch(() => null);
    if (res.ok && data?.success && (data.result?.delivered?.length || data.result?.queued?.length)) return { sent: true };
    console.error("email not accepted", res.status);
    return { sent: false, reason: res.ok ? "not_accepted" : `http_${res.status}` };
  } catch {
    console.error("email request failed");
    return { sent: false, reason: "network_error" };
  }
}
