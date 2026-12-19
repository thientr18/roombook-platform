import { z } from 'zod';

// All configuration comes from environment variables (12-factor).
// The process refuses to start when a required variable is missing or invalid,
// and prints which one: read the first log line when a container exits at once.

const optionalUrl = z
  .string()
  .optional()
  .transform((v) => (v ? v : undefined))
  .pipe(z.url().optional());

const schema = z.object({
  NODE_ENV: z.enum(['development', 'test', 'production']).default('development'),
  HOST: z.string().default('0.0.0.0'),
  PORT: z.coerce.number().int().min(1).max(65535).default(3000),
  LOG_LEVEL: z.enum(['fatal', 'error', 'warn', 'info', 'debug', 'trace', 'silent']).default('info'),

  DATABASE_URL: z
    .string({ error: 'DATABASE_URL is required, e.g. postgres://user:pass@host:5432/roombook' })
    .regex(/^postgres(ql)?:\/\//, 'DATABASE_URL must start with postgres://'),
  // TLS to PostgreSQL. "true" encrypts and verifies the server's certificate and host name, against
  // DATABASE_SSL_CA when it is set (RDS: the AWS bundle), otherwise against Node's built-in CAs.
  // "no-verify" encrypts without checking who answers: only to debug a connection, never in production.
  DATABASE_SSL: z
    .enum(['true', 'false', '1', '0', '', 'no-verify'], { error: 'DATABASE_SSL is true, false or no-verify' })
    .optional()
    .transform((v) => (v === 'true' || v === '1' ? 'verify' : v === 'no-verify' ? 'no-verify' : 'off')),
  // Path of a PEM file with the CA certificates that signed the database server's certificate.
  DATABASE_SSL_CA: z
    .string()
    .optional()
    .transform((v) => v || undefined),
  DB_POOL_MAX: z.coerce.number().int().min(1).max(100).default(10),

  REDIS_URL: z
    .string({ error: 'REDIS_URL is required, e.g. redis://localhost:6379' })
    .regex(/^rediss?:\/\//, 'REDIS_URL must start with redis:// or rediss://'),

  JWT_SECRET: z
    .string({ error: 'JWT_SECRET is required (openssl rand -hex 32)' })
    .min(32, 'JWT_SECRET must be at least 32 characters'),
  JWT_TTL: z.string().default('8h'),

  // Number of reverse proxies in front of the API (Nginx = 1). Needed for the real client IP.
  TRUST_PROXY: z.coerce.number().int().min(0).max(5).default(0),
  // Only when the frontend is served from another origin. Same origin behind Nginx: leave empty.
  CORS_ORIGIN: z.string().optional(),
  // Self-registration is limited to this e-mail domain (the company's). Empty = anyone may register.
  ALLOWED_EMAIL_DOMAIN: z.string().optional(),
  // Offset used to turn a calendar date (2027-02-15) into a day window. Vietnam: +07:00.
  APP_UTC_OFFSET: z.string().regex(/^[+-]\d{2}:\d{2}$/, 'APP_UTC_OFFSET looks like +07:00').default('+07:00'),

  // Which deployment this process belongs to. NODE_ENV stays "production" in staging too, so libraries
  // behave the same in both; APP_ENV is what tells staging and production apart.
  APP_ENV: z.enum(['development', 'test', 'staging', 'production']).default('development'),
  // Blue/green: which of the two copies of an environment this process is. Unset outside blue/green.
  DEPLOY_SLOT: z
    .enum(['blue', 'green', ''])
    .optional()
    .transform((v) => v || undefined),

  // Injected at build time by the pipeline, shown by GET /api/version.
  APP_VERSION: z.string().default('0.0.0-dev'),
  GIT_SHA: z.string().default('unknown'),
  BUILD_TIME: z.string().default('unknown'),

  // Worker
  WORKER_PORT: z.coerce.number().int().min(1).max(65535).default(9091),
  REMINDER_MINUTES_BEFORE: z.coerce.number().int().min(1).max(1440).default(15),
  REMINDER_SCAN_SECONDS: z.coerce.number().int().min(5).max(3600).default(60),
  NOTIFY_WEBHOOK_URL: optionalUrl,
  TELEGRAM_BOT_TOKEN: z.string().optional(),
  TELEGRAM_CHAT_ID: z.string().optional(),
  TELEGRAM_API_URL: z.url().default('https://api.telegram.org'),
  NOTIFY_MAX_ATTEMPTS: z.coerce.number().int().min(1).max(10).default(3),

  // Seed
  ADMIN_EMAIL: z.string().optional(),
  ADMIN_PASSWORD: z.string().optional(),
}).superRefine((c, ctx) => {
  if (c.DATABASE_SSL_CA && c.DATABASE_SSL === 'off') {
    ctx.addIssue({
      code: 'custom',
      path: ['DATABASE_SSL_CA'],
      message: 'DATABASE_SSL_CA is set but TLS is off: set DATABASE_SSL=true, or remove DATABASE_SSL_CA',
    });
  }
});

export type Config = z.infer<typeof schema>;
export type AppEnv = Config['APP_ENV'];

export class ConfigError extends Error {}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const parsed = schema.safeParse(env);
  if (!parsed.success) {
    const lines = parsed.error.issues.map((i) => `  - ${i.path.join('.')}: ${i.message}`);
    throw new ConfigError(`Invalid configuration:\n${lines.join('\n')}`);
  }
  return parsed.data;
}
