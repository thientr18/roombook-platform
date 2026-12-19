import { createLogger } from '../../src/logger.js';
import { createMetrics } from '../../src/metrics.js';
import { loadConfig, type Config } from '../../src/config.js';

export const testConfig = (over: Record<string, string> = {}): Config =>
  loadConfig({
    NODE_ENV: 'test',
    LOG_LEVEL: 'silent',
    DATABASE_URL: 'postgres://u:p@localhost:5432/db',
    REDIS_URL: 'redis://localhost:6379',
    JWT_SECRET: 'test-secret-test-secret-test-secret!',
    ...over,
  });

export const silentLog = () => createLogger('silent', 'test');
export const metrics = () => createMetrics('api', testConfig());

/** In-memory stand-in for the few Redis list commands the worker uses. */
export function fakeRedis() {
  const lists = new Map<string, string[]>();
  return {
    lists,
    async lPush(key: string, value: string) {
      const l = lists.get(key) ?? [];
      l.unshift(value);
      lists.set(key, l);
      return l.length;
    },
  };
}
