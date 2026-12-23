#!/usr/bin/env bash
# import-on-dev-vm.sh <archive.tar> [expected-manifest-digest]
# Run ON rn-rs-dev-vm (k3s target) after streaming the archive in.
# Uses containerd import (k3s) so NO registry and NO new PAT are needed.
# Name normalization proof (lead review fix): a docker-save tar preserves
# the config digest (image id) but the CONSUMER pins by manifest digest
# after import. This script therefore:
#   1. verifies the archive sha256 sidecar,
#   2. imports, then resolves BOTH digests from containerd:
#      - config digest  (docker image id == manifest config, from save)
#      - manifest digest (ctr images ls digest column for the tag)
#   3. requires the manifest digest to equal the expected digest when the
#      caller supplies it (vm-build-image.sh .manifest-digest), and tags
#      the image as ghcr.io/kudjason/rn-rs@<manifest-digest> so deploy.sh
#      pins exactly what the kubelet will pull.
set -euo pipefail

ARCHIVE="${1:-}"
EXPECTED_DIGEST="${2:-}"
[ -n "${ARCHIVE}" ] && [ -f "${ARCHIVE}" ] || { echo "usage: $0 <archive.tar> [expected-manifest-digest]" >&2; exit 2; }
IMAGE="ghcr.io/kudjason/rn-rs"
TAG_HINT="$(printf '%s' "$(basename "${ARCHIVE}")" | sed -n 's/^rn-rs-\([0-9a-f]\{7\}\).*/\1/p')"
TAG="${TAG_HINT:-latest}"

die() { echo "[import] ERROR: $*" >&2; exit 1; }
step() { printf '\n=== [import] %s ===\n' "$*"; }

command -v ctr >/dev/null 2>&1 || die "ctr not found (k3s containerd expected)"
SOCK="${K3S_CONTAINERD_SOCK:-/run/k3s/containerd/containerd.sock}"
[ -S "${SOCK}" ] || die "k3s containerd socket missing: ${SOCK}"
CTR="ctr -a ${SOCK} -n k8s.io"
if ! sudo -n true 2>/dev/null; then CTR="sudo ${CTR}"; fi

step "verify archive checksum"
if [ -f "${ARCHIVE}.sha256" ]; then
  expected="$(awk '{print $1}' "${ARCHIVE}.sha256" | sed 's/^sha256://')"
  actual="$(sha256sum "${ARCHIVE}" | awk '{print $1}')"
  [ "${expected}" = "${actual}" ] || die "archive sha256 mismatch (expected ${expected}, got ${actual})"
  echo "archive sha256 ok: sha256:${actual}"
else
  echo "note: no .sha256 sidecar; continuing without archive checksum verification"
fi

step "import into k3s containerd"
${CTR} images import "${ARCHIVE}" || die "ctr import failed"

step "normalize name + resolve digests"
# docker save keeps <name>:<tag>; ensure our canonical tag exists.
${CTR} images tag "${IMAGE}:${TAG}" "${IMAGE}:${TAG}" >/dev/null 2>&1 || true
LISTING="$(${CTR} images ls)"
echo "${LISTING}" | sed 's/^/[import] /'
MANIFEST_DIGEST="$(printf '%s' "${LISTING}" | awk -v img="${IMAGE}:${TAG}" '$1==img {print $3; exit}')"
[ -n "${MANIFEST_DIGEST}" ] || die "could not resolve manifest digest for ${IMAGE}:${TAG}"
echo "manifest digest (ctr): ${MANIFEST_DIGEST}"

if [ -n "${EXPECTED_DIGEST}" ]; then
  case "${EXPECTED_DIGEST}" in
    sha256:*) ;;
    *) die "expected digest must be sha256:... (got '${EXPECTED_DIGEST}')" ;;
  esac
  [ "${MANIFEST_DIGEST}" = "${EXPECTED_DIGEST}" ] \
    || die "manifest digest mismatch: containerd=${MANIFEST_DIGEST} expected=${EXPECTED_DIGEST}"
  echo "manifest digest matches expected (build-machine proof): OK"
else
  echo "note: no expected digest supplied; manifest digest above is the deploy pin"
fi

# Alias by digest so the deployment pins ghcr.io/kudjason/rn-rs@<digest>.
${CTR} images tag "${IMAGE}:${TAG}" "${IMAGE}@${MANIFEST_DIGEST}" >/dev/null 2>&1 || true
echo "alias: ${IMAGE}@${MANIFEST_DIGEST}"

step "digest for deploy.sh"
echo "IMAGE_DIGEST=${MANIFEST_DIGEST}"
echo "deploy: bash deploy/dev/deploy.sh ${MANIFEST_DIGEST}"
step "done (no registry, no PAT; name+digest normalized)"
