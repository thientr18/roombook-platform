import { createClient } from 'redis';
import type { Logger } from './logger.js';

function newClient(url: string) {
  return createClient({
    url,
    // Fail fast while disconnected instead of queueing commands in memory forever.
    disableOfflineQueue: true,
    socket: {
      connectTimeout: 5000,
      // Keep retrying in the background; /readyz reports 503 while Redis is away.
      reconnectStrategy: (retries) => Math.min(retries * 200, 5000),
    },
  });
}

export type Redis = ReturnType<typeof newClient>;

export function connectRedis(url: string, log: Logger): Redis {
  const client = newClient(url);
  let lastError = '';
  client.on('error', (err: Error) => {
    // node-redis emits an error on every failed reconnect: log each distinct message once.
    if (err.message !== lastError) {
      lastError = err.message;
      log.error({ err: err.message }, 'redis error');
    }
  });
  client.on('ready', () => {
    lastError = '';
    log.info('redis connected');
  });
  // Do not block startup on Redis: the process starts, /readyz says 503 until Redis answers,
  // and the client keeps reconnecting in the background.
  client.connect().catch((err: Error) => log.error({ err: err.message }, 'redis connect failed'));
  return client;
}
