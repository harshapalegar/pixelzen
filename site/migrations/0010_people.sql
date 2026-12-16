-- people.pixelzen.app (people/, docs/zen/PEOPLE-PLAN.md): what the dashboard needs that the licensing tables don't keep.
-- Nothing here leaves the Mac that didn't already: the app's daily check-in sends its key, a salted device hash and its
-- version, and these tables only stop overwriting that.

-- One row per Mac per UTC day it checked in (validate, or activate through a key or the account's entitlement). The app
-- checks in about once a day while it runs, so a row means "PixelZen was open on this Mac that day".
CREATE TABLE IF NOT EXISTS checkins (
  device_hash  TEXT NOT NULL,
  day          TEXT NOT NULL,              -- YYYY-MM-DD (UTC)
  license_id   TEXT NOT NULL,
  app_version  TEXT,
  first_at     INTEGER NOT NULL,
  PRIMARY KEY (device_hash, day)
);
CREATE INDEX IF NOT EXISTS checkins_day ON checkins(day);
CREATE INDEX IF NOT EXISTS checkins_license ON checkins(license_id, day);

-- API calls that failed (handle() in src/lib/http.js): the route and the error code, never the body, IP or key.
CREATE TABLE IF NOT EXISTS ops_events (
  id       INTEGER PRIMARY KEY,
  at       INTEGER NOT NULL,
  route    TEXT NOT NULL,
  status   INTEGER NOT NULL,
  code     TEXT NOT NULL,
  message  TEXT
);
CREATE INDEX IF NOT EXISTS ops_events_at ON ops_events(at);

-- Every payment, refund and dispute Dodo tells us about, renewals and failed charges included. Only what the dashboard
-- shows: never the card, billing address or anything else the privacy page says we don't keep.
CREATE TABLE IF NOT EXISTS payments (
  id               TEXT PRIMARY KEY,       -- payment_id, refund_id or dispute_id
  kind             TEXT NOT NULL,          -- payment | refund | dispute
  status           TEXT NOT NULL,          -- succeeded | failed | cancelled | processing | … (Dodo's), or the dispute's
  payment_id       TEXT,
  subscription_id  TEXT,
  email            TEXT,
  amount           INTEGER,                -- smallest currency unit
  currency         TEXT,
  reason           TEXT,                   -- a failed charge's error, a refund's or dispute's reason
  at               INTEGER NOT NULL,
  updated_at       INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS payments_at ON payments(at);
CREATE INDEX IF NOT EXISTS payments_email ON payments(email);
CREATE INDEX IF NOT EXISTS payments_subscription ON payments(subscription_id);

-- The dashboard's own: who looked at what, and which alerts went out (so each is sent once).
CREATE TABLE IF NOT EXISTS people_audit (
  id      INTEGER PRIMARY KEY,
  at      INTEGER NOT NULL,
  actor   TEXT NOT NULL,
  action  TEXT NOT NULL,
  detail  TEXT
);
CREATE INDEX IF NOT EXISTS people_audit_at ON people_audit(at);

CREATE TABLE IF NOT EXISTS people_alerts (
  key      TEXT PRIMARY KEY,
  sent_at  INTEGER NOT NULL
);
