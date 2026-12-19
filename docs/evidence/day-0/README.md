# Day 0: application changes before the freeze

2026-12-19. Everything between the tags `app-v1.0.0` (the hand-over) and `app-v1.1.0` (the freeze). Each change was written test-first: the new test failed for the expected reason before the code existed.

## Test results

Run on a laptop-style setup: Node.js 22.23, PostgreSQL 16 and Redis 7 installed locally. CI repeats them on PostgreSQL 18 and Redis 8 from Day 1.

| Check | `app-v1.0.0` | `app-v1.1.0` |
| --- | --- | --- |
| backend lint and typecheck | pass | pass |
| backend unit tests | 41 passed | 66 passed |
| backend integration tests (real PostgreSQL and Redis) | 19 passed | 19 passed |
| frontend lint, typecheck and build | pass | pass |
| frontend tests | 7 passed | 13 passed |
| freeze check script tests | – | 9 passed |

## The page in each environment

The api ran with `APP_ENV=staging DEPLOY_SLOT=green`, then with `APP_ENV=production DEPLOY_SLOT=blue`, behind `vite preview`; screenshots from headless Chrome.

| Screenshot | Shows |
| --- | --- |
| [staging-login.png](staging-login.png) | The red Staging badge, already on the login page |
| [staging-phone.png](staging-phone.png) | On a 390 px phone the badge drops under the brand instead of covering the menu |
| [production-topbar.png](production-topbar.png) | Production: no badge |
| [footer.png](footer.png) | The footer names the version, the build and the blue/green slot |

```console
$ curl -s localhost:3000/api/version
{"version":"1.1.0","commit":"1a19862...","builtAt":"unknown","environment":"staging","slot":"green"}
$ curl -sI localhost:3000/healthz | grep -i x-request-id
X-Request-Id: 7d2638a4-2ee3-40e4-8a21-1c4be35877fe
```
