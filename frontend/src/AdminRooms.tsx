import { useCallback, useEffect, useState, type FormEvent } from 'react';
import { api, errorText, type Room } from './api';

const empty = { name: '', floor: 1, capacity: 4, equipment: '' };

export function AdminRooms() {
  const [rooms, setRooms] = useState<Room[]>([]);
  const [form, setForm] = useState(empty);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      setRooms((await api.rooms(true)).rooms);
    } catch (err) {
      setError(errorText(err));
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  async function create(e: FormEvent) {
    e.preventDefault();
    setError('');
    try {
      await api.createRoom({
        name: form.name, floor: form.floor, capacity: form.capacity, isActive: true,
        equipment: form.equipment.split(',').map((s) => s.trim()).filter(Boolean),
      });
      setForm(empty);
      await load();
    } catch (err) {
      setError(errorText(err));
    }
  }

  async function update(room: Room, change: Partial<Room>) {
    setError('');
    try {
      await api.updateRoom(room.id, change);
      await load();
    } catch (err) {
      setError(errorText(err));
    }
  }

  return (
    <section>
      <header className="hero">
        <p className="eyebrow">Admin</p>
        <h1 className="display">Rooms</h1>
      </header>
      {error && <p className="error notice" role="alert">{error}</p>}
      <form className="bookbar addroom" onSubmit={create} aria-label="Add a room">
        <label className="slot">Name<input required minLength={2} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
        <label className="slot">Floor<input type="number" value={form.floor} onChange={(e) => setForm({ ...form, floor: Number(e.target.value) })} /></label>
        <label className="slot">Seats<input type="number" min={1} value={form.capacity} onChange={(e) => setForm({ ...form, capacity: Number(e.target.value) })} /></label>
        <label className="slot">Equipment<input placeholder="TV, Whiteboard" value={form.equipment} onChange={(e) => setForm({ ...form, equipment: e.target.value })} /></label>
        <button className="primary reserve">Add room</button>
      </form>
      <table className="table">
        <thead><tr><th>Name</th><th>Floor</th><th>Seats</th><th>Equipment</th><th>Status</th><th><span className="visually-hidden">Actions</span></th></tr></thead>
        <tbody>
          {rooms.map((r) => (
            <tr key={r.id} className={r.isActive ? '' : 'off'}>
              <td><span className="room-name">{r.name}</span></td>
              <td>{r.floor}</td>
              <td>
                <input type="number" min={1} defaultValue={r.capacity} className="small" aria-label={`Seats in ${r.name}`}
                  onBlur={(e) => Number(e.target.value) !== r.capacity && void update(r, { capacity: Number(e.target.value) })} />
              </td>
              <td>{r.equipment.join(', ')}</td>
              <td><span className={r.isActive ? 'status active' : 'status'}>{r.isActive ? 'Active' : 'Closed'}</span></td>
              <td><button className="ghost" onClick={() => void update(r, { isActive: !r.isActive })}>{r.isActive ? 'Close' : 'Reopen'}</button></td>
            </tr>
          ))}
        </tbody>
      </table>
    </section>
  );
}
