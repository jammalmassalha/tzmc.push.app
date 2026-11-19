-- Password Reset Requests Table
-- Stores password reset requests with encryption support and comprehensive status tracking

CREATE TABLE IF NOT EXISTS `password_reset_requests` (
  `id` INT AUTO_INCREMENT PRIMARY KEY,
  `user_id` VARCHAR(100) NOT NULL,
  `request_type` ENUM('VERIFY_YEAR', 'SUBMIT_PASSWORD', 'BY_USERNAME') DEFAULT 'VERIFY_YEAR' COMMENT 'Type of reset request',
  `status` ENUM('PENDING', 'VERIFIED', 'COMPLETED', 'FAILED', 'EXPIRED') DEFAULT 'PENDING' COMMENT 'Current status of reset request',
  
  -- Identity Verification
  `birth_year` VARCHAR(4) NULL COMMENT 'Birth year provided for verification (not sensitive)',
  `birth_year_verified` BOOLEAN DEFAULT FALSE,
  `birth_year_verified_at` DATETIME NULL,
  
  -- Password Data (encrypted)
  `new_password_encrypted` LONGTEXT NULL COMMENT 'Encrypted new password using AES encryption',
  `password_set_at` DATETIME NULL COMMENT 'When password was successfully set',
  
  -- Admin/Support Reset (by-username flow)
  `requested_by` VARCHAR(100) NULL COMMENT 'User who initiated reset (for admin resets)',
  `target_username` VARCHAR(255) NULL COMMENT 'Username of user being reset (for admin resets)',
  `sms_code` VARCHAR(10) NULL COMMENT 'SMS code for verification (not stored after verification)',
  `sms_verified` BOOLEAN DEFAULT FALSE,
  `sms_verified_at` DATETIME NULL,
  
  -- Windows Integration
  `windows_update_status` ENUM('PENDING', 'IN_PROGRESS', 'SUCCESS', 'FAILED') DEFAULT 'PENDING' COMMENT 'Status of Windows password update',
  `windows_update_response` LONGTEXT NULL COMMENT 'Response/error message from Windows API',
  `windows_update_attempted_at` DATETIME NULL,
  
  -- Rate Limiting & Security
  `attempt_count` INT DEFAULT 1 COMMENT 'Number of attempts for this request',
  `ip_address` VARCHAR(50) NULL COMMENT 'IP address of requester',
  `user_agent` VARCHAR(500) NULL COMMENT 'User agent of requester',
  
  -- Error Tracking
  `error_message` VARCHAR(500) NULL,
  `error_code` VARCHAR(50) NULL,
  `last_error_at` DATETIME NULL,
  
  -- Timestamps
  `created_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  `updated_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  `expires_at` DATETIME NULL COMMENT 'Request expires after this time (e.g., 24 hours)',
  
  -- Indexes for efficient queries
  INDEX `idx_user_id_status` (`user_id`, `status`),
  INDEX `idx_status` (`status`),
  INDEX `idx_created_at` (`created_at`),
  INDEX `idx_expires_at` (`expires_at`),
  INDEX `idx_windows_status` (`windows_update_status`),
  UNIQUE KEY `uk_user_pending` (`user_id`, `request_type`, `status`) COMMENT 'Only one pending request per user per type'
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Audit Log Table for password reset requests
CREATE TABLE IF NOT EXISTS `password_reset_audit_log` (
  `id` INT AUTO_INCREMENT PRIMARY KEY,
  `request_id` INT NOT NULL,
  `action` VARCHAR(50) NOT NULL COMMENT 'verify_year, submit_password, check_status, delete_request, etc.',
  `status_before` VARCHAR(50) NULL,
  `status_after` VARCHAR(50) NULL,
  `details` JSON NULL COMMENT 'Additional details as JSON',
  `actor` VARCHAR(100) NULL COMMENT 'User or system that performed the action',
  `ip_address` VARCHAR(50) NULL,
  `created_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  
  INDEX `idx_request_id` (`request_id`),
  INDEX `idx_action` (`action`),
  INDEX `idx_created_at` (`created_at`),
  FOREIGN KEY (`request_id`) REFERENCES `password_reset_requests` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
