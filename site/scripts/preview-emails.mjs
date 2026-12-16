// Every email with sample data, as .html and .txt plus an index: bun site/scripts/preview-emails.mjs [OUT_DIR]
// Art is read from site/public, so a design can be checked before a deploy. Sends nothing.
import { mkdirSync, writeFileSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import * as mail from "../src/lib/email-templates.js";

const site = resolve(import.meta.dir, "..");
const out = resolve(process.argv[2] || resolve(site, "../build/email-preview"));
const at = Date.UTC(2026, 11, 3, 17) / 1000;
const license = (plan, max, extra = {}) => ({
  plan, max_devices: max, name: "Priya Example", status: "active", created_at: at, ...extra,
});
const household = license("household", 3), solo = license("solo", 1);
const unsubscribeUrl = "https://pixelzen.app/unsubscribe/example";
const release = JSON.parse(readFileSync(`${site}/changelog.json`, "utf8"))[0];

const samples = {
  "05-new-mac": mail.newMacEmail(household, { deviceName: "Priya's MacBook Air", at, devices: [{ name: "Priya's MacBook Air", detail: "Just now", isNew: true }, { name: "Studio iMac", detail: "Since Sep 2" }] }),
  "06-macs-full": mail.macsFullEmail(solo, { deviceName: "Ravi's MacBook Pro", oldest: "Studio iMac" }),
  "07-day-1": mail.dayOneEmail({ unsubscribeUrl }),
  "08-hey-zen": mail.heyZenEmail({ unsubscribeUrl }),
  "10-release": mail.releaseEmail(household, { release, unsubscribeUrl }),
};

mkdirSync(out, { recursive: true });
const local = (html) => html.replaceAll("https://pixelzen.app/assets/", `file://${site}/public/assets/`).replaceAll("https://pixelzen.app/fonts/", `file://${site}/public/fonts/`);
for (const [name, m] of Object.entries(samples)) {
  writeFileSync(`${out}/${name}.html`, local(m.html));
  writeFileSync(`${out}/${name}.txt`, `${m.subject}\n\n${m.text}\n`);
  console.log(`${name.padEnd(20)} ${(m.html.length / 1024).toFixed(1).padStart(5)} KB  ${m.subject}`);
}
writeFileSync(`${out}/index.html`, `<!doctype html><meta charset="utf-8"><title>PixelZen emails</title><body style="margin:0;padding:24px;background:#111;color:#f4f4f1;font:14px system-ui"><div style="display:flex;flex-wrap:wrap;gap:24px">${Object.entries(samples).map(([n, m]) => `<figure style="margin:0"><figcaption style="padding-bottom:8px;max-width:660px"><a style="color:#FFB224" href="${n}.html">${n}</a> · ${m.subject}</figcaption><iframe src="${n}.html" width="660" height="1000" style="border:0;background:#ECECEA"></iframe></figure>`).join("")}</div></body>`);
console.log(`\n${out}/index.html`);
