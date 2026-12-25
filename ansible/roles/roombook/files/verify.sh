#!/usr/bin/env bash
# Is this image the one that release.yml made for this commit? Then this prints its exact name,
# with the digest; anything else is an error. Tags can move, a digest cannot.
#
#   verify.sh <image, without a tag> <commit>
#
# A signature carries a certificate that Sigstore gave to the workflow while it ran, after GitHub
# had confirmed which one it was: this file, on main, for this commit (docs/adr/0009).
set -euo pipefail

image=$1 commit=$2
signatures=$(cosign verify "$image:sha-$commit" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity https://github.com/thientr18/roombook-platform/.github/workflows/release.yml@refs/heads/main \
  --certificate-github-workflow-sha "$commit") || {
  echo "error: $image:sha-$commit has no signature of release.yml on main for this commit" >&2
  exit 1
}
digest=$(jq --exit-status --raw-output '.[0].critical.image."docker-manifest-digest"' <<< "$signatures")
echo "$image:sha-$commit@$digest"
