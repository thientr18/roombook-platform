import { Router } from 'express';
import type { Deps } from '../app.js';
import { pendingMigrations } from '../migrate.js';

async function withTimeout<T>(p: Promise<T>, ms: number): Promise<T> {
  let timer: NodeJS.Timeout | undefined;
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error(`timed out after ${ms} ms`)), ms);
  });
  try {
    return await Promise.race([p, timeout]);
  } finally {
    clearTimeout(timer);
  }
}

export function healthRouter({ db, redis }: Deps): Router {
  const r = Router();

  // Liveness: is the process alive and able to answer? Never checks dependencies:
  // restarting the API does not fix a database outage, it only adds a restart storm.
  r.get('/healthz', (_req, res) => {
    res.json({ status: 'ok', uptimeSeconds: Math.round(process.uptime()) });
  });

  // Readiness: should this instance receive traffic? Checks PostgreSQL, Redis and that every
  // migration shipped with this version has been applied (deploy order: migrate, then start).
  r.get('/readyz', async (_req, res) => {
    const checks: Record<string, string> = {};
    await Promise.all([
      withTimeout(db.query('SELECT 1'), 2000)
        .then(() => (checks.database = 'ok'))
        .catch((e: Error) => (checks.database = `fail: ${e.message}`)),
      withTimeout(redis.ping(), 2000)
        .then(() => (checks.redis = 'ok'))
        .catch((e: Error) => (checks.redis = `fail: ${e.message}`)),
      withTimeout(pendingMigrations(db), 2000)
        .then((p) => (checks.migrations = p.length === 0 ? 'ok' : `fail: pending ${p.map((m) => m.name).join(', ')}`))
        .catch((e: Error) => (checks.migrations = `fail: ${e.message}`)),
    ]);
    const ready = Object.values(checks).every((v) => v === 'ok');
    res.status(ready ? 200 : 503).json({ status: ready ? 'ready' : 'not ready', checks });
  });

  return r;
}
