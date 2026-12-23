#!/usr/bin/env bash
# jenkins-loopback.sh — start/stop the loopback-only Jenkins on the VM.
# Binds 127.0.0.1:18080 ONLY (see startup-script.sh). Reach it through an
# SSH local forward; there is no public controller URL.
# Usage (on the VM): bash scripts/jenkins-loopback.sh start|stop|status
set -euo pipefail

CMD="${1:-status}"
case "${CMD}" in
  start)
    docker rm -f rn-jenkins >/dev/null 2>&1 || true
    docker run -d --name rn-jenkins --restart unless-stopped \
      -p 127.0.0.1:18080:8080 \
      -v rn-jenkins-home:/var/jenkins_home \
      jenkins/jenkins:lts
    echo "Jenkins starting on 127.0.0.1:18080 (tunnel: ssh -L 18080:127.0.0.1:18080 <vm>)"
    ;;
  stop)
    docker rm -f rn-jenkins >/dev/null 2>&1 || true
    echo "loopback Jenkins stopped"
    ;;
  status)
    docker ps --filter name=rn-jenkins --format '{{.Names}} {{.Status}} {{.Ports}}' || true
    ;;
  *)
    echo "usage: $0 start|stop|status" >&2
    exit 2
    ;;
esac
