-- When an order's email (the purchase: key and personal download; a renewal: the new date) went out. A send that
-- failed used to be lost for good; now the webhook fails instead, Dodo delivers the event again, and the email is
-- retried until this is set. Orders paid before this migration had their email sent (or lost) already.
ALTER TABLE orders ADD COLUMN emailed_at INTEGER;
UPDATE orders SET emailed_at = COALESCE(paid_at, created_at) WHERE status <> 'pending';
