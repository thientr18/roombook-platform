// Business rules for a booking, kept free of I/O so unit tests can cover every branch.

export const SLOT_MINUTES = 15;
export const MIN_MINUTES = 15;
export const MAX_MINUTES = 240;
export const HORIZON_DAYS = 60;

export interface BookingTimes {
  startsAt: Date;
  endsAt: Date;
}

/** Returns null when the times are acceptable, otherwise a message for the user. */
export function checkBookingTimes({ startsAt, endsAt }: BookingTimes, now: Date = new Date()): string | null {
  if (Number.isNaN(startsAt.getTime()) || Number.isNaN(endsAt.getTime())) return 'invalid date';
  for (const d of [startsAt, endsAt]) {
    if (d.getUTCSeconds() !== 0 || d.getUTCMilliseconds() !== 0 || d.getUTCMinutes() % SLOT_MINUTES !== 0) {
      return `times must be on a ${SLOT_MINUTES}-minute boundary (e.g. 09:00, 09:15)`;
    }
  }
  const minutes = (endsAt.getTime() - startsAt.getTime()) / 60_000;
  if (minutes <= 0) return 'end must be after start';
  if (minutes < MIN_MINUTES) return `a booking lasts at least ${MIN_MINUTES} minutes`;
  if (minutes > MAX_MINUTES) return `a booking lasts at most ${MAX_MINUTES / 60} hours`;
  if (startsAt.getTime() < now.getTime()) return 'cannot book in the past';
  if (startsAt.getTime() > now.getTime() + HORIZON_DAYS * 86_400_000) {
    return `bookings open at most ${HORIZON_DAYS} days ahead`;
  }
  return null;
}

/** Day window [from, to) for a calendar date "YYYY-MM-DD" in a fixed UTC offset such as +07:00. */
export function dayWindow(date: string, utcOffset = '+07:00'): { from: Date; to: Date } | null {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date) || !/^[+-]\d{2}:\d{2}$/.test(utcOffset)) return null;
  const from = new Date(`${date}T00:00:00${utcOffset}`);
  if (Number.isNaN(from.getTime())) return null;
  return { from, to: new Date(from.getTime() + 86_400_000) };
}

/** Same idea as the bookings_no_overlap constraint: half-open ranges [start, end). */
export function overlaps(a: BookingTimes, b: BookingTimes): boolean {
  return a.startsAt < b.endsAt && b.startsAt < a.endsAt;
}

/** "+07:00" -> 420, "-03:30" -> -210 */
export function offsetMinutes(offset: string): number {
  const m = /^([+-])(\d{2}):(\d{2})$/.exec(offset);
  if (!m) return 0;
  return (m[1] === '-' ? -1 : 1) * (Number(m[2]) * 60 + Number(m[3]));
}
