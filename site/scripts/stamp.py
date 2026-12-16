"""Adds ?v=<content hash> to the stylesheet and scripts in every page, so a deploy never pairs new HTML with a
browser's cached copy of an older styles.css or app.js. Idempotent; deploy-site.sh runs it before uploading."""
import hashlib
import re
from pathlib import Path

PUBLIC = Path(__file__).resolve().parent.parent / "public"
ASSETS = ["styles.css", "zen.js", "app.js", "home.js", "footer.js", "account.js"]
versions = {a: hashlib.sha256((PUBLIC / a).read_bytes()).hexdigest()[:10] for a in ASSETS}

for page in PUBLIC.rglob("*.html"):
    text = page.read_text()
    new = text
    for asset, v in versions.items():
        new = re.sub(rf'"/{re.escape(asset)}(\?v=[0-9a-f]+)?"', f'"/{asset}?v={v}"', new)
    if new != text:
        page.write_text(new)
print("stamped", versions)
