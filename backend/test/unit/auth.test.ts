import { describe, expect, it } from 'vitest';
import { hashPassword, signToken, verifyPassword, verifyToken } from '../../src/auth.js';

describe('passwords', () => {
  it('verifies the right password and rejects a wrong one', async () => {
    const h = await hashPassword('correct horse');
    expect(h).toMatch(/^scrypt\$[0-9a-f]{32}\$[0-9a-f]{128}$/);
    expect(await verifyPassword('correct horse', h)).toBe(true);
    expect(await verifyPassword('wrong horse', h)).toBe(false);
  });
  it('uses a new salt every time', async () => {
    expect(await hashPassword('same')).not.toBe(await hashPassword('same'));
  });
  it('rejects a malformed stored hash', async () => {
    expect(await verifyPassword('x', 'md5$abc')).toBe(false);
  });
});

describe('tokens', () => {
  const secret = 'a'.repeat(32);
  const user = { id: 7, email: 'an@roombook.local', name: 'An', role: 'employee' as const };
  it('round-trips the user', () => {
    expect(verifyToken(signToken(user, secret, '1h'), secret)).toEqual(user);
  });
  it('rejects a token signed with another secret', () => {
    expect(() => verifyToken(signToken(user, 'b'.repeat(32), '1h'), secret)).toThrow();
  });
  it('rejects an expired token', () => {
    expect(() => verifyToken(signToken(user, secret, '-1s'), secret)).toThrow(/expired/);
  });
});
