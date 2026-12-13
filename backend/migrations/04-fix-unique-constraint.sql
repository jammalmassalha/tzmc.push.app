-- Fix unique constraint to allow multiple FAILED/COMPLETED requests
-- The old constraint prevented AD retries because changing status to FAILED
-- violated the unique constraint if another request was already in FAILED state

-- Drop the old strict unique constraint that applied to ALL statuses
ALTER TABLE `password_reset_requests` DROP KEY `uk_user_pending`;

-- Add a new constraint that only restricts PENDING/VERIFIED requests
-- MySQL doesn't support conditional unique constraints natively, but NULL handling works:
-- - Only PENDING/VERIFIED records get this constraint
-- - FAILED/COMPLETED/EXPIRED records have NULL in the constraint column, so they don't conflict
-- This allows multiple FAILED/COMPLETED records but prevents multiple PENDING/VERIFIED per type

-- First, add a generated column that is NULL for non-active states
ALTER TABLE `password_reset_requests` 
ADD COLUMN `active_status` VARCHAR(50) GENERATED ALWAYS AS (
  CASE WHEN status IN ('PENDING', 'VERIFIED') THEN status ELSE NULL END
) STORED;

-- Then create the unique constraint on the generated column
ALTER TABLE `password_reset_requests` 
ADD UNIQUE KEY `uk_user_active_request` (`user_id`, `request_type`, `active_status`) 
COMMENT 'Only one active (PENDING/VERIFIED) request per user per type. Completed/Failed requests dont conflict.';
