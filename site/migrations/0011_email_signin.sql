-- Sign-in by email (a magic link, or its 6-digit code in the app) next to Google, and signing in on pixelzen.app itself
-- (the nav's "Sign in", /account/, buying a plan on the site). An account is its email: Google and an email link for the
-- same address are the same account, whichever came first.

-- accounts.google_sub becomes optional (an account made by email has none until it signs in with Google), and email
-- unique. SQLite can't change a column's constraints, so the table is rebuilt; nothing references it by rowid.
CREATE TABLE accounts_new (
  id             TEXT PRIMARY KEY,
  google_sub     TEXT UNIQUE,                 -- Google's stable id, once the account has signed in with Google
  email          TEXT NOT NULL,               -- lowercase, verified by Google or by an email link
  name           TEXT,
  trial_used_at  INTEGER,                     -- one free day per account
  created_at     INTEGER NOT NULL,
  last_login_at  INTEGER NOT NULL
);
INSERT INTO accounts_new (id, google_sub, email, name, trial_used_at, created_at, last_login_at)
  SELECT id, google_sub, lower(email), name, trial_used_at, created_at, last_login_at FROM accounts;
DROP TABLE accounts;
ALTER TABLE accounts_new RENAME TO accounts;
CREATE UNIQUE INDEX IF NOT EXISTS accounts_email ON accounts(email);

-- A Google sign-in started on the site rather than in the app: where to send the browser afterwards ("/account/").
ALTER TABLE auth_states ADD COLUMN web_next TEXT;

-- An email sign-in in flight, for 15 minutes: the link's token and (asked for by the app) a 6-digit code, both hashed.
-- device_hash: the Mac that asked, so the link hands that Mac its one-time code and the code only works there.
CREATE TABLE IF NOT EXISTS email_logins (
  token_hash   TEXT PRIMARY KEY,
  email        TEXT NOT NULL,
  code_hash    TEXT,
  device_hash  TEXT,
  next         TEXT,                          -- the site page to land on after a link asked for on the site
  attempts     INTEGER NOT NULL DEFAULT 0,    -- wrong codes typed; 5 and the code stops working
  created_at   INTEGER NOT NULL,
  used_at      INTEGER
);
CREATE INDEX IF NOT EXISTS email_logins_email ON email_logins(email, created_at);
