#!/usr/bin/env bash
# Deploys pixelzen.app: site/public (static pages) and site/functions (the licensing API) to Cloudflare
# Pages, after the API tests pass and the D1 migrations are applied. Secrets live in Pages, never here.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SITE_DIR="$ROOT/site"
PROJECT_NAME="${PIXELZEN_CLOUDFLARE_PROJECT:-pixelzen}"
BRANCH="${PIXELZEN_CLOUDFLARE_BRANCH:-master}"
if command -v wrangler >/dev/null 2>&1; then WRANGLER=(wrangler); else WRANGLER=(npx --yes wrangler@4); fi

cd "$SITE_DIR"
for f in public/index.html public/zen.js public/app.js public/home.js public/footer.js wrangler.toml; do
  [[ -f "$f" ]] || { echo "Missing site/$f" >&2; exit 1; }
done
node --check public/zen.js && node --check public/app.js && node --check public/home.js && node --check public/footer.js
python3 scripts/pages.py >/dev/null
python3 scripts/stamp.py >/dev/null

# The update feeds are written by release.sh: update.json (1.0.9 and later) and latest.json (copies up to 1.0.8).
# A deploy replaces every file, so a deploy without one would take that feed offline and those copies would stop
# finding updates: keep the one that's live.
for FEED in update.json latest.json; do
  [[ -f "public/$FEED" ]] && continue
  if curl -sf -m 20 "https://pixelzen.app/$FEED?v=$RANDOM" -o "public/$FEED.tmp" \
    && python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["build"] and d["url"]' "public/$FEED.tmp" 2>/dev/null; then
    mv "public/$FEED.tmp" "public/$FEED"
    echo "→ Kept the live update feed ($FEED)"
  else
    rm -f "public/$FEED.tmp"
    echo "! No update feed ($FEED) to keep: those copies report \"Couldn't check\" until ./release.sh publishes one." >&2
  fi
done

echo "→ API tests"
(cd "$ROOT" && bun test site/tests >/dev/null) || { echo "site/tests failed: run 'bun test site/tests'" >&2; exit 1; }

if [[ -z "${CLOUDFLARE_API_TOKEN:-}" ]] && ! "${WRANGLER[@]}" whoami >/dev/null 2>&1; then
  echo "Wrangler isn't logged in. Run 'npx wrangler login' or set CLOUDFLARE_API_TOKEN." >&2
  exit 1
fi

echo "→ D1 migrations"
if [[ "$BRANCH" == dodo-test ]]; then
  "${WRANGLER[@]}" d1 migrations apply pixelzen-licensing-test --env preview --remote
else
  "${WRANGLER[@]}" d1 migrations apply pixelzen-licensing --remote
fi

echo "→ Deploying to Cloudflare Pages ($PROJECT_NAME, $BRANCH)"
"${WRANGLER[@]}" pages deploy --project-name="$PROJECT_NAME" --branch="$BRANCH" --commit-dirty=true
