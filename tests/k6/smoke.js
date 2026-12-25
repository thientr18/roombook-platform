// Does RoomBook work, seen from outside? Every release has to pass this at its public address, or
// all servers go back to the release before (scripts/release.sh). On your laptop: make smoke.
//
//   k6 run --env URL=<address> [--env COMMIT=<the commit that has to answer>] smoke.js
//
// Production has no demo users, so there it only looks. Everywhere else it also books a room,
// finds it taken, and cancels.
import http from 'k6/http'
import { check } from 'k6'
import { Counter } from 'k6/metrics'

const { URL, COMMIT } = __ENV
const finished = new Counter('finished')

export const options = {
  iterations: 1,
  userAgent: 'Mozilla/5.0 (compatible; RoomBook smoke test)',
  // For k6 a script that breaks off halfway has passed all the checks it made: count the end too.
  thresholds: { checks: ['rate==1'], finished: ['count==1'] },
}

// expect <what> <answer> <is it so?>: a check that also shows the answer when it is not
function expect(what, answer, isSo) {
  if (!check(answer, { [what]: isSo })) {
    console.error(`${answer.request.method} ${answer.url}: HTTP ${answer.status} ${answer.body}`.slice(0, 500))
  }
}

function json(answer) {
  try {
    return answer.json()
  } catch {
    return {} // an error page, for example; the check on it fails
  }
}

export default function () {
  const get = path => http.get(URL + path)
  const send = (method, path, body, token) =>
    http.request(method, URL + path, JSON.stringify(body), {
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
    })

  expect('ready: the database, the cache and the migrations', get('/api/readyz'), a => a.status === 200)
  const version = get('/api/version')
  const { commit, environment } = json(version)
  expect('the api is the release that was asked for', version, () => commit && commit === (COMMIT || commit))

  const page = get('/')
  const script = /\/assets\/[^"]+\.js/.exec(page.body)?.[0] ?? '/assets/none.js'
  expect('the page opens', page, a => a.status === 200)
  expect('its script is there', get(script), a => a.status === 200 && /javascript/.test(a.headers['Content-Type']))
  const missing = get('/assets/none.js')
  expect('no cache keeps a script that is missing', missing, a => a.status === 404 && !/immutable/.test(a.headers['Cache-Control']))
  expect('the metrics are hidden', get('/metrics'), a => a.status === 404)
  if (URL.startsWith('https://')) {
    expect('browsers are told to use HTTPS only', page, a => 'Strict-Transport-Security' in a.headers)
  }

  // A new address every time, or the sixth smoke test in a quarter of an hour would meet the limit.
  const stranger = { email: `smoke-${Math.random()}@example.com`, password: 'not-a-password' }
  expect('a wrong password is refused', send('POST', '/api/auth/login', stranger), a => a.status === 401)
  if (environment !== 'production') book(get, send)

  finished.add(1)
}

function book(get, send) {
  const login = send('POST', '/api/auth/login', { email: 'an.nguyen@roombook.local', password: 'Demo12345!' })
  const { token } = json(login)
  expect('a demo user logs in', login, () => token)
  if (!token) return
  const list = http.get(`${URL}/api/rooms`, { headers: { Authorization: `Bearer ${token}` } })
  const rooms = json(list).rooms ?? []
  expect('there are rooms', list, () => rooms.length > 0)

  // Some half hour between 8:00 and 18:00, far enough ahead that nobody misses it.
  const random = n => Math.floor(Math.random() * n)
  const start = new Date(Date.now() + (40 + random(15)) * 86_400_000)
  start.setUTCHours(1 + random(10), random(2) * 30, 0, 0)
  const booking = {
    roomId: rooms[random(rooms.length)]?.id,
    title: 'Smoke test',
    startsAt: start.toISOString(),
    endsAt: new Date(start.getTime() + 1_800_000).toISOString(),
  }
  const booked = send('POST', '/api/bookings', booking, token)
  expect('a room can be booked', booked, a => a.status === 201)
  expect('but not twice', send('POST', '/api/bookings', booking, token), a => a.status === 409)
  expect('the booking can be cancelled', send('DELETE', `/api/bookings/${json(booked).booking?.id}`, {}, token), a => a.status === 200)
}

export function handleSummary({ root_group, metrics }) {
  const lines = root_group.checks.map(({ name, fails }) => `${fails ? '✗' : '✓'} ${name}`)
  if (!metrics.finished) lines.push('✗ the smoke test did not get to its end')
  return { stdout: `${lines.join('\n')}\n` }
}
