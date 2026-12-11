import { useCallback, useEffect, useState } from 'react';
import { api, errorText, type Booking, type Settings } from './api';
import { prettyDate, toLocal } from './time';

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
      <div className="toolbar">
        <h2>My bookings</h2>
        <div className="seg">
          <button className={scope === 'upcoming' ? 'on' : ''} onClick={() => setScope('upcoming')}>Upcoming</button>
          <button className={scope === 'past' ? 'on' : ''} onClick={() => setScope('past')}>Past and cancelled</button>
        </div>
      </div>
      {error && <p className="error" role="alert">{error}</p>}
      {!loading && items.length === 0 && <p className="muted pad">Nothing here yet.</p>}
      <ul className="list">
        {items.map((b) => {
          const s = toLocal(b.startsAt, settings.utcOffset);
          const e = toLocal(b.endsAt, settings.utcOffset);
          return (
            <li key={b.id} className={`card item ${b.status}`}>
              <div>
                <b>{b.title}</b>
                <span className="muted">{prettyDate(s.date)} · {s.time}–{e.time} · {b.roomName} · {b.attendees} people</span>
              </div>
              {b.status === 'cancelled' ? <span className="badge">cancelled</span>
                : scope === 'upcoming' && <button className="ghost danger" onClick={() => void cancel(b)}>Cancel</button>}
            </li>
          );
        })}
      </ul>
    </section>
  );
}
