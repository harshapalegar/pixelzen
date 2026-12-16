-- Accounts: Google sign-in, a 1-day trial (card up front, through Dodo) and subscriptions.
-- A subscription runs on an ordinary license row (licenses.subscription_id), so activation, Macs, moves and tokens
-- work exactly as for a key; its tokens can't outlive what was paid for (licenses.paid_until).

CREATE TABLE IF NOT EXISTS accounts (
  id             TEXT PRIMARY KEY,
  google_sub     TEXT NOT NULL UNIQUE,        -- Google's stable id for the person; email can change
  email          TEXT NOT NULL,               -- lowercase, verified by Google
  name           TEXT,
  trial_used_at  INTEGER,                     -- one free day per account
  created_at     INTEGER NOT NULL,
  last_login_at  INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS accounts_email ON accounts(email);

-- One free day per Mac too, whichever Google account asks: a second Gmail address on the same Mac gets none.
CREATE TABLE IF NOT EXISTS trial_devices (
  device_hash  TEXT PRIMARY KEY,
  account_id   TEXT NOT NULL,
  started_at   INTEGER NOT NULL
);

-- A sign-in in flight: the OAuth state (hashed) and its PKCE verifier, for 10 minutes.
CREATE TABLE IF NOT EXISTS auth_states (
  state_hash   TEXT PRIMARY KEY,
  verifier     TEXT NOT NULL,
  device_hash  TEXT,
  created_at   INTEGER NOT NULL
);

-- The one-time code the browser hands back to the app (pixelzen://signed-in?code=…), hashed, for 10 minutes.
CREATE TABLE IF NOT EXISTS auth_codes (
  code_hash    TEXT PRIMARY KEY,
  account_id   TEXT NOT NULL,
  device_hash  TEXT,
  created_at   INTEGER NOT NULL,
  used_at      INTEGER
);

CREATE TABLE IF NOT EXISTS subscriptions (
  id                    TEXT PRIMARY KEY,     -- Dodo subscription id
  account_id            TEXT,                 -- NULL until someone signs in with its email (bought outside the app)
  email                 TEXT,                 -- the buyer's, lowercase
  license_id            TEXT,
  order_id              TEXT,
  plan                  TEXT NOT NULL,
  seats                 INTEGER NOT NULL DEFAULT 1,
  interval              TEXT NOT NULL,        -- month | year
  status                TEXT NOT NULL,        -- as Dodo reports it: active | on_hold | cancelled | expired | failed | pending
  dodo_customer_id      TEXT,
  trial_ends_at         INTEGER,
  current_period_end    INTEGER,              -- next billing date
  cancel_at_period_end  INTEGER NOT NULL DEFAULT 0,
  created_at            INTEGER NOT NULL,
  updated_at            INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS subscriptions_account ON subscriptions(account_id);
CREATE INDEX IF NOT EXISTS subscriptions_email ON subscriptions(email);

ALTER TABLE licenses ADD COLUMN account_id TEXT;
ALTER TABLE licenses ADD COLUMN subscription_id TEXT;
ALTER TABLE licenses ADD COLUMN paid_until INTEGER;   -- subscriptions only: NULL for a one-time key
CREATE INDEX IF NOT EXISTS licenses_account ON licenses(account_id);

ALTER TABLE orders ADD COLUMN account_id TEXT;
ALTER TABLE orders ADD COLUMN interval TEXT;          -- month | year for a subscription checkout
ALTER TABLE orders ADD COLUMN device_hash TEXT;       -- the Mac a subscription checkout was opened from
ALTER TABLE orders ADD COLUMN trial INTEGER NOT NULL DEFAULT 0;
ALTER TABLE orders ADD COLUMN subscription_id TEXT;   -- the Dodo subscription this checkout started
CREATE INDEX IF NOT EXISTS orders_subscription ON orders(subscription_id);
