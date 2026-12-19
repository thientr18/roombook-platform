import { describe, expect, it } from 'vitest';
import { ConfigError, loadConfig } from '../../src/config.js';

const base = {
  DATABASE_URL: 'postgres://u:p@db:5432/roombook',
  REDIS_URL: 'redis://redis:6379',
  JWT_SECRET: 'x'.repeat(32),
};

describe('loadConfig', () => {
  it('applies defaults', () => {
    const c = loadConfig(base);
    expect(c.PORT).toBe(3000);
    expect(c.TRUST_PROXY).toBe(0);
    expect(c.APP_UTC_OFFSET).toBe('+07:00');
    expect(c.DATABASE_SSL).toBe('off');
  });
  it('names every missing variable', () => {
    try {
      loadConfig({});
      expect.unreachable();
    } catch (e) {
      expect(e).toBeInstanceOf(ConfigError);
      expect((e as Error).message).toMatch(/DATABASE_URL/);
      expect((e as Error).message).toMatch(/REDIS_URL/);
      expect((e as Error).message).toMatch(/JWT_SECRET/);
    }
  });
  it('rejects a short JWT secret', () => {
    expect(() => loadConfig({ ...base, JWT_SECRET: 'short' })).toThrow(/at least 32/);
  });
  it('rejects a MySQL URL', () => {
    expect(() => loadConfig({ ...base, DATABASE_URL: 'mysql://x' })).toThrow(/postgres:\/\//);
  });
  it('parses numbers from strings', () => {
    const c = loadConfig({ ...base, PORT: '8080', TRUST_PROXY: '1' });
    expect(c.PORT).toBe(8080);
    expect(c.TRUST_PROXY).toBe(1);
  });
  it('reads DATABASE_SSL as a TLS mode', () => {
    expect(loadConfig({ ...base, DATABASE_SSL: 'true' }).DATABASE_SSL).toBe('verify');
    expect(loadConfig({ ...base, DATABASE_SSL: '1' }).DATABASE_SSL).toBe('verify');
    expect(loadConfig({ ...base, DATABASE_SSL: 'no-verify' }).DATABASE_SSL).toBe('no-verify');
    expect(loadConfig({ ...base, DATABASE_SSL: 'false' }).DATABASE_SSL).toBe('off');
    expect(loadConfig({ ...base, DATABASE_SSL: '' }).DATABASE_SSL).toBe('off');
    expect(() => loadConfig({ ...base, DATABASE_SSL: 'require' })).toThrow(/DATABASE_SSL/);
  });
  it('refuses a CA bundle while TLS is off, instead of silently not using it', () => {
    expect(() => loadConfig({ ...base, DATABASE_SSL_CA: '/etc/ssl/rds.pem' })).toThrow(/DATABASE_SSL_CA.*DATABASE_SSL=true/);
  });
  it('treats an empty webhook URL as unset', () => {
    expect(loadConfig({ ...base, NOTIFY_WEBHOOK_URL: '' }).NOTIFY_WEBHOOK_URL).toBeUndefined();
  });
});

describe('deployment identity', () => {
  it('is a development process with no blue/green slot unless told otherwise', () => {
    const c = loadConfig(base);
    expect(c.APP_ENV).toBe('development');
    expect(c.DEPLOY_SLOT).toBeUndefined();
  });
  it('knows its environment and slot', () => {
    const c = loadConfig({ ...base, APP_ENV: 'staging', DEPLOY_SLOT: 'green' });
    expect(c.APP_ENV).toBe('staging');
    expect(c.DEPLOY_SLOT).toBe('green');
  });
  it('treats an empty slot as no slot', () => {
    expect(loadConfig({ ...base, DEPLOY_SLOT: '' }).DEPLOY_SLOT).toBeUndefined();
  });
  it('refuses an environment or slot it does not know', () => {
    expect(() => loadConfig({ ...base, APP_ENV: 'prod' })).toThrow(/APP_ENV/);
    expect(() => loadConfig({ ...base, DEPLOY_SLOT: 'red' })).toThrow(/DEPLOY_SLOT/);
  });
});
