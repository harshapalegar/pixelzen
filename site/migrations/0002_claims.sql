-- In-app purchases: the app opens checkout with a random claim code and polls /api/license/claim with it.
-- Only the SHA-256 of the code is stored; the code itself stays with the app and the buyer's browser.
ALTER TABLE orders ADD COLUMN claim_hash TEXT;
CREATE INDEX IF NOT EXISTS orders_claim ON orders(claim_hash);
