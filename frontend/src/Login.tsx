import { useState, type FormEvent } from 'react';
import { api, errorText, type User } from './api';

export function Login({ onLogin }: { onLogin: (user: User, token: string) => void }) {
  const [mode, setMode] = useState<'login' | 'register'>('login');
  const [email, setEmail] = useState('');
  const [name, setName] = useState('');
  const [password, setPassword] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  async function submit(e: FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError('');
    try {
      const res = mode === 'login' ? await api.login(email, password) : await api.register(email, name, password);
      onLogin(res.user, res.token);
    } catch (err) {
      setError(errorText(err));
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="login">
      <div>
        <p className="eyebrow">Meeting rooms</p>
        <h1 className="display">A room for every meeting, booked in ten seconds.</h1>
        <p className="lede">See every room on one calm schedule, pick a free hour and it is yours. No more double bookings.</p>
      </div>
      <form className="card" onSubmit={submit}>
        <h2>{mode === 'login' ? 'Log in' : 'Create your account'}</h2>
        <label>Work e-mail<input type="email" required value={email} onChange={(e) => setEmail(e.target.value)} autoComplete="username" /></label>
        {mode === 'register' && (
          <label>Full name<input required minLength={2} value={name} onChange={(e) => setName(e.target.value)} autoComplete="name" /></label>
        )}
        <label>Password<input type="password" required minLength={mode === 'register' ? 8 : 1} value={password}
          onChange={(e) => setPassword(e.target.value)} autoComplete={mode === 'login' ? 'current-password' : 'new-password'} /></label>
        {error && <p className="error" role="alert">{error}</p>}
        <button className="primary" disabled={busy}>{busy ? 'Please wait…' : mode === 'login' ? 'Log in' : 'Create account'}</button>
        <p className="switch">
          <button type="button" className="link" onClick={() => { setMode(mode === 'login' ? 'register' : 'login'); setError(''); }}>
            {mode === 'login' ? 'New here? Create an account' : 'Already have an account? Log in'}
          </button>
        </p>
      </form>
    </div>
  );
}
