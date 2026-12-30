CREATE TABLE IF NOT EXISTS `AnalyticsClientActivity` (
  `ActivityDate` DATE NOT NULL,
  `UserId` VARCHAR(100) NOT NULL,
  `Platform` ENUM('android', 'ios', 'web', 'windows', 'macos', 'linux', 'fuchsia') NOT NULL,
  `AppVersion` VARCHAR(40) NOT NULL DEFAULT '',
  `LastSeenAt` DATETIME NOT NULL,
  PRIMARY KEY (`ActivityDate`, `UserId`, `Platform`, `AppVersion`),
  INDEX `idx_analytics_platform_date_user` (`Platform`, `ActivityDate`, `UserId`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
