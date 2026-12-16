// The pieces every PixelZen email is built from (Paper page "Emails"): notch header, hero card with Zen, panels, the
// pixel footer. Tables and inline styles, because Gmail and Outlook drop most of the rest. What degrades:
//   - VT323 loads in Apple Mail and iOS Mail only. Everywhere else labels are Menlo/Courier, which is much wider, so
//     the inline size suits that and the `v…` classes set VT323's own size where web fonts work.
//   - Outlook for Windows has no hard shadows and shows only a GIF's first frame.
//   - Art is PNG and GIF, never SVG. Zen sits inside the white card: a GIF can't overhang two backgrounds.
// Every string passed as `html` is trusted markup: run anything from a buyer (names, Macs, keys) through esc().

export const SITE = "https://pixelzen.app";
const ASSETS = `${SITE}/assets/email`;

export const C = {
  island: "#000000", desk: "#ECECEA", paper: "#F4F4F1", dial: "#F4F4F1", dim: "#A3A3A0", line: "#E2E2DE",
  body: "#33332F", soft: "#555555", label: "#444444", amber: "#FFB224", mint: "#46E0A0", warn: "#FF5A3C",
};

export const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const toDate = (unix) => new Date(unix * 1000);
export const date = (unix) => toDate(unix).toLocaleDateString("en-US", { year: "numeric", month: "long", day: "numeric", timeZone: "UTC" });
export const shortDate = (unix, withYear = true) =>
  toDate(unix).toLocaleDateString("en-US", { month: "short", day: "numeric", ...(withYear ? { year: "numeric" } : {}), timeZone: "UTC" });
export const macs = (n) => (n === 1 ? "1 Mac" : `${n} Macs`);
export const firstName = (name) => String(name ?? "").trim().split(/\s+/)[0].slice(0, 40);
const UI = "-apple-system,BlinkMacSystemFont,'SF Pro Text','Helvetica Neue',Helvetica,Arial,sans-serif";
const DISPLAY = "-apple-system,BlinkMacSystemFont,'SF Pro Display','Helvetica Neue',Helvetica,Arial,sans-serif";
const PIXEL = "Menlo,Consolas,'Courier New',monospace";
const table = (attrs, rows) => `<table role="presentation" cellpadding="0" cellspacing="0" border="0" ${attrs}>${rows}</table>`;
const gap = (h) => `<tr><td height="${h}" style="height:${h}px;line-height:${h}px;font-size:0">&nbsp;</td></tr>`;

/** Pixel label. `size` is VT323's; the fallback font is inlined at about two thirds of it. */
export const px = (html, { size = 19, color = C.label, spacing = 0.06 } = {}) =>
  `<span class="v v${size}" style="font-family:${PIXEL};font-size:${Math.round(size * 0.66)}px;line-height:1.15;font-weight:700;letter-spacing:${spacing}em;color:${color}">${html}</span>`;
export const p = (html, { size = 15, color = C.soft, pad = "0", weight = 400 } = {}) =>
  `<p style="margin:0;padding:${pad};font-family:${UI};font-size:${size}px;line-height:${Math.round(size * 1.5)}px;font-weight:${weight};color:${color}">${html}</p>`;
export const strong = (html, color = C.island) => p(html, { size: 16, color, weight: 700 });
export const link = (href, html, color = C.island) => `<a href="${esc(href)}" style="color:${color};text-decoration:underline;font-weight:500">${html}</a>`;

export const button = (href, label, { size = 25, bg = C.amber, color = C.island, border = C.island, shadow = C.island, pad = "14px 22px" } = {}) =>
  table('class="btn" style="border-collapse:separate;margin:0 6px 6px 0"', `<tr><td bgcolor="${bg}" style="background:${bg};border:3px solid ${border};box-shadow:6px 6px 0 ${shadow}"><a href="${esc(href)}" style="display:block;padding:${pad};text-decoration:none;color:${color}">${px(`${label}&nbsp;→`, { size, color, spacing: 0.02 })}</a></td></tr>`);

/** Crisp 6px 5-color Zen pixel mosaic accent strip (matches site .launch-pixel-strip, 100% table-based). */
export const pixelStrip = (h = 6) =>
  table('width="100%"', `<tr>${["#8FD8FF", "#B9A3F0", "#FF72B8", "#FFB224", "#46E0A0"].map((bg) =>
    `<td width="20%" height="${h}" bgcolor="${bg}" style="background:${bg};height:${h}px;line-height:${h}px;font-size:0">&nbsp;</td>`).join("")}</tr>`);

/** Any box: border, optional hard shadow. */
export const box = (html, { bg = "#FFFFFF", border = `3px solid ${C.island}`, shadow = "", pad = "20px 22px", cls = "" } = {}) =>
  table('width="100%" style="border-collapse:separate"', `<tr><td class="${cls}" bgcolor="${bg}" style="background:${bg};border:${border};${shadow ? `box-shadow:${shadow};` : ""}padding:${pad}">${html}</td></tr>`);

/** Two boxes side by side, stacked on a phone. */
export const pair = (a, b) =>
  table('width="100%"', `<tr><td class="stack" width="48%" valign="top">${a}</td><td class="stack-gap" width="4%" style="font-size:0;line-height:20px">&nbsp;</td><td class="stack" width="48%" valign="top">${b}</td></tr>`);

/** A bar filled to `percent`, with a label at each end. */
export function meter(percent, { left = "", right = "", fill = C.amber, rest = "#FFFFFF" } = {}) {
  const pct = Math.max(2, Math.min(98, Math.round(percent)));
  const cell = (w, bg, border = "") => `<td width="${w}%" height="20" bgcolor="${bg}" style="background:${bg};height:20px;font-size:0;line-height:20px;${border}">&nbsp;</td>`;
  return table(`width="100%" style="border:3px solid ${C.island}"`, `<tr>${cell(pct, fill)}${cell(100 - pct, rest, `border-left:3px solid ${C.island}`)}</tr>`)
    + table('width="100%"', `<tr><td style="padding-top:8px">${px(left, { size: 17 })}</td><td align="right" style="padding-top:8px">${px(right, { size: 17, color: C.island })}</td></tr>`);
}

/** A filled, outlined or dashed square: a Mac in a list, a seat in a meter. */
export const square = (w, h, { bg = "#FFFFFF", dashed = false } = {}) =>
  `<td width="${w}" height="${h}" bgcolor="${bg}" style="width:${w}px;height:${h}px;background:${bg};border:${dashed ? "2px dashed #9A9A96" : `3px solid ${C.island}`};font-size:0;line-height:0">&nbsp;</td>`;

/** Rows with a fixed left slot: [{ left, title, text, right }]. */
export const rows = (list, { slot = 52, dark = false, top = true } = {}) => {
  const line = dark ? "#2A2A2A" : C.line;
  return table('width="100%"', list.map((r, i) => {
    const border = i || top ? `border-top:1px solid ${line};` : "";
    return `<tr><td width="${slot}" valign="top" style="${border}padding:16px 0">${r.left || "&nbsp;"}</td><td valign="top"${r.right ? "" : ' colspan="2"'} style="${border}padding:16px 0">${r.title ? strong(r.title, dark ? C.dial : C.island) : ""}${r.text ? p(r.text, { color: dark ? C.dim : C.soft, pad: "3px 0 0" }) : ""}</td>${r.right ? `<td align="right" valign="top" style="${border}padding:16px 0">${r.right}</td>` : ""}</tr>`;
  }).join(""));
};

export const chip = (html, { bg = C.amber, border = C.island, color = C.island } = {}) =>
  `<span style="display:inline-block;white-space:nowrap;padding:3px 9px;background:${bg};border:2px solid ${border}">${px(html, { size: 17, color })}</span>`;

export const darkPanel = (html) =>
  table('width="100%"', `<tr><td class="pad" bgcolor="${C.island}" style="background:${C.island};padding:32px 40px 22px">${html}</td></tr>`);

/** An icon, a pixel heading and a line: the closing note on most emails. */
export const note = ({ icon, w = 30, h = 34, title, html, isWarning = false }) =>
  box(table('width="100%"', `<tr><td width="${w + 20}" valign="top"><img src="${ASSETS}/icon-${icon}.png" width="${w}" height="${h}" alt="" style="display:block;border:0"></td><td valign="top">${px(title, { color: isWarning ? "#B82D13" : C.island })}${p(html, { pad: "7px 0 0" })}</td></tr>`),
    { pad: "24px 36px 26px", cls: "pad", border: `3px solid ${isWarning ? C.warn : C.island}`, shadow: isWarning ? `6px 6px 0 ${C.warn}` : "" });

/** The hero card: what it's about, the headline, Zen, then whatever the email is for. */
const hero = ({ eyebrow, headline, lede, mood, moodAlt, body, shadow = C.amber, eyebrowBadge = false }) => {
  const eyebrowHtml = eyebrowBadge
    ? `<div style="padding:0 0 16px"><span style="display:inline-block;background:${C.amber};border:2px solid ${C.island};box-shadow:3px 3px 0 ${C.island};padding:4px 10px 3px"><span class="pz-blink" style="display:inline-block;width:7px;height:7px;background:${C.island};vertical-align:1px;margin-right:7px"></span>${px(eyebrow, { size: 18, color: C.island, spacing: 0.07 })}</span></div>`
    : `<div style="padding:6px 0 14px">${px(eyebrow)}</div>`;
  return box(`${table('width="100%"', `<tr><td class="stack hero-text" valign="top">
${eyebrowHtml}
<h1 class="h1" style="margin:0;font-family:${DISPLAY};font-size:42px;line-height:42px;font-weight:800;letter-spacing:-0.045em;color:${C.island}">${headline}</h1></td>
${mood ? `<td class="stack zen" width="150" valign="top" align="right"><img src="${ASSETS}/zen-${mood}.gif" width="150" height="150" alt="${esc(moodAlt)}" style="display:block;border:0;width:150px;height:150px"></td>` : ""}</tr>`)}
${p(lede, { size: 17, color: C.body, pad: "18px 0 0" })}${body ? `<div style="padding-top:24px">${body}</div>` : ""}`,
  { pad: "34px 36px 36px", cls: "pad", shadow: `8px 8px 0 ${shadow}` });
};

const FONT_CSS = `@font-face{font-family:'VT323';font-weight:400;font-style:normal;src:url(${SITE}/fonts/VT323-Regular.ttf) format('truetype')}
:root{color-scheme:light only;supported-color-schemes:light only}
@media screen and (-webkit-min-device-pixel-ratio:0){.v{font-family:VT323,${PIXEL}!important;font-weight:400!important}
${[15, 16, 17, 18, 19, 20, 22, 24, 25, 27, 30, 36, 40, 44, 48, 58, 64].map((n) => `.v${n}{font-size:${n}px!important}`).join("")}}
@media (max-width:620px){.wrap{width:100%!important}.pad{padding:26px 22px!important}.pad-sm{padding:18px 16px!important}.stack{display:block!important;width:100%!important;box-sizing:border-box}.stack-gap{display:block!important;width:100%!important;height:20px}.stack-pad{padding:12px 0 0!important}.left-m{text-align:left!important}.full-m{width:100%!important}.foot-links{text-align:left!important}.zen{text-align:left!important;padding-top:8px}.h1{font-size:36px!important;line-height:37px!important}.key{font-size:15px!important}.hide{display:none!important}}
@media (max-width:620px) and (-webkit-min-device-pixel-ratio:0){.v.key{font-size:22px!important}.v.v58{font-size:50px!important}.btn .v.v27,.btn .v.v25{font-size:21px!important}.btn .v.v22{font-size:18px!important}}`;

/**
 * The whole email. `preheader` is the line inboxes show after the subject. `sections` go under the hero card, each a
 * block from above. `foot` is the closing line of small print.
 */
export function render({ subject, preheader, tag, sections = [], foot, closer = "Zen is waiting<br>in your notch.", banner = "", ribbon = "", ...top }) {
  // banner: an optional full-width piece above the card (a campaign's animated hero).
  // ribbon: an optional launch-bar drawer tucked directly beneath the black notch header.
  const blocks = [...(banner ? [banner] : []), hero(top), ...sections].map((s) => `<tr><td>${s}</td></tr>`).join(gap(28));
  const ribbonRow = ribbon ? `<tr><td align="center" style="padding:0 16px">${ribbon}</td></tr>${gap(22)}` : gap(28);
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="light only"><meta name="supported-color-schemes" content="light only"><title>${esc(subject)}</title><style>${FONT_CSS}</style></head>
<body style="margin:0;padding:0;background:${C.desk};-webkit-text-size-adjust:100%">
<div style="display:none;max-height:0;overflow:hidden;mso-hide:all">${esc(preheader)}${"&#847;&zwnj;&nbsp;".repeat(40)}</div>
${table(`width="100%" bgcolor="${C.desk}" style="background:${C.desk}"`, `<tr><td align="center" style="padding:0 12px 40px">
${table('class="wrap" width="600" style="width:600px;max-width:600px"', `
<tr><td bgcolor="${C.island}" style="background:${C.island};border-radius:0 0 24px 24px;padding:14px 22px 14px 18px">${table('width="100%"', `<tr><td width="46"><a href="${SITE}"><img src="${ASSETS}/brand.png" width="36" height="36" alt="PixelZen" style="display:block;border:0"></a></td><td>${px("PIXELZEN", { size: 22, color: C.dial, spacing: 0.04 })}</td><td align="right">${px(tag, { size: 18, color: C.amber })}</td></tr>`)}</td></tr>
${ribbonRow}${blocks}${gap(12)}
<tr><td><img src="${ASSETS}/pixel-band.png" width="600" alt="" style="display:block;border:0;width:100%;height:auto"></td></tr>
<tr><td class="pad" bgcolor="${C.paper}" style="background:${C.paper};padding:24px 36px 30px">${table('width="100%"', `<tr><td class="stack" valign="bottom" style="font-family:${DISPLAY};font-size:23px;line-height:25px;font-weight:800;letter-spacing:-0.04em;color:${C.island}">${closer}</td><td class="stack foot-links" align="right" valign="bottom" style="padding-top:12px"><a href="${SITE}/download" style="color:${C.island}">${px("DOWNLOAD", { size: 17, color: C.island })}</a>&nbsp;&nbsp;${px("·", { size: 17 })}&nbsp;&nbsp;<a href="${SITE}/support/" style="color:${C.island}">${px("SUPPORT", { size: 17, color: C.island })}</a></td></tr>`)}
<div style="border-top:1px solid #DADAD6;margin-top:18px">${p(`${foot} ${link(SITE, "pixelzen.app", C.soft)}`, { size: 13, pad: "16px 0 0" })}</div></td></tr>`)}
</td></tr>`)}</body></html>`;
}
