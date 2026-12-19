import { describe, expect, it } from 'vitest';
import { addMinutes, dateParts, formatDuration, offsetMinutes, shiftDate, timeSlots, toIso, toLocal, today } from './time';

describe('time helpers', () => {
  it('parses UTC offsets', () => {
    expect(offsetMinutes('+07:00')).toBe(420);
    expect(offsetMinutes('-03:30')).toBe(-210);
    expect(offsetMinutes('bad')).toBe(0);
  });
  it('shows a UTC instant in Hanoi time', () => {
    expect(toLocal('2027-02-14T17:30:00.000Z', '+07:00')).toEqual({ date: '2027-02-15', time: '00:30', minutes: 30 });
  });
  it('builds API timestamps with the company offset', () => {
    expect(toIso('2027-02-15', '09:00', '+07:00')).toBe('2027-02-15T09:00:00+07:00');
  });
  it('knows that 23:00 UTC is already tomorrow in Hanoi', () => {
    expect(today('+07:00', new Date('2027-02-14T23:00:00Z'))).toBe('2027-02-15');
  });
  it('adds minutes and lists slots', () => {
    expect(addMinutes('09:45', 30)).toBe('10:15');
    expect(timeSlots(8, 9, 15)).toEqual(['08:00', '08:15', '08:30', '08:45']);
  });
  it('formats durations and shifts dates across months', () => {
    expect(formatDuration(90)).toBe('1 h 30 min');
    expect(formatDuration(15)).toBe('15 min');
    expect(shiftDate('2027-02-28', 1)).toBe('2027-03-01');
  });
  it('splits a date for the large dates in lists', () => {
    expect(dateParts('2027-02-15')).toEqual({ day: '15', weekday: 'Mon', month: 'Feb' });
  });
});
