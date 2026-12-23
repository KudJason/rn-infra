#!/usr/bin/env bash
# import-on-dev-vm.sh <archive.tar> — load the one-shot image on rn-rs-dev-vm.
# Run ON rn-rs-dev-vm (the k3s target) after streaming the archive in.
# Uses containerd import (k3s) so NO registry and NO new PAT are needed:
# the kubelet pulls by the exact name:tag we tag locally, and the digest
# reported by containerd is what deploy.sh pins.
# Steps: verify archive sha -> ctr import -> tag as ghcr.io/kudjason/rn-rs:<tag>
# -> report the containerd digest for deploy.sh.
set -euo pipefail

ARCHIVE="${1:-}"
[ -n "${ARCHIVE}" ] && [ -f "${ARCHIVE}" ] || { echo "usage: $0 <archive.tar>" >&2; exit 2; }
TAG_HINT="${2:-}"
case "${ARCHIVE}" in
  rn-rs-*.tar) TAG_HINT="${TAG_HINT:-$(printf '%s' "$(basename "${ARCHIVE}")" | sed -n 's/^rn-rs-\([0-9a-f]\{7\}\).*/\1/p')}" ;;
esac
IMAGE="ghcr.io/kudjason/rn-rs"
TAG="${TAG_HINT:-latest}"

die() { echo "[import] ERROR: $*" >&2; exit 1; }
step() { printf '\n=== [import] %s ===\n' "$*"; }

command -v ctr >/dev/null 2>&1 || die "ctr not found (k3s containerd socket expected at /run/k3s/containerd/containerd.sock)"
SOCK="${K3S_CONTAINERD_SOCK:-/run/k3s/containerd/containerd.sock}"
[ -S "${SOCK}" ] || die "k3s containerd socket missing: ${SOCK}"

step "verify archive checksum"
if [ -f "${ARCHIVE}.sha256" ]; then
  expected="$(awk '{print $1}' "${ARCHIVE}.sha256" | sed 's/^sha256://')"
  actual="$(sha256sum "${ARCHIVE}" | awk '{print $1}')"
  [ "${expected}" = "${actual}" ] || die "archive sha256 mismatch (expected ${expected}, got ${actual})"
  echo "archive sha256 ok: sha256:${actual}"
else
  echo "note: no .sha256 sidecar; continuing without checksum verification"
fi

step "import into k3s containerd"
sudo ctr -a "${SOCK}" -n k8s.io images import "${ARCHIVE}" \
  || ctr -a "${SOCK}" -n k8s.io images import "${ARCHIVE}" \
  || die "ctr import failed"

step "tag as ${IMAGE}:${TAG}"
# docker save preserves the original name:tag; re-tag defensively.
sudo ctr -a "${SOCK}" -n k8s.io images tag "${IMAGE}:${TAG}" "${IMAGE}:${TAG}" >/dev/null 2>&1 || true
sudo ctr -a "${SOCK}" -n k8s.io images ls | grep "${IMAGE}" | sed 's/^/[import] /' || true

step "digest for deploy.sh"
DIGEST="$(sudo ctr -a "${SOCK}" -n k8s.io images ls -q | grep "^${IMAGE}:${TAG}@" | head -n1 | sed 's/.*@//' || true)"
if [ -z "${DIGEST}" ]; then
  # Fallback: inspect the image record for its digest field.
  DIGEST="$(sudo ctr -a "${SOCK}" -n k8s.io images ls --plain | awk -v img="${IMAGE}:${TAG}" '$1==img {print $3; exit}' || true)"
fi
[ -n "${DIGEST}" ] || die "could not resolve containerd digest for ${IMAGE}:${TAG}"
echo "IMAGE_DIGEST=${DIGEST}"
echo "deploy: bash deploy/dev/deploy.sh ${DIGEST}"
step "done (no registry, no PAT)"
