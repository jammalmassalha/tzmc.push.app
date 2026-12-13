const fs = require('fs');
const path = require('path');

const DEFAULT_SHUTTLE_SHIFT_OPTIONS = ['05:00', '06:00', '12:00', '14:00', '22:00'];
const SHUTTLE_SHIFT_TIME_PATTERN = /^(?:[01]\d|2[0-3]):[0-5]\d$/;

class ShuttleShiftOptionsValidationError extends Error {
  constructor(message) {
    super(message);
    this.name = 'ShuttleShiftOptionsValidationError';
  }
}

function normalizeShuttleShiftOptions(values) {
  if (!Array.isArray(values) || values.length < 1 || values.length > 30) {
    throw new ShuttleShiftOptionsValidationError('Provide between 1 and 30 shuttle times');
  }

  const seen = new Set();
  return values.map((value) => {
    const time = String(value || '').trim();
    if (!SHUTTLE_SHIFT_TIME_PATTERN.test(time)) {
      throw new ShuttleShiftOptionsValidationError(`Invalid shuttle time: ${time || '(empty)'}`);
    }
    if (seen.has(time)) {
      throw new ShuttleShiftOptionsValidationError(`Duplicate shuttle time: ${time}`);
    }
    seen.add(time);
    return time;
  });
}

async function initializeShuttleShiftOptionsTable(dbPool) {
  const migrationPath = path.join(__dirname, '../migrations/05-shuttle-shift-options.sql');
  const sql = fs.readFileSync(migrationPath, 'utf8');
  const connection = await dbPool.getConnection();
  try {
    for (const statement of sql.split(';').filter((item) => item.trim())) {
      await connection.execute(statement);
    }

    const [rows] = await connection.execute(
      'SELECT COUNT(*) AS count FROM `shuttle_shift_options`'
    );
    if (Number(rows[0]?.count || 0) === 0) {
      await connection.beginTransaction();
      try {
        for (const [sortOrder, time] of DEFAULT_SHUTTLE_SHIFT_OPTIONS.entries()) {
          await connection.execute(
            'INSERT IGNORE INTO `shuttle_shift_options` (`time_value`, `sort_order`) VALUES (?, ?)',
            [time, sortOrder]
          );
        }
        await connection.commit();
      } catch (error) {
        await connection.rollback();
        throw error;
      }
    }
    console.log('[ShuttleShiftOptions] Table initialized successfully');
  } catch (error) {
    console.error('[ShuttleShiftOptions] Failed to initialize table:', error.message);
    throw error;
  } finally {
    connection.release();
  }
}

async function getShuttleShiftOptions(dbPool) {
  const [rows] = await dbPool.execute(
    'SELECT `time_value` FROM `shuttle_shift_options` ORDER BY `sort_order`, `id`'
  );
  return rows.map((row) => ({
    label: row.time_value,
    submitValue: `'${row.time_value}`
  }));
}

async function replaceShuttleShiftOptions(dbPool, values) {
  const options = normalizeShuttleShiftOptions(values);
  const connection = await dbPool.getConnection();
  try {
    await connection.beginTransaction();
    await connection.execute('DELETE FROM `shuttle_shift_options`');
    for (const [sortOrder, time] of options.entries()) {
      await connection.execute(
        'INSERT INTO `shuttle_shift_options` (`time_value`, `sort_order`) VALUES (?, ?)',
        [time, sortOrder]
      );
    }
    await connection.commit();
  } catch (error) {
    await connection.rollback();
    throw error;
  } finally {
    connection.release();
  }
  return getShuttleShiftOptions(dbPool);
}

module.exports = {
  DEFAULT_SHUTTLE_SHIFT_OPTIONS,
  ShuttleShiftOptionsValidationError,
  normalizeShuttleShiftOptions,
  initializeShuttleShiftOptionsTable,
  getShuttleShiftOptions,
  replaceShuttleShiftOptions
};
