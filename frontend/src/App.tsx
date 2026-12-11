import { useCallback, useEffect, useState } from 'react';
import { api, session, setUnauthorizedHandler, type Settings, type User, type Version } from './api';
import { Login } from './Login';
import { Schedule } from './Schedule';
import { MyBookings } from './MyBookings';
import { AdminRooms } from './AdminRooms';

type Tab = 'schedule' | 'mine' | 'admin';

export function App() {
  const [user, setUser] = useState<User | null>(null);
  const [settings, setSettings] = useState<Settings | null>(null);
  const [version, setVersion] = useState<Version | null>(null);
  const [tab, setTab] = useState<Tab>('schedule');
  const [booting, setBooting] = useState(true);
  const [bootError, setBootError] = useState('');

  const logout = useCallback(() => {
    session.clear();
    setUser(null);
    setTab('schedule');
  }, []);

  useEffect(() => {
    setUnauthorizedHandler(logout);
    const boot = async () => {
      try {
        const [s, v] = await Promise.all([api.settings(), api.version()]);
        setSettings(s);
        setVersion(v);
        if (session.get()) setUser((await api.me()).user);
      } catch (err) {
        if (!session.get()) setBootError(String((err as Error).message));
      } finally {
        setBooting(false);
      }
    };
    void boot();
  }, [logout]);

  if (booting) return <div className="center muted">Loading…</div>;
  if (!settings) {
    return (
      <div className="center">
        <div className="card narrow">
          <h1 className="brand">RoomBook</h1>
          <p className="error">The API is not reachable. {bootError}</p>
          <p className="muted">If you run this yourself: is the backend up, and does /api reach it?</p>
        </div>
      </div>
    );
  }

  return (
    <div className="shell">
      <header className="topbar">
        <span className="brand">RoomBook</span>
        {user && (
          <nav>
            <button className={tab === 'schedule' ? 'tab on' : 'tab'} onClick={() => setTab('schedule')}>Schedule</button>
            <button className={tab === 'mine' ? 'tab on' : 'tab'} onClick={() => setTab('mine')}>My bookings</button>
            {user.role === 'admin' && (
              <button className={tab === 'admin' ? 'tab on' : 'tab'} onClick={() => setTab('admin')}>Rooms</button>
            )}
          </nav>
        )}
        {user && (
          <div className="who">
            <span>{user.name}{user.role === 'admin' ? ' · admin' : ''}</span>
            <button className="link" onClick={logout}>Log out</button>
          </div>
        )}
      </header>
      <main>
        {!user && <Login onLogin={(u, token) => { session.set(token); setUser(u); }} />}
        {user && tab === 'schedule' && <Schedule settings={settings} user={user} />}
        {user && tab === 'mine' && <MyBookings settings={settings} />}
        {user && tab === 'admin' && user.role === 'admin' && <AdminRooms />}
      </main>
      <footer className="muted">
        RoomBook {version?.version} · build {version?.commit?.slice(0, 7)} · times in UTC{settings.utcOffset}
      </footer>
    </div>
  );
}
