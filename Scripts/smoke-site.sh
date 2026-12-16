#!/usr/bin/env bash
set -euo pipefail

SITE_URL="${PIXELZEN_SITE_SMOKE_URL:-https://pixelzen.app}"
CHECK_WWW="${PIXELZEN_SITE_SMOKE_CHECK_WWW:-1}"
DRY_RUN="${PIXELZEN_SITE_SMOKE_DRY_RUN:-0}"

require_tool() {
  command -v "$1" >/dev/null || {
    echo "$1 is required for site smoke checks." >&2
    exit 1
  }
}

require_tool node

if [[ "$SITE_URL" != https://* ]]; then
  echo "PIXELZEN_SITE_SMOKE_URL must be HTTPS." >&2
  exit 1
fi

if [[ "$DRY_RUN" == "1" ]]; then
  echo "Site smoke dry run target: $SITE_URL"
  exit 0
fi

fetch_body() {
  local url="$1"
  node - "$url" <<'NODE'
const url = process.argv[2];
const timeoutMs = Number(process.env.PIXELZEN_SITE_SMOKE_TIMEOUT_MS || "20000");
const controller = new AbortController();
const timeout = setTimeout(() => controller.abort(), timeoutMs);

async function main() {
  try {
    const response = await fetch(url, { redirect: "follow", signal: controller.signal });
    if (response.status < 200 || response.status >= 300) {
      console.error(`Expected 2xx for ${url}, got HTTP ${response.status}.`);
      process.exit(1);
    }
    process.stdout.write(await response.text());
  } catch (error) {
    const message = error && error.name === "AbortError"
      ? `Timed out after ${timeoutMs}ms while fetching ${url}.`
      : `Failed to fetch ${url}: ${error?.message || error}`;
    console.error(message);
    process.exit(1);
  } finally {
    clearTimeout(timeout);
  }
}

main();
NODE
}

head_status() {
  local url="$1"
  node - "$url" <<'NODE'
const url = process.argv[2];
const timeoutMs = Number(process.env.PIXELZEN_SITE_SMOKE_TIMEOUT_MS || "20000");
const controller = new AbortController();
const timeout = setTimeout(() => controller.abort(), timeoutMs);

async function main() {
  try {
    const response = await fetch(url, { method: "HEAD", redirect: "manual", signal: controller.signal });
    process.stdout.write(String(response.status));
  } catch (error) {
    const message = error && error.name === "AbortError"
      ? `Timed out after ${timeoutMs}ms while fetching ${url}.`
      : `Failed to fetch ${url}: ${error?.message || error}`;
    console.error(message);
    process.exit(1);
  } finally {
    clearTimeout(timeout);
  }
}

main();
NODE
}

content_type() {
  local url="$1"
  node - "$url" <<'NODE'
const url = process.argv[2];
const timeoutMs = Number(process.env.PIXELZEN_SITE_SMOKE_TIMEOUT_MS || "20000");
const controller = new AbortController();
const timeout = setTimeout(() => controller.abort(), timeoutMs);

async function main() {
  try {
    const response = await fetch(url, { redirect: "manual", signal: controller.signal });
    process.stdout.write(`${response.status} ${response.headers.get("content-type") || ""}`);
  } catch (error) {
    const message = error && error.name === "AbortError"
      ? `Timed out after ${timeoutMs}ms while fetching ${url}.`
      : `Failed to fetch ${url}: ${error?.message || error}`;
    console.error(message);
    process.exit(1);
  } finally {
    clearTimeout(timeout);
  }
}

main();
NODE
}

expect_content_type() {
  local url="$1"
  local expected="$2"
  local result
  result="$(content_type "$url")"
  local status="${result%% *}"
  local type="${result#* }"
  if [[ "$status" -lt 200 || "$status" -ge 400 || "$type" != "$expected"* ]]; then
    echo "Expected $expected for $url, got HTTP $status content-type '$type'." >&2
    exit 1
  fi
}

echo "Checking $SITE_URL ..."
home="$(fetch_body "$SITE_URL/")"
if [[ "$home" != *"Pixel Zen"* ]]; then
  echo "Home page did not contain Pixel Zen branding." >&2
  exit 1
fi
if [[ "$home" == *"/refund/"* ]]; then
  echo "Home page still links to /refund/." >&2
  exit 1
fi
if [[ "$home" != *'href="/styles.css"'* || "$home" != *'src="/config.js"'* || "$home" != *'src="/app.js"'* ]]; then
  echo "Home page must use root-relative static assets." >&2
  exit 1
fi
if [[ "$home" == *'href="styles.css"'* || "$home" == *'src="config.js"'* || "$home" == *'src="app.js"'* ]]; then
  echo "Home page still contains route-relative static assets." >&2
  exit 1
fi

config="$(fetch_body "$SITE_URL/config.js")"
if [[ "$config" == *"YOUR"* || "$config" == *"PLACEHOLDER"* || "$config" == *"CHANGE-ME"* || "$config" == *"CHANGE_ME"* ]]; then
  echo "config.js still contains placeholder values." >&2
  exit 1
fi
if [[ "$config" != *"downloadURL"* ]]; then
  echo "config.js did not expose downloadURL." >&2
  exit 1
fi

expect_content_type "$SITE_URL/" "text/html"
expect_content_type "$SITE_URL/app.js" "application/javascript"
expect_content_type "$SITE_URL/config.js" "application/javascript"
expect_content_type "$SITE_URL/styles.css" "text/css"

for dmg in PixelZen.dmg; do
  dmg_status="$(head_status "$SITE_URL/downloads/$dmg")"
  if [[ "$dmg_status" -lt 200 || "$dmg_status" -ge 400 ]]; then
    echo "$dmg did not return success/redirect status, got HTTP $dmg_status." >&2
    exit 1
  fi
done

appcast_status="$(head_status "$SITE_URL/appcast.xml")"
if [[ "$appcast_status" -lt 200 || "$appcast_status" -ge 400 ]]; then
  echo "Sparkle appcast did not return success/redirect status, got HTTP $appcast_status." >&2
  exit 1
fi

if [[ "$CHECK_WWW" == "1" && "$SITE_URL" == "https://pixelzen.app" ]]; then
  www_status="$(head_status "https://www.pixelzen.app/")"
  if [[ "$www_status" -lt 300 || "$www_status" -ge 400 ]]; then
    echo "www.pixelzen.app should redirect to the apex domain; got HTTP $www_status." >&2
    exit 1
  fi
fi

echo "Site smoke checks passed for $SITE_URL."
