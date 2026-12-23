#!/usr/bin/env bash
# vm-build-image.sh — one-shot Rust image build ON the ephemeral VM.
# Run on the VM after the lead streams sources in (see runbook):
#   bash scripts/vm-build-image.sh <pinned-rust-sha>
# Expects in /opt/rn-rs-build:
#   src/          git archive of KudJason/ruralneighbour-rs @ <sha> (extracted)
#   geofences/    the three JSON files from ruralneighbour-k8s @ PY_GEO_SHA
#   Dockerfile    from the same pinned checkout (ci context)
# Mirrors ci/Jenkinsfile.build exactly (fmt/clippy/test/release/claim test),
# minus NAS scratch and GHCR push: docker save produces the OCI archive.
# Output: /opt/rn-rs-build/rn-rs-<7sha>.tar + .digest + compile.log
set -euo pipefail
set -o pipefail

GIT_SHA="${1:-}"
case "${GIT_SHA}" in
  ????????????????????????????????????????) ;;
  *) echo "error: GIT_SHA must be a full 40-char SHA (got '${GIT_SHA}')" >&2; exit 2 ;;
esac
printf '%s' "${GIT_SHA}" | grep -Eq '^[0-9a-f]{40}$' \
  || { echo "error: GIT_SHA must be lowercase hex" >&2; exit 2; }

ROOT="${RN_BUILD_ROOT:-/opt/rn-rs-build}"
SRC="${ROOT}/src"
CARGO_HOME_DIR="${ROOT}/.cargo-home"
CARGO_TMP="${ROOT}/.cargo-tmp"
TARGET_DIR="${ROOT}/target"
OUT_DIR="${ROOT}/out"
LOG="${ROOT}/compile.log"
IMAGE="ghcr.io/kudjason/rn-rs"
TAG_SHORT="$(printf '%s' "${GIT_SHA}" | cut -c1-7)"
RUST_IMAGE="rust:1.99.1-bookworm"
TARGET_TRIPLE="x86_64-unknown-linux-gnu"

die() { echo "[vm-build] ERROR: $*" >&2; exit 1; }
step() { printf '\n=== [vm-build] %s ===\n' "$*"; }

[ -f "${SRC}/Cargo.toml" ] || die "missing ${SRC}/Cargo.toml (stream the pinned archive first)"
[ -f "${SRC}/Dockerfile" ] || die "missing ${SRC}/Dockerfile"
grep -Eq '1\.99\.1' "${SRC}/rust-toolchain.toml" \
  || die "rust-toolchain.toml does not pin 1.99.1"
for f in county_geofences.json county_geofences_simplified.json urban_areas_50k_plus.json; do
  [ -s "${ROOT}/geofences/${f}" ] || die "missing geofence file: geofences/${f} (stream pinned Python files first)"
done
command -v docker >/dev/null 2>&1 || die "docker is required (startup-script installs it)"

mkdir -p "${CARGO_HOME_DIR}" "${CARGO_TMP}" "${TARGET_DIR}" "${OUT_DIR}" "${ROOT}/.docker-context/geofences"

# Claim-path parser (same logic as Jenkinsfile.build).
cat > "${ROOT}/parse-claim-path.py" <<'PYEOF'
import json, sys
for line in sys.stdin:
    try:
        m = json.loads(line)
    except Exception:
        continue
    if m.get("reason") == "compiler-artifact" and m.get("test") and m.get("executable"):
        print(m["executable"])
PYEOF

step "pull rust toolchain image ${RUST_IMAGE}"
docker image inspect "${RUST_IMAGE}" >/dev/null 2>&1 || docker pull "${RUST_IMAGE}"

step "compile + fmt/clippy/unit tests + release + claim test (tee compile.log)"
docker run --rm \
  -v "${SRC}:/src:ro" \
  -v "${OUT_DIR}:/scratch" \
  -v "${CARGO_HOME_DIR}:/cargo-home" \
  -v "${CARGO_TMP}:/cargo-tmp" \
  -v "${TARGET_DIR}:/work-target" \
  -v "${ROOT}/parse-claim-path.py:/tmp/parse.py:ro" \
  -e CARGO_TARGET_DIR=/work-target \
  -e TMPDIR=/cargo-tmp \
  -e CARGO_HOME=/cargo-home \
  -e RUSTFLAGS="" \
  --workdir /src \
  "${RUST_IMAGE}" bash -ec '
    set -eu
    rustc --version
    cargo --version
    rustup target add x86_64-unknown-linux-gnu 2>/dev/null || true
    cargo fmt --check
    cargo clippy --workspace --all-targets -- -D warnings
    cargo test --workspace
    cargo build --release --workspace --target x86_64-unknown-linux-gnu
    echo "compiled binaries:"
    ls -lh /work-target/x86_64-unknown-linux-gnu/release/ | sed "s/^/bin: /"
    mkdir -p /scratch/out
    cargo test -p rn-jobs --release --target x86_64-unknown-linux-gnu --no-run --message-format=json 2>/dev/null \
      | python3 /tmp/parse.py > /scratch/out/claim-it-path.txt
    test -s /scratch/out/claim-it-path.txt || { echo "ERROR claim test executable path not found in cargo JSON output"; exit 1; }
    claim_bin="$(head -n1 /scratch/out/claim-it-path.txt)"
    echo "claim test binary: ${claim_bin}"
    cp "${claim_bin}" /scratch/out/rn-jobs-claim-it
    chmod 0755 /scratch/out/rn-jobs-claim-it
    ls -lh /scratch/out/rn-jobs-claim-it
  ' 2>&1 | tee "${LOG}"
docker_status=${PIPESTATUS[0]}
echo "container exit status: ${docker_status}"
[ "${docker_status}" = "0" ] || die "compile container failed status=${docker_status} (see ${LOG})"

step "assemble runtime context"
CTX="${ROOT}/.docker-context"
cp "${SRC}/Dockerfile" "${CTX}/Dockerfile"
for bin in rn-requests rn-core rn-notify rn-payments rn-worker; do
  src_bin="${TARGET_DIR}/${TARGET_TRIPLE}/release/${bin}"
  [ -x "${src_bin}" ] || die "expected binary missing: ${src_bin}"
  file "${src_bin}" | sed 's/^/[vm-build] /'
  cp "${src_bin}" "${CTX}/${bin}"
  chmod 0755 "${CTX}/${bin}"
done
[ -x "${OUT_DIR}/out/rn-jobs-claim-it" ] || die "rn-jobs-claim-it missing (compile step did not produce it)"
cp "${OUT_DIR}/out/rn-jobs-claim-it" "${CTX}/rn-jobs-claim-it"
chmod 0755 "${CTX}/rn-jobs-claim-it"
cp "${ROOT}/geofences/"* "${CTX}/geofences/"
ls -lh "${CTX}" | sed 's/^/[vm-build] ctx: /'
for bin in rn-requests rn-core rn-notify rn-payments rn-worker rn-jobs-claim-it; do
  out="$(file -b "${CTX}/${bin}")"
  echo "${bin}: ${out}"
  case "${out}" in
    *x86-64*) ;;
    *) die "${bin} is not x86-64: ${out}" ;;
  esac
done

step "build image ${IMAGE}:${TAG_SHORT}"
docker build \
  --label "org.opencontainers.image.revision=${GIT_SHA}" \
  --build-arg REVISION="${GIT_SHA}" \
  -t "${IMAGE}:${TAG_SHORT}" \
  "${CTX}"

step "export archive (no registry push; no PAT involved)"
ARCHIVE="${ROOT}/rn-rs-${TAG_SHORT}.tar"
docker save -o "${ARCHIVE}" "${IMAGE}:${TAG_SHORT}"
LOCAL_ID="$(docker images --no-trunc --format '{{.ID}}' "${IMAGE}:${TAG_SHORT}")"
echo "local image id: ${LOCAL_ID}"
printf '%s\n' "${LOCAL_ID}" > "${ROOT}/rn-rs-${TAG_SHORT}.id"
sha256="$(sha256sum "${ARCHIVE}" | awk '{print $1}')"
printf 'sha256:%s\n' "${sha256}" > "${ROOT}/rn-rs-${TAG_SHORT}.tar.sha256"
echo "archive: ${ARCHIVE} ($(du -h "${ARCHIVE}" | awk '{print $1}'))"
echo "archive sha256: sha256:${sha256}"
echo "image: ${IMAGE}:${TAG_SHORT} (rev ${GIT_SHA})"
step "done: stream ${ARCHIVE} back over SSH; import on rn-rs-dev-vm via scripts/import-on-dev-vm.sh"
