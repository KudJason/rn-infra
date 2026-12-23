# gcp-rs-build-ephemeral — one-shot Rust image build fallback (Jenkins-driven)

Disposable build VM used only while the PVE Jenkins (`rs-build-and-push`)
is unavailable. **Jenkins really runs the build** (review fix for 4a213fa):
the official Jenkins container executes the one-shot FreeStyle job; the
build logic is byte-equivalent to `ci/Jenkinsfile.build` (same compiler
pin, same fmt/clippy/test/release/claim steps, same geofences).

## Isolation (lead-reviewed)

- **Ephemeral external IP** for proven NAT egress + SSH reachability
  (this VM has no proven NAT without it; IAP is denied for the operator).
- **Tagged firewall**: priority 900 allows tcp/22 **only** from
  `var.operator_cidr` (a /32 you must supply, e.g. `203.0.113.7/32`;
  `null` disables SSH ingress), then priority 950 **deny-all ingress**
  for this VM's tag. Project default rules otherwise allow SSH broadly;
  the deny wins for every other port/source. **No public Jenkins.**
- **Jenkins loopback only**: official container `jenkins/jenkins:2.555.3-lts-jdk21`
  (lead Registry-HEAD verified), `--network host` with
  `--httpListenAddress=127.0.0.1 --httpPort=18080`. No HTTP access is needed:
  `init.groovy.d` creates the FreeStyle job and schedules the pinned SHA at
  controller init; results are read from workspace files over SSH.
  Host Docker socket + `/opt/rn-rs-build` are bind-mounted at identical
  paths, so job commands are literal host commands.
- **No service account** attached (default CE SA, no scopes granted);
  no Secret Manager access; **no hosted secrets**. Sources stream in over
  the authenticated SSH channel; the OCI archive streams back the same way.
- **Bounded lifetime**: spot `e2-standard-4` (4 vCPU / 16 GB) default,
  100 GB `auto_delete` boot disk, scheduled self-shutdown
  (`var.auto_delete_hours`, default 6h). `terraform destroy` is cleanup.

## Cost

Spot e2-standard-4 ≈ $0.05-0.08/h; one build ≈ 10-20 min → well under $1.
Set `spot = false` for STANDARD (non-preemptible).

## Runbook (lead executes; nothing here is applied by the author)

```bash
# 0. Review + apply (creates ONLY this stack's VM; supply operator /32)
terraform -chdir=terraform/gcp-rs-build-ephemeral init
terraform -chdir=terraform/gcp-rs-build-ephemeral plan -var="operator_cidr=<your-ip>/32"
terraform -chdir=terraform/gcp-rs-build-ephemeral apply -var="operator_cidr=<your-ip>/32"

# 1. Stream pinned sources (Rust archive + 3 geofence files + helpers)
bash terraform/gcp-rs-build-ephemeral/scripts/stream-to-vm.sh \
  6fe31007825cbdf56156d75f074f1a5c1578a13d

# 2. Start ACTUAL Jenkins; it schedules the pinned SHA itself (no HTTP)
gcloud compute ssh rn-rs-build-ephemeral --zone=us-central1-b --project=rural-neighbor-1 \
  --command 'sudo bash /opt/rn-rs-build/scripts/jenkins-loopback.sh start 6fe31007825cbdf56156d75f074f1a5c1578a13d'
gcloud compute ssh rn-rs-build-ephemeral --zone=us-central1-b --project=rural-neighbor-1 \
  --command 'bash /opt/rn-rs-build/scripts/jenkins-loopback.sh status'

# 3. When SUCCESS: download archive + checksum + manifest digest + log
gcloud compute ssh rn-rs-build-ephemeral --zone=us-central1-b --project=rural-neighbor-1 \
  --command 'cat /opt/rn-rs-build/rn-rs-build-result.txt /opt/rn-rs-build/rn-rs-6fe3100.tar.sha256 /opt/rn-rs-build/rn-rs-6fe3100.config-digest'
gcloud compute ssh rn-rs-build-ephemeral --zone=us-central1-b --project=rural-neighbor-1 \
  --command 'cat /opt/rn-rs-build/rn-rs-6fe3100.tar' > /tmp/rn-rs-6fe3100.tar
gcloud compute ssh rn-rs-build-ephemeral --zone=us-central1-b --project=rural-neighbor-1 \
  --command 'cat /opt/rn-rs-build/compile.log' > /tmp/rn-rs-compile.log

# 4. Import on rn-rs-dev-vm (sudo k3s ctr; .config.digest proof)
gcloud compute ssh rn-rs-dev-vm --zone=us-central1-b --project=rural-neighbor-1 \
  --command 'cat > /tmp/rn-rs-6fe3100.tar' < /tmp/rn-rs-6fe3100.tar
CONFIG=$(cat /tmp/rn-rs-6fe3100.config-digest)
gcloud compute ssh rn-rs-dev-vm --zone=us-central1-b --project=rural-neighbor-1 \
  --command "bash /opt/rn-rs-build/scripts/import-on-dev-vm.sh /tmp/rn-rs-6fe3100.tar ${CONFIG}"
# -> prints IMAGE_DIGEST=sha256:... (REAL manifest digest from containerd; deploy pin)

# 5. Deploy (lead review gate; nothing auto-deploys), then cleanup (always)
terraform -chdir=terraform/gcp-rs-build-ephemeral destroy
```

## Build equivalence (must match ci/Jenkinsfile.build)

Compiler `rust:1.99.1-bookworm` (asserted in-script); `cargo fmt --check` →
`clippy -D warnings` → `cargo test --workspace` → release build → claim
test for package **`rn-jobs` / `--test claim_it`** with **exactly-one**
path assertion (hollow success refused) → five binaries + claim-it size/ELF
checks → geofences @ `2d918e8` → `docker build` (REVISION + oci label) →
`docker save` + archive sha256 + **config digest** (docker `.Id` is the
config digest, NOT the manifest digest). On import, `sudo k3s ctr content get`
must show `.config.digest` equal to it; the deploy pin is the REAL manifest
digest resolved there. Result line:
`rn-rs-build-result.txt` = `SUCCESS image=... config=... archive_sha256=...`.
Jenkins runs as root (`--user 0:0`, single-purpose VM) with the host Docker
CLI bind-mounted read-only + host socket, so job commands are host commands.

## Notes

- State prefix `terraform/rs-build-ephemeral` is dedicated; destroying this
  stack cannot touch dev/staging/prod stacks.
- `terraform fmt/validate` run by the lead before apply (author sandbox has
  no terraform binary).
