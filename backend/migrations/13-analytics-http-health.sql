CREATE TABLE IF NOT EXISTS `AnalyticsHttpLatency` (
  `MinuteUtc` DATETIME NOT NULL,
  `UpperBoundMs` INT UNSIGNED NOT NULL,
  `Requests` BIGINT UNSIGNED NOT NULL,
  `RateLimited` BIGINT UNSIGNED NOT NULL,
  `ServerErrors` BIGINT UNSIGNED NOT NULL,
  PRIMARY KEY (`MinuteUtc`, `UpperBoundMs`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `AnalyticsHttpErrors` (
  `Id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `OccurredAt` DATETIME NOT NULL,
  `CorrelationId` CHAR(36) NOT NULL,
  `Method` VARCHAR(16) NOT NULL,
  `StatusCode` SMALLINT UNSIGNED NOT NULL,
  PRIMARY KEY (`Id`),
  INDEX `idx_analytics_http_errors_time` (`OccurredAt`, `Id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
