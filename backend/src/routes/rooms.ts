import { Router } from 'express';
import { z } from 'zod';
import type { Deps } from '../app.js';
import { requireAdmin, requireAuth } from '../auth.js';
import { HttpError } from '../errors.js';

// The active room list is read on every page load and changes a few times a year:
// cache it in Redis and drop the cache whenever an admin changes a room.
export const ROOMS_CACHE_KEY = 'roombook:cache:rooms:active';
const CACHE_SECONDS = 60;

const roomFields = {
  name: z.string().trim().min(2).max(60),
  floor: z.coerce.number().int().min(-5).max(100),
  capacity: z.coerce.number().int().min(1).max(500),
  equipment: z.array(z.string().trim().min(1).max(40)).max(20),
  isActive: z.boolean(),
};
const createBody = z.object({
  ...roomFields,
  equipment: roomFields.equipment.default([]),
  isActive: roomFields.isActive.default(true),
});
// No defaults on update: a field that is not sent must stay unchanged.
const updateBody = z.object(roomFields).partial();

const idParam = z.object({ id: z.coerce.number().int().positive() });

interface RoomRow {
  id: number;
  name: string;
  floor: number;
  capacity: number;
  equipment: string[];
  is_active: boolean;
}

export const toRoom = (r: RoomRow) => ({
  id: r.id,
  name: r.name,
  floor: r.floor,
  capacity: r.capacity,
  equipment: r.equipment,
  isActive: r.is_active,
});

export function roomsRouter({ config, db, redis, log }: Deps): Router {
  const r = Router();
  r.use(requireAuth(config.JWT_SECRET));

  async function activeRooms() {
    try {
      const cached = await redis.get(ROOMS_CACHE_KEY);
      if (cached) return JSON.parse(cached) as ReturnType<typeof toRoom>[];
    } catch (err) {
      log.warn({ err: (err as Error).message }, 'rooms cache read failed, using database');
    }
    const { rows } = await db.query<RoomRow>(
      'SELECT id, name, floor, capacity, equipment, is_active FROM rooms WHERE is_active ORDER BY floor, name',
    );
    const rooms = rows.map(toRoom);
    redis.set(ROOMS_CACHE_KEY, JSON.stringify(rooms), { EX: CACHE_SECONDS }).catch(() => undefined);
    return rooms;
  }

  const dropCache = () => redis.del(ROOMS_CACHE_KEY).catch(() => undefined);

  r.get('/', async (req, res) => {
    const q = z
      .object({ minCapacity: z.coerce.number().int().min(1).optional(), all: z.enum(['true', 'false']).optional() })
      .parse(req.query);
    let rooms;
    if (q.all === 'true') {
      if (req.user?.role !== 'admin') throw new HttpError(403, 'admin only');
      const { rows } = await db.query<RoomRow>(
        'SELECT id, name, floor, capacity, equipment, is_active FROM rooms ORDER BY floor, name',
      );
      rooms = rows.map(toRoom);
    } else {
      rooms = await activeRooms();
    }
    if (q.minCapacity) rooms = rooms.filter((room) => room.capacity >= q.minCapacity!);
    res.json({ rooms });
  });

  r.post('/', requireAdmin, async (req, res) => {
    const b = createBody.parse(req.body);
    const { rows } = await db
      .query<RoomRow>(
        `INSERT INTO rooms (name, floor, capacity, equipment, is_active) VALUES ($1, $2, $3, $4, $5)
         RETURNING id, name, floor, capacity, equipment, is_active`,
        [b.name, b.floor, b.capacity, b.equipment, b.isActive],
      )
      .catch((err: { code?: string }) => {
        if (err.code === '23505') throw new HttpError(409, 'a room with this name already exists');
        throw err;
      });
    await dropCache();
    res.status(201).json({ room: toRoom(rows[0]!) });
  });

  r.patch('/:id', requireAdmin, async (req, res) => {
    const { id } = idParam.parse(req.params);
    const b = updateBody.parse(req.body);
    const { rows } = await db
      .query<RoomRow>(
        `UPDATE rooms SET
           name = COALESCE($2, name), floor = COALESCE($3, floor), capacity = COALESCE($4, capacity),
           equipment = COALESCE($5, equipment), is_active = COALESCE($6, is_active), updated_at = now()
         WHERE id = $1
         RETURNING id, name, floor, capacity, equipment, is_active`,
        [id, b.name ?? null, b.floor ?? null, b.capacity ?? null, b.equipment ?? null, b.isActive ?? null],
      )
      .catch((err: { code?: string }) => {
        if (err.code === '23505') throw new HttpError(409, 'a room with this name already exists');
        throw err;
      });
    if (!rows[0]) throw new HttpError(404, 'room not found');
    await dropCache();
    res.json({ room: toRoom(rows[0]) });
  });

  return r;
}
