import { readFileSync } from 'node:fs';
import pg from 'pg';
import { ConfigError, type Config } from './config.js';

// COUNT(*) and BIGINT come back as strings by default; our numbers are small, so parse them.
pg.types.setTypeParser(pg.types.builtins.INT8, (v) => Number(v));

export type Db = pg.Pool;

type TlsConfig = Pick<Config, 'DATABASE_SSL' | 'DATABASE_SSL_CA'>;

/** node-postgres TLS options for DATABASE_SSL. "verify" checks the certificate chain and the host name. */
export function sslOptions(config: TlsConfig): pg.PoolConfig['ssl'] {
  if (config.DATABASE_SSL === 'off') return undefined;
  if (config.DATABASE_SSL === 'no-verify') return { rejectUnauthorized: false };
  if (!config.DATABASE_SSL_CA) return { rejectUnauthorized: true };
  try {
    return { rejectUnauthorized: true, ca: readFileSync(config.DATABASE_SSL_CA, 'utf8') };
  } catch (err) {
    throw new ConfigError(`DATABASE_SSL_CA: cannot read ${config.DATABASE_SSL_CA} (${(err as NodeJS.ErrnoException).code})`);
  }
}

export function createPool(config: Pick<Config, 'DATABASE_URL' | 'DB_POOL_MAX'> & TlsConfig): Db {
  return new pg.Pool({
    connectionString: config.DATABASE_URL,
    max: config.DB_POOL_MAX,
    connectionTimeoutMillis: 5000,
    idleTimeoutMillis: 30000,
    // Managed databases (RDS, Azure Database) require TLS; see sslOptions.
    ssl: sslOptions(config),
  });
}

/** Host and database name only, safe to log (no user or password). */
export function describeDatabaseUrl(url: string): string {
  try {
    const u = new URL(url);
    return `${u.hostname}:${u.port || '5432'}${u.pathname}`;
  } catch {
    return '(unparsable DATABASE_URL)';
  }
}
