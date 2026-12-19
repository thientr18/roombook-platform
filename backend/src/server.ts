import { createApp } from './app.js';
import { ConfigError, loadConfig } from './config.js';
import { createPool, describeDatabaseUrl } from './db.js';
import { createLogger } from './logger.js';
import { createMetrics } from './metrics.js';
import { connectRedis } from './redis.js';

// Entry point of the API process: node dist/server.js

function main(): void {
  const config = loadConfig();
  const log = createLogger(config.LOG_LEVEL, 'api');
  const db = createPool(config);
  db.on('error', (err) => log.error({ err: err.message }, 'idle database connection error'));
  const redis = connectRedis(config.REDIS_URL, log);
  const metrics = createMetrics('api', config);
  const app = createApp({ config, db, redis, log, metrics });

  const server = app.listen(config.PORT, config.HOST, () => {
    log.info(
      {
        host: config.HOST,
        port: config.PORT,
        version: config.APP_VERSION,
        commit: config.GIT_SHA,
        database: describeDatabaseUrl(config.DATABASE_URL),
      },
      'api listening',
    );
  });
  server.on('error', (err: NodeJS.ErrnoException) => {
    log.fatal({ err: err.message, code: err.code }, 'cannot listen');
    process.exit(1);
  });

  // Graceful shutdown: `docker stop` and Kubernetes send SIGTERM, wait (10 s by default in Docker),
  // then SIGKILL. Stop accepting connections, finish in-flight requests, close the pools.
  let stopping = false;
  const shutdown = (signal: string) => {
    if (stopping) return;
    stopping = true;
    log.info({ signal }, 'shutting down');
    const force = setTimeout(() => {
      log.warn('forced exit after 8 s');
      process.exit(1);
    }, 8000);
    force.unref();
    server.close(async () => {
      await Promise.allSettled([db.end(), redis.quit()]);
      log.info('bye');
      process.exit(0);
    });
    server.closeIdleConnections();
  };
  process.on('SIGTERM', () => shutdown('SIGTERM'));
  process.on('SIGINT', () => shutdown('SIGINT'));
}

try {
  main();
} catch (err) {
  // Configuration errors are the most common reason a fresh container exits at once.
  const log = createLogger('info', 'api');
  if (err instanceof ConfigError) log.fatal(err.message);
  else log.fatal({ err }, 'startup failed');
  process.exit(1);
}
