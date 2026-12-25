#!/usr/bin/env bash
# The whole server without AWS: the playbook turns a plain Ubuntu 24.04 into a RoomBook server, and
# then it gets good and broken releases while visitors keep clicking.
#
# PostgreSQL and Valkey stand in for RDS and ElastiCache (TLS on, passwords on), moto for the AWS
# API, a local repository and registry for GitHub, and a test CA for Sigstore. It takes over the
# machine it runs on: only for a CI runner (ci.yml, job server) or a VM that you throw away.
set -euo pipefail
[[ ${CI:-} == true && $EUID == 0 ]] || {
  echo "this turns the machine into a RoomBook server; run it as root on a CI runner, with CI=true" >&2
  exit 1
}
cd "$(dirname "$0")/../.."
lab=$(mktemp -d)
registry=localhost:5000/thientr18

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
ok() { printf '\033[32m✓\033[0m %s\n' "$*"; }
fail() {
  printf '\033[31m✗ %s\033[0m\n' "$*"
  exit 1
}
trap '[[ $? == 0 ]] || journalctl --unit roombook --no-pager --lines 60' EXIT
trap 'kill $(jobs -p) 2> /dev/null; exit 1' INT TERM

rooms="rooms.tran-thien.id.vn" staging="rooms-staging.tran-thien.id.vn"
# visit <host name> <path> [curl arguments...]: a request as the load balancer passes it on
visit() { curl --silent --max-time 5 --resolve "$1:80:127.0.0.1" "http://$1$2" "${@:3}"; }
status() { visit "$@" --output /dev/null --write-out '%{http_code}'; }
live() { visit "$1" /api/version | jq --raw-output '"\(.commit) \(.slot)"'; }
script_of() { curl --silent --resolve "$1:8080:127.0.0.1" "http://$1:8080/" | grep -om1 '/assets/[^"]*\.js'; }
# visitors <host name> <path...>: from here on they keep clicking, five at once on each path
visitors() {
  local path
  rm -f "$lab/stop" "$lab/visits"
  clicking=()
  for path in "${@:2}"; do
    while [[ ! -e $lab/stop ]]; do
      curl --silent --parallel --parallel-max 5 --max-time 5 --resolve "$1:80:127.0.0.1" \
        --output /dev/null --write-out '%{http_code}\n' "http://$1$path?[1-100]"
    done >> "$lab/visits" &
    clicking+=($!)
  done
}
# nobody_noticed: they stop, and every request must have been answered well
nobody_noticed() {
  local total failed
  touch "$lab/stop"
  wait "${clicking[@]}" || true
  total=$(wc -l < "$lab/visits")
  failed=$(grep --count --invert-match '^200$' "$lab/visits") || true # grep exits 1 when it counts none
  ((total > 1000 && failed == 0)) || fail "$failed of $total requests failed: $(sort "$lab/visits" | uniq -c)"
  ok "$total requests, none failed"
}

step "Docker, Caddy and cosign"
ansible-playbook ansible/server.yml --tags docker,edge,cosign

step "A registry, and a CA that signs in Sigstore's place"
docker run --detach --name registry.test --publish 127.0.0.1:5000:5000 \
  registry:3@sha256:b16f50434f3fc0f545c4b340b166b0d80f229c027859729bff1407396d006586 > /dev/null
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout "$lab/ca.key" -out "$lab/ca.pem" -subj "/CN=Test CA" 2> /dev/null
export COSIGN_PASSWORD=""
cosign signing-config create --out "$lab/signing.json"
cosign trusted-root create --fulcio "url=https://test.ca,certificate-chain=$lab/ca.pem" --out "$lab/trusted.json"
# This server trusts the test CA, which keeps no public logs. What a signature must say is the same.
mkdir "$lab/bin"
cat > "$lab/bin/cosign" << EOF
#!/bin/sh
[ "\$HOME" = /root ] || { echo "cosign would keep the keys it trusts in a folder that anyone can write to" >&2; exit 1; }
exec /usr/local/bin/cosign "\$@" --trusted-root $lab/trusted.json --insecure-ignore-sct --rekor-threshold 0 --timestamp-threshold 0
EOF
chmod 755 "$lab/bin/cosign"

hex() { printf %s "$1" | od -An -v -tx1 | tr -d ' \n'; }
# sign <branch> <commit>: both images of that commit, the way release.yml on that branch does it
sign() {
  local name
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$lab/workflow.key" -subj / 2> /dev/null |
    openssl x509 -req -CA "$lab/ca.pem" -CAkey "$lab/ca.key" -days 1 -out "$lab/workflow.pem" -extfile <(
      echo "extendedKeyUsage=codeSigning"
      echo "subjectAltName=critical,URI:https://github.com/thientr18/roombook-platform/.github/workflows/release.yml@refs/heads/$1"
      echo "1.3.6.1.4.1.57264.1.1=DER:$(hex https://token.actions.githubusercontent.com)" # who said so: GitHub
      echo "1.3.6.1.4.1.57264.1.3=DER:$(hex "$2")"                                        # the commit it ran for
    ) 2> /dev/null
  cosign import-key-pair --yes --key "$lab/workflow.key" --output-key-prefix "$lab/cosign" 2> /dev/null
  for name in backend web; do
    cosign sign --yes --key "$lab/cosign.key" --certificate "$lab/workflow.pem" --signing-config "$lab/signing.json" \
      "$(docker image inspect "$registry/roombook-$name:sha-$2" --format '{{index .RepoDigests 0}}')" 2> /dev/null
  done
}

step "Two good releases, and all those that must not get through"
git init --quiet --initial-branch main "$lab/repository"
cp -r deploy "$lab/repository/"
commit() {
  git -C "$lab/repository" add --all
  git -C "$lab/repository" -c user.name=test -c user.email=test@example.com commit --quiet --allow-empty --message "$1"
  git -C "$lab/repository" rev-parse HEAD
}
first=$(commit first) second=$(commit second)
unsigned=$(commit unsigned) foreign=$(commit foreign) moved=$(commit moved)
crashes=$(commit crashes) unready=$(commit unready) breaks=$(commit breaks)
git -C "$lab/repository" switch --quiet --create feature
unmerged=$(commit unmerged)
git -C "$lab/repository" switch --quiet main

for image in backend:backend frontend:web; do
  docker image inspect "roombook-${image#*:}:test" > /dev/null 2>&1 ||
    docker build --quiet --target runtime --tag "roombook-${image#*:}:test" "${image%:*}"
done
# push <commit> [Dockerfile lines for the backend] [and for the web image]
push() {
  # The cache's certificate comes from the test CA here, and from Amazon's public one on AWS.
  printf 'FROM roombook-backend:test\nENV GIT_SHA=%s NODE_EXTRA_CA_CERTS=/etc/roombook/rds-ca.pem\n%s\n' "$1" "${2-}" | docker build --quiet --tag "$registry/roombook-backend:sha-$1" -
  printf 'FROM roombook-web:test\nLABEL revision=%s\n%s\n' "$1" "${3-}" | docker build --quiet --tag "$registry/roombook-web:sha-$1" -
  docker push --quiet "$registry/roombook-backend:sha-$1"
  docker push --quiet "$registry/roombook-web:sha-$1"
} > /dev/null
release() {
  push "$@"
  sign main "$1"
}
release "$first"
release "$second" "" 'USER root
RUN cd /usr/share/nginx/html && mv assets/index-*.js assets/index-second.js && sed -i "s#/assets/index-[^.]*[.]js#/assets/index-second.js#" index.html
USER 101'
push "$unsigned"
push "$foreign"
sign feature "$foreign"
for name in backend web; do # the tag says one commit, the signature another
  docker tag "$registry/roombook-$name:sha-$first" "$registry/roombook-$name:sha-$moved"
  docker push --quiet "$registry/roombook-$name:sha-$moved" > /dev/null
done
release "$crashes" 'CMD ["node", "-e", "process.exit(1)"]'
release "$unready" 'CMD ["node", "-e", "require(\"http\").createServer((q, r) => { r.statusCode = q.url.endsWith(\"/readyz\") ? 503 : 200; r.end(\"{}\") }).listen(3000)"]'
# Passes every test before the switch, because it fails under staging's public name only.
release "$breaks" "USER root
RUN echo 'const { Server } = require(\"http\"), { emit } = Server.prototype; Server.prototype.emit = function (event, q, r) { return event === \"request\" && q.headers.host === \"$staging\" ? r.writeHead(500).end() : emit.apply(this, arguments) }' > /app/breaks.cjs
ENV NODE_OPTIONS=--require=/app/breaks.cjs
USER 1000"
# From here on the server has to pull them, as on AWS.
docker images --format '{{.Repository}}:{{.Tag}}' | grep "^$registry/" | xargs docker image rm --force > /dev/null

step "PostgreSQL, Valkey and the AWS API"
for name in database valkey; do
  openssl req -newkey rsa:2048 -nodes -keyout "$lab/$name.key" -subj "/CN=$name.test" 2> /dev/null |
    openssl x509 -req -CA "$lab/ca.pem" -CAkey "$lab/ca.key" -days 2 -out "$lab/$name.pem" \
      -extfile <(echo "subjectAltName=DNS:$name.test") 2> /dev/null
done
chmod 755 "$lab" && chmod 644 "$lab"/*.pem "$lab"/*.key
postgres=$(sed -n 's/^ *image: \(postgres:.*\)/\1/p' compose.yaml | head -n 1)
valkey=$(sed -n 's/^ *image: \(valkey.*\)/\1/p' compose.yaml | head -n 1)
# Like RDS: no connection without TLS, and an admin who is not a superuser.
cat > "$lab/init.sh" << 'EOF'
psql -U postgres -c "CREATE ROLE roombook_admin LOGIN CREATEDB CREATEROLE PASSWORD 'admin'"
printf 'local all all trust\nhostssl all all all scram-sha-256\n' > "$PGDATA/pg_hba.conf"
EOF
docker run --detach --name database.test --publish 127.0.0.1:5432:5432 --volume "$lab:/lab:ro" \
  --volume "$lab/init.sh:/docker-entrypoint-initdb.d/init.sh:ro" --env POSTGRES_PASSWORD=unused --entrypoint sh "$postgres" \
  -c 'install -o postgres -m 600 /lab/database.key /tmp/key && exec docker-entrypoint.sh postgres -c ssl=on -c ssl_cert_file=/lab/database.pem -c ssl_key_file=/tmp/key' > /dev/null
docker run --detach --name valkey.test --volume "$lab:/lab:ro" "$valkey" valkey-server --port 0 --tls-port 6379 \
  --tls-cert-file /lab/valkey.pem --tls-key-file /lab/valkey.key --tls-ca-cert-file /lab/ca.pem --tls-auth-clients no \
  --requirepass token > /dev/null
for network in roombook-production roombook-staging; do
  docker network connect "$network" database.test
  docker network connect "$network" valkey.test
done
echo "127.0.0.1 database.test" >> /etc/hosts

python3 -m venv "$lab/moto" && "$lab/moto/bin/pip" install --quiet "moto[server]==5.2.7"
"$lab/moto/bin/moto_server" --port 5555 > "$lab/moto.log" 2>&1 &
export AWS_ENDPOINT_URL=http://127.0.0.1:5555 AWS_DEFAULT_REGION=ap-southeast-1 AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test
curl --silent --retry 20 --retry-connrefused --retry-delay 1 --output /dev/null "$AWS_ENDPOINT_URL"
"$lab/moto/bin/python" - "sha-$first" << 'EOF'
import boto3, sys

ssm = boto3.client("ssm")
def put(name, value, type="SecureString"):
    ssm.put_parameter(Name=f"/roombook/{environment}/{name}", Value=value, Type=type)

for environment in "production", "staging":
    put("postgres-password", f"password-{environment}")
    put("jwt-secret", f"{environment}-0123456789abcdef0123456789abcdef")
    put("admin-password", f"admin-{environment}")
    put("telegram-bot-token", "unset")
    put("telegram-chat-id", "unset")
    put("database-host", "database.test", "String")
    put("valkey-host", "valkey.test", "String")
    put("valkey-auth-token", "token")
    put("release", sys.argv[1], "String")
    secret = boto3.client("secretsmanager").create_secret(
        Name=f"rds!db-{environment}", SecretString='{"username": "roombook_admin", "password": "admin"}')
    put("database-admin-secret", secret["ARN"], "String")
EOF
cat > "$lab/vars.json" << EOF
{
  "roombook_rds_ca": "file://$lab/ca.pem",
  "roombook_server_env": {
    "AWS_REGION": "ap-southeast-1", "REGISTRY": "$registry", "REPOSITORY": "$lab/repository",
    "AWS_ENDPOINT_URL": "$AWS_ENDPOINT_URL", "AWS_ACCESS_KEY_ID": "test", "AWS_SECRET_ACCESS_KEY": "test",
    "PATH": "$lab/bin:$PATH"
  }
}
EOF

step "First boot: the playbook, an empty database, both environments"
ansible-playbook ansible/server.yml --extra-vars "@$lab/vars.json"
[[ $(live $rooms) == "$first blue" ]] || fail "production runs $(live $rooms)"
[[ $(live $staging) == "$first blue" ]] || fail "staging does not run"
ok "production and staging run the first release"
# They share the server: what runs wild in staging must not take it all.
greedy=$(docker ps --quiet --filter name=roombook-production- --filter name=roombook-staging- | xargs docker inspect |
  jq --raw-output '.[] | select(.HostConfig.Memory == 0 or (.HostConfig.PidsLimit // 0) < 1).Name')
[[ -z $greedy ]] || fail "no limit on memory or on processes: $greedy"
ok "no container can take all the memory or all the processes of the server"
[[ $(status 10.20.0.12 /healthz) == 200 && $(status 10.20.0.12 /) == 404 ]] || fail "the load balancer's health check"
ok "the load balancer's health check answers by address, and nothing else does"
[[ $(status $rooms /metrics) == 404 ]] || fail "/metrics is public"
ok "/metrics is hidden"
visit $rooms /api/auth/login --json '{"email": "admin@tran-thien.id.vn", "password": "admin-production"}' |
  jq --exit-status '.token' > /dev/null || fail "the admin cannot log in"
ok "the admin logs in with the password from Parameter Store"
ansible-playbook ansible/server.yml --extra-vars "@$lab/vars.json" | tee "$lab/again.log" | grep --quiet 'changed=0 .*failed=0' ||
  { cat "$lab/again.log"; fail "the playbook is not idempotent"; }
ok "the playbook changes nothing the second time"

step "The login limit counts per visitor"
login() { status $rooms /api/auth/login --header "CF-Connecting-IP: $1" --json '{"email": "admin@tran-thien.id.vn", "password": "wrong"}'; }
for _ in 1 2 3 4 5; do login 203.0.113.1 > /dev/null; done
[[ $(login 203.0.113.1) == 429 && $(login 203.0.113.2) == 401 ]] || fail "one visitor locks out another"
ok "the sixth wrong login of one address gets 429, another address still gets 401"

step "A release and a rollback while visitors keep clicking"
visitors $rooms / /api/version "$(script_of production-blue.localhost)"
deploy=/opt/roombook/deploy.sh
$deploy staging "sha-$second" prepare > "$lab/staging.log" & # the other environment, at the same time
$deploy production "sha-$second" prepare
wait $! || fail "staging does not get it at the same time: $(cat "$lab/staging.log")"
[[ $(live $rooms) == "$first blue" ]] || fail "prepare must not switch"
new=$(script_of production-green.localhost) old=$(script_of production-blue.localhost)
[[ $new != "$old" && $(status $rooms "$new") == 200 ]] || fail "the other server's new page finds no script here"
ok "prepared: the first release is live, and the script of the second one is there"
$deploy production "sha-$second" activate
[[ $(live $rooms) == "$second green" && $(status $rooms "$old") == 200 ]] || fail "activate"
ok "activated: the second release is live, and an open page of the first one still finds its script"
SECONDS=0
$deploy production "sha-$first"
[[ $(live $rooms) == "$first blue" ]] || fail "rollback"
ok "rolled back in $SECONDS seconds"
nobody_noticed

step "Releases that must not get through"
# refuse <commit> <why> [step]
refuse() {
  if $deploy staging "sha-$1" "${@:3}" > "$lab/bad.log"; then fail "accepted: $2"; fi
  tail -n 1 "$lab/bad.log"
  [[ $(live $staging) == "$first blue" ]] || fail "staging is not on the release before"
}
nothing_left() {
  local bad
  for bad in "$@"; do
    if docker ps --all --format '{{.Label "roombook.release"}}' | grep --quiet "$bad"; then fail "a bad release was left behind"; fi
  done
}
refuse "$unmerged" "a commit that is not on main"
refuse "$unsigned" "images without a signature"
refuse "$foreign" "images that release.yml of another branch has signed"
refuse "$moved" "signed images of another commit"
nothing_left "$unmerged" "$unsigned" "$foreign" "$moved"
ok "refused before it starts: not merged, not signed, signed on a branch, signed for another commit"
refuse "$crashes" "a release that crashes"
refuse "$unready" "a release that never gets ready"
nothing_left "$crashes" "$unready"
ok "refused before the switch: one that crashes, one that never gets ready"
# A release passes its tests on all servers, then it is one server's turn after the other.
$deploy staging "sha-$second" prepare > /dev/null
docker stop roombook-staging-green-api-1 roombook-staging-green-api-2 > /dev/null
visitors $staging / /api/version
refuse "$second" "a release that dies before its turn" activate
nobody_noticed
ok "refused before the switch: one that dies while it waits for its turn"
refuse "$breaks" "a release that fails once it is live"
ok "taken back after the switch: one that fails once it is live"
[[ $(status $rooms "/assets/none.js" ) == 404 && $(visit $rooms /assets/none.js --head | tr -d '\r' | grep -i '^cache-control') == *no-store ]] || fail "a missing script can be cached"
ok "a script that neither release has is a 404 that nobody keeps"

step "A restart needs neither the registry nor Sigstore"
docker stop registry.test > /dev/null
systemctl restart roombook
[[ $(live $rooms) == "$first blue" && $(live $staging) == "$first blue" ]] || fail "the server does not come back"
ok "production and staging run what they ran before"
