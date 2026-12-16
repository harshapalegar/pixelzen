// Every PixelZen email, welcome to goodbye (designs: Paper page "Emails"). Each returns { subject, html, text }.
// The story is hiring Zen: an offer letter, orientation, a contract review, an exit interview.
//
// Sent: signInEmail by accounts.js, newMacEmail and macsFullEmail by notices.js. Nothing sends the others yet. The
// privacy page says we email you only about your account and no newsletters unless you ask, so the ones that aren't
// about your account (first-week tips, release notes) refuse to render without an unsubscribe link, and need consent
// before anything sends them.

import { PLANS } from "./plans.js";
import {
  SITE, C, esc, shortDate, macs, firstName, px, p, strong, link, box, square, rows, chip, note, render, button,
} from "./email-kit.js";

const REPLY = "Reply to this email and a human answers.";

const planName = (license) => PLANS[license.plan]?.name || license.plan;
const planLine = (license) => `${esc(planName(license)).toUpperCase()} · ${macs(license.max_devices).toUpperCase()}`;
const hi = (license) => { const n = firstName(license.name); return n ? `Hi ${n}, ` : ""; };
const cap = (s) => s.charAt(0).toUpperCase() + s.slice(1);
/** A greeting and a sentence that may start the paragraph. */
const greet = (license, sentence) => { const h = hi(license); return h ? h + sentence : cap(sentence); };
const now = () => Math.floor(Date.now() / 1000);

function optOut(url, label) {
  if (!url) throw new Error("this email needs an unsubscribe link");
  return { html: link(url, label, C.soft), text: `${label}: ${url}` };
}

const textOf = (...lines) => lines.filter((l) => l != null && l !== false).join("\n");
function email({ subject, text, ...design }) {
  return { subject, html: render({ subject, ...design }), text };
}

function table2(a, b) {
  return `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0"><tr><td valign="top">${a}</td><td align="right" valign="top">${b}</td></tr></table>`;
}

// ---------- Macs ----------

const MACS_SHOWN = 6;

/** One row per Mac on a plan (the first few of a big team's), then the free seats. `devices`: [{ name, detail, isNew }]. */
function macList(devices, max) {
  const cell = (opts) => `<table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr>${square(34, 22, opts)}</tr></table>`;
  const shown = devices.slice(0, MACS_SHOWN), more = devices.length - shown.length;
  const list = shown.map((d) => ({
    left: cell({ bg: d.isNew ? C.amber : "#FFFFFF" }), title: esc(d.name || "Mac"), text: d.detail ? esc(d.detail) : "",
    right: d.isNew ? chip("NEW") : "",
  }));
  if (more) list.push({ left: cell({}), text: `and ${more} more` });
  const free = max - devices.length;
  if (free > 0) list.push({ left: cell({ dashed: true }), text: free === 1 ? "One free seat" : `${free} free seats` });
  return `<div style="border-bottom:3px solid ${C.island};padding-bottom:10px">${table2(px("MACS ON THIS PLAN", { size: 18 }), px(`${devices.length} / ${max}`, { size: 18, color: C.island }))}</div>${rows(list, { slot: 56, top: false })}`;
}

/** 05: a Mac started using the plan. `devices` includes it, marked isNew. */
export function newMacEmail(license, { deviceName, devices = [], at = now() }) {
  const name = deviceName || "a new Mac";
  return email({
    subject: `Zen moved in on ${name}`,
    preheader: "If that was you, there's nothing to do.",
    tag: "SECURITY NOTICE",
    eyebrow: `${esc(planName(license)).toUpperCase()} PLAN · ${shortDate(at).toUpperCase()}`,
    headline: "Zen moved in<br>on a new Mac.",
    lede: `PixelZen was just activated on <b>${esc(name)}</b>. If that was you, there's nothing to do.`,
    mood: "awake", moodAlt: "Zen looking around its new desk", shadow: C.island,
    body: macList(devices, license.max_devices),
    sections: [note({ icon: "warn", w: 33, h: 30, isWarning: true, title: "NOT YOU?", html: "Reply to this email: we'll free that Mac, and Zen stops there at its next check-in. Then sign out of Google on Macs you don't know." })],
    foot: `Sent because a new Mac started using your plan. ${REPLY}`,
    text: textOf(`PixelZen was just activated on ${name}. If that was you, there's nothing to do.`, "",
      "Not you? Reply to this email: we'll free that Mac, and Zen stops there at its next check-in."),
  });
}

const choice = (letter, title, text, isMain) => box(
  `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0"><tr><td width="42" valign="top">${px(letter, { size: 30, color: C.island })}</td><td>${strong(title)}${p(text, { size: 14, color: isMain ? "#3A2A00" : C.soft, pad: "2px 0 0" })}</td></tr></table>`,
  { bg: isMain ? C.amber : "#FFFFFF", pad: "16px 20px", shadow: `5px 5px 0 ${C.island}` });

/** 06: PixelZen couldn't activate, every Mac on the plan is taken. `oldest`: the Mac a move would sign out. */
export function macsFullEmail(license, { deviceName, oldest }) {
  const max = license.max_devices, name = deviceName || "a new Mac";
  const leaves = oldest ? `Zen leaves “${oldest}” and starts here.` : "Zen leaves the Mac seen longest ago and starts here.";
  const more = ["Need more Macs?", "Reply to this email and we'll sort it out."];
  return email({
    subject: "Zen's desk is taken",
    preheader: `Your ${planName(license)} plan is already on ${macs(max)}. Here's how to make room.`,
    tag: "ACTIVATION PAUSED",
    eyebrow: `${esc(planName(license)).toUpperCase()} PLAN · ${max} OF ${macs(max).toUpperCase()} IN USE`,
    headline: "Zen's desk<br>is taken.",
    lede: `You tried to start PixelZen on <b>${esc(name)}</b>, but your ${esc(planName(license))} plan is already on ${max === 1 ? "another Mac" : `${max} others`}. Pick one:`,
    mood: "confused", moodAlt: "Zen tilting its head, puzzled",
    body: `${choice("A", "Move Zen to that Mac", `In PixelZen, choose “Move it to this Mac”. ${esc(leaves)}`, true)}<div style="height:16px;line-height:16px;font-size:0">&nbsp;</div>${choice("B", more[0], more[1], false)}`,
    sections: [note({ icon: "hourglass", h: 36, title: "A MAC YOU DON'T USE ANYMORE?", html: "It frees its seat by itself after 90 days. No need to wait: move Zen from the new Mac, or reply and we'll free it." })],
    foot: `Sent because PixelZen couldn't start on a Mac on your plan. ${REPLY}`,
    text: textOf(`You tried to start PixelZen on ${name}, but your ${planName(license)} plan is already on ${max === 1 ? "another Mac" : `${max} others`}.`, "",
      `A. Move Zen to that Mac: in PixelZen, choose "Move it to this Mac". ${leaves}`,
      `B. ${more[0]}: ${more[1]}`, "",
      "A Mac you don't use anymore frees its seat after 90 days, or reply and we'll free it now."),
  });
}

// ---------- first week (not about the purchase: consent first) ----------

const said = (when, words, does) => `<tr><td class="hide" width="66" valign="top" style="padding-top:13px">${px(when, { size: 18 })}</td><td style="padding-bottom:16px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0"><tr><td bgcolor="${C.island}" style="background:${C.island};border-radius:16px 16px 16px 4px;padding:13px 18px">${p(`“${words}”`, { size: 16, color: C.dial, weight: 600 })}</td></tr></table>${p(does, { size: 14, pad: "6px 0 0 4px" })}</td></tr>`;

/** 07: day 1. */
export function dayOneEmail({ unsubscribeUrl } = {}) {
  const out = optOut(unsubscribeUrl, "No more tips");
  const asks = [
    ["08:30", "What's on my calendar? And move the 3 o'clock to 4.", "Reads your day out loud and moves it."],
    ["11:00", "Put every screenshot from this week in one folder.", "Tidies up while you keep typing."],
    ["15:00", "Draft a reply to Sam saying Friday works.", "Writes it, then asks before sending."],
  ];
  return email({
    subject: "Three things to say to Zen today",
    preheader: "Hold Option, say it, let go.",
    tag: "DAY 1 · ORIENTATION", eyebrow: "THREE THINGS TO SAY TODAY",
    headline: "Your first day<br>with Zen.",
    lede: "Hold ⌥ Option, say it, let go. Zen does the work on your Mac and answers out loud.",
    mood: "speak", moodAlt: "Zen talking",
    body: `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0">${asks.map((a) => said(...a)).join("")}</table>`,
    sections: [note({ icon: "chat", w: 34, h: 31, title: "ZEN ASKS FIRST", html: "Deleting, sending, buying? Zen stops and waits for your yes. You choose how much it may do on its own in Settings › Privacy." })],
    foot: `You get a few tips in your first week. ${out.html}. ${REPLY}`,
    text: textOf("Your first day with Zen. Hold Option, say it, let go. Try:", "", ...asks.map(([, w, d]) => `- "${w}" ${d}`), "", out.text),
  });
}

/** 08: day 3, the wake word. */
export function heyZenEmail({ unsubscribeUrl } = {}) {
  const out = optOut(unsubscribeUrl, "No more tips");
  return email({
    subject: "Just say “Hey Zen”",
    preheader: "No key, no hands. Off until you turn it on.",
    tag: "DAY 3 · NEW TRICK", eyebrow: "NO HANDS NEEDED",
    headline: "Say<br>“Hey Zen.”",
    lede: "Turn it on and Zen wakes to its name, no key needed. What it hears while it waits is checked on your Mac and never saved or sent. macOS shows the orange dot while the mic is on.",
    mood: "listen", moodAlt: "Zen listening, sound bars pulsing",
    body: `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="border:3px solid ${C.island}"><tr><td align="center" valign="top" height="140" bgcolor="#5B5B86" style="height:140px;background:#5B5B86;background-image:linear-gradient(172deg,#2B3350 0%,#5B5B86 48%,#C99BB4 100%)"><table role="presentation" cellpadding="0" cellspacing="0" border="0" style="width:84%;max-width:340px"><tr><td bgcolor="${C.island}" style="background:${C.island};border-radius:0 0 26px 26px;padding:16px 22px 18px">${px("LISTENING...", { size: 17, color: C.dim })}${p("“Hey Zen, what's the weather?”", { color: C.dial, pad: "4px 0 0", weight: 500 })}</td></tr></table></td></tr></table>
<div style="padding-top:18px">${box(`${px("TURN IT ON", { size: 18, color: C.island })}${strong("Settings › General › “Hey Zen”")}`, { bg: C.amber, pad: "14px 18px" })}</div>`,
    sections: [note({ icon: "chat", w: 34, h: 31, title: "KEEP TALKING", html: "After Zen answers, it keeps listening for a follow-up. Say “thanks” when you're done." })],
    foot: `You get a few tips in your first week. ${out.html}. ${REPLY}`,
    text: textOf("Say \"Hey Zen\". Turn it on in Settings > General > \"Hey Zen\", and Zen wakes to its name, no key needed.", "",
      "What it hears while it waits is checked on your Mac and never saved or sent. macOS shows the orange dot while the mic is on.", "", out.text),
  });
}

// ---------- updates ----------

/** 10: a release. `release`: an entry of site/changelog.json ({ version, title, changes }), so the notes are the real ones. */
export function releaseEmail(license, { release, unsubscribeUrl }) {
  const out = optOut(unsubscribeUrl, "No more release emails");
  const anchor = `${SITE}/changelog/#v${release.version.replace(/\./g, "-")}`;
  return email({
    subject: `PixelZen ${release.version}: ${release.title}`,
    preheader: "What changed in this update.",
    tag: `PATCH NOTES · ${esc(release.version)}`, eyebrow: "WHAT'S NEW IN PIXELZEN",
    headline: `${esc(release.title)}.`,
    lede: `${esc(release.version)} is out. Zen updates itself while it's quiet, and your settings stay put.`,
    mood: "work", moodAlt: "Zen hard at work on the update",
    body: `${rows(release.changes.map((c, i) => ({ left: px(String(i + 1).padStart(2, "0"), { size: 22, color: C.island }), text: esc(c) })))}${p(link(anchor, "Read the full changelog"), { pad: "8px 0 0" })}`,
    sections: [note({ icon: "heart", w: 35, h: 30, title: "FREE, LIKE ALWAYS", html: "PixelZen is free and open source. Nothing to buy, nothing to do." })],
    foot: `You get these because you asked for release emails. ${out.html}. ${REPLY}`,
    text: textOf(`PixelZen ${release.version}: ${release.title}`, "", ...release.changes.map((c) => `- ${c}`), "", anchor, "", out.text),
  });
}

// ---------- signing in ----------

/** The sign-in link (and, asked for by the app, its 6-digit code). Works once, for `minutes`. */
export function signInEmail({ link: url, code = null, minutes = 15 }) {
  const digits = code ? `${code.slice(0, 3)} ${code.slice(3)}` : null;
  const codeBox = digits
    ? box(`${px("OR TYPE THIS CODE IN PIXELZEN", { size: 18, color: C.island })}<div style="padding-top:8px">${px(digits, { size: 58, color: C.island, spacing: 0.12 })}</div>${p("Opened this on your phone? Type the code into PixelZen on your Mac instead.", { size: 14, pad: "6px 0 0" })}`,
      { pad: "18px 22px", shadow: `5px 5px 0 ${C.island}` })
    : "";
  return email({
    subject: code ? `Your PixelZen sign-in code: ${digits}` : "Sign in to PixelZen",
    preheader: code ? "Press the button on this Mac, or type the code into PixelZen." : `The link works once, for ${minutes} minutes.`,
    tag: "SIGN IN", eyebrow: `WORKS ONCE · FOR ${minutes} MINUTES`,
    headline: "Here's your<br>way in.",
    lede: code
      ? "Press the button on the Mac where PixelZen is asking, and Zen carries on by itself."
      : "Press the button to sign in to PixelZen in this browser.",
    mood: "awake", moodAlt: "Zen waiting by the door",
    body: `${button(url, "SIGN IN TO PIXELZEN")}${codeBox ? `<div style="padding-top:22px">${codeBox}</div>` : ""}`,
    sections: [note({ icon: "lock", w: 30, h: 34, title: "DIDN'T ASK FOR THIS?", html: "Then someone typed your email by mistake. Ignore this email: nobody can sign in without it." })],
    foot: `Sent because someone asked to sign in to PixelZen with this email. ${REPLY}`,
    text: textOf("Sign in to PixelZen:", url, "", code ? `Or type this code into PixelZen on your Mac: ${digits}` : null, code ? "" : null,
      `The link${code ? " and the code work" : " works"} once, for ${minutes} minutes. Didn't ask for this? Ignore this email: nobody can sign in without it.`),
  });
}
