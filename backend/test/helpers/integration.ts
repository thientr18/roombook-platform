import { createApp } from '../../src/app.js';
import { createPool, type Db } from '../../src/db.js';
import { migrateUp } from '../../src/migrate.js';
import { connectRedis, type Redis } from '../../src/redis.js';
import { hashPassword } from '../../src/auth.js';
import { metrics, silentLog, testConfig } from './fakes.js';
import request from 'supertest';

// Integration tests talk to a real, THROWAWAY PostgreSQL database and Redis:
//   TEST_DATABASE_URL=postgres://roombook:roombook@localhost:5432/roombook_test
//   TEST_REDIS_URL=redis://localhost:6379/1
// Every run drops and recreates the public schema, so never point them at real data.

export async function setup() {
  const dbUrl = process.env.TEST_DATABASE_URL;
  const redisUrl = process.env.TEST_REDIS_URL;
  if (!dbUrl || !redisUrl) {
    throw new Error('Set TEST_DATABASE_URL and TEST_REDIS_URL to run integration tests (see docs/local-development.md)');
  }
  const config = testConfig({ DATABASE_URL: dbUrl, REDIS_URL: redisUrl, ALLOWED_EMAIL_DOMAIN: 'roombook.local' });
  const db: Db = createPool(config);
  await db.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public;');
  await migrateUp(db, () => undefined);
  const log = silentLog();
  const redis: Redis = connectRedis(redisUrl, log);
  for (let i = 0; i < 50 && !redis.isReady; i++) await new Promise((r) => setTimeout(r, 100));
  await redis.flushDb();
  const app = createApp({ config, db, redis, log, metrics: metrics() });

  await db.query(
    `INSERT INTO users (email, full_name, password_hash, role) VALUES ('admin@roombook.local', 'Admin', $1, 'admin')`,
    [await hashPassword('Admin12345!')],
  );

  async function login(email: string, password: string): Promise<string> {
    const res = await request(app).post('/api/auth/login').send({ email, password });
    if (res.status !== 200) throw new Error(`login failed: ${res.status} ${JSON.stringify(res.body)}`);
    return res.body.token as string;
  }

  async function teardown() {
    await redis.quit();
    await db.end();
  }

  return { app, db, redis, config, login, teardown };
}

/** Next quarter hour at least `minutesAhead` from now, as a Date. */
export function slot(minutesAhead: number, lengthMinutes = 60) {
  const t = new Date(Date.now() + minutesAhead * 60_000);
  t.setUTCMinutes(Math.ceil(t.getUTCMinutes() / 15) * 15, 0, 0);
  return { startsAt: t.toISOString(), endsAt: new Date(t.getTime() + lengthMinutes * 60_000).toISOString() };
}
