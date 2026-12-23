import type { PoolOptions } from 'mysql2/promise';

export function getMysqlTlsOptions(
  env: NodeJS.ProcessEnv | Record<string, string | undefined>,
  host: string,
): Pick<PoolOptions, 'ssl'>;
