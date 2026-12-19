import type { NextFunction, Request, Response } from 'express';
import { ZodError } from 'zod';
import type { Logger } from './logger.js';

export class HttpError extends Error {
  constructor(
    public status: number,
    message: string,
    public details?: unknown,
  ) {
    super(message);
  }
}

/** Last middleware: turns every error into a JSON body and logs server errors. */
export function errorHandler(log: Logger) {
  return (err: unknown, req: Request, res: Response, _next: NextFunction) => {
    if (err instanceof ZodError) {
      res.status(400).json({
        error: 'invalid request',
        details: err.issues.map((i) => ({ field: i.path.join('.'), message: i.message })),
      });
      return;
    }
    if (err instanceof HttpError) {
      res.status(err.status).json({ error: err.message, ...(err.details ? { details: err.details } : {}) });
      return;
    }
    if (err instanceof SyntaxError && 'body' in (err as object)) {
      res.status(400).json({ error: 'request body is not valid JSON' });
      return;
    }
    log.error({ err, method: req.method, path: req.path, reqId: req.id }, 'unhandled error');
    // The ID lets a user report the failure and lets you find its log line.
    res.status(500).json({ error: 'internal server error', requestId: req.id });
  };
}
