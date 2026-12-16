-- One-time keys are retired (9 Dec 2026): every plan belongs to a Google account, as a subscription or a plan we
-- granted. A license with no subscription runs to its paid_until, so each working key becomes a granted plan that
-- ends when its updates would have; it joins its buyer's account when they sign in with that email
-- (accounts.js accountFor). Only one key was ever live, the founder's.
UPDATE licenses SET paid_until = updates_until
  WHERE subscription_id IS NULL AND paid_until IS NULL AND status = 'active';

-- Nothing reads these any more: emailed download codes ("Already bought?") and the in-app purchase claims.
DROP TABLE IF EXISTS download_codes;
DROP INDEX IF EXISTS orders_claim;
DROP INDEX IF EXISTS licenses_download;
