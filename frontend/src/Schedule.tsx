import { useCallback, useEffect, useMemo, useState, type FormEvent, type MouseEvent } from 'react';
import { api, errorText, type Booking, type Room, type Settings, type User } from './api';
import { addMinutes, formatDuration, prettyDate, shiftDate, timeSlots, toIso, toLocal, today } from './time';

const DAY_START = 7; // 07:00
const DAY_END = 21; // 21:00
const SPAN = (DAY_END - DAY_START) * 60;

interface Draft { roomId: number; date: string; start: string; minutes: number; title: string; attendees: number }

export function Schedule({ settings, user }: { settings: Settings; user: User }) {
  const off = settings.utcOffset;
  const [date, setDate] = useState(() => today(off));
  const [minCapacity, setMinCapacity] = useState(1);
  const [rooms, setRooms] = useState<Room[]>([]);
  const [bookings, setBookings] = useState<Booking[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState<Draft | null>(null);
  const [notice, setNotice] = useState('');

  const load = useCallback(async () => {
    setLoading(true);
    setError('');
    try {
      const [r, b] = await Promise.all([api.rooms(), api.dayBookings(date)]);
      setRooms(r.rooms);
      setBookings(b.bookings);
    } catch (err) {
      setError(errorText(err));
    } finally {
      setLoading(false);
    }
  }, [date]);

  useEffect(() => {
    void load();
  }, [load]);

  const visible = useMemo(() => rooms.filter((r) => r.capacity >= minCapacity), [rooms, minCapacity]);
  const hours = Array.from({ length: DAY_END - DAY_START }, (_, i) => DAY_START + i);
  const slots = timeSlots(DAY_START, DAY_END, settings.slotMinutes);

  function openDraft(room: Room, e?: MouseEvent<HTMLDivElement>) {
    let start = '09:00';
    if (e) {
      const box = e.currentTarget.getBoundingClientRect();
      const minute = Math.floor(((e.clientX - box.left) / box.width) * SPAN / settings.slotMinutes) * settings.slotMinutes;
      start = addMinutes(`${String(DAY_START).padStart(2, '0')}:00`, minute);
    }
    setNotice('');
    setDraft({ roomId: room.id, date, start, minutes: 60, title: '', attendees: Math.min(2, room.capacity) });
  }

  return (
    <section>
      <header className="hero">
        <p className="eyebrow">{date === today(off) ? 'Today' : 'Day schedule'}</p>
        <h1 className="display">{prettyDate(date)}</h1>
      </header>

      <div className="bookbar">
        <div className="slot">
          <span className="caps muted" id="day-label">Day</span>
          <div className="daynav">
            <button className="step" onClick={() => setDate(shiftDate(date, -1))} aria-label="Previous day">‹</button>
            <input type="date" aria-labelledby="day-label" value={date} onChange={(e) => e.target.value && setDate(e.target.value)} />
            <button className="step" onClick={() => setDate(shiftDate(date, 1))} aria-label="Next day">›</button>
            <button className="link caps" onClick={() => setDate(today(off))}>Today</button>
          </div>
        </div>
        <label className="slot">People
          <input type="number" min={1} max={100} value={minCapacity} onChange={(e) => setMinCapacity(Math.max(1, Number(e.target.value)))} />
        </label>
        <div className="slot">
          <span className="caps muted">Rooms that fit</span>
          <span className="value">{loading && rooms.length === 0 ? '…' : `${visible.length} of ${rooms.length}`}</span>
        </div>
        <button className="primary reserve" disabled={visible.length === 0} onClick={() => visible[0] && openDraft(visible[0])}>Book a room</button>
      </div>

      {notice && <p className="ok notice" role="status">{notice}</p>}
      {error && <p className="error notice" role="alert">{error} <button className="link" onClick={() => void load()}>Retry</button></p>}

      <div className={`grid ${loading ? 'dim' : ''}`}>
        <div className="row head">
          <div className="roomcell" />
          <div className="track">
            {hours.map((h) => (
              <span key={h} className="hour" style={{ left: `${((h - DAY_START) * 60 / SPAN) * 100}%` }}>{String(h).padStart(2, '0')}:00</span>
            ))}
          </div>
        </div>
        {visible.map((room) => (
          <div className="row" key={room.id}>
            <div className="roomcell">
              <b className="room-name">{room.name}</b>
              <span className="caps room-meta">Floor {room.floor} · {room.capacity} seats</span>
              {room.equipment.length > 0 && <span className="tags">{room.equipment.join(', ')}</span>}
            </div>
            <div className="track clickable" onClick={(e) => openDraft(room, e)} title="Click a free time to book">
              {bookings.filter((b) => b.roomId === room.id).map((b) => {
                const s = toLocal(b.startsAt, off);
                const e = toLocal(b.endsAt, off);
                const startMin = (s.date < date ? 0 : s.minutes) - DAY_START * 60;
                const endMin = (e.date > date ? 24 * 60 : e.minutes) - DAY_START * 60;
                const left = Math.max(0, startMin) / SPAN;
                const shown = Math.min(SPAN, endMin) - Math.max(0, startMin);
                const width = shown / SPAN;
                if (width <= 0) return null;
                // Under 45 minutes there is no room for text: the tooltip carries it.
                const size = shown < 45 ? 'short' : '';
                return (
                  <div key={b.id} className={`block ${b.userId === user.id ? 'mine' : ''} ${size}`}
                    style={{ left: `${left * 100}%`, width: `${width * 100}%` }}
                    onClick={(ev) => ev.stopPropagation()}
                    title={`${b.title}\n${s.time}–${e.time} · ${b.userName} · ${b.attendees} people`}>
                    <b>{b.title}</b>
                    <span>{shown < 90 ? s.time : `${s.time}–${e.time}`}</span>
                  </div>
                );
              })}
            </div>
          </div>
        ))}
        {!loading && visible.length === 0 && <p className="muted pad">No room fits {minCapacity} people. Try a smaller number.</p>}
      </div>
      <p className="legend caps" aria-hidden="true">
        <span><i />Booked</span>
        <span><i className="mine" />Your bookings</span>
        <span>Click a free time to book it</span>
      </p>

      {draft && (
        <BookingForm draft={draft} rooms={visible.length ? visible : rooms} slots={slots} settings={settings}
          onClose={() => setDraft(null)}
          onBooked={(b) => {
            setDraft(null);
            setNotice(`Booked "${b.title}" in ${b.roomName}, ${toLocal(b.startsAt, off).time}–${toLocal(b.endsAt, off).time}.`);
            void load();
          }} />
      )}
    </section>
  );
}

function BookingForm({ draft, rooms, slots, settings, onClose, onBooked }: {
  draft: Draft; rooms: Room[]; slots: string[]; settings: Settings; onClose: () => void; onBooked: (b: Booking) => void;
}) {
  const [d, setD] = useState(draft);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const room = rooms.find((r) => r.id === d.roomId);
  const durations = [];
  for (let m = settings.minMinutes; m <= settings.maxMinutes; m += settings.slotMinutes) durations.push(m);

  async function submit(e: FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError('');
    try {
      const startsAt = toIso(d.date, d.start, settings.utcOffset);
      const endsAt = new Date(new Date(startsAt).getTime() + d.minutes * 60_000).toISOString();
      const res = await api.book({ roomId: d.roomId, title: d.title, startsAt, endsAt, attendees: d.attendees });
      onBooked(res.booking);
    } catch (err) {
      setError(errorText(err));
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="overlay" onClick={onClose}>
      <form className="card dialog" role="dialog" aria-modal="true" aria-labelledby="book-title"
        onClick={(e) => e.stopPropagation()} onSubmit={submit}>
        <h2 id="book-title">Book a room</h2>
        <label>Room
          <select value={d.roomId} onChange={(e) => setD({ ...d, roomId: Number(e.target.value) })}>
            {rooms.map((r) => <option key={r.id} value={r.id}>{r.name} ({r.capacity} seats, floor {r.floor})</option>)}
          </select>
        </label>
        <label>Title<input required maxLength={120} value={d.title} autoFocus placeholder="Sprint planning"
          onChange={(e) => setD({ ...d, title: e.target.value })} /></label>
        <div className="cols">
          <label>Date<input type="date" required value={d.date} onChange={(e) => setD({ ...d, date: e.target.value })} /></label>
          <label>Start
            <select value={d.start} onChange={(e) => setD({ ...d, start: e.target.value })}>
              {slots.map((s) => <option key={s}>{s}</option>)}
            </select>
          </label>
          <label>Length
            <select value={d.minutes} onChange={(e) => setD({ ...d, minutes: Number(e.target.value) })}>
              {durations.map((m) => <option key={m} value={m}>{formatDuration(m)}</option>)}
            </select>
          </label>
          <label>People<input type="number" min={1} max={room?.capacity ?? 500} value={d.attendees}
            onChange={(e) => setD({ ...d, attendees: Number(e.target.value) })} /></label>
        </div>
        <p className="ends muted">Ends at {addMinutes(d.start, d.minutes)}.</p>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="actions">
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Booking…' : 'Book'}</button>
        </div>
      </form>
    </div>
  );
}
