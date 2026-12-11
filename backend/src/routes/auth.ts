import { Router } from 'express';
import { z } from 'zod';
import type { Deps } from '../app.js';
import { hashPassword, requireAuth, signToken, verifyPassword, type AuthUser, type Role } from '../auth.js';
import { HttpError } from '../errors.js';

const MAX_FAILURES = 5;
const WINDOW_SECONDS = 15 * 60;

const loginBody = z.object({
  email: z.string().trim().toLowerCase().pipe(z.email()),
  password: z.string().min(1).max(200),
});

const registerBody = z.object({
  email: z.string().trim().toLowerCase().pipe(z.email()),
  fullName: z.string().trim().min(2).max(80),
  password: z.string().min(8, 'password must be at least 8 characters').max(200),
});

interface UserRow {
  id: number;
  email: string;
  full_name: string;
  role: Role;
  password_hash: string;
}

const toAuthUser = (u: UserRow): AuthUser => ({ id: u.id, email: u.email, name: u.full_name, role: u.role });

export function authRouter({ config, db, redis, metrics }: Deps): Router {
  const r = Router();

  r.post('/register', async (req, res) => {
    const body = registerBody.parse(req.body);
    const domain = config.ALLOWED_EMAIL_DOMAIN?.toLowerCase();
    if (domain && !body.email.endsWith(`@${domain}`)) {
      throw new HttpError(403, `only @${domain} addresses can register`);
    }
    const hash = await hashPassword(body.password);
    const result = await db
      .query<UserRow>(
        `INSERT INTO users (email, full_name, password_hash) VALUES ($1, $2, $3)
         RETURNING id, email, full_name, role, password_hash`,
        [body.email, body.fullName, hash],
      )
      .catch((err: { code?: string }) => {
        if (err.code === '23505') throw new HttpError(409, 'this e-mail is already registered');
        throw err;
      });
    const user = toAuthUser(result.rows[0]!);
    res.status(201).json({ token: signToken(user, config.JWT_SECRET, config.JWT_TTL), user });
  });

  r.post('/login', async (req, res) => {
    const { email, password } = loginBody.parse(req.body);
    // Brute-force protection shared by every API replica: failures are counted in Redis.
    const key = `roombook:login-fail:${req.ip}:${email}`;
    const failures = Number((await redis.get(key)) ?? 0);
    if (failures >= MAX_FAILURES) {
      metrics.logins.inc({ result: 'rate_limited' });
      const ttl = await redis.ttl(key);
      res.set('Retry-After', String(Math.max(ttl, 1)));
      throw new HttpError(429, `too many failed logins, try again in ${Math.ceil(Math.max(ttl, 1) / 60)} min`);
    }
    const { rows } = await db.query<UserRow>(
      'SELECT id, email, full_name, role, password_hash FROM users WHERE lower(email) = $1',
      [email],
    );
    const row = rows[0];
    if (!row || !(await verifyPassword(password, row.password_hash))) {
      await redis.multi().incr(key).expire(key, WINDOW_SECONDS).exec();
      metrics.logins.inc({ result: 'bad_credentials' });
      throw new HttpError(401, 'wrong e-mail or password');
    }
    await redis.del(key);
    metrics.logins.inc({ result: 'ok' });
    const user = toAuthUser(row);
    res.json({ token: signToken(user, config.JWT_SECRET, config.JWT_TTL), user });
  });

  r.get('/me', requireAuth(config.JWT_SECRET), (req, res) => {
    res.json({ user: req.user });
  });

  return r;
}
