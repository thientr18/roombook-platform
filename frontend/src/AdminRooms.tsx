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
      <div className="toolbar"><h2>Rooms</h2></div>
      {error && <p className="error" role="alert">{error}</p>}
      <form className="card addroom" onSubmit={create}>
        <label>Name<input required minLength={2} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
        <label>Floor<input type="number" value={form.floor} onChange={(e) => setForm({ ...form, floor: Number(e.target.value) })} /></label>
        <label>Seats<input type="number" min={1} value={form.capacity} onChange={(e) => setForm({ ...form, capacity: Number(e.target.value) })} /></label>
        <label>Equipment<input placeholder="TV, Whiteboard" value={form.equipment} onChange={(e) => setForm({ ...form, equipment: e.target.value })} /></label>
        <button className="primary">Add room</button>
      </form>
      <table className="card table">
        <thead><tr><th>Name</th><th>Floor</th><th>Seats</th><th>Equipment</th><th>Status</th><th /></tr></thead>
        <tbody>
          {rooms.map((r) => (
            <tr key={r.id} className={r.isActive ? '' : 'off'}>
              <td>{r.name}</td>
              <td>{r.floor}</td>
              <td>
                <input type="number" min={1} defaultValue={r.capacity} className="small"
                  onBlur={(e) => Number(e.target.value) !== r.capacity && void update(r, { capacity: Number(e.target.value) })} />
              </td>
              <td>{r.equipment.join(', ')}</td>
              <td>{r.isActive ? 'active' : 'closed'}</td>
              <td><button className="ghost" onClick={() => void update(r, { isActive: !r.isActive })}>{r.isActive ? 'Close' : 'Reopen'}</button></td>
            </tr>
          ))}
        </tbody>
      </table>
    </section>
  );
}
