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
  pkg-config libssl-dev python3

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

# --- loopback-only Jenkins (one-shot; reached only via ssh -L) ----------------
# Binds 127.0.0.1:18080 on the VM. No firewall rule opens it; no public UI.
# Started only when explicitly requested (RN_BUILD_START_JENKINS=1 in
# metadata or a marker file dropped by the lead over SSH).
if [ "${RN_BUILD_START_JENKINS:-0}" = "1" ] || [ -f /opt/rn-rs-build/start-jenkins ]; then
  echo "[rn-rs-build] starting loopback Jenkins on 127.0.0.1:18080"
  docker rm -f rn-jenkins >/dev/null 2>&1 || true
  docker run -d --name rn-jenkins --restart unless-stopped \
    -p 127.0.0.1:18080:8080 \
    -v rn-jenkins-home:/var/jenkins_home \
    jenkins/jenkins:lts
  echo "[rn-rs-build] Jenkins starting; tunnel: ssh -L 18080:127.0.0.1:18080 <vm>"
fi

install -d -m 0755 /opt/rn-rs-build
echo "[rn-rs-build] ready at $(date -Is); workspace: /opt/rn-rs-build"
df -h / | sed 's/^/[rn-rs-build] df: /'
free -m | sed 's/^/[rn-rs-build] mem: /'
