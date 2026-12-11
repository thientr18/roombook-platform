import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import request from 'supertest';
import { setup } from '../helpers/integration.js';
import { queueReminders } from '../../src/worker-jobs.js';
import { QUEUE_KEY } from '../../src/queue.js';

let t: Awaited<ReturnType<typeof setup>>;

beforeAll(async () => {
  t = await setup();
});
afterAll(() => t?.teardown());

describe('reminders', () => {
  it('queues one reminder per meeting that starts soon, and only once', async () => {
    const admin = await t.login('admin@roombook.local', 'Admin12345!');
    const room = await request(t.app).post('/api/rooms').set({ Authorization: `Bearer ${admin}` }).send({ name: 'Huế', floor: 3, capacity: 4 });
    // Insert directly: the API refuses times that are not on the 15-minute grid, the test needs "in 10 minutes".
    await t.db.query(
      `INSERT INTO bookings (room_id, user_id, title, starts_at, ends_at)
       SELECT $1, id, t.title, now() + t.off, now() + t.off + interval '30 minutes'
       FROM users, (VALUES ('soon', interval '10 minutes'), ('later', interval '3 hours')) AS t(title, off)
       WHERE email = 'admin@roombook.local'`,
      [room.body.room.id],
    );
    await t.redis.del(QUEUE_KEY);
    expect(await queueReminders(t.db, t.redis, 15)).toBe(1);
    expect(await queueReminders(t.db, t.redis, 15)).toBe(0);
    const job = JSON.parse((await t.redis.lIndex(QUEUE_KEY, 0))!);
    expect(job).toMatchObject({ type: 'booking.reminder', title: 'soon', roomName: 'Huế' });
  });
});
