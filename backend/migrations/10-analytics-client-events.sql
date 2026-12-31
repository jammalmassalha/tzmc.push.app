CREATE TABLE IF NOT EXISTS `AnalyticsClientEvents` (
  `UserId` VARCHAR(100) NOT NULL,
  `EventId` CHAR(32) NOT NULL,
  `EventType` ENUM('barcode', 'ocr', 'pushOpen', 'pushForegroundReceived') NOT NULL,
  `CreatedAt` DATETIME NOT NULL,
  PRIMARY KEY (`UserId`, `EventId`),
  INDEX `idx_analytics_client_events_time_type` (`CreatedAt`, `EventType`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
