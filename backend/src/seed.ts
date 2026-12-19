import { loadConfig } from './config.js';
import { createPool } from './db.js';
import { createLogger } from './logger.js';
import { hashPassword } from './auth.js';
import { offsetMinutes } from './rules.js';

// Usage: node dist/seed.js            -> admin account (ADMIN_EMAIL / ADMIN_PASSWORD) + demo rooms
//        node dist/seed.js --demo     -> also two demo employees and a few bookings for today and tomorrow
//                                        (refused when APP_ENV=production)
// Idempotent: running it twice changes nothing. Run it after `migrate`.

const ROOMS: [string, number, number, string[]][] = [
  ['Hà Nội', 3, 12, ['TV', 'Video conference', 'Whiteboard']],
  ['Huế', 3, 6, ['TV', 'Whiteboard']],
  ['Đà Nẵng', 3, 4, ['Whiteboard']],
  ['Sài Gòn', 5, 20, ['Projector', 'Video conference', 'Microphone']],
  ['Cần Thơ', 5, 8, ['TV']],
  ['Phone booth 1', 5, 1, []],
];

async function main(): Promise<void> {
  const config = loadConfig({ JWT_SECRET: 'x'.repeat(32), REDIS_URL: 'redis://unused', ...process.env });
  const log = createLogger(config.LOG_LEVEL, 'seed');
  const demo = process.argv.includes('--demo');
  // Demo users have a published password. Checked before anything else, so nothing is written.
  if (demo && config.APP_ENV === 'production') {
    throw new Error('demo data is never seeded in production (APP_ENV=production): run seed without --demo');
  }
  if (!config.ADMIN_EMAIL || !config.ADMIN_PASSWORD || config.ADMIN_PASSWORD.length < 8) {
    throw new Error('set ADMIN_EMAIL and ADMIN_PASSWORD (8+ characters) to seed the admin account');
  }
  const db = createPool(config);
  try {
    await db.query(
      `INSERT INTO users (email, full_name, password_hash, role) VALUES (lower($1), 'Administrator', $2, 'admin')
       ON CONFLICT ((lower(email))) DO NOTHING`,
      [config.ADMIN_EMAIL, await hashPassword(config.ADMIN_PASSWORD)],
    );
    for (const [name, floor, capacity, equipment] of ROOMS) {
      await db.query(
        'INSERT INTO rooms (name, floor, capacity, equipment) VALUES ($1, $2, $3, $4) ON CONFLICT (name) DO NOTHING',
        [name, floor, capacity, equipment],
      );
    }
    log.info({ admin: config.ADMIN_EMAIL, rooms: ROOMS.length }, 'admin and rooms seeded');

    if (demo) {
      const pw = await hashPassword('Demo12345!');
      for (const [email, name] of [['an.nguyen@roombook.local', 'Nguyễn Văn An'], ['binh.tran@roombook.local', 'Trần Thị Bình']]) {
        await db.query(
          `INSERT INTO users (email, full_name, password_hash) VALUES ($1, $2, $3) ON CONFLICT ((lower(email))) DO NOTHING`,
          [email, name, pw],
        );
      }
      // A few bookings tomorrow (company time zone), so the schedule is not empty in a demo.
      const tomorrow = new Date(Date.now() + (offsetMinutes(config.APP_UTC_OFFSET) + 24 * 60) * 60_000).toISOString().slice(0, 10);
      const at = (hhmm: string) => `${tomorrow}T${hhmm}:00${config.APP_UTC_OFFSET}`;
      const demoBookings: [string, string, string, string, string, number][] = [
        ['Hà Nội', 'an.nguyen@roombook.local', 'Sprint planning', '09:00', '10:30', 8],
        ['Huế', 'binh.tran@roombook.local', '1-1 with manager', '10:00', '10:30', 2],
        ['Sài Gòn', 'an.nguyen@roombook.local', 'All hands', '14:00', '15:00', 18],
        ['Đà Nẵng', 'binh.tran@roombook.local', 'Interview: DevOps intern', '15:30', '16:30', 3],
      ];
      const rows: unknown[] = [];
      for (const [room, email, title, from, to, attendees] of demoBookings) {
        const res = await db.query(
          `INSERT INTO bookings (room_id, user_id, title, starts_at, ends_at, attendees)
           SELECT r.id, u.id, $3, $4, $5, $6 FROM rooms r, users u WHERE r.name = $1 AND lower(u.email) = $2
           ON CONFLICT DO NOTHING RETURNING id`,
          [room, email, title, at(from), at(to), attendees],
        );
        rows.push(...res.rows);
      }
      log.info({ users: 2, bookings: rows.length }, 'demo data seeded (demo users: see docs/local-development.md)');
    }
  } finally {
    await db.end();
  }
}

main().catch((err: Error) => {
  createLogger('error', 'seed').fatal({ err: err.message }, 'seed failed');
  process.exit(1);
});
