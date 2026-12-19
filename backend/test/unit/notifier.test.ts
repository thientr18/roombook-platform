import { describe, expect, it, vi, type Mock } from 'vitest';
import { formatMessage, pickChannel, send } from '../../src/notifier.js';
import { handleJob } from '../../src/worker-jobs.js';
import { DEAD_KEY, QUEUE_KEY, type NotificationJob } from '../../src/queue.js';
import { fakeRedis, metrics, silentLog, testConfig } from '../helpers/fakes.js';
import type { Redis } from '../../src/redis.js';

const job: NotificationJob = {
  type: 'booking.created',
  bookingId: 1,
  title: 'Sprint planning',
  roomName: 'Hà Nội',
  startsAt: '2027-02-15T02:00:00.000Z',
  endsAt: '2027-02-15T03:00:00.000Z',
  userName: 'An',
  userEmail: 'an@roombook.local',
};

describe('notifier', () => {
  it('formats times in the company time zone', () => {
    expect(formatMessage(job, '+07:00', 'production')).toContain('2027-02-15 09:00–10:00');
  });
  it('marks messages that do not come from production', () => {
    expect(formatMessage(job, '+07:00', 'staging')).toMatch(/^\[staging\] ✅ Booked: Sprint planning\n/);
    expect(formatMessage(job, '+07:00', 'development')).toMatch(/^\[development\] /);
  });
  it('leaves production messages unmarked', () => {
    expect(formatMessage(job, '+07:00', 'production')).toMatch(/^✅ Booked: Sprint planning\n/);
  });
  it('sends the marked text, so a staging booking never looks real in the chat', async () => {
    const config = testConfig({ APP_ENV: 'staging', TELEGRAM_BOT_TOKEN: 't', TELEGRAM_CHAT_ID: '42' });
    const fetchFn = vi.fn().mockResolvedValue(new Response('{}', { status: 200 }));
    await send('telegram', job, config, fetchFn);
    const body = JSON.parse(fetchFn.mock.calls[0]![1].body as string);
    expect(body).toMatchObject({ chat_id: '42' });
    expect(body.text).toMatch(/^\[staging\] ✅ Booked/);
  });
  it('picks Telegram, then webhook, then log', () => {
    expect(pickChannel({ TELEGRAM_BOT_TOKEN: 't', TELEGRAM_CHAT_ID: '1', NOTIFY_WEBHOOK_URL: 'http://x' })).toBe('telegram');
    expect(pickChannel({ TELEGRAM_BOT_TOKEN: 't', NOTIFY_WEBHOOK_URL: 'http://x' })).toBe('webhook');
    expect(pickChannel({})).toBe('log');
  });
  it('posts to Telegram and hides the token from errors', async () => {
    const config = testConfig({ TELEGRAM_BOT_TOKEN: 'SECRET123', TELEGRAM_CHAT_ID: '42' });
    const fetchFn = vi.fn().mockResolvedValue(new Response('{}', { status: 401 }));
    await expect(send('telegram', job, config, fetchFn)).rejects.toThrow('telegram answered HTTP 401');
    await expect(send('telegram', job, config, fetchFn)).rejects.not.toThrow(/SECRET123/);
    expect(fetchFn.mock.calls[0]![0]).toBe('https://api.telegram.org/botSECRET123/sendMessage');
  });
});

describe('handleJob', () => {
  const deps = (sendFn: Mock<typeof send>, redis = fakeRedis()) => ({
    config: testConfig({ NOTIFY_MAX_ATTEMPTS: '2' }),
    redis: redis as unknown as Redis,
    log: silentLog(),
    metrics: metrics(),
    sendFn,
  });

  it('sends a job once', async () => {
    const sendFn = vi.fn<typeof send>().mockResolvedValue(undefined);
    await handleJob(JSON.stringify(job), deps(sendFn));
    expect(sendFn).toHaveBeenCalledOnce();
  });
  it('re-queues a failed job with attempt + 1', async () => {
    vi.useFakeTimers();
    const redis = fakeRedis();
    const p = handleJob(JSON.stringify(job), deps(vi.fn<typeof send>().mockRejectedValue(new Error('boom')), redis));
    await vi.runAllTimersAsync();
    await p;
    vi.useRealTimers();
    const requeued = JSON.parse(redis.lists.get(QUEUE_KEY)![0]!);
    expect(requeued).toMatchObject({ attempt: 1, lastError: 'boom' });
  });
  it('moves a job to the dead-letter list after the last attempt', async () => {
    const redis = fakeRedis();
    await handleJob(JSON.stringify({ ...job, attempt: 1 }), deps(vi.fn<typeof send>().mockRejectedValue(new Error('boom')), redis));
    expect(redis.lists.get(DEAD_KEY)).toHaveLength(1);
    expect(redis.lists.get(QUEUE_KEY)).toBeUndefined();
  });
  it('dead-letters a job that is not JSON', async () => {
    const redis = fakeRedis();
    await handleJob('not json', deps(vi.fn<typeof send>(), redis));
    expect(redis.lists.get(DEAD_KEY)).toEqual(['not json']);
  });
});
