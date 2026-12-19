// Time helpers. The company works in one time zone, given by the API as a UTC offset ("+07:00"),
// so the schedule looks the same whatever time zone the browser is set to.

export function offsetMinutes(offset: string): number {
  const m = /^([+-])(\d{2}):(\d{2})$/.exec(offset);
  if (!m) return 0;
  return (m[1] === '-' ? -1 : 1) * (Number(m[2]) * 60 + Number(m[3]));
}

/** ISO instant -> { date: "2027-02-15", time: "09:00", minutes: 540 } in the company time zone. */
export function toLocal(iso: string, offset: string) {
  const shifted = new Date(new Date(iso).getTime() + offsetMinutes(offset) * 60_000).toISOString();
  const time = shifted.slice(11, 16);
  return { date: shifted.slice(0, 10), time, minutes: Number(time.slice(0, 2)) * 60 + Number(time.slice(3, 5)) };
}

/** Calendar date + "HH:MM" in the company time zone -> ISO string with offset for the API. */
export function toIso(date: string, time: string, offset: string): string {
  return `${date}T${time}:00${offset}`;
}

/** Today's date in the company time zone. */
export function today(offset: string, now = new Date()): string {
  return toLocal(now.toISOString(), offset).date;
}

export function addMinutes(time: string, minutes: number): string {
  const total = Number(time.slice(0, 2)) * 60 + Number(time.slice(3, 5)) + minutes;
  const h = Math.floor(total / 60);
  const m = total % 60;
  return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}`;
}

/** "07:00", "07:15", ... between two hours (end excluded). */
export function timeSlots(fromHour: number, toHour: number, step: number): string[] {
  const out: string[] = [];
  for (let t = fromHour * 60; t < toHour * 60; t += step) out.push(addMinutes('00:00', t));
  return out;
}

export function formatDuration(minutes: number): string {
  const h = Math.floor(minutes / 60);
  const m = minutes % 60;
  return [h ? `${h} h` : '', m ? `${m} min` : ''].filter(Boolean).join(' ');
}

export function shiftDate(date: string, days: number): string {
  const d = new Date(`${date}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return d.toISOString().slice(0, 10);
}

export function prettyDate(date: string): string {
  const d = new Date(`${date}T00:00:00Z`);
  return d.toLocaleDateString('en-GB', { weekday: 'long', day: 'numeric', month: 'long', timeZone: 'UTC' });
}

/** "2027-02-15" -> { day: "15", weekday: "Mon", month: "Feb" }, for the large dates in lists. */
export function dateParts(date: string): { day: string; weekday: string; month: string } {
  const d = new Date(`${date}T00:00:00Z`);
  const part = (o: Intl.DateTimeFormatOptions) => d.toLocaleDateString('en-GB', { ...o, timeZone: 'UTC' });
  return { day: String(d.getUTCDate()), weekday: part({ weekday: 'short' }), month: part({ month: 'short' }) };
}
