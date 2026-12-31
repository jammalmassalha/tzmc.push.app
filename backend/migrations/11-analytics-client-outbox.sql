CREATE TABLE IF NOT EXISTS `AnalyticsClientOutbox` (
  `DeviceId` VARCHAR(64) NOT NULL,
  `UserId` VARCHAR(100) NOT NULL,
  `PendingCount` INT UNSIGNED NOT NULL,
  `RetryCount` INT UNSIGNED NOT NULL,
  `UpdatedAt` DATETIME NOT NULL,
  PRIMARY KEY (`UserId`, `DeviceId`),
  INDEX `idx_analytics_outbox_updated` (`UpdatedAt`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
