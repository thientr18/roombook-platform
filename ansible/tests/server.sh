#!/usr/bin/env bash
# The whole server without AWS: the playbook turns a plain Ubuntu 24.04 into a RoomBook server, and
# then it gets good and broken releases while visitors keep clicking.
#
# PostgreSQL and Valkey stand in for RDS and ElastiCache (TLS on, passwords on), moto for the AWS
# API, and a local repository for GitHub. It takes over the machine it runs on: only for a CI
# runner (ci.yml, job server) or a VM that you throw away.
set -euo pipefail
[[ ${CI:-} == true && $EUID == 0 ]] || {
  echo "this turns the machine into a RoomBook server; run it as root on a CI runner, with CI=true" >&2
  exit 1
}
cd "$(dirname "$0")/../.."
lab=$(mktemp -d)
registry=ghcr.io/thientr18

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

step "Docker and Caddy"
ansible-playbook ansible/server.yml --tags docker,edge

step "Four releases and one that was never merged"
git init --quiet --initial-branch main "$lab/repository"
cp -r deploy "$lab/repository/"
commit() {
  git -C "$lab/repository" add --all
  git -C "$lab/repository" -c user.name=test -c user.email=test@example.com commit --quiet --allow-empty --message "$1"
  git -C "$lab/repository" rev-parse HEAD
}
first=$(commit first) second=$(commit second) crashes=$(commit crashes) unready=$(commit unready)
git -C "$lab/repository" switch --quiet --create feature
unmerged=$(commit unmerged)
git -C "$lab/repository" switch --quiet main

for image in backend:backend frontend:web; do
  docker image inspect "roombook-${image#*:}:test" > /dev/null 2>&1 ||
    docker build --quiet --target runtime --tag "roombook-${image#*:}:test" "${image%:*}"
done
# release <commit> [Dockerfile lines for the backend] [and for the web image]
release() {
  # The cache's certificate comes from the test CA here, and from Amazon's public one on AWS.
  printf 'FROM roombook-backend:test\nENV GIT_SHA=%s NODE_EXTRA_CA_CERTS=/etc/roombook/rds-ca.pem\n%s\n' "$1" "${2-}" | docker build --quiet --tag "$registry/roombook-backend:sha-$1" -
  printf 'FROM roombook-web:test\n%s\n' "${3-}" | docker build --quiet --tag "$registry/roombook-web:sha-$1" -
}
release "$first"
release "$second" "" 'USER root
RUN cd /usr/share/nginx/html && mv assets/index-*.js assets/index-second.js && sed -i "s#/assets/index-[^.]*[.]js#/assets/index-second.js#" index.html
USER 101'
release "$crashes" 'CMD ["node", "-e", "process.exit(1)"]'
release "$unready" 'CMD ["node", "-e", "require(\"http\").createServer((q, r) => { r.statusCode = q.url.endsWith(\"/readyz\") ? 503 : 200; r.end(\"{}\") }).listen(3000)"]'

step "PostgreSQL, Valkey and the AWS API"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout "$lab/ca.key" -out "$lab/ca.pem" -subj "/CN=Test CA" 2> /dev/null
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
    "AWS_ENDPOINT_URL": "$AWS_ENDPOINT_URL", "AWS_ACCESS_KEY_ID": "test", "AWS_SECRET_ACCESS_KEY": "test"
  }
}
EOF

step "First boot: the playbook, an empty database, both environments"
ansible-playbook ansible/server.yml --extra-vars "@$lab/vars.json"
[[ $(live $rooms) == "$first blue" ]] || fail "production runs $(live $rooms)"
[[ $(live $staging) == "$first blue" ]] || fail "staging does not run"
ok "production and staging run the first release"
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
page() { while [[ ! -e $lab/stop ]]; do curl --silent --parallel --parallel-max 5 --max-time 5 --resolve "$rooms:80:127.0.0.1" \
  --output /dev/null --write-out '%{http_code}\n' "http://$rooms$1?[1-100]"; done; }
for path in / /api/version "$(script_of production-blue.localhost)"; do page "$path" >> "$lab/visits" & done
deploy=/opt/roombook/deploy.sh
$deploy production "sha-$second" prepare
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
touch "$lab/stop" && sleep 1
total=$(wc -l < "$lab/visits")
failed=$(grep --count --invert-match '^200$' "$lab/visits") || true # grep exits 1 when it counts none
((total > 1000 && failed == 0)) || fail "$failed of $total requests failed: $(sort "$lab/visits" | uniq -c)"
ok "$total requests, none failed"

step "Releases that must not get through"
for bad in "$crashes" "$unready" "$unmerged"; do
  if $deploy staging "sha-$bad" > "$lab/bad.log"; then fail "a bad release was accepted"; fi
  tail -n 1 "$lab/bad.log"
  [[ $(live $staging) == "$first blue" ]] || fail "staging is not on the release before"
  [[ -z $(docker ps --all --quiet --filter label=com.docker.compose.project=roombook-staging-green) ]] || fail "a bad release was left behind"
done
ok "refused: one that crashes, one that never gets ready, one that was never merged"
[[ $(status $rooms "/assets/none.js" ) == 404 && $(visit $rooms /assets/none.js --head | tr -d '\r' | grep -i '^cache-control') == *no-store ]] || fail "a missing script can be cached"
ok "a script that neither release has is a 404 that nobody keeps"
