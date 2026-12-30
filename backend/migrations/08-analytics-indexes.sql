-- Apply during a suitable maintenance window: indexing large tables may take time.
SET @analytics_index_exists = (SELECT COUNT(*) FROM information_schema.statistics
  WHERE table_schema = DATABASE() AND table_name = 'Subscribe' AND index_name = 'idx_analytics_registration');
SET @analytics_ddl = IF(@analytics_index_exists = 0,
  'ALTER TABLE `Subscribe` ADD INDEX `idx_analytics_registration` (`DateTimeRegistration`)',
  'SELECT 1');
PREPARE analytics_statement FROM @analytics_ddl;
EXECUTE analytics_statement;
DEALLOCATE PREPARE analytics_statement;

SET @analytics_index_exists = (SELECT COUNT(*) FROM information_schema.statistics
  WHERE table_schema = DATABASE() AND table_name = 'MessageActivities' AND index_name = 'idx_analytics_action_time');
SET @analytics_ddl = IF(@analytics_index_exists = 0,
  'ALTER TABLE `MessageActivities` ADD INDEX `idx_analytics_action_time` (`ActionType`, `ActionTimestamp`)',
  'SELECT 1');
PREPARE analytics_statement FROM @analytics_ddl;
EXECUTE analytics_statement;
DEALLOCATE PREPARE analytics_statement;

SET @analytics_index_exists = (SELECT COUNT(*) FROM information_schema.statistics
  WHERE table_schema = DATABASE() AND table_name = 'helpdesk_tickets' AND index_name = 'idx_analytics_created');
SET @analytics_ddl = IF(@analytics_index_exists = 0,
  'ALTER TABLE `helpdesk_tickets` ADD INDEX `idx_analytics_created` (`created_at`)',
  'SELECT 1');
PREPARE analytics_statement FROM @analytics_ddl;
EXECUTE analytics_statement;
DEALLOCATE PREPARE analytics_statement;
