-- "Already bought?" (pixelzen.app/already-bought/): a buyer proves they own their checkout email with a 6-digit code,
-- then gets their personal downloads. One live code per email; only its SHA-256 is stored, it expires after 10 minutes
-- and allows 5 tries.
CREATE TABLE IF NOT EXISTS download_codes (
  email TEXT PRIMARY KEY,
  code_hash TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);
