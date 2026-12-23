#!/usr/bin/env bash
# import-on-dev-vm.sh <archive.tar> <expected-config-digest>
# Run ON rn-rs-dev-vm (k3s target). No registry, no PAT.
# Digest discipline (lead review): docker's image .Id is the CONFIG digest,
# NOT the manifest digest. The build machine therefore supplies the CONFIG
# digest (rn-rs-<tag>.config-digest). After `ctr images import` this script:
#   1. MANDATORILY verifies the archive sha256 sidecar (absent = failure),
#   2. resolves the imported image's manifest via `k3s ctr images ls`,
#   3. fetches the manifest blob with `k3s ctr content get` and requires
#      .config.digest == expected config digest (content-address proof),
#   4. verified CRI alias = ghcr.io/kudjason/rn-rs@<real-manifest-digest>,
#      which is what deploy.sh must pin.
# All ctr invocations go through `sudo k3s ctr` (k3s containerd namespace).
set -euo pipefail

ARCHIVE="${1:-}"
EXPECTED_CONFIG="${2:-}"
[ -n "${ARCHIVE}" ] && [ -f "${ARCHIVE}" ] || { echo "usage: $0 <archive.tar> <expected-config-digest>" >&2; exit 2; }
[ -n "${EXPECTED_CONFIG}" ] || { echo "usage: $0 <archive.tar> <expected-config-digest> (from rn-rs-<tag>.config-digest)" >&2; exit 2; }
case "${EXPECTED_CONFIG}" in
  sha256:*) ;;
  *) echo "error: expected config digest must be sha256:... (got '${EXPECTED_CONFIG}')" >&2; exit 2 ;;
esac
IMAGE="ghcr.io/kudjason/rn-rs"
TAG="$(printf '%s' "$(basename "${ARCHIVE}")" | sed -n 's/^rn-rs-\([0-9a-f]\{7\}\).*/\1/p')"
[ -n "${TAG}" ] || TAG="latest"

die() { echo "[import] ERROR: $*" >&2; exit 1; }
step() { printf '\n=== [import] %s ===\n' "$*"; }

command -v k3s >/dev/null 2>&1 || die "k3s not found on this VM (expected rn-rs-dev-vm)"

step "mandatory archive sha256 verification"
SIDECAR="${ARCHIVE}.sha256"
[ -f "${SIDECAR}" ] || die "missing mandatory sidecar ${SIDECAR} (stream it with the archive)"
expected_archive="$(awk '{print $1}' "${SIDECAR}" | sed 's/^sha256://')"
actual_archive="$(sha256sum "${ARCHIVE}" | awk '{print $1}')"
[ "${expected_archive}" = "${actual_archive}" ] \
  || die "archive sha256 mismatch (expected ${expected_archive}, got ${actual_archive})"
echo "archive sha256 ok: sha256:${actual_archive}"

step "import into k3s containerd (sudo k3s ctr)"
sudo k3s ctr images import "${ARCHIVE}" || die "k3s ctr images import failed"

step "resolve imported manifest (sudo k3s ctr images ls)"
LISTING="$(sudo k3s ctr images ls)"
echo "${LISTING}" | sed 's/^/[import] /'
MANIFEST_DIGEST="$(printf '%s' "${LISTING}" | awk -v img="${IMAGE}:${TAG}" '$1==img {print $3; exit}')"
# Fallback: any line for this repo+tag (column drift across k3s versions).
if [ -z "${MANIFEST_DIGEST}" ]; then
  MANIFEST_DIGEST="$(printf '%s' "${LISTING}" | grep "^${IMAGE}:${TAG} " | awk '{print $3; exit}')"
fi
[ -n "${MANIFEST_DIGEST}" ] || die "could not resolve manifest digest for ${IMAGE}:${TAG} via k3s ctr images ls"
case "${MANIFEST_DIGEST}" in
  sha256:*) ;;
  *) die "resolved digest is not sha256:... (${MANIFEST_DIGEST})" ;;
esac
echo "real manifest digest: ${MANIFEST_DIGEST}"

step "content-address proof: manifest .config.digest == expected config digest"
# Fetch the manifest blob and read .config.digest. `k3s ctr content get`
# (via sudo) is the authority; the kubelet/CRI sees exactly this blob.
MANIFEST_JSON="$(sudo k3s ctr content get "${MANIFEST_DIGEST}" 2>/dev/null)" \
  || die "sudo k3s ctr content get ${MANIFEST_DIGEST} failed"
IMPORTED_CONFIG="$(printf '%s' "${MANIFEST_JSON}" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print("")
    sys.exit(0)
cfg = (d.get("config") or {}).get("digest", "")
print(cfg)
')"
[ -n "${IMPORTED_CONFIG}" ] || die "manifest ${MANIFEST_DIGEST} has no .config.digest (not an OCI image manifest?)"
echo "imported .config.digest: ${IMPORTED_CONFIG}"
echo "expected config digest:  ${EXPECTED_CONFIG}"
[ "${IMPORTED_CONFIG}" = "${EXPECTED_CONFIG}" ] \
  || die "config digest mismatch: imported=${IMPORTED_CONFIG} expected=${EXPECTED_CONFIG}"
echo "config digest proof: OK (.config.digest matches build machine)"

step "verified CRI alias by real manifest digest"
sudo k3s ctr images tag "${IMAGE}:${TAG}" "${IMAGE}@${MANIFEST_DIGEST}" >/dev/null 2>&1 || true
echo "alias: ${IMAGE}@${MANIFEST_DIGEST}"
sudo k3s ctr images ls | grep "${IMAGE}" | sed 's/^/[import] /' || true

step "digest for deploy.sh (real manifest digest)"
echo "IMAGE_DIGEST=${MANIFEST_DIGEST}"
echo "deploy: bash deploy/dev/deploy.sh ${MANIFEST_DIGEST}"
step "done (archive hash + config proof + manifest alias; no registry, no PAT)"
