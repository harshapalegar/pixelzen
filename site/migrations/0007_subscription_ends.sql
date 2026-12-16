-- A cancelled subscription's last day (site/src/lib/subscriptions.js). The 3-day grace after paid_until is for a renewal
-- whose payment is late (India's mandates confirm ~2 days after the charge); a cancelled plan never renews, so it stops
-- here instead: at the billing date it was cancelled for ("Cancel on next billing date", or the end of the free day),
-- or at once ("Cancel now"). NULL while the subscription runs; a renewal or resubscription clears it.
ALTER TABLE licenses ADD COLUMN ends_at INTEGER;
