import { describe, expect, it } from 'vitest';
import { listMigrations } from '../../src/migrate.js';

describe('migrations folder', () => {
  it('has numbered SQL files in order, without gaps or duplicates', async () => {
    const ms = await listMigrations();
    expect(ms.length).toBeGreaterThan(0);
    ms.forEach((m, i) => expect(Number(m.version)).toBe(i + 1));
  });
});
