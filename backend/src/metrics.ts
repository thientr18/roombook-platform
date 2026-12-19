import client from 'prom-client';
import type { NextFunction, Request, Response } from 'express';
import type { Config } from './config.js';

// Prometheus metrics: GET /metrics on the API, GET /metrics on the worker port.

type BuildConfig = Pick<Config, 'APP_VERSION' | 'GIT_SHA' | 'APP_ENV' | 'DEPLOY_SLOT'>;

export function createMetrics(service: 'api' | 'worker', config: BuildConfig) {
  const registry = new client.Registry();
  registry.setDefaultLabels({ service });
  client.collectDefaultMetrics({ register: registry });

  // Always 1. Dashboards read the live version from its labels, and a change of commit marks a deploy.
  const buildInfo = new client.Gauge({
    name: 'roombook_build_info',
    help: 'Build and deployment of this process, as labels; the value is always 1',
    labelNames: ['version', 'commit', 'environment', 'slot'] as const,
    registers: [registry],
  });
  buildInfo.set(
    { version: config.APP_VERSION, commit: config.GIT_SHA, environment: config.APP_ENV, slot: config.DEPLOY_SLOT ?? '' },
    1,
  );

  const httpDuration = new client.Histogram({
    name: 'roombook_http_request_duration_seconds',
    help: 'HTTP request duration by method, route and status code',
    labelNames: ['method', 'route', 'status'] as const,
    buckets: [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5],
    registers: [registry],
  });
  const bookings = new client.Counter({
    name: 'roombook_bookings_total',
    help: 'Booking attempts by result (created, conflict, rejected, cancelled)',
    labelNames: ['result'] as const,
    registers: [registry],
  });
  const logins = new client.Counter({
    name: 'roombook_logins_total',
    help: 'Login attempts by result (ok, bad_credentials, rate_limited)',
    labelNames: ['result'] as const,
    registers: [registry],
  });
  const notifications = new client.Counter({
    name: 'roombook_notifications_total',
    help: 'Notifications handled by the worker, by channel and result',
    labelNames: ['channel', 'result'] as const,
    registers: [registry],
  });
  const queueDepth = new client.Gauge({
    name: 'roombook_notification_queue_depth',
    help: 'Jobs waiting in the notification queue',
    registers: [registry],
  });

  function httpMiddleware(req: Request, res: Response, next: NextFunction) {
    const end = httpDuration.startTimer();
    res.on('finish', () => {
      // Route pattern (/api/rooms/:id), not the raw path, so label values stay few.
      const route = req.route?.path ? `${req.baseUrl}${req.route.path}` : 'unmatched';
      end({ method: req.method, route, status: String(res.statusCode) });
    });
    next();
  }

  return { registry, httpMiddleware, bookings, logins, notifications, queueDepth };
}

export type Metrics = ReturnType<typeof createMetrics>;
