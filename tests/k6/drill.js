// People who use RoomBook while something fails on purpose, to see what they notice. scripts/drill.sh
// starts this, causes the failure and counts: every request is one line,
//
//   <when it began, ms> <page|schedule|login|booking> <ok|failed> <HTTP status> <ms it took> [booking ID]
//
// They book a room that exists for the drill only, so nobody finds their own room taken.
import http from 'k6/http'
import { fail, sleep } from 'k6'
import { scenario } from 'k6/execution'

const { URL, ROOM, ADMIN_EMAIL, ADMIN_PASSWORD } = __ENV
const DAY = 86_400_000

const every = (seconds, exec) => ({
  executor: 'constant-arrival-rate', // requests that hang do not make for fewer new ones
  exec,
  rate: 1,
  timeUnit: `${seconds}s`,
  duration: '30m',
  preAllocatedVUs: 25,
})

export const options = {
  userAgent: 'Mozilla/5.0 (compatible; RoomBook failure drill)',
  noVUConnectionReuse: true,
  scenarios: {
    page: every(1, 'page'), // needs neither the database nor the cache
    schedule: every(0.5, 'schedule'), // the database
    login: every(2, 'login'), // the database and the cache
    booking: { executor: 'constant-vus', exec: 'booking', vus: 1, duration: '30m' },
  },
}

const headers = token => ({ 'Content-Type': 'application/json', Authorization: `Bearer ${token}` })

export function setup() {
  const login = http.post(`${URL}/api/auth/login`, JSON.stringify({ email: ADMIN_EMAIL, password: ADMIN_PASSWORD }), { headers: headers('') })
  if (login.status !== 200) fail(`the admin cannot log in: HTTP ${login.status} ${login.body}`)
  const { token } = login.json()
  const room = http.post(`${URL}/api/rooms`, JSON.stringify({ name: ROOM, floor: 1, capacity: 1 }), { headers: headers(token) })
  if (room.status !== 201) fail(`no room for the drill: HTTP ${room.status} ${room.body}`)
  return { token, room: room.json().room.id }
}

// ask <kind> <HTTP status it should have> <method> <path>: true if it was as it should be
function ask(kind, status, method, path, body, token) {
  const begin = Date.now()
  const answer = http.request(method, URL + path, body && JSON.stringify(body), { headers: headers(token), timeout: '10s' })
  const ok = answer.status === status
  const id = kind === 'booking' && ok ? answer.json().booking.id : ''
  console.log(`${begin} ${kind} ${ok ? 'ok' : 'failed'} ${answer.status} ${Date.now() - begin} ${id}`)
  return ok
}

export const page = () => ask('page', 200, 'GET', '/')
export const schedule = ({ token }) => ask('schedule', 200, 'GET', `/api/bookings?date=${new Date(Date.now() + DAY).toISOString().slice(0, 10)}`, null, token)
// Refused, but only after a look at the database and the count in the cache. A new address each time,
// or the sixth would meet the limit.
export const login = () => ask('login', 401, 'POST', '/api/auth/login', { email: `drill-${Math.random()}@example.com`, password: 'not-a-password' })

export function booking({ token, room }) {
  // The next free quarter of an hour, from tomorrow on. One that failed is not tried again.
  const start = Math.ceil(Date.now() / DAY) * DAY + DAY + scenario.iterationInTest * 900_000
  const times = { startsAt: new Date(start).toISOString(), endsAt: new Date(start + 900_000).toISOString() }
  const ok = ask('booking', 201, 'POST', '/api/bookings', { roomId: room, title: 'Drill', ...times }, token)
  // Each booking is a message to the Telegram chat, which takes 20 a minute. After a failure: soon.
  sleep(ok ? 4 : 1)
}

export const handleSummary = () => ({})
