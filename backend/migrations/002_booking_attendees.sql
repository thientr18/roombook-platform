-- 002: how many people attend. The API rejects bookings for more people than the room holds.
-- Adding a column with a constant default is instant in PostgreSQL 11+ (no table rewrite),
-- so this migration is safe to run while the previous app version is still serving traffic.
ALTER TABLE bookings
  ADD COLUMN attendees INTEGER NOT NULL DEFAULT 1 CHECK (attendees > 0);
