CREATE TABLE IF NOT EXISTS `AnalyticsWorkerHeartbeats` (
  `InstanceId` CHAR(36) NOT NULL,
  `WorkerKind` VARCHAR(32) NOT NULL,
  `LastSeenAt` DATETIME NOT NULL,
  PRIMARY KEY (`InstanceId`),
  INDEX `idx_analytics_worker_seen` (`LastSeenAt`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
