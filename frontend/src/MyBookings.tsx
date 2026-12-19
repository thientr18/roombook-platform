import { useCallback, useEffect, useState } from 'react';
import { api, errorText, type Booking, type Settings } from './api';
import { dateParts, prettyDate, toLocal } from './time';

export function MyBookings({ settings }: { settings: Settings }) {
  const [scope, setScope] = useState<'upcoming' | 'past'>('upcoming');
  const [items, setItems] = useState<Booking[]>([]);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);

  const load = useCallback(async () => {
    setLoading(true);
    setError('');
    try {
      setItems((await api.myBookings(scope)).bookings);
    } catch (err) {
      setError(errorText(err));
    } finally {
      setLoading(false);
    }
  }, [scope]);

  useEffect(() => {
    void load();
  }, [load]);

  async function cancel(b: Booking) {
    if (!window.confirm(`Cancel "${b.title}"?`)) return;
    try {
      await api.cancel(b.id);
      await load();
    } catch (err) {
      setError(errorText(err));
    }
  }

  return (
    <section>
      <header className="hero hero-row">
        <div>
          <p className="eyebrow">Your meetings</p>
          <h1 className="display">My bookings</h1>
        </div>
        <div className="seg">
          <button className={scope === 'upcoming' ? 'on' : ''} aria-pressed={scope === 'upcoming'} onClick={() => setScope('upcoming')}>Upcoming</button>
          <button className={scope === 'past' ? 'on' : ''} aria-pressed={scope === 'past'} onClick={() => setScope('past')}>Past and cancelled</button>
        </div>
      </header>
      {error && <p className="error notice" role="alert">{error}</p>}
      <ul className="list">
        {items.map((b) => {
          const s = toLocal(b.startsAt, settings.utcOffset);
          const e = toLocal(b.endsAt, settings.utcOffset);
          const day = dateParts(s.date);
          return (
            <li key={b.id} className={`item ${b.status}`}>
              <p className="when" aria-label={prettyDate(s.date)}>
                <span className="day" aria-hidden="true">{day.day}</span>
                <span className="caps" aria-hidden="true">{day.weekday} · {day.month}</span>
              </p>
              <div className="what">
                <b>{b.title}</b>
                <span className="caps muted">{s.time}–{e.time} · {b.roomName} · {b.attendees} people</span>
              </div>
              {b.status === 'cancelled' ? <span className="badge caps">Cancelled</span>
                : scope === 'upcoming' && <button className="ghost danger" onClick={() => void cancel(b)}>Cancel</button>}
            </li>
          );
        })}
      </ul>
      {!loading && items.length === 0 && (
        <p className="muted pad">
          {scope === 'upcoming' ? 'No upcoming bookings. Pick a free time on the schedule to book a room.' : 'Nothing here yet.'}
        </p>
      )}
    </section>
  );
}
