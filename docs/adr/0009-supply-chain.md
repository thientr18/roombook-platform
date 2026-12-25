# ADR 9: Servers run only images that release.yml on main has signed

Status: accepted, December 2026

## Context

The servers pull images from a registry and run them with the database password and the login secret. A tag in a registry is a name that anyone with write access can point at something else: a stolen token or another workflow of this repository is enough. So the question at the server is not "is this our registry?" but "who made this image, from which commit?".

## Decision

**Images live in GHCR**, public like the code. The servers need no password to pull.

**`release.yml` signs each image with [cosign](https://docs.sigstore.dev), keyless.** The run shows Sigstore the OIDC token that GitHub gave it, and gets a certificate that says which workflow, branch and commit it is. The certificate lasts ten minutes and its key is never written down. The list of what is inside the image (an SBOM in CycloneDX format) is signed the same way. The signature comes last, after the vulnerability gate: no signature, no release.

**The server decides, not the pipeline.** Before `deploy.sh` starts a release, [`verify.sh`](../../ansible/roles/roombook/files/verify.sh) asks for each image:

1. Which digest does the tag name now? Everything after this is about that digest, and that digest is what runs.
2. Is there a signature for exactly this digest?
3. Did Sigstore's certificate authority issue its certificate, and does the certificate say GitHub Actions, `release.yml` on `main` of this repository, and the commit that is being released?
4. Is it in the public transparency log, at a time when the certificate was valid? That is how a signature outlives its ten-minute certificate.

One "no" and nothing starts. `make release` and a server that boots go the same way.

## Options rejected

| Option | Why not |
| --- | --- |
| Unsigned images | The registry decides what runs in production, and with it everyone who can write there |
| Amazon ECR | Its access control answers who may push, not who built it. Costs a little, and pulls need a login |
| cosign with a key of our own | A secret to store, rotate and lose. Whoever has it signs anything, from anywhere |
| GitHub artifact attestations | Also Sigstore, and close. But `gh attestation verify` wants a GitHub login on every server |

## Consequences

- The trust ends at `main`: whoever can change it can release. The branch rules, the required checks and the approval for production are part of this decision.
- A signature says where an image comes from, not that it is good. That is the job of the tests, the Trivy gate and staging.
- Each signature is public for good, with the name of the repository, the workflow and the commit. Fine for a public repository.
- A new release and a new server need GitHub and Sigstore. Going back and restarting do not: a server keeps the digests it has verified.
- Even an emergency fix has to be merged. Going back is faster anyway.
- "Which release has this library?" is a question for the SBOMs, long after the build ([cloud.md](../cloud.md#releases)).

## What would change it

A private repository: then a private Sigstore, or a key in KMS, because the public log would show every release. Several teams on Kubernetes: then an admission controller asks the same questions for all of them.
