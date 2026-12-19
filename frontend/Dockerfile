# syntax=docker/dockerfile:1

# The web app is static files after `npm run build`, so the image is a web server and nothing
# else: no Node.js at run time. It serves the files only; the reverse proxy in front (Caddy)
# sends /api/* to the api, so the same image works in every environment.
#
# Build:  docker build -t roombook-web frontend/

# ---- build: runs on the builder's own CPU, because HTML, CSS and JS are the same for every CPU -
FROM --platform=$BUILDPLATFORM node:26-alpine@sha256:5f34ae846dc28d3666d2929d94301a3cf79ca946c36f467525ee869dfb171e33 AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci --no-audit --no-fund
COPY . .
RUN npm run build

# ---- test: what `make test` runs (never shipped) ---------------------------------------------
FROM build AS test
CMD ["sh", "-c", "npm run lint && npm run typecheck && npm test"]

# ---- runtime: unprivileged Nginx (runs as uid 101 and listens on 8080, not 80) ---------------
FROM nginxinc/nginx-unprivileged:alpine@sha256:b5047b9b76845eac124358373c6852377c52e4b05834a47647e955dd91cb8f1e AS runtime
# Take Alpine's security fixes that are newer than the base image (see backend/Dockerfile).
USER root
RUN apk upgrade --no-cache
USER 101:101
COPY nginx/default.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/dist /usr/share/nginx/html
EXPOSE 8080

HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
  CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1:8080/healthz"]

ARG APP_VERSION=0.0.0-dev
ARG GIT_SHA=unknown
ARG BUILD_TIME=unknown
LABEL org.opencontainers.image.title="roombook-web" \
      org.opencontainers.image.description="RoomBook web app, static files served by Nginx" \
      org.opencontainers.image.source="https://github.com/thientr18/roombook-platform" \
      org.opencontainers.image.licenses="UNLICENSED" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.created="${BUILD_TIME}"
