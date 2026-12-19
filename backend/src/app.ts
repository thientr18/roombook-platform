import express, { type Express } from 'express';
import type { Config } from './config.js';
import type { Db } from './db.js';
import type { Logger } from './logger.js';
import type { Metrics } from './metrics.js';
import type { Redis } from './redis.js';
import { errorHandler, HttpError } from './errors.js';
import { requestId } from './request-id.js';
import { healthRouter } from './routes/health.js';
import { authRouter } from './routes/auth.js';
import { roomsRouter } from './routes/rooms.js';
import { bookingsRouter } from './routes/bookings.js';
import { MAX_MINUTES, MIN_MINUTES, SLOT_MINUTES } from './rules.js';

export interface Deps {
  config: Config;
  db: Db;
  redis: Redis;
  log: Logger;
  metrics: Metrics;
}

export function createApp(deps: Deps): Express {
  const { config, log, metrics } = deps;
  const app = express();

  app.disable('x-powered-by');
  // Behind Nginx, req.ip must come from X-Forwarded-For, otherwise every user has Nginx's IP
  // and the login rate limit blocks everyone at once.
  app.set('trust proxy', config.TRUST_PROXY);
  app.use(requestId);
  app.use(express.json({ limit: '100kb' }));
  app.use(metrics.httpMiddleware);

  // One access-log line per request. Health checks are frequent and boring: debug level.
  app.use((req, res, next) => {
    const start = process.hrtime.bigint();
    res.on('finish', () => {
      const ms = Number(process.hrtime.bigint() - start) / 1e6;
      const quiet = req.path.endsWith('/healthz') || req.path.endsWith('/readyz') || req.path === '/metrics';
      log[quiet ? 'debug' : 'info'](
        {
          method: req.method,
          path: req.originalUrl,
          status: res.statusCode,
          ms: Math.round(ms),
          ip: req.ip,
          user: req.user?.id,
          reqId: req.id,
        },
        'request',
      );
    });
    next();
  });

  if (config.CORS_ORIGIN) {
    app.use((req, res, next) => {
      res.set('Access-Control-Allow-Origin', config.CORS_ORIGIN);
      res.set('Access-Control-Allow-Headers', 'Authorization, Content-Type');
      res.set('Access-Control-Allow-Methods', 'GET, POST, PATCH, DELETE, OPTIONS');
      if (req.method === 'OPTIONS') return res.sendStatus(204);
      next();
    });
  }

  const health = healthRouter(deps);
  app.use('/', health); // /healthz, /readyz for the container runtime (port 3000 directly)
  app.use('/api', health); // /api/healthz, /api/readyz through the reverse proxy

  app.get('/metrics', async (_req, res) => {
    res.set('Content-Type', metrics.registry.contentType);
    res.send(await metrics.registry.metrics());
  });

  app.get('/api/version', (_req, res) => {
    res.json({
      version: config.APP_VERSION,
      commit: config.GIT_SHA,
      builtAt: config.BUILD_TIME,
      environment: config.APP_ENV,
      slot: config.DEPLOY_SLOT ?? null,
    });
  });

  // Settings the frontend needs at runtime, so the same frontend build works in every environment.
  app.get('/api/settings', (_req, res) => {
    res.json({ utcOffset: config.APP_UTC_OFFSET, slotMinutes: SLOT_MINUTES, minMinutes: MIN_MINUTES, maxMinutes: MAX_MINUTES });
  });

  app.use('/api/auth', authRouter(deps));
  app.use('/api/rooms', roomsRouter(deps));
  app.use('/api/bookings', bookingsRouter(deps));

  app.use((req, _res, next) => next(new HttpError(404, `no route for ${req.method} ${req.path}`)));
  app.use(errorHandler(log));
  return app;
}
