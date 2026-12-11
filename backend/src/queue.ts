import type { Redis } from './redis.js';

// A minimal job queue on a Redis list: the API pushes on the left, the worker pops on the right.
// Jobs that keep failing end up in the dead-letter list for a human to inspect:
//   redis-cli LRANGE roombook:notifications:dead 0 -1

export const QUEUE_KEY = 'roombook:notifications';
export const DEAD_KEY = 'roombook:notifications:dead';

export type NotificationType = 'booking.created' | 'booking.cancelled' | 'booking.reminder';

export interface NotificationJob {
  type: NotificationType;
  bookingId: number;
  title: string;
  roomName: string;
  startsAt: string;
  endsAt: string;
  userName: string;
  userEmail: string;
  attempt?: number;
  lastError?: string;
}

export async function enqueue(redis: Redis, job: NotificationJob): Promise<void> {
  await redis.lPush(QUEUE_KEY, JSON.stringify(job));
}
