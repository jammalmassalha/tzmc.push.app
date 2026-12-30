CREATE TABLE IF NOT EXISTS `AnalyticsUploadScans` (
  `HourUtc` DATETIME NOT NULL,
  `Outcome` ENUM('passed', 'rejected', 'error') NOT NULL,
  `Scans` BIGINT UNSIGNED NOT NULL,
  `KnownSizes` BIGINT UNSIGNED NOT NULL,
  `Bytes` BIGINT UNSIGNED NOT NULL,
  PRIMARY KEY (`HourUtc`, `Outcome`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
