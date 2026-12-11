import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import request from 'supertest';
import { setup, slot } from '../helpers/integration.js';
import { QUEUE_KEY } from '../../src/queue.js';
import { ROOMS_CACHE_KEY } from '../../src/routes/rooms.js';

let t: Awaited<ReturnType<typeof setup>>;
let admin: string;
let an: string;
let binh: string;
let roomId: number;

beforeAll(async () => {
  t = await setup();
  admin = await t.login('admin@roombook.local', 'Admin12345!');
  for (const [email, fullName] of [['an@roombook.local', 'An'], ['binh@roombook.local', 'Bình']]) {
    const res = await request(t.app).post('/api/auth/register').send({ email, fullName, password: 'Password1!' });
    expect(res.status).toBe(201);
  }
  an = await t.login('an@roombook.local', 'Password1!');
  binh = await t.login('binh@roombook.local', 'Password1!');
});
afterAll(() => t?.teardown());

const auth = (token: string) => ({ Authorization: `Bearer ${token}` });

describe('readiness', () => {
  it('is ready when the database is migrated and Redis answers', async () => {
    const res = await request(t.app).get('/readyz');
    expect(res.body).toEqual({ status: 'ready', checks: { database: 'ok', redis: 'ok', migrations: 'ok' } });
  });
  it('is not ready while a migration is pending', async () => {
    await t.db.query(`DELETE FROM schema_migrations WHERE version = '002'`);
    const res = await request(t.app).get('/readyz');
    expect(res.status).toBe(503);
    expect(res.body.checks.migrations).toMatch(/pending 002_booking_attendees.sql/);
    await t.db.query(`INSERT INTO schema_migrations (version, name) VALUES ('002', '002_booking_attendees.sql')`);
  });
});

describe('accounts', () => {
  it('refuses e-mail addresses outside the company domain', async () => {
    const res = await request(t.app).post('/api/auth/register').send({ email: 'x@gmail.com', fullName: 'Xavier', password: 'Password1!' });
    expect(res.status).toBe(403);
  });
  it('refuses a duplicate e-mail, whatever the case', async () => {
    const res = await request(t.app).post('/api/auth/register').send({ email: 'AN@roombook.local', fullName: 'An 2', password: 'Password1!' });
    expect(res.status).toBe(409);
  });
  it('blocks login after 5 failures, for that address only', async () => {
    for (let i = 0; i < 5; i++) {
      expect((await request(t.app).post('/api/auth/login').send({ email: 'binh@roombook.local', password: 'wrong' })).status).toBe(401);
    }
    const blocked = await request(t.app).post('/api/auth/login').send({ email: 'binh@roombook.local', password: 'Password1!' });
    expect(blocked.status).toBe(429);
    expect(blocked.headers['retry-after']).toBeDefined();
    expect((await request(t.app).post('/api/auth/login').send({ email: 'an@roombook.local', password: 'Password1!' })).status).toBe(200);
  });
  it('/api/auth/me returns the user from the token', async () => {
    const res = await request(t.app).get('/api/auth/me').set(auth(an));
    expect(res.body.user).toMatchObject({ email: 'an@roombook.local', role: 'employee' });
  });
});

describe('rooms', () => {
  it('only admins create rooms', async () => {
    const body = { name: 'Hà Nội', floor: 3, capacity: 6, equipment: ['TV'] };
    expect((await request(t.app).post('/api/rooms').set(auth(an)).send(body)).status).toBe(403);
    const res = await request(t.app).post('/api/rooms').set(auth(admin)).send(body);
    expect(res.status).toBe(201);
    roomId = res.body.room.id;
    expect((await request(t.app).post('/api/rooms').set(auth(admin)).send(body)).status).toBe(409);
  });
  it('lists active rooms from the cache and drops the cache on change', async () => {
    const first = await request(t.app).get('/api/rooms').set(auth(an));
    expect(first.body.rooms.map((r: { name: string }) => r.name)).toEqual(['Hà Nội']);
    expect(await t.redis.exists(ROOMS_CACHE_KEY)).toBe(1);
    const patch = await request(t.app).patch(`/api/rooms/${roomId}`).set(auth(admin)).send({ capacity: 8 });
    expect(patch.body.room).toMatchObject({ capacity: 8, equipment: ['TV'], isActive: true });
    expect(await t.redis.exists(ROOMS_CACHE_KEY)).toBe(0);
  });
  it('filters by capacity', async () => {
    const res = await request(t.app).get('/api/rooms?minCapacity=10').set(auth(an));
    expect(res.body.rooms).toEqual([]);
  });
});

describe('bookings', () => {
  const s = slot(120);

  it('creates a booking and queues a notification', async () => {
    await t.redis.del(QUEUE_KEY);
    const res = await request(t.app).post('/api/bookings').set(auth(an)).send({ roomId, title: 'Sprint planning', attendees: 5, ...s });
    expect(res.status).toBe(201);
    expect(res.body.booking).toMatchObject({ roomName: 'Hà Nội', userName: 'An', status: 'confirmed', attendees: 5 });
    const queued = JSON.parse((await t.redis.lIndex(QUEUE_KEY, 0))!);
    expect(queued).toMatchObject({ type: 'booking.created', title: 'Sprint planning' });
  });
  it('refuses an overlapping booking with 409', async () => {
    const overlap = { startsAt: new Date(Date.parse(s.startsAt) + 30 * 60_000).toISOString(), endsAt: new Date(Date.parse(s.endsAt) + 30 * 60_000).toISOString() };
    const res = await request(t.app).post('/api/bookings').set(auth(binh)).send({ roomId, title: 'Clash', ...overlap });
    expect(res.status).toBe(409);
  });
  it('accepts a back-to-back booking', async () => {
    const next = { startsAt: s.endsAt, endsAt: new Date(Date.parse(s.endsAt) + 15 * 60_000).toISOString() };
    expect((await request(t.app).post('/api/bookings').set(auth(binh)).send({ roomId, title: 'Right after', ...next })).status).toBe(201);
  });
  it('lets exactly one of 10 simultaneous requests win the same slot', async () => {
    const race = slot(24 * 60);
    const results = await Promise.all(
      Array.from({ length: 10 }, (_, i) => request(t.app).post('/api/bookings').set(auth(i % 2 ? an : binh)).send({ roomId, title: `Race ${i}`, ...race })),
    );
    const codes = results.map((r) => r.status).sort();
    expect(codes.filter((c) => c === 201)).toHaveLength(1);
    expect(codes.filter((c) => c === 409)).toHaveLength(9);
  });
  it('refuses more attendees than the room holds', async () => {
    const res = await request(t.app).post('/api/bookings').set(auth(an)).send({ roomId, title: 'Too big', attendees: 50, ...slot(48 * 60) });
    expect(res.status).toBe(422);
    expect(res.body.error).toMatch(/holds 8 people/);
  });
  it('refuses bad times with 422 and bad bodies with 400', async () => {
    expect((await request(t.app).post('/api/bookings').set(auth(an)).send({ roomId, title: 'Odd', startsAt: '2030-01-01T09:07:00+07:00', endsAt: '2030-01-01T10:00:00+07:00' })).status).toBe(422);
    const bad = await request(t.app).post('/api/bookings').set(auth(an)).send({ roomId, title: '' });
    expect(bad.status).toBe(400);
    expect(bad.body.details.map((d: { field: string }) => d.field)).toEqual(expect.arrayContaining(['title', 'startsAt', 'endsAt']));
  });
  it('shows the day schedule', async () => {
    const day = new Date(Date.parse(s.startsAt) + 7 * 3600_000).toISOString().slice(0, 10);
    const res = await request(t.app).get(`/api/bookings?date=${day}&roomId=${roomId}`).set(auth(binh));
    expect(res.body.bookings.map((b: { title: string }) => b.title)).toContain('Sprint planning');
  });
  it('only the owner or an admin can cancel, and the slot becomes free', async () => {
    const mine = await request(t.app).get('/api/bookings/mine').set(auth(an));
    const b = mine.body.bookings.find((x: { title: string }) => x.title === 'Sprint planning');
    expect((await request(t.app).delete(`/api/bookings/${b.id}`).set(auth(binh))).status).toBe(403);
    expect((await request(t.app).delete(`/api/bookings/${b.id}`).set(auth(an))).status).toBe(200);
    expect((await request(t.app).delete(`/api/bookings/${b.id}`).set(auth(an))).status).toBe(409);
    expect((await request(t.app).post('/api/bookings').set(auth(binh)).send({ roomId, title: 'Took the slot', ...s })).status).toBe(201);
  });
  it('does not book a deactivated room', async () => {
    await request(t.app).patch(`/api/rooms/${roomId}`).set(auth(admin)).send({ isActive: false });
    expect((await request(t.app).post('/api/bookings').set(auth(an)).send({ roomId, title: 'Closed', ...slot(72 * 60) })).status).toBe(404);
    await request(t.app).patch(`/api/rooms/${roomId}`).set(auth(admin)).send({ isActive: true });
  });
});
