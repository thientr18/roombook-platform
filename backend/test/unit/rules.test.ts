import { describe, expect, it } from 'vitest';
import { checkBookingTimes, dayWindow, offsetMinutes, overlaps } from '../../src/rules.js';

const now = new Date('2027-02-15T01:00:00Z'); // 08:00 in Hanoi
const at = (iso: string) => new Date(iso);

describe('checkBookingTimes', () => {
  it('accepts a 1-hour booking on quarter hours', () => {
    expect(checkBookingTimes({ startsAt: at('2027-02-15T02:00:00Z'), endsAt: at('2027-02-15T03:00:00Z') }, now)).toBeNull();
  });
  it('rejects times off the 15-minute grid', () => {
    expect(checkBookingTimes({ startsAt: at('2027-02-15T02:10:00Z'), endsAt: at('2027-02-15T03:00:00Z') }, now)).toMatch(/15-minute/);
  });
  it('rejects end before start', () => {
    expect(checkBookingTimes({ startsAt: at('2027-02-15T03:00:00Z'), endsAt: at('2027-02-15T02:00:00Z') }, now)).toMatch(/after start/);
  });
  it('rejects bookings longer than 4 hours', () => {
    expect(checkBookingTimes({ startsAt: at('2027-02-15T02:00:00Z'), endsAt: at('2027-02-15T06:15:00Z') }, now)).toMatch(/at most 4 hours/);
  });
  it('rejects bookings in the past', () => {
    expect(checkBookingTimes({ startsAt: at('2027-02-15T00:00:00Z'), endsAt: at('2027-02-15T00:30:00Z') }, now)).toMatch(/past/);
  });
  it('rejects bookings more than 60 days ahead', () => {
    expect(checkBookingTimes({ startsAt: at('2027-05-01T02:00:00Z'), endsAt: at('2027-05-01T03:00:00Z') }, now)).toMatch(/60 days/);
  });
  it('rejects invalid dates', () => {
    expect(checkBookingTimes({ startsAt: new Date('nope'), endsAt: at('2027-02-15T03:00:00Z') }, now)).toBe('invalid date');
  });
});

describe('dayWindow', () => {
  it('turns a Hanoi calendar day into a UTC window', () => {
    const w = dayWindow('2027-02-15', '+07:00')!;
    expect(w.from.toISOString()).toBe('2027-02-14T17:00:00.000Z');
    expect(w.to.toISOString()).toBe('2027-02-15T17:00:00.000Z');
  });
  it('rejects malformed input', () => {
    expect(dayWindow('15/02/2027')).toBeNull();
    expect(dayWindow('2027-02-15', '7')).toBeNull();
  });
});

describe('overlaps', () => {
  const a = { startsAt: at('2027-02-15T02:00:00Z'), endsAt: at('2027-02-15T03:00:00Z') };
  it('back-to-back meetings do not overlap', () => {
    expect(overlaps(a, { startsAt: at('2027-02-15T03:00:00Z'), endsAt: at('2027-02-15T04:00:00Z') })).toBe(false);
  });
  it('a meeting inside another overlaps', () => {
    expect(overlaps(a, { startsAt: at('2027-02-15T02:15:00Z'), endsAt: at('2027-02-15T02:30:00Z') })).toBe(true);
  });
});

describe('offsetMinutes', () => {
  it('parses positive, negative and bad offsets', () => {
    expect(offsetMinutes('+07:00')).toBe(420);
    expect(offsetMinutes('-03:30')).toBe(-210);
    expect(offsetMinutes('7')).toBe(0);
  });
});
