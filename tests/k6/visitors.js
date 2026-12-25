// Visitors who keep clicking while a release goes out, to see whether any of them notices: five
// times a second somebody new opens the page, its script and the api. scripts/release.sh starts
// this next to the release and stops it at the end; the last line is the result.
//
//   k6 run --env URL=https://rooms-staging.tran-thien.id.vn visitors.js     (Ctrl+C to stop)
import http from 'k6/http'

const { URL } = __ENV

export const options = {
  userAgent: 'Mozilla/5.0 (compatible; RoomBook release visitors)',
  noVUConnectionReuse: true, // somebody new: another connection, so perhaps another server
  scenarios: {
    visitors: {
      executor: 'constant-arrival-rate', // slow answers do not make for fewer visitors
      rate: 5,
      timeUnit: '1s',
      duration: '1h',
      preAllocatedVUs: 10,
      maxVUs: 100,
      gracefulStop: '5s',
    },
  },
}

export default function () {
  const page = http.get(`${URL}/`)
  const script = /\/assets\/[^"]+\.js/.exec(page.body)?.[0]
  http.batch([`${URL}${script ?? '/assets/none.js'}`, `${URL}/api/version`])
}

export function handleSummary({ metrics }) {
  const { passes: failed, fails: fine } = metrics.http_req_failed.values
  const { max } = metrics.http_req_duration.values
  return { stdout: `${failed + fine} requests, ${failed} failed, the slowest took ${Math.round(max)} ms\n` }
}
