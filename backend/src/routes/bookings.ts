import { Router } from 'express';
import { z } from 'zod';
import type { Deps } from '../app.js';
import { requireAuth } from '../auth.js';
import { HttpError } from '../errors.js';
import { enqueue, type NotificationType } from '../queue.js';
import { checkBookingTimes, dayWindow } from '../rules.js';

const createBody = z.object({
  roomId: z.coerce.number().int().positive(),
  title: z.string().trim().min(1).max(120),
  startsAt: z.iso.datetime({ offset: true }),
  endsAt: z.iso.datetime({ offset: true }),
  attendees: z.coerce.number().int().min(1).max(500).default(1),
});

interface BookingRow {
  id: number;
  room_id: number;
  room_name: string;
  user_id: number;
  user_name: string;
  user_email: string;
  title: string;
  starts_at: Date;
  ends_at: Date;
  attendees: number;
  status: 'confirmed' | 'cancelled';
}

const SELECT = `
  SELECT b.id, b.room_id, r.name AS room_name, b.user_id, u.full_name AS user_name, u.email AS user_email,
         b.title, b.starts_at, b.ends_at, b.attendees, b.status
  FROM bookings b JOIN rooms r ON r.id = b.room_id JOIN users u ON u.id = b.user_id`;

export const toBooking = (b: BookingRow) => ({
  id: b.id,
  roomId: b.room_id,
  roomName: b.room_name,
  userId: b.user_id,
  userName: b.user_name,
  title: b.title,
  startsAt: b.starts_at.toISOString(),
  endsAt: b.ends_at.toISOString(),
  attendees: b.attendees,
  status: b.status,
});

export function bookingsRouter({ config, db, redis, log, metrics }: Deps): Router {
  const r = Router();
  r.use(requireAuth(config.JWT_SECRET));

  // The booking is already saved when we notify: a Redis problem must not fail the request.
  async function notify(type: NotificationType, b: BookingRow) {
    try {
      await enqueue(redis, {
        type,
        bookingId: b.id,
        title: b.title,
        roomName: b.room_name,
        startsAt: b.starts_at.toISOString(),
        endsAt: b.ends_at.toISOString(),
        userName: b.user_name,
        userEmail: b.user_email,
      });
    } catch (err) {
      log.error({ err: (err as Error).message, bookingId: b.id, type }, 'could not queue notification');
    }
  }

  async function findOne(id: number): Promise<BookingRow | undefined> {
    const { rows } = await db.query<BookingRow>(`${SELECT} WHERE b.id = $1`, [id]);
    return rows[0];
  }

  // Schedule of one day, all rooms or one room: GET /api/bookings?date=2027-02-15[&roomId=3]
  r.get('/', async (req, res) => {
    const q = z
      .object({ date: z.string(), roomId: z.coerce.number().int().positive().optional() })
      .parse(req.query);
    const win = dayWindow(q.date, config.APP_UTC_OFFSET);
    if (!win) throw new HttpError(400, 'date must look like 2027-02-15');
    const params: unknown[] = [win.from, win.to];
    let where = `b.status = 'confirmed' AND b.starts_at < $2 AND b.ends_at > $1`;
    if (q.roomId) {
      params.push(q.roomId);
      where += ' AND b.room_id = $3';
    }
    const { rows } = await db.query<BookingRow>(`${SELECT} WHERE ${where} ORDER BY b.starts_at`, params);
    res.json({ bookings: rows.map(toBooking) });
  });

  r.get('/mine', async (req, res) => {
    const { scope } = z.object({ scope: z.enum(['upcoming', 'past']).default('upcoming') }).parse(req.query);
    const { rows } = await db.query<BookingRow>(
      scope === 'upcoming'
        ? `${SELECT} WHERE b.user_id = $1 AND b.ends_at > now() AND b.status = 'confirmed' ORDER BY b.starts_at LIMIT 100`
        : `${SELECT} WHERE b.user_id = $1 AND (b.ends_at <= now() OR b.status = 'cancelled') ORDER BY b.starts_at DESC LIMIT 100`,
      [req.user!.id],
    );
    res.json({ bookings: rows.map(toBooking) });
  });

  r.post('/', async (req, res) => {
    const b = createBody.parse(req.body);
    const times = { startsAt: new Date(b.startsAt), endsAt: new Date(b.endsAt) };
    const problem = checkBookingTimes(times);
    if (problem) {
      metrics.bookings.inc({ result: 'rejected' });
      throw new HttpError(422, problem);
    }
    const room = await db.query<{ capacity: number; is_active: boolean }>(
      'SELECT capacity, is_active FROM rooms WHERE id = $1',
      [b.roomId],
    );
    if (!room.rows[0] || !room.rows[0].is_active) throw new HttpError(404, 'room not found');
    if (b.attendees > room.rows[0].capacity) {
      metrics.bookings.inc({ result: 'rejected' });
      throw new HttpError(422, `this room holds ${room.rows[0].capacity} people, you asked for ${b.attendees}`);
    }

    let id: number;
    try {
      const ins = await db.query<{ id: number }>(
        `INSERT INTO bookings (room_id, user_id, title, starts_at, ends_at, attendees)
         VALUES ($1, $2, $3, $4, $5, $6) RETURNING id`,
        [b.roomId, req.user!.id, b.title, times.startsAt, times.endsAt, b.attendees],
      );
      id = ins.rows[0]!.id;
    } catch (err) {
      // 23P01 = exclusion_violation: the bookings_no_overlap constraint said no.
      if ((err as { code?: string }).code === '23P01') {
        metrics.bookings.inc({ result: 'conflict' });
        throw new HttpError(409, 'the room is already booked for part of this time');
      }
      throw err;
    }
    metrics.bookings.inc({ result: 'created' });
    const row = (await findOne(id))!;
    log.info({ bookingId: id, roomId: b.roomId, user: req.user!.id }, 'booking created');
    await notify('booking.created', row);
    res.status(201).json({ booking: toBooking(row) });
  });

  r.delete('/:id', async (req, res) => {
    const { id } = z.object({ id: z.coerce.number().int().positive() }).parse(req.params);
    const row = await findOne(id);
    if (!row) throw new HttpError(404, 'booking not found');
    if (row.user_id !== req.user!.id && req.user!.role !== 'admin') {
      throw new HttpError(403, 'you can only cancel your own bookings');
    }
    if (row.status === 'cancelled') throw new HttpError(409, 'booking is already cancelled');
    if (row.ends_at <= new Date()) throw new HttpError(409, 'this meeting is over and cannot be cancelled');
    await db.query(`UPDATE bookings SET status = 'cancelled', cancelled_at = now() WHERE id = $1`, [id]);
    metrics.bookings.inc({ result: 'cancelled' });
    log.info({ bookingId: id, user: req.user!.id }, 'booking cancelled');
    await notify('booking.cancelled', row);
    res.json({ booking: { ...toBooking(row), status: 'cancelled' } });
  });

  return r;
}
