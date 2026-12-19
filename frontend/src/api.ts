// Thin wrapper around fetch for the RoomBook API. Same origin: every path starts with /api.

export interface User { id: number; email: string; name: string; role: 'employee' | 'admin' }
export interface Room { id: number; name: string; floor: number; capacity: number; equipment: string[]; isActive: boolean }
export interface Booking {
  id: number; roomId: number; roomName: string; userId: number; userName: string; title: string;
  startsAt: string; endsAt: string; attendees: number; status: 'confirmed' | 'cancelled';
}
export interface Settings { utcOffset: string; slotMinutes: number; minMinutes: number; maxMinutes: number }
export interface Version {
  version: string; commit: string; builtAt: string;
  environment: 'development' | 'test' | 'staging' | 'production'; slot: 'blue' | 'green' | null;
}

export class ApiError extends Error {
  constructor(public status: number, message: string, public details?: { field: string; message: string }[]) {
    super(message);
  }
}

const TOKEN_KEY = 'roombook.token';
export const session = {
  get: () => localStorage.getItem(TOKEN_KEY),
  set: (t: string) => localStorage.setItem(TOKEN_KEY, t),
  clear: () => localStorage.removeItem(TOKEN_KEY),
};

let onUnauthorized: () => void = () => undefined;
export function setUnauthorizedHandler(fn: () => void) {
  onUnauthorized = fn;
}

async function call<T>(method: string, path: string, body?: unknown): Promise<T> {
  const headers: Record<string, string> = {};
  const token = session.get();
  if (token) headers.Authorization = `Bearer ${token}`;
  if (body !== undefined) headers['Content-Type'] = 'application/json';
  let res: Response;
  try {
    res = await fetch(`/api${path}`, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
  } catch {
    throw new ApiError(0, 'Cannot reach the server. Check your connection.');
  }
  const text = await res.text();
  let data: Record<string, unknown>;
  try {
    data = text ? JSON.parse(text) : {};
  } catch {
    // A reverse proxy error page (502/504) is HTML, not JSON.
    throw new ApiError(res.status, `The server answered ${res.status} ${res.statusText}. Try again in a minute.`);
  }
  if (!res.ok) {
    if (res.status === 401 && token) onUnauthorized();
    throw new ApiError(res.status, String(data.error ?? res.statusText), data.details as ApiError['details']);
  }
  return data as T;
}

export const api = {
  settings: () => call<Settings>('GET', '/settings'),
  version: () => call<Version>('GET', '/version'),
  login: (email: string, password: string) => call<{ token: string; user: User }>('POST', '/auth/login', { email, password }),
  register: (email: string, fullName: string, password: string) =>
    call<{ token: string; user: User }>('POST', '/auth/register', { email, fullName, password }),
  me: () => call<{ user: User }>('GET', '/auth/me'),
  rooms: (all = false) => call<{ rooms: Room[] }>('GET', all ? '/rooms?all=true' : '/rooms'),
  createRoom: (r: Omit<Room, 'id'>) => call<{ room: Room }>('POST', '/rooms', r),
  updateRoom: (id: number, r: Partial<Omit<Room, 'id'>>) => call<{ room: Room }>('PATCH', `/rooms/${id}`, r),
  dayBookings: (date: string) => call<{ bookings: Booking[] }>('GET', `/bookings?date=${date}`),
  myBookings: (scope: 'upcoming' | 'past') => call<{ bookings: Booking[] }>('GET', `/bookings/mine?scope=${scope}`),
  book: (b: { roomId: number; title: string; startsAt: string; endsAt: string; attendees: number }) =>
    call<{ booking: Booking }>('POST', '/bookings', b),
  cancel: (id: number) => call<{ booking: Booking }>('DELETE', `/bookings/${id}`),
};

export function errorText(err: unknown): string {
  if (err instanceof ApiError) {
    if (err.details?.length) return err.details.map((d) => `${d.field}: ${d.message}`).join('; ');
    return err.message;
  }
  return 'Something went wrong.';
}
