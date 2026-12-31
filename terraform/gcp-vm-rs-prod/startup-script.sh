#!/bin/bash
# Rust production-like VM (rn-rs-prod-vm) startup script.
# Single-node k3s: this VM is both control plane and worker.
# Idempotent: safe to re-run. Installs a pinned k3s (with Traefik) and mounts
# the persistent data disk at /data. Formats ONLY a disk with no filesystem.
# No repo clone, no credentials, no application deployment.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

K3S_VERSION="__K3S_VERSION__"
DATA_DISK_ID="google-rn-rs-prod-data"
MOUNT_POINT="/data"

apt-get update -y
apt-get install -y ca-certificates curl gnupg apt-transport-https software-properties-common jq git util-linux

# --- google-cloud-cli (required by deploy-prod.sh `gcloud` calls) ---
# The debian-cloud image preconfigures packages.cloud.google.com/apt
# (serial shows cloud-sdk-bookworm InRelease) but does not install the
# CLI itself. Install idempotently; ADC comes from the VM service
# account metadata server, no key file is created.
if ! command -v gcloud >/dev/null 2>&1; then
  echo "Installing google-cloud-cli ..."
  apt-get install -y google-cloud-cli || echo "WARN google-cloud-cli install failed; deploy-prod.sh will fail closed on missing gcloud"
fi
command -v gcloud >/dev/null 2>&1 && gcloud --version | head -n 1 || echo "WARN gcloud still absent after install attempt"

# --- Persistent data disk: format only when it has no filesystem signature ---
DATA_DEV="/dev/disk/by-id/${DATA_DISK_ID}"
mkdir -p "${MOUNT_POINT}"
# Without the data disk the database would silently land on the boot disk: stop.
[ -b "${DATA_DEV}" ] || { echo "ERROR: data disk ${DATA_DEV} not found"; exit 1; }
probe=0
blkid -p "${DATA_DEV}" >/dev/null 2>&1 || probe=$?
# blkid exits 2 only when it finds no signature; any other error must not format.
case "${probe}" in
  0) echo "Filesystem already present on ${DATA_DEV}; leaving it untouched." ;;
  2) echo "No filesystem found on ${DATA_DEV}; creating ext4."; mkfs.ext4 "${DATA_DEV}" ;;
  *) echo "ERROR: cannot probe ${DATA_DEV} (blkid exit ${probe})"; exit 1 ;;
esac
UUID="$(blkid -s UUID -o value "${DATA_DEV}")"
if ! grep -q "UUID=${UUID}" /etc/fstab; then
  echo "UUID=${UUID} ${MOUNT_POINT} ext4 defaults,nofail 0 2" >> /etc/fstab
fi
mount -a
mountpoint -q "${MOUNT_POINT}" || { echo "ERROR: ${MOUNT_POINT} is not mounted"; exit 1; }

# --- k3s (pinned version, Traefik enabled by default) ---
if [ ! -f /usr/local/bin/k3s ]; then
  echo "Installing k3s ${K3S_VERSION} ..."
  curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="${K3S_VERSION}" sh -
else
  echo "k3s already installed: $(k3s --version || true)"
fi

# Ensure kubectl is available (k3s ships kubectl via symlink support).
if ! command -v kubectl >/dev/null 2>&1; then
  ln -s /usr/local/bin/k3s /usr/local/bin/kubectl || true
fi

systemctl enable --now k3s || true

cat > /etc/motd <<'MOTD'
=== RuralNeighbour Rust production-like VM (rn-rs-prod-vm) ===
Single-node k3s with Traefik. Data disk mounted at /data.
Check: sudo k3s kubectl get nodes
MOTD

echo "rn-rs-prod-vm startup complete."
