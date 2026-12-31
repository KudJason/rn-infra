
# --- Declarative bootstrap tail (appended when bootstrap_enabled) ---
# Runs as root from startup-script on THIS VM only. Downloads the
# pinned assets archive from the dedicated bootstrap bucket via the
# VM service account, verifies SHA-256, extracts, and runs
# deploy-prod.sh with the pinned image digest. Writes only
# non-sensitive status to the serial console and to
# gs://<bootstrap-bucket>/status/<asset-sha>.txt. Never prints or
# stores secret values; deploy-prod.sh reads dedicated rs-prod-*
# keys itself via the VM SA. Idempotent: a stamp file matching the
# pinned asset+image pair skips re-deploy on later boots.
BOOTSTRAP_ENABLED="__BOOTSTRAP_ENABLED__"
BOOTSTRAP_BUCKET="__BOOTSTRAP_BUCKET__"
BOOTSTRAP_ASSET_SHA="__BOOTSTRAP_ASSET_SHA__"
BOOTSTRAP_IMAGE_SHA="__BOOTSTRAP_IMAGE_SHA__"
BOOTSTRAP_IMAGE_DIGEST="__BOOTSTRAP_IMAGE_DIGEST__"
BOOTSTRAP_ARCHIVE_SHA256="__BOOTSTRAP_ARCHIVE_SHA256__"
BOOTSTRAP_PROJECT="__BOOTSTRAP_PROJECT__"
BOOTSTRAP_STAMP="/data/.rn-rs-prod-bootstrap-stamp"

boot_status() {
  # $1 phase  $2 detail (non-sensitive only; never secrets/tokens)
  printf 'BOOTSTRAP_STATUS phase=%s detail=%s asset=%s image_sha=%s boot=%s host=%s\n' \
    "$1" "$2" "${BOOTSTRAP_ASSET_SHA}" "${BOOTSTRAP_IMAGE_SHA}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(hostname)" \
    | tee -a /var/log/rn-rs-prod-bootstrap.log
}

if [ "${BOOTSTRAP_ENABLED}" != "true" ]; then
  boot_status "skipped" "bootstrap_enabled=false infra-only"
else
  boot_status "start" "enabled"
  # Hostname guard: this tail must never run on any other VM.
  if [ "$(hostname)" != "rn-rs-prod-vm" ]; then
    boot_status "failed" "hostname-guard"
    echo "BOOTSTRAP_FATAL hostname mismatch; refusing" >&2
  else
    WANT_STAMP="${BOOTSTRAP_ASSET_SHA} ${BOOTSTRAP_IMAGE_SHA} ${BOOTSTRAP_IMAGE_DIGEST}"
    if [ -r "${BOOTSTRAP_STAMP}" ] && [ "$(cat "${BOOTSTRAP_STAMP}")" = "${WANT_STAMP}" ]; then
      boot_status "skipped" "stamp-matches-noop"
    else
      set +e
      ARCHIVE="/tmp/assets-${BOOTSTRAP_ASSET_SHA}.tar.gz"
      EXTRACT_DIR="/opt/ruralneighbour-rs-bootstrap"
      mkdir -p "${EXTRACT_DIR}"
      if ! command -v gcloud >/dev/null 2>&1; then
        # google-cloud-sdk is not on vanilla Debian; use curl + metadata token.
        boot_status "fetch" "gcloud-absent-using-metadata-token"
        META_TOKEN="$(curl -fs -H 'Metadata-Flavor: Google' 'http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token' \
          | python3 -c 'import json,sys; print(json.load(sys.stdin).get("access_token",""))')"
        if [ -z "${META_TOKEN}" ]; then
          boot_status "failed" "metadata-token-empty"
        else
          curl -fs -H "Authorization: Bearer ${META_TOKEN}" -o "${ARCHIVE}" \
            "https://storage.googleapis.com/storage/v1/b/${BOOTSTRAP_BUCKET}/o/assets-${BOOTSTRAP_ASSET_SHA}.tar.gz?alt=media" \
            && boot_status "fetch" "archive-downloaded"
          unset META_TOKEN
        fi
      else
        gcloud storage cp "gs://${BOOTSTRAP_BUCKET}/assets-${BOOTSTRAP_ASSET_SHA}.tar.gz" "${ARCHIVE}" \
          && boot_status "fetch" "archive-downloaded"
      fi
      RC=$?
      set -e
      if [ "${RC}" != "0" ] || [ ! -s "${ARCHIVE}" ]; then
        boot_status "failed" "archive-missing-or-download-failed"
      else
        GOT_SHA="$(sha256sum "${ARCHIVE}" | awk '{print $1}')"
        if [ -z "${BOOTSTRAP_ARCHIVE_SHA256}" ]; then
          boot_status "failed" "archive-sha256-unpinned-got=${GOT_SHA}"
        elif [ "${GOT_SHA}" != "${BOOTSTRAP_ARCHIVE_SHA256}" ]; then
          boot_status "failed" "archive-sha256-mismatch-got=${GOT_SHA}"
        else
          boot_status "verified" "sha256-ok"
          rm -rf "${EXTRACT_DIR}.tmp"
          mkdir -p "${EXTRACT_DIR}.tmp"
          if tar -xzf "${ARCHIVE}" -C "${EXTRACT_DIR}.tmp" \
             && [ -f "${EXTRACT_DIR}.tmp/deploy/dev/deploy-prod.sh" ] \
             && [ -f "${EXTRACT_DIR}.tmp/deploy/dev/migrations.sh" ] \
             && [ -f "${EXTRACT_DIR}.tmp/deploy/dev/smoke-prod.sh" ] \
             && [ -d "${EXTRACT_DIR}.tmp/deploy/k8s/overlays/prod" ] \
             && [ -d "${EXTRACT_DIR}.tmp/crates" ]; then
            rm -rf "${EXTRACT_DIR}.old"
            [ -d "${EXTRACT_DIR}" ] && mv "${EXTRACT_DIR}" "${EXTRACT_DIR}.old" || true
            mv "${EXTRACT_DIR}.tmp" "${EXTRACT_DIR}"
            boot_status "extracted" "assets-ok"
            # Wait briefly for k3s API (installed above on first boot).
            for _try in 1 2 3 4 5 6 7 8 9 10 11 12; do
              k3s kubectl get nodes >/dev/null 2>&1 && break
              sleep 5
            done
            export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
            export VM_IP="$(curl -fs -H 'Metadata-Flavor: Google' 'http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip' 2>/dev/null || gcloud compute instances describe rn-rs-prod-vm --zone=us-central1-b --format='value(networkInterfaces[0].accessConfigs[0].natIP)' 2>/dev/null || echo '')"
            export NAMESPACE="rn-rs-prod"
            export HOST="api-rs-prod.ruralneighbor.com"
            boot_status "deploy" "running-deploy-prod"
            if REPO_ROOT="${EXTRACT_DIR}" bash "${EXTRACT_DIR}/deploy/dev/deploy-prod.sh" "${BOOTSTRAP_IMAGE_DIGEST}" >>/var/log/rn-rs-prod-bootstrap.log 2>&1; then
              printf '%s' "${WANT_STAMP}" > "${BOOTSTRAP_STAMP}"
              chmod 600 "${BOOTSTRAP_STAMP}" || true
              boot_status "success" "deploy-prod-complete"
            else
              boot_status "failed" "deploy-prod-nonzero-see-log-and-serialtail"
            fi
          else
            boot_status "failed" "extract-or-required-files-missing"
          fi
        fi
      fi
      # Best-effort status upload (non-sensitive). Never fails the boot.
      set +e
      STATUS_FILE="/tmp/rn-rs-prod-bootstrap-status.txt"
      { boot_status "final" "upload-attempt"; cat /var/log/rn-rs-prod-bootstrap.log 2>/dev/null | tail -n 50; } > "${STATUS_FILE}" 2>/dev/null || true
      if command -v gcloud >/dev/null 2>&1; then
        timeout 30 gcloud storage cp "${STATUS_FILE}" "gs://${BOOTSTRAP_BUCKET}/status/${BOOTSTRAP_ASSET_SHA}.txt" >/dev/null 2>&1 || true
      else
        META_TOKEN2="$(curl -fs -H 'Metadata-Flavor: Google' 'http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token' \
          | python3 -c 'import json,sys; print(json.load(sys.stdin).get("access_token",""))' 2>/dev/null || true)"
        if [ -n "${META_TOKEN2}" ]; then
          curl -fs -X POST -H "Authorization: Bearer ${META_TOKEN2}" -H "Content-Type: text/plain" \
            --data-binary "@${STATUS_FILE}" \
            "https://storage.googleapis.com/upload/storage/v1/b/${BOOTSTRAP_BUCKET}/o?name=status%2F${BOOTSTRAP_ASSET_SHA}.txt" >/dev/null 2>&1 || true
          unset META_TOKEN2
        fi
      fi
      rm -f "${ARCHIVE}" "${STATUS_FILE}" || true
      set -e
    fi
  fi
fi
