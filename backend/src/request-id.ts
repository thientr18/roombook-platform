import { randomUUID } from 'node:crypto';
import type { NextFunction, Request, Response } from 'express';

// Every request gets an ID that is returned in X-Request-Id and written on its log lines, so one
// user's complaint can be followed from the reverse proxy's log to the api's log.
// The proxy's own ID is kept when it sends one. Anything that could forge a log line is replaced.
const VALID = /^[A-Za-z0-9._-]{8,128}$/;

declare module 'express-serve-static-core' {
  interface Request {
    id?: string;
  }
}

export function requestId(req: Request, res: Response, next: NextFunction) {
  const incoming = req.get('x-request-id');
  req.id = incoming && VALID.test(incoming) ? incoming : randomUUID();
  res.set('X-Request-Id', req.id);
  next();
}
