# syntax=docker/dockerfile:1

# One image runs all four backend programs; only the command changes:
#   api      node dist/server.js            (the default)
#   worker   node dist/worker.js
#   migrate  node dist/migrate-cli.js up
#   seed     node dist/seed.js [--demo]
#
# Build:  docker build -t roombook-backend backend/
#         The server is x86 (linux/amd64); an Apple-silicon Mac adds --platform linux/amd64
#
# Base images are pinned to a digest, so a rebuild of the same commit starts from the same bytes.
# They are written out in every FROM line (not in an ARG) because that is where Dependabot looks
# when it proposes a new digest.

# ---- deps: every dependency, for compiling and testing --------------------------------------
# Runs on the builder's own CPU ($BUILDPLATFORM): compiled JavaScript is the same on every CPU,
# so an amd64 image built on an Apple-silicon Mac does not compile TypeScript under emulation.
FROM --platform=$BUILDPLATFORM node:26-alpine@sha256:5f34ae846dc28d3666d2929d94301a3cf79ca946c36f467525ee869dfb171e33 AS deps
WORKDIR /app
COPY package.json package-lock.json ./
# The cache mount keeps npm's download cache between builds without putting it in a layer.
RUN --mount=type=cache,target=/root/.npm npm ci --no-audit --no-fund

# ---- build: TypeScript to dist/ --------------------------------------------------------------
FROM deps AS build
COPY tsconfig.json tsconfig.build.json ./
COPY src ./src
RUN npm run build

# ---- test: what `make test` and the integration tests run in (never shipped) -----------------
FROM deps AS test
COPY . .
CMD ["sh", "-c", "npm run lint && npm run typecheck && npm run test:all"]

# ---- prod-deps: runtime dependencies only, installed for the target CPU -----------------------
FROM node:26-alpine@sha256:5f34ae846dc28d3666d2929d94301a3cf79ca946c36f467525ee869dfb171e33 AS prod-deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci --omit=dev --no-audit --no-fund

# ---- runtime ---------------------------------------------------------------------------------
FROM node:26-alpine@sha256:5f34ae846dc28d3666d2929d94301a3cf79ca946c36f467525ee869dfb171e33 AS runtime

# Alpine fixes vulnerabilities in its packages faster than the Node image is republished, so take
# the fixes now; the Trivy gate in CI fails on any HIGH or CRITICAL one that has a fix.
# npm, npx and corepack are not needed to run the app. Removing them makes the image smaller and
# takes their own dependencies, a regular source of CVEs, out of the vulnerability scan.
RUN apk upgrade --no-cache \
 && rm -rf /usr/local/lib/node_modules /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack

ENV NODE_ENV=production \
    HEALTHCHECK_PORT=3000
WORKDIR /app

# Files are owned by root and only readable by the app user: a compromised process cannot
# rewrite its own code.
COPY --from=prod-deps /app/node_modules ./node_modules
COPY --from=build /app/dist ./dist
COPY migrations ./migrations
COPY package.json ./

# Numeric, so a runtime can check it is not root without reading /etc/passwd (uid 1000 = node).
USER 1000:1000
EXPOSE 3000 9091

# Liveness only: /healthz never checks PostgreSQL or Redis. The worker sets HEALTHCHECK_PORT=9091.
# Node's own fetch, because the image has no curl.
HEALTHCHECK --interval=10s --timeout=3s --start-period=20s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:'+process.env.HEALTHCHECK_PORT+'/healthz').then(r=>process.exit(r.ok?0:1),()=>process.exit(1))"]

# Build metadata last, so a new commit only rebuilds this tiny layer. /api/version, the page
# footer and the metric roombook_build_info show them.
ARG APP_VERSION=0.0.0-dev
ARG GIT_SHA=unknown
ARG BUILD_TIME=unknown
ENV APP_VERSION=${APP_VERSION} \
    GIT_SHA=${GIT_SHA} \
    BUILD_TIME=${BUILD_TIME}
LABEL org.opencontainers.image.title="roombook-backend" \
      org.opencontainers.image.description="RoomBook api, worker, migrate and seed" \
      org.opencontainers.image.source="https://github.com/thientr18/roombook-platform" \
      org.opencontainers.image.licenses="UNLICENSED" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.created="${BUILD_TIME}"

# Exec form: node is PID 1 and receives SIGTERM from `docker stop` directly. The api and the
# worker handle it: stop accepting work, finish what is in flight, close the pools, exit 0.
CMD ["node", "dist/server.js"]
