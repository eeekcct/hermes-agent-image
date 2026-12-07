# hermes-agent-image

A Hermes Agent container image with Blender, Bot Screen, GitHub CLI, Opus, Edge TTS, local Whisper speech recognition, and Dex dashboard authentication.
Supports linux/amd64 and linux/arm64.

## Publishing

The **Build** workflow builds and tests pull requests without publishing,
and smoke-tests the release verifier installation with read-only permissions.
The **Build and push** workflow publishes after changes to the Dockerfile,
build script, build context rules, or publishing workflows are merged into main.
It can also be run manually from main.

After the first publish, set the package visibility to **Public** in GitHub Packages.
Images are published as `ghcr.io/eeekcct/hermes-agent-image:sha-<commit SHA>` and `latest`.
Use a commit SHA tag or image digest for deployments.

Published images include BuildKit-generated SPDX SBOMs for both architectures.
Build and release are managed by `.github/workflows/_image.yml`, a reusable
workflow with no caller-supplied build commands, image digests, or runner inputs.
It follows GitHub's [SLSA v1 Build Level 3 guidance](https://docs.github.com/en/actions/how-tos/secure-your-work/use-artifact-attestations/increase-security-rating).

- `_build.yml` runs Dockerfile builds and runtime smoke tests on fresh
  GitHub-hosted amd64/arm64 VMs. These jobs have no OIDC or attestation permission.
- Release builds do not import or export persistent Actions build caches.
  The publish export reuses only that job's own BuildKit cache after its test.
  Pull requests use a separate `pr-image-*` cache and read-only token permissions.
- `_image.yml` assembles the index using the two image index digests returned
  by this run, preserving their SBOMs. Mutable architecture tags are not inputs.
- A fresh signing VM, without source checkout or application/test execution,
  uses GitHub's official `actions/attest` to sign the final index digest and
  publish provenance to GitHub and GHCR.
- A separate read-only verification VM runs `gh attestation verify` to check
  the index digest, reusable signer workflow, signer/source commit, main ref,
  and hosted runner. It has no OIDC, attestation-write, or package-write permission.
- The same VM checks the verified bundle with the new
  [SLSA Verifier](https://github.com/slsa-framework/verifier), requiring signatures,
  the expected signer, source repository, main branch, and image digest, with
  the reviewed `_image.yml` workflow explicitly trusted as the builder.
  The verifier version and SHA-256 are pinned in `_image.yml`.
  The SHA-pinned official
  [`slsa-framework/actions/install/verifier`](https://github.com/slsa-framework/actions/tree/v0.2.0/install/verifier)
  action installs the CLI and verifies its release provenance. An additional
  checksum check retains the exact binary pin before the image policy check.
  Verification remains in named workflow steps without project script files
  or a source checkout.
- Only after both verifiers succeed does a separate promotion job update `latest`.
  The Actions summary includes the image digest, source commit, level, and check results.

The signed subject is the multi-platform index, whose immutable descriptors
bind the amd64/arm64 images and SBOMs. It is not a separate signature for every
base image or dependency. Architecture/commit tags can exist if a later
attestation or verification step fails; `latest` is promoted only on success.
Pull request builds never invoke the signing workflow.
The overall exit status gates promotion, including when a failed verifier still
prints `SLSA Level: 3`. The workflow never accepts a numeric level or a `PASS`
string by itself.

### Verify a released image

Authenticate with `gh auth login` and `docker login ghcr.io`. Use the index
digest from the release and a commit you have independently reviewed and trust:

```sh
IMAGE=ghcr.io/eeekcct/hermes-agent-image
DIGEST='sha256:<released-index-digest>'
TRUSTED_COMMIT='<reviewed-40-character-commit>'

gh attestation verify "oci://$IMAGE@$DIGEST" \
  --repo eeekcct/hermes-agent-image \
  --signer-workflow eeekcct/hermes-agent-image/.github/workflows/_image.yml \
  --signer-digest "$TRUSTED_COMMIT" \
  --source-digest "$TRUSTED_COMMIT" \
  --source-ref refs/heads/main \
  --deny-self-hosted-runners
```

Replace the placeholder values before running. To verify the attestation bundle
stored in GHCR instead of retrieving it from GitHub, add `--bundle-from-oci`.
Do not derive `TRUSTED_COMMIT` solely from an untrusted attestation. Workflow
changes must be reviewed: the local reusable workflow is versioned with the
source commit, and verification pins that version. Pin deployments by digest.

Inspect the SBOM inventory with Docker Buildx:

```sh
docker buildx imagetools inspect ghcr.io/eeekcct/hermes-agent-image:latest \
  --format '{{json .SBOM}}'
```

This is a configuration targeting SLSA Build Level 3, not an independent
certification. The verifier's level is a policy result based on trusting the
reviewed reusable workflow; it is not an independent audit of builder isolation.
SLSA assesses the build
process and provenance integrity; it does not guarantee vulnerability-free
application code or dependencies. The SBOM is BuildKit metadata, not a
GitHub-signed SBOM attestation, and no vulnerability scan is added here.

## Usage

```sh
docker run -it --rm \
  -v hermes-data:/opt/data \
  ghcr.io/eeekcct/hermes-agent-image:latest setup
```

```sh
docker run -d --name hermes \
  -v hermes-data:/opt/data \
  ghcr.io/eeekcct/hermes-agent-image:latest gateway run
```

See the [official Hermes documentation](https://hermes-agent.nousresearch.com/docs/user-guide/docker) for configuration and authentication.

The [Dex dashboard auth plugin](https://github.com/eeekcct/hermes-dex-auth-plugin) is bundled at the commit pinned in the Dockerfile.
Configure `dashboard.oauth.dex` in your Hermes configuration to activate it.
For a confidential Dex client, supply `HERMES_DEX_CLIENT_SECRET` at runtime.

Advanced Delegation's runtime and skill are bundled at the reviewed Hermes catalog pin.
The dashboard preset API is deliberately not bundled; use declarative configuration
for a GitOps deployment. The runtime is opt-in:
add `advanced-delegation` to `plugins.enabled` and set up the desired
`delegation.backend` and `delegation.backends` in the deployed configuration.
Do not select `model_map` on an older image that lacks the plugin.

Whisper model files are downloaded on first use and are not bundled in the image.

Bot Screen uses the upstream `-desktop` base (TigerVNC/Xfce). The image
also stages the Linux `cua-driver` from upstream's PM lock in `/opt/hermes/tools`,
outside the `/opt/data` volume. Screen startup and Computer Use remain runtime opt-ins;
this image does not expose a VNC port.

Blender is pinned to the upstream Linux 5.3.0 build on amd64 and Debian
testing's 5.2.3 package on arm64 (no upstream Linux arm64 5.3 binary).
The arm64 build temporarily enables Debian testing to resolve the pinned
Blender package and dependencies; do not use this image as a stable Debian base.
For script-driven
model generation and rendering, use `blender --background --factory-startup
--disable-autoexec --python-exit-code 1 --python /path/to/build.py` inside the
container. No display, Bot Screen, or MCP server is necessary. CI tests scene
creation, save/reopen, and a small CPU render as the runtime user.

### Blender Lab MCP (opt-in)

The image includes the pinned Blender Lab 1.0.3 server and extension ZIP.
The gateway does not start Blender or enable the tools by default. In a trusted
profile, install the extension once as the runtime user, then start a session:

```sh
blender --background --online-mode --command extension install-file \
  /opt/blender-mcp/mcp-1.0.3.zip --repo user_default --enable
blender --background --online-mode --command blender_mcp --port 9876
```

Add to the profile's Hermes config (GitOps values for a managed deployment):

```yaml
mcp_servers:
  blender:
    command: /usr/local/bin/blender-mcp
    args: [--transport, stdio]
    env:
      BLENDER_MCP_HOST: 127.0.0.1
      BLENDER_MCP_PORT: "9876"
    sampling:
      enabled: false
```

Use the same private Blender user directory for both Blender commands. For
example, set `BLENDER_USER_RESOURCES` to a dedicated directory on the data
volume. Keep the bridge on loopback and never publish port 9876: the MCP tools
can execute Python as the Blender user. Do not enable this on an untrusted or
shared profile. The CI fixture calls `get_objects_summary` against a real
headless test scene; a headless session does not provide viewport screenshots.

## Building locally

```sh
docker buildx build --load -t hermes-agent-image:local .
docker run --rm -i --user 10000:10000 \
  -e HOME=/tmp/hermes-image-check -e HERMES_HOME=/tmp/hermes-image-check \
  --entrypoint /bin/sh hermes-agent-image:local -s < scripts/smoke-test.sh
```

When upgrading Hermes, update the base image and digest in the Dockerfile and
check `scripts/build-dependencies.sh` against the new upstream Dockerfile.
Renovate is configured in `renovate.json5`. It proposes updates to the base image,
GitHub Actions, GitHub CLI versions and checksums for both architectures, and the
SLSA Verifier version and binary checksum in both workflows. The verifier pairs
are updated together in a separate PR group from GitHub CLI and GitHub Actions.

When reviewing SLSA Verifier updates, check the official release and the paired
version and SHA-256 changes in `.github/workflows/_image.yml` and the
`.github/workflows/build.yml` installer smoke test. Keep each pair adjacent for
Renovate, and preserve the existing `gh` certificate checks and fail-closed
verifier exit-status checks.
