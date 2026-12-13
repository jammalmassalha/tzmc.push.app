CREATE TABLE IF NOT EXISTS `shuttle_shift_options` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `time_value` VARCHAR(5) NOT NULL,
  `sort_order` INT NOT NULL,
  `updated_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_shuttle_shift_options_time` (`time_value`)
) ENGINE=InnoDB;
