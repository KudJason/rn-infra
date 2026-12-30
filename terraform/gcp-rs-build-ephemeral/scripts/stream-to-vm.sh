#!/usr/bin/env bash
# stream-to-vm.sh — run on the OPERATOR machine (lead). Streams pinned
# sources to the ephemeral build VM over the authenticated gcloud SSH
# channel. No GitHub token is used on the VM; the archive is produced
# locally from the pinned git objects.
# Usage:
#   bash scripts/stream-to-vm.sh <pinned-rust-sha> <vm-name> <zone>
# Example:
#   bash scripts/stream-to-vm.sh 6fe31007825cbdf56156d75f074f1a5c1578a13d rn-rs-build-ephemeral us-central1-b
set -euo pipefail

GIT_SHA="${1:-}"
VM_NAME="${2:-rn-rs-build-ephemeral}"
ZONE="${3:-us-central1-b}"
PROJECT="${GCP_PROJECT:-rural-neighbor-1}"
PY_GEO_SHA="2d918e8c70610df038ab4dac9d3210c57672aafb"
RS_REPO="${RS_REPO:-/Users/jasonjia/dsh-workspace/ruralneighbour/ruralneighbour-rs-deploy}"
PY_REPO="${PY_REPO:-/Users/jasonjia/dsh-workspace/ruralneighbour/ms-backend}"

die() { echo "[stream] ERROR: $*" >&2; exit 1; }
step() { printf '\n=== [stream] %s ===\n' "$*"; }

case "${GIT_SHA}" in
  ????????????????????????????????????????) ;;
  *) die "GIT_SHA must be a full 40-char SHA (got '${GIT_SHA}')" ;;
esac
# Worktrees have .git as a FILE (gitdir pointer), not a directory.
# Resolve the common dir via git itself instead of testing ${RS_REPO}/.git.
RS_COMMON="$(git -C "${RS_REPO}" rev-parse --git-common-dir 2>/dev/null)" \
  || die "RS_REPO is not inside a git worktree: ${RS_REPO}"
[ -n "${RS_COMMON}" ] || die "git-common-dir empty for ${RS_REPO}"
command -v gcloud >/dev/null 2>&1 || die "gcloud is required on the operator machine"

step "verify pinned SHA exists locally (no network needed)"
git -C "${RS_REPO}" cat-file -e "${GIT_SHA}^{commit}" || die "SHA ${GIT_SHA} not in ${RS_REPO}"

step "create VM workspace"
gcloud compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT}" --command \
  "sudo install -d -m 0755 /opt/rn-rs-build/src /opt/rn-rs-build/geofences /opt/rn-rs-build/out"

step "stream Rust archive @ ${GIT_SHA}"
git -C "${RS_REPO}" archive --format=tar "${GIT_SHA}" \
  | gcloud compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT}" --command \
      "sudo tar -x -C /opt/rn-rs-build/src"

step "stream geofences @ ${PY_GEO_SHA} from PINNED COMMIT objects (not the working tree)"
# PY_REPO may itself be a worktree; read blobs at the pinned SHA so a dirty
# or moved working tree cannot silently change the dataset.
git -C "${PY_REPO}" cat-file -e "${PY_GEO_SHA}^{commit}" \
  || die "PY_GEO_SHA ${PY_GEO_SHA} not in ${PY_REPO} (fetch the pinned commit first)"
for f in county_geofences.json county_geofences_simplified.json urban_areas_50k_plus.json; do
  path="services/location-service/app/data/geofences/${f}"
  git -C "${PY_REPO}" cat-file -e "${PY_GEO_SHA}:${path}" \
    || die "geofence blob missing at pinned SHA: ${path}"
  git -C "${PY_REPO}" show "${PY_GEO_SHA}:${path}" \
    | gcloud compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT}" --command \
        "sudo tee /opt/rn-rs-build/geofences/${f} >/dev/null"
  echo "streamed ${f} from ${PY_GEO_SHA}:${path}"
done

step "stream build helper scripts"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
gcloud compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT}" --command \
  "sudo install -d -m 0755 /opt/rn-rs-build/scripts"
for s in vm-build-image.sh import-on-dev-vm.sh jenkins-loopback.sh stream-to-vm.sh; do
  gcloud compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT}" --command \
    "sudo tee /opt/rn-rs-build/scripts/${s} >/dev/null" < "${HERE}/${s}"
  gcloud compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT}" --command \
    "sudo chmod +x /opt/rn-rs-build/scripts/${s}"
done

step "done: build on the VM with:"
echo "  gcloud compute ssh ${VM_NAME} --zone=${ZONE} --project=${PROJECT} --command 'sudo bash /opt/rn-rs-build/scripts/vm-build-image.sh ${GIT_SHA}'"
