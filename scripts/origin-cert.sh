#!/usr/bin/env bash
# make origin-cert: the client certificate that Cloudflare shows the load balancer (Authenticated
# Origin Pulls), so that only this Cloudflare zone gets in. make bootstrap runs it the first time;
# run it again before the certificate expires after two years, or if its key may have leaked.
#
# It makes a CA that signs one certificate and is then thrown away. Cloudflare gets the certificate
# and its key; S3 gets the CA certificate, which is public. The keys are on this disk only while
# the script runs.
# shellcheck source=scripts/lib.sh source-path=SCRIPTDIR
source "$(dirname "$0")/lib.sh"
require aws openssl curl

days=730
domain=$(sed -n 's/^domain *= *"\(.*\)"/\1/p' infra/terraform/foundation/terraform.tfvars)
hosts=("rooms.$domain" "rooms-staging.$domain") # var.hostnames in platform/

# While the environment is up, the load balancer still trusts the old CA: switching now would cut
# the site off until the next apply.
if aws elbv2 describe-load-balancers --names "$PROJECT" > /dev/null 2>&1; then
  die "the environment is up; run make cloud-down first"
fi

token=$(parameter "/$PROJECT/operator/cloudflare-api-token") ||
  die "No Cloudflare token. Set it once with: make param-set name=/$PROJECT/operator/cloudflare-api-token"
bucket=$(state_bucket)

umask 077
dir=$(mktemp -d .origin-cert.XXXXXX) # a relative path, for the Windows builds of openssl and curl
trap 'rm -rf "$dir"' EXIT

# cf <method> <path> [file with a JSON body]: call the Cloudflare API and print the answer. The
# token goes in through stdin, so it never shows in the process list.
cf() {
  local method=$1 path=$2 answer
  local -a body=()
  [[ $# -lt 3 ]] || body=(--header "Content-Type: application/json" --data "@$3")
  answer=$(printf 'header = "Authorization: Bearer %s"\n' "$token" |
    curl --silent --show-error --config - --request "$method" ${body[@]+"${body[@]}"} \
      "https://api.cloudflare.com/client/v4$path") || die "Cloudflare did not answer"
  if ! grep -Eq '"success": *true' <<< "$answer"; then
    # Only the errors: an answer can hold the private key.
    die "Cloudflare refused $method $path: $(grep -Eo '"message": *"[^"]*"' <<< "$answer" | head -3 | tr '\n' ' ')"
  fi
  printf '%s' "$answer"
}
first_id() {
  tr '\n' ' ' | awk 'match($0, /"id": *"[^"]+"/) { split(substr($0, RSTART, RLENGTH), part, "\""); print part[4] }'
}
json_pem() { tr -d '\r' < "$1" | awk '{printf "%s\\n", $0}'; }

log "Making a certificate for ${hosts[*]}, valid for $days days"
cat > "$dir/openssl.cnf" << EOF
[req]
prompt = no
distinguished_name = dn
[dn]
CN = $domain
O = RoomBook origin pull
[ca]
basicConstraints = critical, CA:TRUE, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
[client]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = clientAuth
subjectAltName = DNS:${hosts[0]}, DNS:${hosts[1]}
EOF
{
  openssl req -x509 -newkey rsa:3072 -nodes -sha256 -days "$days" -config "$dir/openssl.cnf" -extensions ca \
    -keyout "$dir/ca.key" -out "$dir/ca.pem"
  openssl req -new -newkey rsa:2048 -nodes -sha256 -config "$dir/openssl.cnf" \
    -keyout "$dir/client.key" -out "$dir/client.csr"
  openssl x509 -req -in "$dir/client.csr" -CA "$dir/ca.pem" -CAkey "$dir/ca.key" -CAcreateserial \
    -sha256 -days "$days" -extfile "$dir/openssl.cnf" -extensions client -out "$dir/client.pem"
} 2> "$dir/openssl.log" || die "openssl failed: $(cat "$dir/openssl.log")"
rm "$dir/ca.key"

log "Uploading it to Cloudflare"
zone=$(cf GET "/zones?name=$domain" | first_id)
[[ -n $zone ]] || die "the Cloudflare token does not see the zone $domain"
printf '{"certificate":"%s","private_key":"%s"}' \
  "$(json_pem "$dir/client.pem")" "$(json_pem "$dir/client.key")" > "$dir/upload.json"
cert=$(cf POST "/zones/$zone/origin_tls_client_auth/hostnames/certificates" "$dir/upload.json" | first_id)
[[ -n $cert ]] || die "Cloudflare returned no certificate ID"

printf '{"config":[{"hostname":"%s","cert_id":"%s","enabled":true},{"hostname":"%s","cert_id":"%s","enabled":true}]}' \
  "${hosts[0]}" "$cert" "${hosts[1]}" "$cert" > "$dir/hostnames.json"
cf PUT "/zones/$zone/origin_tls_client_auth/hostnames" "$dir/hostnames.json" > /dev/null

old=$(aws_text s3api head-object --bucket "$bucket" --key "$ORIGIN_CA_KEY" \
  --query 'Metadata."cloudflare-cert-id"' 2> /dev/null) || old=None
aws s3 cp --only-show-errors "$dir/ca.pem" "s3://$bucket/$ORIGIN_CA_KEY" --metadata "cloudflare-cert-id=$cert"

if [[ -n $old && $old != None ]]; then
  # Not worth failing for: Cloudflare keeps up to 10 of them, and the old one opens nothing now.
  (cf DELETE "/zones/$zone/origin_tls_client_auth/hostnames/certificates/$old" > /dev/null) ||
    warn "the old certificate $old is still at Cloudflare"
fi
log "Done: the next make cloud-up builds a load balancer that lets in only this certificate, until $(openssl x509 -noout -enddate -in "$dir/ca.pem" | cut -d= -f2)"
