import { afterAll, describe, expect, it } from 'vitest';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { ConfigError } from '../../src/config.js';
import { createPool, sslOptions } from '../../src/db.js';
import { testConfig } from '../helpers/fakes.js';

const dir = mkdtempSync(join(tmpdir(), 'roombook-ca-'));
const caFile = join(dir, 'ca.pem');
const PEM = '-----BEGIN CERTIFICATE-----\nMIIB-test-only\n-----END CERTIFICATE-----\n';
writeFileSync(caFile, PEM);
afterAll(() => rmSync(dir, { recursive: true, force: true }));

describe('TLS to PostgreSQL', () => {
  it('is off unless asked for', () => {
    expect(sslOptions(testConfig())).toBeUndefined();
  });
  it('verifies the certificate and host name against the system CAs', () => {
    expect(sslOptions(testConfig({ DATABASE_SSL: 'true' }))).toEqual({ rejectUnauthorized: true });
  });
  it('verifies against the CA bundle in DATABASE_SSL_CA', () => {
    expect(sslOptions(testConfig({ DATABASE_SSL: 'true', DATABASE_SSL_CA: caFile }))).toEqual({ rejectUnauthorized: true, ca: PEM });
  });
  it('skips verification only when told so in words', () => {
    expect(sslOptions(testConfig({ DATABASE_SSL: 'no-verify' }))).toEqual({ rejectUnauthorized: false });
  });
  it('names the variable when the CA file cannot be read', () => {
    const missing = join(dir, 'missing.pem');
    expect(() => sslOptions(testConfig({ DATABASE_SSL: 'true', DATABASE_SSL_CA: missing }))).toThrow(ConfigError);
    expect(() => sslOptions(testConfig({ DATABASE_SSL: 'true', DATABASE_SSL_CA: missing }))).toThrow(/DATABASE_SSL_CA.*missing\.pem/);
  });
  it('is what the pool connects with', async () => {
    const pool = createPool(testConfig({ DATABASE_SSL: 'true', DATABASE_SSL_CA: caFile }));
    expect(pool.options.ssl).toEqual({ rejectUnauthorized: true, ca: PEM });
    await pool.end();
  });
});
