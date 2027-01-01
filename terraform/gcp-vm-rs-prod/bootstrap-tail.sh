
# --- Declarative bootstrap tail (appended when bootstrap_enabled) ---
# Thin launcher only: this tail does NOT call deploy-prod.sh or
# implement rollout logic. The PR #4 wrapper (deploy/dev/vm-first-
# rollout.sh inside the pinned assets archive) owns rollout. The
# chicken-and-egg problem: the wrapper lives inside the archive,
# so the tail must obtain exactly that pinned script first. The
# tail downloads the whole pinned archive, verifies its SHA-256,
# extracts ONLY the wrapper to a fixed path, then delegates with
# RS_PROD_* env. To avoid a second download, the tail passes the
# already verified local archive via RS_PROD_LOCAL_ARCHIVE
# (wrapper mode A re-hashes it before extract and skips the
# second download; the path alone is never trusted). CRITICAL:
# the launcher file MUST live at a mktemp path distinct from the
# wrapper's canonical /tmp/assets-<sha>.tar.gz — the same path
# makes the wrapper cp the file onto itself and fail closed
# (regression covered by test-bootstrap-tail.sh). All image
# import, deploy, migration verify, digest checks, smoke, and
# status upload live solely in the wrapper. This tail uploads
# nothing. No secret value is stored here; the wrapper reads
# dedicated rs-prod-* keys via the VM SA (ADC / gcloud shim).
BOOTSTRAP_ENABLED="__BOOTSTRAP_ENABLED__"
BOOTSTRAP_BUCKET="__BOOTSTRAP_BUCKET__"
BOOTSTRAP_ASSET_SHA="__BOOTSTRAP_ASSET_SHA__"
BOOTSTRAP_IMAGE_SHA="__BOOTSTRAP_IMAGE_SHA__"
BOOTSTRAP_IMAGE_DIGEST="__BOOTSTRAP_IMAGE_DIGEST__"
BOOTSTRAP_ARCHIVE_SHA256="__BOOTSTRAP_ARCHIVE_SHA256__"
BOOTSTRAP_PROJECT="__BOOTSTRAP_PROJECT__"
BOOTSTRAP_IMAGE_ARCHIVE="__BOOTSTRAP_IMAGE_ARCHIVE__"
BOOTSTRAP_IMAGE_ARCHIVE_SHA256="__BOOTSTRAP_IMAGE_ARCHIVE_SHA256__"
BOOTSTRAP_BACKUP_AFTER_HEALTH="__BOOTSTRAP_BACKUP_AFTER_HEALTH__"
BOOTSTRAP_ORIGIN_TLS_OBJECT="__BOOTSTRAP_ORIGIN_TLS_OBJECT__"
BOOTSTRAP_ORIGIN_TLS_SHA256="__BOOTSTRAP_ORIGIN_TLS_SHA256__"
WRAPPER_DIR="/opt/ruralneighbour-rs-bootstrap"
WRAPPER_BIN="${WRAPPER_DIR}/deploy/dev/vm-first-rollout.sh"

boot_log() {
  printf 'BOOTSTRAP_TAIL phase=%s detail=%s asset=%s image_sha=%s time=%s host=%s\n' \
    "$1" "$2" "${BOOTSTRAP_ASSET_SHA}" "${BOOTSTRAP_IMAGE_SHA}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(hostname)" \
    | tee -a /var/log/rn-rs-prod-bootstrap.log
}

if [ "${BOOTSTRAP_ENABLED}" != "true" ]; then
  boot_log "skipped" "disabled-infra-only"
else
  boot_log "start" "enabled"
  # Zero/empty pins must never enable: refuse before any download.
  case "${BOOTSTRAP_ASSET_SHA}:${BOOTSTRAP_IMAGE_SHA}:${BOOTSTRAP_IMAGE_DIGEST}:${BOOTSTRAP_ARCHIVE_SHA256}" in
    *"0000000000000000"*|"::"*|*"sha256:0000"*)
      boot_log "failed" "zero-or-empty-pin-refused"
      echo "BOOTSTRAP_TAIL_FATAL zero/empty pin refused" >&2
      ;;
    *)
      if [ "$(hostname)" != "rn-rs-prod-vm" ]; then
        boot_log "failed" "hostname-guard"
        echo "BOOTSTRAP_TAIL_FATAL hostname mismatch; refusing" >&2
      else
        set +e
        # Launcher archive at a private mktemp path — never the
        # wrapper's canonical /tmp/assets-<sha>.tar.gz (same-file
        # cp would fail). Trap-cleaned on every exit path below.
        ARCHIVE="$(mktemp /tmp/rn-rs-prod-launcher-assets.XXXXXX.tar.gz)"
        trap 'rm -f "${ARCHIVE:-}"' EXIT
        mkdir -p "${WRAPPER_DIR}"
        if ! command -v gcloud >/dev/null 2>&1; then
          boot_log "fetch" "gcloud-missing-base-install-expected"
          RC=1
        else
          gcloud storage cp "gs://${BOOTSTRAP_BUCKET}/assets-${BOOTSTRAP_ASSET_SHA}.tar.gz" "${ARCHIVE}" \
            && boot_log "fetch" "archive-downloaded"
          RC=$?
        fi
        set -e
        if [ "${RC}" != "0" ] || [ ! -s "${ARCHIVE}" ]; then
          boot_log "failed" "archive-missing-or-download-failed"
        else
          GOT_SHA="$(sha256sum "${ARCHIVE}" | awk '{print $1}')"
          if [ -z "${BOOTSTRAP_ARCHIVE_SHA256}" ]; then
            boot_log "failed" "archive-sha256-unpinned"
          elif [ "${GOT_SHA}" != "${BOOTSTRAP_ARCHIVE_SHA256}" ]; then
            boot_log "failed" "archive-sha256-mismatch"
          else
            boot_log "verified" "sha256-ok"
            rm -rf "${WRAPPER_DIR}.tmp"
            mkdir -p "${WRAPPER_DIR}.tmp"
            if tar -xzf "${ARCHIVE}" -C "${WRAPPER_DIR}.tmp" deploy/dev/vm-first-rollout.sh \
               && [ -r "${WRAPPER_DIR}.tmp/deploy/dev/vm-first-rollout.sh" ] \
               && grep -q 'RS_PROD_IMAGE_ARCHIVE' "${WRAPPER_DIR}.tmp/deploy/dev/vm-first-rollout.sh"; then
              rm -rf "${WRAPPER_DIR}.old"
              [ -d "${WRAPPER_DIR}" ] && mv "${WRAPPER_DIR}" "${WRAPPER_DIR}.old" || true
              mv "${WRAPPER_DIR}.tmp" "${WRAPPER_DIR}"
              chmod 0755 "${WRAPPER_BIN}" || true
              boot_log "extracted" "wrapper-ok"
              export RS_PROD_BOOTSTRAP_BUCKET="${BOOTSTRAP_BUCKET}"
              export RS_PROD_ASSET_SHA="${BOOTSTRAP_ASSET_SHA}"
              export RS_PROD_ARCHIVE_SHA256="${BOOTSTRAP_ARCHIVE_SHA256}"
              export RS_PROD_IMAGE_SHA="${BOOTSTRAP_IMAGE_SHA}"
              export RS_PROD_IMAGE_DIGEST="${BOOTSTRAP_IMAGE_DIGEST}"
              export RS_PROD_GCP_PROJECT="${BOOTSTRAP_PROJECT}"
              export RS_PROD_IMAGE_ARCHIVE="${BOOTSTRAP_IMAGE_ARCHIVE}"
              export RS_PROD_IMAGE_ARCHIVE_SHA256="${BOOTSTRAP_IMAGE_ARCHIVE_SHA256}"
              export RS_PROD_BACKUP_AFTER_HEALTH="${BOOTSTRAP_BACKUP_AFTER_HEALTH}"
              # Origin TLS pair (optional): download the pinned tarball
              # from the private bootstrap bucket, verify SHA-256,
              # extract tls.crt/tls.key to a root-only dir, and hand
              # the dir to the wrapper (which installs the k8s TLS
              # Secret). Empty object = legacy mode (wrapper skips).
              # Key material never leaves the VM; never logged.
              if [ -n "${BOOTSTRAP_ORIGIN_TLS_OBJECT}" ]; then
                TLS_DIR_TMP="$(mktemp -d /tmp/rn-rs-prod-origin-tls.XXXXXX)"
                TLS_TARBALL="${TLS_DIR_TMP}/origin-tls.tar.gz"
                if gcloud storage cp "gs://${BOOTSTRAP_BUCKET}/${BOOTSTRAP_ORIGIN_TLS_OBJECT}" "${TLS_TARBALL}" 2>/dev/null \
                  && [ "$(sha256sum "${TLS_TARBALL}" | awk '{print $1}')" = "${BOOTSTRAP_ORIGIN_TLS_SHA256}" ]; then
                  mkdir -p /etc/rn-rs/origin-tls
                  rm -f /etc/rn-rs/origin-tls/tls.crt /etc/rn-rs/origin-tls/tls.key
                  tar -xzf "${TLS_TARBALL}" -C /etc/rn-rs/origin-tls tls.crt tls.key 2>/dev/null \
                    && chmod 0600 /etc/rn-rs/origin-tls/tls.key \
                    && chmod 0644 /etc/rn-rs/origin-tls/tls.crt \
                    && export RS_PROD_ORIGIN_TLS_DIR="/etc/rn-rs/origin-tls" \
                    && boot_log "origin-tls" "fetched-verified"
                  [ -n "${RS_PROD_ORIGIN_TLS_DIR:-}" ] || boot_log "failed" "origin-tls-fetch-or-verify-failed"
                else
                  boot_log "failed" "origin-tls-download-or-sha-failed"
                fi
                rm -rf "${TLS_DIR_TMP}"
              fi
              export RS_PROD_LOCAL_ARCHIVE="${ARCHIVE}"
              boot_log "delegate" "running-vm-first-rollout"
              bash "${WRAPPER_BIN}" >>/var/log/rn-rs-prod-bootstrap.log 2>&1 \
                && boot_log "delegate" "wrapper-exit0-check-status-json" \
                || boot_log "failed" "wrapper-nonzero-see-status-json"
            else
              boot_log "failed" "wrapper-missing-or-not-pr4"
            fi
          fi
        fi
        # Archive retained only until the wrapper has consumed it via
        # RS_PROD_LOCAL_ARCHIVE; removed here on every path.
        rm -f "${ARCHIVE}" || true
      fi
      ;;
  esac
fi
