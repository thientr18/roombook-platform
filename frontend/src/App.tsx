import { useCallback, useEffect, useState } from 'react';
import { api, session, setUnauthorizedHandler, type Settings, type User, type Version } from './api';
import { Login } from './Login';
import { Schedule } from './Schedule';
import { MyBookings } from './MyBookings';
import { AdminRooms } from './AdminRooms';
import { buildLine, environmentBadge } from './environment';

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

  if (booting) return <div className="center muted caps">Loading…</div>;
  if (!settings) {
    return (
      <div className="center">
        <div className="card narrow">
          <p className="brand">RoomBook</p>
          <p className="error">The API is not reachable. {bootError}</p>
          <p className="muted">If you run this yourself: is the backend up, and does /api reach it?</p>
        </div>
      </div>
    );
  }

  const badge = environmentBadge(version);

  return (
    <div className="shell">
      <header className="topbar">
        <span className="brand-line">
          <span className="brand">RoomBook</span>
          {badge && <span className={`caps env-badge env-${version?.environment}`}>{badge}</span>}
        </span>
        {user ? (
          <nav aria-label="Main">
            <button className={tab === 'schedule' ? 'tab on' : 'tab'} aria-current={tab === 'schedule' ? 'page' : undefined} onClick={() => setTab('schedule')}>Schedule</button>
            <button className={tab === 'mine' ? 'tab on' : 'tab'} aria-current={tab === 'mine' ? 'page' : undefined} onClick={() => setTab('mine')}>My bookings</button>
            {user.role === 'admin' && (
              <button className={tab === 'admin' ? 'tab on' : 'tab'} aria-current={tab === 'admin' ? 'page' : undefined} onClick={() => setTab('admin')}>Rooms</button>
            )}
          </nav>
        ) : <span />}
        {user && (
          <div className="who">
            <span className="who-name">{user.name}</span>
            {user.role === 'admin' && <span className="caps who-role">Admin</span>}
            <button className="ghost" onClick={logout}>Log out</button>
          </div>
        )}
      </header>
      <main>
        {!user && <Login onLogin={(u, token) => { session.set(token); setUser(u); }} />}
        {user && tab === 'schedule' && <Schedule settings={settings} user={user} />}
        {user && tab === 'mine' && <MyBookings settings={settings} />}
        {user && tab === 'admin' && user.role === 'admin' && <AdminRooms />}
      </main>
      <footer>
        <span className="brand">RoomBook</span>
        <span className="caps muted">
          RoomBook{version ? ` ${buildLine(version)}` : ''} · times in UTC{settings.utcOffset}
        </span>
      </footer>
    </div>
  );
}
