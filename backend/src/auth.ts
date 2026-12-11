import { randomBytes, scrypt as scryptCb, timingSafeEqual } from 'node:crypto';
import { promisify } from 'node:util';
import jwt from 'jsonwebtoken';
import type { NextFunction, Request, Response } from 'express';
import { HttpError } from './errors.js';

const scrypt = promisify(scryptCb) as (pw: string, salt: Buffer, keylen: number) => Promise<Buffer>;
const KEYLEN = 64;

/** Hash format: scrypt$<salt hex>$<hash hex>. Built into Node, no native module to compile. */
export async function hashPassword(password: string): Promise<string> {
  const salt = randomBytes(16);
  const hash = await scrypt(password, salt, KEYLEN);
  return `scrypt$${salt.toString('hex')}$${hash.toString('hex')}`;
}

export async function verifyPassword(password: string, stored: string): Promise<boolean> {
  const [algo, saltHex, hashHex] = stored.split('$');
  if (algo !== 'scrypt' || !saltHex || !hashHex) return false;
  const expected = Buffer.from(hashHex, 'hex');
  const actual = await scrypt(password, Buffer.from(saltHex, 'hex'), expected.length);
  return timingSafeEqual(actual, expected);
}

export type Role = 'employee' | 'admin';

export interface AuthUser {
  id: number;
  email: string;
  name: string;
  role: Role;
}

export function signToken(user: AuthUser, secret: string, ttl: string): string {
  return jwt.sign({ email: user.email, name: user.name, role: user.role }, secret, {
    subject: String(user.id),
    expiresIn: ttl as jwt.SignOptions['expiresIn'],
    algorithm: 'HS256',
  });
}

export function verifyToken(token: string, secret: string): AuthUser {
  const p = jwt.verify(token, secret, { algorithms: ['HS256'] }) as jwt.JwtPayload;
  return { id: Number(p.sub), email: String(p.email), name: String(p.name), role: p.role as Role };
}

declare module 'express-serve-static-core' {
  interface Request {
    user?: AuthUser;
  }
}

/** Requires a valid "Authorization: Bearer <token>" header. Stateless: any API replica can check it. */
export function requireAuth(secret: string) {
  return (req: Request, _res: Response, next: NextFunction) => {
    const header = req.get('authorization') ?? '';
    const [scheme, token] = header.split(' ');
    if (scheme !== 'Bearer' || !token) return next(new HttpError(401, 'login required'));
    try {
      req.user = verifyToken(token, secret);
      next();
    } catch {
      next(new HttpError(401, 'session expired or invalid, please log in again'));
    }
  };
}

export function requireAdmin(req: Request, _res: Response, next: NextFunction) {
  if (req.user?.role !== 'admin') return next(new HttpError(403, 'admin only'));
  next();
}
