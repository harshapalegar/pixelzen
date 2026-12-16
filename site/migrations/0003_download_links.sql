-- Personal download links: pixelzen.app/dl/<token> serves the DMG as PixelZen-<token>.dmg, and the app redeems the
-- token from that filename on first launch, so a new Mac activates with nothing typed. Only the token's SHA-256 is
-- stored; the token itself is derived from the license id with LICENSE_SIGNING_KEY (see downloadToken).
ALTER TABLE licenses ADD COLUMN download_hash TEXT;
CREATE INDEX IF NOT EXISTS licenses_download ON licenses(download_hash);
