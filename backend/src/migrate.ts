import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import type { Db } from './db.js';

// A small, transparent migration runner:
//  - every file in migrations/ named NNN_description.sql is one migration, applied in name order
//  - applied versions are recorded in the schema_migrations table
//  - each migration runs in its own transaction: it applies completely or not at all
//  - a PostgreSQL advisory lock makes concurrent runs (two deploys at once) wait for each other
//  - migrations are forward-only: to undo one, write a new migration

const here = path.dirname(fileURLToPath(import.meta.url));
// Works from src/ (tsx) and from dist/ (node): both sit next to migrations/.
export const DEFAULT_MIGRATIONS_DIR = process.env.MIGRATIONS_DIR ?? path.resolve(here, '..', 'migrations');

const LOCK_ID = 7_351_001; // any constant number, the same for every runner
const FILE_RE = /^(\d{3,})_[a-z0-9_]+\.sql$/;

export interface Migration {
  version: string;
  name: string;
  file: string;
}

export async function listMigrations(dir = DEFAULT_MIGRATIONS_DIR): Promise<Migration[]> {
  const entries = await fs.readdir(dir);
  return entries
    .filter((f) => FILE_RE.test(f))
    .sort()
    .map((f) => ({ version: f.match(FILE_RE)![1]!, name: f, file: path.join(dir, f) }));
}

async function ensureTable(db: Db): Promise<void> {
  await db.query(`CREATE TABLE IF NOT EXISTS schema_migrations (
    version    TEXT PRIMARY KEY,
    name       TEXT NOT NULL,
    applied_at TIMESTAMPTZ NOT NULL DEFAULT now()
  )`);
}

export async function appliedVersions(db: Db): Promise<Set<string>> {
  const exists = await db.query(`SELECT to_regclass('public.schema_migrations') AS t`);
  if (!exists.rows[0]?.t) return new Set();
  const res = await db.query<{ version: string }>('SELECT version FROM schema_migrations');
  return new Set(res.rows.map((r) => r.version));
}

export async function pendingMigrations(db: Db, dir = DEFAULT_MIGRATIONS_DIR): Promise<Migration[]> {
  const [all, applied] = await Promise.all([listMigrations(dir), appliedVersions(db)]);
  return all.filter((m) => !applied.has(m.version));
}

export async function migrateUp(
  db: Db,
  log: (msg: string) => void,
  dir = DEFAULT_MIGRATIONS_DIR,
): Promise<Migration[]> {
  const client = await db.connect();
  const done: Migration[] = [];
  try {
    await client.query('SELECT pg_advisory_lock($1)', [LOCK_ID]);
    await ensureTable(db);
    const pending = await pendingMigrations(db, dir);
    if (pending.length === 0) log('database is up to date');
    for (const m of pending) {
      const sql = await fs.readFile(m.file, 'utf8');
      log(`applying ${m.name}`);
      try {
        await client.query('BEGIN');
        await client.query(sql);
        await client.query('INSERT INTO schema_migrations (version, name) VALUES ($1, $2)', [m.version, m.name]);
        await client.query('COMMIT');
      } catch (err) {
        await client.query('ROLLBACK');
        throw new Error(`migration ${m.name} failed: ${(err as Error).message}`, { cause: err });
      }
      done.push(m);
    }
    return done;
  } finally {
    await client.query('SELECT pg_advisory_unlock($1)', [LOCK_ID]).catch(() => undefined);
    client.release();
  }
}
