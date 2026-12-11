import pg from 'pg';
import type { Config } from './config.js';

// COUNT(*) and BIGINT come back as strings by default; our numbers are small, so parse them.
pg.types.setTypeParser(pg.types.builtins.INT8, (v) => Number(v));

export type Db = pg.Pool;

export function createPool(config: Pick<Config, 'DATABASE_URL' | 'DATABASE_SSL' | 'DB_POOL_MAX'>): Db {
  return new pg.Pool({
    connectionString: config.DATABASE_URL,
    max: config.DB_POOL_MAX,
    connectionTimeoutMillis: 5000,
    idleTimeoutMillis: 30000,
    // Managed databases (RDS, Azure Database) require TLS. rejectUnauthorized=false accepts
    // the provider's certificate without bundling its CA: fine for a course, not for a bank.
    ssl: config.DATABASE_SSL ? { rejectUnauthorized: false } : undefined,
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
