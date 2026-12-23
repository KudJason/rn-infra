#!/bin/bash
# Rust dev VM (rn-rs-dev-vm) startup script.
# Idempotent: safe to re-run. Installs a pinned k3s (with Traefik) and mounts
# the persistent data disk at /data. Formats ONLY a disk with no filesystem.
# No repo clone, no credentials, no application deployment.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

K3S_VERSION="__K3S_VERSION__"
DATA_DISK_ID="google-rn-rs-dev-data"
MOUNT_POINT="/data"

apt-get update -y
apt-get install -y ca-certificates curl gnupg apt-transport-https software-properties-common jq git util-linux

# --- Persistent data disk: format only when it has no filesystem signature ---
DATA_DEV="/dev/disk/by-id/${DATA_DISK_ID}"
mkdir -p "${MOUNT_POINT}"
if [ -b "${DATA_DEV}" ]; then
  if ! blkid -p "${DATA_DEV}" >/dev/null 2>&1; then
    echo "No filesystem found on ${DATA_DEV}; creating ext4."
    mkfs.ext4 -F "${DATA_DEV}"
  else
    echo "Filesystem already present on ${DATA_DEV}; leaving it untouched."
  fi
  UUID="$(blkid -s UUID -o value "${DATA_DEV}")"
  if ! grep -q "UUID=${UUID}" /etc/fstab; then
    echo "UUID=${UUID} ${MOUNT_POINT} ext4 defaults,nofail 0 2" >> /etc/fstab
  fi
  mount -a
else
  echo "WARNING: data disk ${DATA_DEV} not found; continuing without /data mount."
fi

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
=== RuralNeighbour Rust dev VM (rn-rs-dev-vm) ===
Single-node k3s with Traefik. Data disk mounted at /data.
Check: sudo k3s kubectl get nodes
MOTD

echo "rn-rs-dev-vm startup complete."
