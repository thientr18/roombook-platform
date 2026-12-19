import http from 'node:http';
import { ConfigError, loadConfig } from './config.js';
import { createPool } from './db.js';
import { createLogger } from './logger.js';
import { createMetrics } from './metrics.js';
import { QUEUE_KEY } from './queue.js';
import { connectRedis } from './redis.js';
import { pickChannel } from './notifier.js';
import { handleJob, queueReminders, sleep } from './worker-jobs.js';

// Entry point of the worker process: node dist/worker.js
// Two loops in one process:
//  1. queue loop    - takes notification jobs from Redis and delivers them, with retries
//  2. reminder loop - every REMINDER_SCAN_SECONDS, queues a reminder for meetings that start soon
// Plus a tiny HTTP server on WORKER_PORT: GET /healthz and GET /metrics.
// Several worker replicas are safe: BRPOP gives each job to one worker, and the reminder query
// uses FOR UPDATE SKIP LOCKED so two workers never remind the same booking.

async function main(): Promise<void> {
  const config = loadConfig({ JWT_SECRET: 'x'.repeat(32), ...process.env });
  const log = createLogger(config.LOG_LEVEL, 'worker');
  const db = createPool({ ...config, DB_POOL_MAX: 2 });
  db.on('error', (err) => log.error({ err: err.message }, 'idle database connection error'));
  const redis = connectRedis(config.REDIS_URL, log);
  // BRPOP blocks its connection, so it gets a connection of its own.
  const blocking = connectRedis(config.REDIS_URL, log);
  const metrics = createMetrics('worker', config);
  let stopping = false;
  let lastLoop = Date.now();

  const server = http.createServer(async (req, res) => {
    if (req.url === '/healthz') {
      // Unhealthy if the queue loop has been stuck for 2 minutes (BRPOP wakes every 5 s).
      const ok = Date.now() - lastLoop < 120_000;
      res.writeHead(ok ? 200 : 503, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ status: ok ? 'ok' : 'stuck', channel: pickChannel(config) }));
    } else if (req.url === '/metrics') {
      res.writeHead(200, { 'content-type': metrics.registry.contentType });
      res.end(await metrics.registry.metrics());
    } else {
      res.writeHead(404).end();
    }
  });
  server.listen(config.WORKER_PORT, config.HOST, () =>
    log.info({ port: config.WORKER_PORT, channel: pickChannel(config), version: config.APP_VERSION, commit: config.GIT_SHA }, 'worker started'),
  );

  const queueLoop = async () => {
    while (!stopping) {
      lastLoop = Date.now();
      try {
        const item = await blocking.brPop(QUEUE_KEY, 5);
        if (item) await handleJob(item.element, { config, redis, log, metrics });
        metrics.queueDepth.set(await redis.lLen(QUEUE_KEY));
      } catch (err) {
        if (stopping) break;
        log.error({ err: (err as Error).message }, 'queue loop error, retrying in 2 s');
        await sleep(2000);
      }
    }
  };

  const reminderLoop = async () => {
    while (!stopping) {
      try {
        const n = await queueReminders(db, redis, config.REMINDER_MINUTES_BEFORE);
        if (n > 0) log.info({ count: n }, 'reminders queued');
      } catch (err) {
        log.error({ err: (err as Error).message }, 'reminder scan failed');
      }
      for (let i = 0; i < config.REMINDER_SCAN_SECONDS && !stopping; i++) await sleep(1000);
    }
  };

  const loops = Promise.all([queueLoop(), reminderLoop()]);

  const shutdown = async (signal: string) => {
    if (stopping) return;
    stopping = true;
    log.info({ signal }, 'shutting down, finishing the current job');
    setTimeout(() => process.exit(1), 8000).unref();
    blocking.destroy();
    await loops;
    server.close();
    await Promise.allSettled([db.end(), redis.quit()]);
    log.info('bye');
    process.exit(0);
  };
  process.on('SIGTERM', () => void shutdown('SIGTERM'));
  process.on('SIGINT', () => void shutdown('SIGINT'));
}

main().catch((err) => {
  const log = createLogger('info', 'worker');
  if (err instanceof ConfigError) log.fatal(err.message);
  else log.fatal({ err }, 'worker failed to start');
  process.exit(1);
});
