-- PixelZen is free and open source (16 Dec 2026). Every plan becomes the free plan: it never ends, and it covers up
-- to 10 Macs (plans.js FREE_MAX_DEVICES). Plans that ended, lapsed or were refunded work again, so whoever signs in
-- with that email is back in at once. Accounts without a plan get one on their next sign-in (accounts.js ensureLicense).
--
-- The old billing tables (orders, subscriptions, payments, trial_devices) stay as history; nothing writes them any more.
UPDATE licenses SET
  plan = 'free',
  max_devices = MAX(max_devices, 10),
  paid_until = 4102444800,
  updates_until = 4102444800,
  ends_at = NULL,
  status = 'active',
  revoked_reason = NULL;
