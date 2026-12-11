import { loadConfig } from './config.js';
import { createPool, describeDatabaseUrl } from './db.js';
import { createLogger } from './logger.js';
import { appliedVersions, listMigrations, migrateUp } from './migrate.js';

// Usage: node dist/migrate-cli.js up|status
// Run it as a one-off step BEFORE starting a new API version. Exit code 0 = success.
// Needs only DATABASE_URL (the other variables are not required here).

async function main(): Promise<void> {
  const cmd = process.argv[2] ?? 'up';
  const config = loadConfig({ JWT_SECRET: 'x'.repeat(32), REDIS_URL: 'redis://unused', ...process.env });
  const log = createLogger(config.LOG_LEVEL, 'migrate');
  const db = createPool(config);
  log.info({ database: describeDatabaseUrl(config.DATABASE_URL), cmd }, 'migrate starting');
  try {
    if (cmd === 'up') {
      const applied = await migrateUp(db, (m) => log.info(m));
      log.info({ applied: applied.map((m) => m.name) }, `migrate done, ${applied.length} applied`);
    } else if (cmd === 'status') {
      const [all, applied] = await Promise.all([listMigrations(), appliedVersions(db)]);
      for (const m of all) log.info({ migration: m.name, applied: applied.has(m.version) }, 'status');
    } else {
      throw new Error(`unknown command "${cmd}" (use up or status)`);
    }
  } finally {
    await db.end();
  }
}

main().catch((err: Error) => {
  createLogger('error', 'migrate').fatal({ err: err.message }, 'migrate failed');
  process.exit(1);
});
