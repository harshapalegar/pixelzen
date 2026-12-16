-- PixelZen licensing: orders from Dodo Payments, the licenses they create, and the Macs using them.
-- Times are unix seconds (UTC).

CREATE TABLE IF NOT EXISTS orders (
  id               TEXT PRIMARY KEY,          -- our id, sent to Dodo as metadata.order_id
  plan             TEXT NOT NULL,             -- solo | household | team
  seats            INTEGER NOT NULL DEFAULT 1,
  email            TEXT,                      -- known once Dodo reports the payment
  status           TEXT NOT NULL DEFAULT 'pending', -- pending | paid | refunded | disputed
  dodo_session_id  TEXT,
  dodo_payment_id  TEXT UNIQUE,
  amount           INTEGER,                   -- smallest currency unit, as Dodo reports it
  currency         TEXT,
  license_id       TEXT,
  created_at       INTEGER NOT NULL,
  paid_at          INTEGER
);
CREATE INDEX IF NOT EXISTS orders_email ON orders(email);

CREATE TABLE IF NOT EXISTS licenses (
  id             TEXT PRIMARY KEY,
  license_key    TEXT NOT NULL UNIQUE,        -- PZ-XXXXX-XXXXX-XXXXX-XXXXX
  email          TEXT NOT NULL,
  name           TEXT,
  plan           TEXT NOT NULL,
  max_devices    INTEGER NOT NULL,
  updates_until  INTEGER NOT NULL,            -- builds released after this need a renewal
  status         TEXT NOT NULL DEFAULT 'active', -- active | revoked
  revoked_reason TEXT,
  order_id       TEXT,
  created_at     INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS licenses_email ON licenses(email);

CREATE TABLE IF NOT EXISTS activations (
  id               TEXT PRIMARY KEY,
  license_id       TEXT NOT NULL REFERENCES licenses(id),
  device_hash      TEXT NOT NULL,             -- salted SHA-256 of the Mac's hardware UUID; never the raw id
  device_name      TEXT,
  app_version      TEXT,
  created_at       INTEGER NOT NULL,
  last_seen_at     INTEGER NOT NULL,
  deactivated_at   INTEGER,
  deactivated_why  TEXT                       -- user | moved | stale | revoked
);
CREATE INDEX IF NOT EXISTS activations_license ON activations(license_id, deactivated_at);
CREATE UNIQUE INDEX IF NOT EXISTS activations_live ON activations(license_id, device_hash) WHERE deactivated_at IS NULL;

-- Every webhook Dodo sends, keyed by its webhook-id, so retries are processed once.
CREATE TABLE IF NOT EXISTS webhook_events (
  id           TEXT PRIMARY KEY,
  type         TEXT NOT NULL,
  received_at  INTEGER NOT NULL,
  processed    INTEGER NOT NULL DEFAULT 0,
  error        TEXT,
  payload      TEXT NOT NULL
);

-- Throttles the lost-key email so it can't be used to spam an inbox.
CREATE TABLE IF NOT EXISTS email_log (
  email    TEXT NOT NULL,
  kind     TEXT NOT NULL,
  sent_at  INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS email_log_lookup ON email_log(email, kind, sent_at);
