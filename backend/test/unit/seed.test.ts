import { describe, expect, it } from 'vitest';
import { execFile } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// seed.ts is a program, not a module: run it the way an operator would.
const backend = fileURLToPath(new URL('../..', import.meta.url));

function seed(args: string[], env: Record<string, string>): Promise<{ code: number; out: string }> {
  return new Promise((resolve) => {
    execFile(
      process.execPath,
      ['--import', 'tsx', 'src/seed.ts', ...args],
      { cwd: backend, env: { PATH: process.env.PATH ?? '', ...env }, timeout: 20_000 },
      (err, stdout, stderr) => resolve({ code: err ? Number(err.code) : 0, out: stdout + stderr }),
    );
  });
}

// Port 9 is closed: a run that gets as far as the database fails with ECONNREFUSED.
const env = {
  DATABASE_URL: 'postgres://u:p@127.0.0.1:9/none',
  ADMIN_EMAIL: 'admin@roombook.local',
  ADMIN_PASSWORD: 'Admin12345!',
};

describe('seed --demo', () => {
  it('refuses to add demo users in production, before it touches the database', async () => {
    const r = await seed(['--demo'], { ...env, APP_ENV: 'production' });
    expect(r.code).toBe(1);
    expect(r.out).toMatch(/demo data is never seeded in production/);
    expect(r.out).not.toMatch(/ECONNREFUSED/);
  }, 20_000);
  it('goes on to the database in staging', async () => {
    const r = await seed(['--demo'], { ...env, APP_ENV: 'staging' });
    expect(r.code).toBe(1);
    expect(r.out).toMatch(/ECONNREFUSED/);
  }, 20_000);
});
