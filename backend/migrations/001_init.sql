-- 001: users, rooms and bookings.
-- btree_gist lets one EXCLUDE constraint combine "same room" (=) with "time overlaps" (&&).
-- Creating an extension needs a privileged role. On managed PostgreSQL (RDS, Azure) btree_gist
-- is on the allow-list; if your app user cannot create it, create it once as the admin user.
CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE TABLE users (
  id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  email         TEXT        NOT NULL,
  full_name     TEXT        NOT NULL,
  password_hash TEXT        NOT NULL,
  role          TEXT        NOT NULL DEFAULT 'employee' CHECK (role IN ('employee', 'admin')),
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX users_email_lower_key ON users (lower(email));

CREATE TABLE rooms (
  id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name       TEXT        NOT NULL UNIQUE,
  floor      INTEGER     NOT NULL,
  capacity   INTEGER     NOT NULL CHECK (capacity > 0),
  equipment  TEXT[]      NOT NULL DEFAULT '{}',
  is_active  BOOLEAN     NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE bookings (
  id               BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  room_id          BIGINT      NOT NULL REFERENCES rooms (id),
  user_id          BIGINT      NOT NULL REFERENCES users (id),
  title            TEXT        NOT NULL CHECK (char_length(title) BETWEEN 1 AND 120),
  starts_at        TIMESTAMPTZ NOT NULL,
  ends_at          TIMESTAMPTZ NOT NULL,
  status           TEXT        NOT NULL DEFAULT 'confirmed' CHECK (status IN ('confirmed', 'cancelled')),
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  cancelled_at     TIMESTAMPTZ,
  reminder_sent_at TIMESTAMPTZ,
  CHECK (ends_at > starts_at),
  -- The database, not the API, guarantees that a room is never double-booked,
  -- even with several API replicas handling two requests at the same millisecond.
  CONSTRAINT bookings_no_overlap EXCLUDE USING gist (
    room_id WITH =,
    tstzrange(starts_at, ends_at, '[)') WITH &&
  ) WHERE (status = 'confirmed')
);
CREATE INDEX bookings_user_starts_idx ON bookings (user_id, starts_at);
CREATE INDEX bookings_reminder_idx ON bookings (starts_at)
  WHERE status = 'confirmed' AND reminder_sent_at IS NULL;
