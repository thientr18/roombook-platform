import { describe, expect, it } from 'vitest';
import { buildLine, environmentBadge } from './environment';
import type { Version } from './api';

const version = (over: Partial<Version> = {}): Version => ({
  version: '1.1.0',
  commit: 'abc1234def5678',
  builtAt: '2026-12-19T08:00:00Z',
  environment: 'production',
  slot: 'green',
  ...over,
});

describe('environment badge', () => {
  it('is not shown in production', () => {
    expect(environmentBadge(version())).toBeNull();
  });
  it('names every other environment', () => {
    expect(environmentBadge(version({ environment: 'staging' }))).toBe('Staging');
    expect(environmentBadge(version({ environment: 'development' }))).toBe('Development');
  });
  it('is not shown before the version is known, or by an API too old to say', () => {
    expect(environmentBadge(null)).toBeNull();
    const old = { version: '1.0.0', commit: 'abc1234', builtAt: 'unknown' } as Version;
    expect(environmentBadge(old)).toBeNull();
  });
});

describe('build line in the footer', () => {
  it('shows the version, the short commit and the blue/green slot', () => {
    expect(buildLine(version())).toBe('1.1.0 · build abc1234 · green');
  });
  it('leaves out a slot that is not set', () => {
    expect(buildLine(version({ slot: null }))).toBe('1.1.0 · build abc1234');
  });
  it('is empty until the version is known', () => {
    expect(buildLine(null)).toBe('');
  });
});
