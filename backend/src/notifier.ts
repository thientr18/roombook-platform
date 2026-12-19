import type { AppEnv, Config } from './config.js';
import type { NotificationJob } from './queue.js';
import { offsetMinutes } from './rules.js';

// Where notifications go, chosen by configuration:
//   TELEGRAM_BOT_TOKEN + TELEGRAM_CHAT_ID  -> a Telegram chat (the monitoring alert bot can be reused)
//   NOTIFY_WEBHOOK_URL                     -> HTTP POST of the job as JSON (Slack-style webhook, n8n...)
//   neither                                -> "log" channel: the message is only written to the log

export type Channel = 'telegram' | 'webhook' | 'log';

export function pickChannel(config: Pick<Config, 'TELEGRAM_BOT_TOKEN' | 'TELEGRAM_CHAT_ID' | 'NOTIFY_WEBHOOK_URL'>): Channel {
  if (config.TELEGRAM_BOT_TOKEN && config.TELEGRAM_CHAT_ID) return 'telegram';
  if (config.NOTIFY_WEBHOOK_URL) return 'webhook';
  return 'log';
}

function fmtTime(iso: string, offset: string): string {
  // "2027-02-15 09:00" in the company time zone, without a date library.
  const shifted = new Date(new Date(iso).getTime() + offsetMinutes(offset) * 60_000);
  return shifted.toISOString().slice(0, 16).replace('T', ' ');
}

export function formatMessage(job: NotificationJob, utcOffset: string, environment: AppEnv): string {
  const when = `${fmtTime(job.startsAt, utcOffset)}–${fmtTime(job.endsAt, utcOffset).slice(11)}`;
  const head = {
    'booking.created': '✅ Booked',
    'booking.cancelled': '❌ Cancelled',
    'booking.reminder': '⏰ Starting soon',
  }[job.type];
  // Staging may share the office chat with production: its messages must never look like real bookings.
  const tag = environment === 'production' ? '' : `[${environment}] `;
  return `${tag}${head}: ${job.title}\nRoom: ${job.roomName}\nTime: ${when} (UTC${utcOffset})\nBy: ${job.userName}`;
}

export async function send(
  channel: Channel,
  job: NotificationJob,
  config: Config,
  fetchFn: typeof fetch = fetch,
): Promise<void> {
  const text = formatMessage(job, config.APP_UTC_OFFSET, config.APP_ENV);
  if (channel === 'log') return;
  const res =
    channel === 'telegram'
      ? await fetchFn(`${config.TELEGRAM_API_URL}/bot${config.TELEGRAM_BOT_TOKEN}/sendMessage`, {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ chat_id: config.TELEGRAM_CHAT_ID, text }),
          signal: AbortSignal.timeout(5000),
        })
      : await fetchFn(config.NOTIFY_WEBHOOK_URL!, {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ text, ...job }),
          signal: AbortSignal.timeout(5000),
        });
  if (!res.ok) {
    // Never put the URL in the error: the Telegram URL contains the bot token.
    throw new Error(`${channel} answered HTTP ${res.status}`);
  }
}
