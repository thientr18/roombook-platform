import { pino, type Logger } from 'pino';

// JSON lines on stdout: the container runtime collects them (docker logs, journald, Loki later).
// Never log passwords, tokens or full connection strings.
export function createLogger(level: string, service: string): Logger {
  return pino({
    level,
    base: { service },
    timestamp: pino.stdTimeFunctions.isoTime,
    redact: {
      paths: ['req.headers.authorization', 'password', '*.password', 'token', '*.token'],
      censor: '[redacted]',
    },
  });
}

export type { Logger };
