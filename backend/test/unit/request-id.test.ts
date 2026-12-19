import { describe, expect, it } from 'vitest';
import express from 'express';
import request from 'supertest';
import { pino } from 'pino';
import { createApp } from '../../src/app.js';
import { errorHandler } from '../../src/errors.js';
import { requestId } from '../../src/request-id.js';
import type { Db } from '../../src/db.js';
import type { Redis } from '../../src/redis.js';
import { metrics, testConfig } from '../helpers/fakes.js';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

/** A real pino logger that keeps its JSON lines in memory. */
function memoryLog() {
  const lines: Record<string, unknown>[] = [];
  const log = pino({ level: 'debug' }, { write: (line: string) => void lines.push(JSON.parse(line)) });
  return { log, lines };
}

function app(log = memoryLog().log) {
  return createApp({
    config: testConfig(),
    db: {} as Db,
    redis: {} as Redis,
    log,
    metrics: metrics(),
  });
}

describe('request IDs', () => {
  it('gives every response a new ID', async () => {
    const a = await request(app()).get('/healthz');
    const b = await request(app()).get('/healthz');
    expect(a.headers['x-request-id']).toMatch(UUID);
    expect(b.headers['x-request-id']).toMatch(UUID);
    expect(a.headers['x-request-id']).not.toBe(b.headers['x-request-id']);
  });
  it('keeps the ID that the reverse proxy sent', async () => {
    const res = await request(app()).get('/healthz').set('X-Request-Id', '0f3c2a9e-caddy-1');
    expect(res.headers['x-request-id']).toBe('0f3c2a9e-caddy-1');
  });
  it('replaces an ID that is too short, too long or could forge a log line', async () => {
    for (const bad of ['abc', 'x'.repeat(129), 'id with spaces', '"}{"level":60']) {
      const res = await request(app()).get('/healthz').set('X-Request-Id', bad);
      expect(res.headers['x-request-id']).toMatch(UUID);
    }
  });
  it('writes the ID on the access log line', async () => {
    const { log, lines } = memoryLog();
    const res = await request(app(log)).get('/api/version').set('X-Request-Id', 'trace-me-123');
    expect(res.status).toBe(200);
    expect(lines.find((l) => l.msg === 'request')).toMatchObject({ path: '/api/version', status: 200, reqId: 'trace-me-123' });
  });
  it('logs the ID with an unhandled error and gives it to the user to report', async () => {
    const { log, lines } = memoryLog();
    const broken = express();
    broken.use(requestId);
    broken.get('/boom', () => {
      throw new Error('boom');
    });
    broken.use(errorHandler(log));
    const res = await request(broken).get('/boom').set('X-Request-Id', 'trace-me-456');
    expect(res.status).toBe(500);
    expect(res.body).toEqual({ error: 'internal server error', requestId: 'trace-me-456' });
    expect(lines.find((l) => l.msg === 'unhandled error')).toMatchObject({ reqId: 'trace-me-456', path: '/boom' });
  });
});
