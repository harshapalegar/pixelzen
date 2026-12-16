-- The free day's reminder email (site/src/lib/reminders.js): when it went out, so each free day gets exactly one.
ALTER TABLE subscriptions ADD COLUMN trial_reminded_at INTEGER;
CREATE INDEX IF NOT EXISTS subscriptions_trial_ends ON subscriptions(trial_ends_at);
