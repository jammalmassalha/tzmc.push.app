CREATE TABLE IF NOT EXISTS `AnalyticsUserActivity` (
  `UserId` VARCHAR(100) NOT NULL,
  `ActivityDate` DATE NOT NULL,
  `LastSeenAt` DATETIME NOT NULL,
  `SmsLogins` INT UNSIGNED NOT NULL DEFAULT 0,
  `WindowsLogins` INT UNSIGNED NOT NULL DEFAULT 0,
  PRIMARY KEY (`ActivityDate`, `UserId`),
  INDEX `idx_analytics_activity_user_date` (`UserId`, `ActivityDate`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
