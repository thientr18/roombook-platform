# Day 1: containers, local stack, pull request checks

Goal: `git clone` plus `make up` runs the whole stack on any laptop in under 10 minutes, and every pull request is tested before it can merge.

## Measured

| What | Where it was measured | Result |
| --- | --- | --- |
| `make up` on a warm machine, images already built | Linux container, Docker 29.9 | 19 s to every service healthy |
| `make up` on a clean runner, images built from scratch | `local stack` job in ci.yml, arm64 | _from the first green run_ |
| `make up` on a clean clone on the Windows laptop | Docker Desktop 4.103, Git Bash | _fill in_ |
| Backend image, linux/arm64 | `image (backend)` job summary | _fill in_ (about 300 MB uncompressed on amd64) |
| Web image, linux/arm64 | `image (frontend)` job summary | _fill in_ (about 90 MB uncompressed on amd64) |
| Tests in containers (`make test`) | Linux container | 13 frontend and 85 backend tests passed |
| Graceful stop of the api | `docker compose stop api` | SIGTERM to "bye" in 2 ms |

## Found while building it

| Problem | How it showed | Fix |
| --- | --- | --- |
| Nginx would not start | `web` unhealthy; `socket() [::]:8080 failed (97: Address family not supported by protocol)` in `make logs s=web` | Listen on IPv4 only: Docker networks have no IPv6 unless you turn it on |
| `/metrics` reachable through the proxy | `make smoke` failed: `metrics: exposed (200)`, the web app answered with index.html | In Caddy, `respond` runs after `handle`; the 404 went into its own `handle /metrics*` block |
| `docker compose up --wait` exited 1 although everything was healthy | `container roombook-seed-1 exited (0)` | `--wait` fails on any named container that exits; start migrate and seed as dependencies of api instead |
| Trivy found fixable HIGH vulnerabilities in the base images | busybox, musl and zlib in Alpine, fixed upstream but not yet in the Node and Nginx images | `apk upgrade --no-cache` in each runtime stage; the CI gate fails on any HIGH or CRITICAL with a fix |
| hadolint DL3066 | `USER node` is a name, not a number | `USER 1000:1000`, so a runtime can check "not root" without reading /etc/passwd |

## Screenshots to add

- [ ] A green pull request with all seven required checks
- [ ] A red pull request (for example a Dockerfile with `USER root`) with the merge button blocked
- [ ] The `image (backend)` job summary: size and Trivy result
- [ ] The ruleset page in Settings, Rules
