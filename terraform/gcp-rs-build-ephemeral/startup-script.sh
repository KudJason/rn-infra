#!/bin/bash
# Ephemeral Rust build VM bootstrap. Idempotent-ish; safe to re-run.
# Installs Docker + build essentials, schedules the self-destruct deadline,
# and (optionally) starts a LOOPBACK-ONLY Jenkins for the one-shot job.
# No credentials are embedded; source arrives over gcloud SSH by the lead.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
exec > >(tee -a /var/log/rn-rs-build-startup.log) 2>&1

echo "[rn-rs-build] starting on $(hostname) at $(date -Is)"

# --- self-destruct deadline ---------------------------------------------------
HOURS="__AUTO_DELETE_HOURS__"
case "${HOURS}" in
  ''|*[!0-9]*) HOURS=6 ;;
esac
echo "[rn-rs-build] scheduling shutdown in ${HOURS}h (cleanup backstop)"
nohup bash -c "sleep $((HOURS * 3600)); /sbin/shutdown -h now" >/dev/null 2>&1 &

# --- base packages ------------------------------------------------------------
apt-get update -y
apt-get install -y ca-certificates curl gnupg apt-transport-https \
  software-properties-common jq git file binutils gcc libc6-dev \
  pkg-config libssl-dev python3 default-jre-headless || true

# --- Docker -------------------------------------------------------------------
if ! command -v docker >/dev/null 2>&1; then
  install -d -m 0755 /etc/apt/keyrings
  if [ ! -f /etc/apt/keyrings/docker.gpg ]; then
    curl -fsSL https://download.docker.com/linux/debian/gpg \
      | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
  fi
  chmod a+r /etc/apt/keyrings/docker.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/debian $(. /etc/os-release && echo $VERSION_CODENAME) stable" \
    | tee /etc/apt/sources.list.d/docker.list >/dev/null
  apt-get update -y
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin
fi
systemctl enable --now docker || systemctl start docker || true

# Jenkins is driven by scripts/jenkins-loopback.sh (single entry point):
# official container (pinned tag), host network, 127.0.0.1 bind,
# init.groovy.d one-shot FreeStyle job scheduling the pinned SHA.
# Startup only prepares the host (Docker + socket + workspace); the lead
# starts Jenkins explicitly when streaming sources, so a bare boot never
# idles a controller.

install -d -m 0755 /opt/rn-rs-build
echo "[rn-rs-build] ready at $(date -Is); workspace: /opt/rn-rs-build"
df -h / | sed 's/^/[rn-rs-build] df: /'
free -m | sed 's/^/[rn-rs-build] mem: /'
