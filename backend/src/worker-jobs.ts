import type { Config } from './config.js';
import type { Db } from './db.js';
import type { Logger } from './logger.js';
import type { Metrics } from './metrics.js';
import { DEAD_KEY, enqueue, type NotificationJob } from './queue.js';
import type { Redis } from './redis.js';
import { formatMessage, pickChannel, send } from './notifier.js';

// The worker's two jobs, kept apart from worker.ts so tests can import them.

export const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

export async function handleJob(
  raw: string,
  deps: { config: Config; redis: Redis; log: Logger; metrics: Metrics; sendFn?: typeof send },
): Promise<void> {
  const { config, redis, log, metrics } = deps;
  const channel = pickChannel(config);
  let job: NotificationJob;
  try {
    job = JSON.parse(raw) as NotificationJob;
  } catch {
    log.error({ raw: raw.slice(0, 200) }, 'dropping a job that is not JSON');
    await redis.lPush(DEAD_KEY, raw);
    return;
  }
  const attempt = (job.attempt ?? 0) + 1;
  try {
    await (deps.sendFn ?? send)(channel, job, config);
    metrics.notifications.inc({ channel, result: 'sent' });
    log.info({ type: job.type, bookingId: job.bookingId, channel, attempt, message: formatMessage(job, config.APP_UTC_OFFSET, config.APP_ENV) }, 'notification sent');
  } catch (err) {
    const error = (err as Error).message;
    if (attempt >= config.NOTIFY_MAX_ATTEMPTS) {
      metrics.notifications.inc({ channel, result: 'dead' });
      log.error({ type: job.type, bookingId: job.bookingId, channel, attempt, error }, 'notification failed for good, moved to dead-letter list');
      await redis.lPush(DEAD_KEY, JSON.stringify({ ...job, attempt, lastError: error }));
    } else {
      metrics.notifications.inc({ channel, result: 'retry' });
      log.warn({ type: job.type, bookingId: job.bookingId, channel, attempt, error }, 'notification failed, will retry');
      await sleep(Math.min(1000 * 2 ** attempt, 8000));
      await enqueue(redis, { ...job, attempt, lastError: error });
    }
  }
}

/** Marks bookings that start within the reminder window and queues one reminder each. */
export async function queueReminders(db: Db, redis: Redis, minutesBefore: number): Promise<number> {
  const client = await db.connect();
  try {
    await client.query('BEGIN');
    const { rows } = await client.query<{
      id: number; title: string; starts_at: Date; ends_at: Date; room_name: string; user_name: string; user_email: string;
    }>(
      `SELECT b.id, b.title, b.starts_at, b.ends_at, r.name AS room_name, u.full_name AS user_name, u.email AS user_email
       FROM bookings b JOIN rooms r ON r.id = b.room_id JOIN users u ON u.id = b.user_id
       WHERE b.status = 'confirmed' AND b.reminder_sent_at IS NULL
         AND b.starts_at > now() AND b.starts_at <= now() + make_interval(mins => $1)
       ORDER BY b.starts_at
       LIMIT 200
       FOR UPDATE OF b SKIP LOCKED`,
      [minutesBefore],
    );
    for (const b of rows) {
      await enqueue(redis, {
        type: 'booking.reminder',
        bookingId: b.id,
        title: b.title,
        roomName: b.room_name,
        startsAt: b.starts_at.toISOString(),
        endsAt: b.ends_at.toISOString(),
        userName: b.user_name,
        userEmail: b.user_email,
      });
      await client.query('UPDATE bookings SET reminder_sent_at = now() WHERE id = $1', [b.id]);
    }
    await client.query('COMMIT');
    return rows.length;
  } catch (err) {
    await client.query('ROLLBACK').catch(() => undefined);
    throw err;
  } finally {
    client.release();
  }
}
