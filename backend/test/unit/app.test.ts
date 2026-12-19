import { describe, expect, it } from 'vitest';
import request from 'supertest';
import { createApp } from '../../src/app.js';
import type { Db } from '../../src/db.js';
import type { Redis } from '../../src/redis.js';
import { metrics, silentLog, testConfig } from '../helpers/fakes.js';

// HTTP behaviour that needs no database: the fakes fail if a route touches them.
const failingDb = { query: () => Promise.reject(new Error('db down')) } as unknown as Db;
const failingRedis = { ping: () => Promise.reject(new Error('redis down')) } as unknown as Redis;
const app = createApp({
  config: testConfig({ APP_VERSION: '1.2.3', GIT_SHA: 'abc1234' }),
  db: failingDb,
  redis: failingRedis,
  log: silentLog(),
  metrics: metrics(),
});

describe('HTTP basics', () => {
  it('GET /healthz is 200 even when dependencies are down', async () => {
    const res = await request(app).get('/healthz');
    expect(res.status).toBe(200);
    expect(res.body.status).toBe('ok');
  });
  it('GET /api/readyz is 503 and says what is wrong', async () => {
    const res = await request(app).get('/api/readyz');
    expect(res.status).toBe(503);
    expect(res.body.checks.database).toMatch(/fail: db down/);
    expect(res.body.checks.redis).toMatch(/fail: redis down/);
  });
  it('GET /api/version shows build information', async () => {
    const res = await request(app).get('/api/version');
    expect(res.body).toEqual({ version: '1.2.3', commit: 'abc1234', builtAt: 'unknown', environment: 'development', slot: null });
  });
  it('GET /api/version says which environment and blue/green slot answered', async () => {
    const green = createApp({
      config: testConfig({ APP_VERSION: '1.2.3', GIT_SHA: 'abc1234', APP_ENV: 'staging', DEPLOY_SLOT: 'green' }),
      db: failingDb,
      redis: failingRedis,
      log: silentLog(),
      metrics: metrics(),
    });
    const res = await request(green).get('/api/version');
    expect(res.body).toMatchObject({ environment: 'staging', slot: 'green' });
  });
  it('GET /api/settings gives the frontend its runtime settings', async () => {
    const res = await request(app).get('/api/settings');
    expect(res.body).toEqual({ utcOffset: '+07:00', slotMinutes: 15, minMinutes: 15, maxMinutes: 240 });
  });
  it('GET /metrics serves Prometheus text', async () => {
    const res = await request(app).get('/metrics');
    expect(res.status).toBe(200);
    expect(res.text).toContain('roombook_http_request_duration_seconds');
  });
  it('protected routes need a token', async () => {
    expect((await request(app).get('/api/rooms')).status).toBe(401);
    expect((await request(app).get('/api/rooms').set('Authorization', 'Bearer nonsense')).status).toBe(401);
  });
  it('unknown routes are JSON 404s', async () => {
    const res = await request(app).get('/api/nope');
    expect(res.status).toBe(404);
    expect(res.body.error).toMatch(/no route/);
  });
  it('bad JSON is a 400, not a 500', async () => {
    const res = await request(app).post('/api/auth/login').set('Content-Type', 'application/json').send('{bad');
    expect(res.status).toBe(400);
  });
  it('does not advertise Express', async () => {
    expect((await request(app).get('/healthz')).headers['x-powered-by']).toBeUndefined();
  });
});
