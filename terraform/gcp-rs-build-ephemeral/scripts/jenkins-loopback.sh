#!/usr/bin/env bash
# jenkins-loopback.sh — drive the ACTUAL one-shot Jenkins on this VM.
# Model (lead review fix for 4a213fa): Jenkins really runs the build.
#   - Official Jenkins container (pinned tag), HOST network mode, HTTP
#     bound to 127.0.0.1:18080 (--httpListenAddress). No public UI exists.
#   - Host Docker CLI/socket are mounted in, and /opt/rn-rs-build is
#     bind-mounted at the SAME path, so the job's commands are identical
#     on host and in the controller.
#   - init.groovy.d (01-rs-build-oneshot.groovy) creates a FreeStyleProject
#     "rn-rs-build-oneshot" whose shell step is vm-build-image.sh with the
#     EXACT pinned SHA, then schedules it. No HTTP interaction is needed:
#     Jenkins schedules at init; the result is read from files over SSH.
# Usage (on the VM):
#   bash scripts/jenkins-loopback.sh start <pinned-sha>
#   bash scripts/jenkins-loopback.sh status
#   bash scripts/jenkins-loopback.sh log  [build-number]
#   bash scripts/jenkins-loopback.sh stop
set -euo pipefail

ROOT="${RN_BUILD_ROOT:-/opt/rn-rs-build}"
JENKINS_IMAGE="${JENKINS_IMAGE:-jenkins/jenkins:2.555.3-lts-jdk21}"
JHOME="${ROOT}/jenkins-home"
GROOVY_DIR="${JHOME}/init.groovy.d"
CMD="${1:-status}"
SHA="${2:-}"

die() { echo "[jenkins-loopback] ERROR: $*" >&2; exit 1; }

write_groovy() {
  local sha="$1"
  mkdir -p "${GROOVY_DIR}"
  cat > "${GROOVY_DIR}/01-rs-build-oneshot.groovy" <<GROOVY
import jenkins.model.Jenkins
import hudson.model.FreeStyleProject
import hudson.tasks.Shell

// One-shot Rust image build (ephemeral fallback). Created at controller
// init; schedules exactly the pinned SHA via the host build script.
// Identical host paths: the controller sees /opt/rn-rs-build as-is.
def sha = "${sha}"
def root = "${ROOT}"
def job = Jenkins.instance.getItem("rn-rs-build-oneshot")
if (job == null) {
    job = Jenkins.instance.createProject(FreeStyleProject, "rn-rs-build-oneshot")
}
def shell = new Shell("bash " + root + "/scripts/vm-build-image.sh " + sha)
job.buildersList.clear()
job.buildersList.add(shell)
job.save()

// Schedule exactly one parameterized-by-construction run (SHA is baked
// into the command; no parameters, no UI interaction needed).
job.scheduleBuild2(0)
println "[rn-rs-build-oneshot] scheduled pinned SHA ${sha}"
GROOVY
  echo "wrote ${GROOVY_DIR}/01-rs-build-oneshot.groovy (pinned SHA ${sha})"
}

case "${CMD}" in
  start)
    [ -n "${SHA}" ] || die "usage: $0 start <40-char-pinned-sha>"
    printf '%s' "${SHA}" | grep -Eq '^[0-9a-f]{40}$' || die "SHA must be lowercase 40-hex (got '${SHA}')"
    [ -f "${ROOT}/scripts/vm-build-image.sh" ] || die "missing ${ROOT}/scripts/vm-build-image.sh (stream helpers first)"
    mkdir -p "${JHOME}" "${ROOT}"
    write_groovy "${SHA}"
    install -d -m 0755 "${ROOT}"
    touch "${ROOT}/start-jenkins"
    docker rm -f rn-jenkins >/dev/null 2>&1 || true
    docker run -d --name rn-jenkins --restart unless-stopped \
      --network host \
      -e JAVA_OPTS="-Djenkins.install.runSetupWizard=false" \
      -e JENKINS_OPTS="--httpListenAddress=127.0.0.1 --httpPort=18080" \
      -v "${JHOME}:/var/jenkins_home" \
      -v /var/run/docker.sock:/var/run/docker.sock \
      -v "${ROOT}:${ROOT}" \
      "${JENKINS_IMAGE}"
    echo "Jenkins ${JENKINS_IMAGE} starting (host net, 127.0.0.1:18080, init job self-schedules ${SHA})"
    echo "No HTTP needed. Watch progress: bash scripts/jenkins-loopback.sh status"
    ;;
  status)
    docker ps --filter name=rn-jenkins --format '{{.Names}} {{.Status}} {{.Ports}}' || true
    # Job result files written by vm-build-image.sh under the workspace.
    for f in "${ROOT}/rn-rs-build-result.txt" "${ROOT}/compile.log"; do
      if [ -f "${f}" ]; then
        echo "--- ${f} (tail) ---"
        tail -n 20 "${f}" | sed 's/^/  /'
      fi
    done
    # Jenkins own build record (last build) if present.
    last="$(ls -td "${JHOME}/jobs/rn-rs-build-oneshot/builds/"[0-9]* 2>/dev/null | head -n1 || true)"
    if [ -n "${last}" ]; then
      echo "--- jenkins build dir: ${last} ---"
      [ -f "${last}/result" ] && echo "result: $(cat "${last}/result")"
      [ -f "${last}/log" ] && tail -n 20 "${last}/log" | sed 's/^/  /'
    else
      echo "no Jenkins build record yet under ${JHOME}/jobs/rn-rs-build-oneshot/builds/"
    fi
    ;;
  log)
    n="${2:-}"
    if [ -n "${n}" ]; then
      f="${JHOME}/jobs/rn-rs-build-oneshot/builds/${n}/log"
      [ -f "${f}" ] && tail -n 200 "${f}" || die "no Jenkins log for build ${n} (${f})"
    else
      last="$(ls -td "${JHOME}/jobs/rn-rs-build-oneshot/builds/"[0-9]* 2>/dev/null | head -n1 || true)"
      [ -n "${last}" ] && [ -f "${last}/log" ] && tail -n 200 "${last}/log" || die "no Jenkins build log yet"
    fi
    ;;
  stop)
    docker rm -f rn-jenkins >/dev/null 2>&1 || true
    echo "loopback Jenkins stopped"
    ;;
  *)
    echo "usage: $0 start <sha>|status|log [n]|stop" >&2
    exit 2
    ;;
esac
