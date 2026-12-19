import type { Version } from './api';

// What the page says about the deployment it talks to, so nobody tests on production by mistake.

/** "Staging" or "Development" next to the brand; nothing in production or before the API has answered. */
export function environmentBadge(v: Version | null): string | null {
  const env = v?.environment;
  if (!env || env === 'production') return null;
  return env.charAt(0).toUpperCase() + env.slice(1);
}

/** "1.1.0 · build abc1234 · green" for the footer; the slot shows which blue/green copy answered. */
export function buildLine(v: Version | null): string {
  if (!v) return '';
  return [v.version, `build ${v.commit.slice(0, 7)}`, v.slot].filter(Boolean).join(' · ');
}
