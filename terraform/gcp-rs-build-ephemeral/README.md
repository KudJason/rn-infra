# gcp-rs-build-ephemeral — one-shot Rust image build fallback

Disposable build VM used only while the PVE Jenkins (`rs-build-and-push`)
is unavailable. It exists to produce the exact `ghcr.io/kudjason/rn-rs`
image (same tests, toolchain, binaries, claim test, geofences as
`ci/Jenkinsfile.build`) without any hosted credential or public service.

## Isolation properties

- **No public IP** (`network_interface` without `access_config`): outbound
  NAT only (apt / crates.io / base images). Nothing inbound is routable.
- **No managed firewall/IAM/API changes**: this stack creates only the VM
  and its dedicated service account (no bindings by default). It does not
  enable/disable project APIs.
- **Loopback-only Jenkins** (optional): `127.0.0.1:18080` on the VM, reached
  only through `gcloud compute ssh -L`. There is no public controller URL.
- **No hosted secrets**: source archives stream in over the authenticated
  `gcloud compute ssh` channel; the image archive streams back the same
  way. No PAT lives on the VM.
- **Bounded lifetime**: spot e2-standard-4 (4 vCPU / 16 GB) by default,
  100 GB boot disk, `auto_delete`, plus a startup-scheduled shutdown
  (`var.auto_delete_hours`, default 6h). `terraform destroy` is the
  normal cleanup; the shutdown is only a backstop.

## Cost

Spot e2-standard-4 ≈ $0.05–0.08/h. One build ≈ 10–20 min → well under $1.
Set `spot = false` for STANDARD (non-preemptible) if desired.

## Runbook (lead executes; nothing here is applied by the author)

From the infra checkout root:

```bash
# 0. Review + apply (creates ONLY this stack's VM + SA)
terraform -chdir=terraform/gcp-rs-build-ephemeral init
terraform -chdir=terraform/gcp-rs-build-ephemeral plan
terraform -chdir=terraform/gcp-rs-build-ephemeral apply

# 1. Stream pinned sources (Rust archive + 3 geofence files + helpers)
bash terraform/gcp-rs-build-ephemeral/scripts/stream-to-vm.sh \
  6fe31007825cbdf56156d75f074f1a5c1578a13d

# 2. Build on the VM (fmt/clippy/test/release/claim + docker save)
gcloud compute ssh rn-rs-build-ephemeral --zone=us-central1-b --project=rural-neighbor-1 \
  --command 'sudo bash /opt/rn-rs-build/scripts/vm-build-image.sh 6fe31007825cbdf56156d75f074f1a5c1578a13d'

# 3. Download the archive + checksum + compile log over SSH
gcloud compute ssh rn-rs-build-ephemeral --zone=us-central1-b --project=rural-neighbor-1 \
  --command 'cat /opt/rn-rs-build/rn-rs-6fe3100.tar.sha256'
gcloud compute ssh rn-rs-build-ephemeral --zone=us-central1-b --project=rural-neighbor-1 \
  --command 'cat /opt/rn-rs-build/rn-rs-6fe3100.tar' > /tmp/rn-rs-6fe3100.tar
gcloud compute ssh rn-rs-build-ephemeral --zone=us-central1-b --project=rural-neighbor-1 \
  --command 'cat /opt/rn-rs-build/compile.log' > /tmp/rn-rs-compile.log

# 4. Import on rn-rs-dev-vm (k3s containerd; no registry, no PAT)
gcloud compute ssh rn-rs-dev-vm --zone=us-central1-b --project=rural-neighbor-1 \
  --command 'cat > /tmp/rn-rs-6fe3100.tar' < /tmp/rn-rs-6fe3100.tar
gcloud compute ssh rn-rs-dev-vm --zone=us-central1-b --project=rural-neighbor-1 \
  --command 'bash /opt/rn-rs-build/scripts/import-on-dev-vm.sh /tmp/rn-rs-6fe3100.tar'
#    -> prints IMAGE_DIGEST=sha256:... for deploy.sh

# 5. Deploy (lead review gate; nothing auto-deploys)
bash deploy/dev/deploy.sh <IMAGE_DIGEST>   # on rn-rs-dev-vm, via gcloud ssh

# 6. Cleanup (always)
terraform -chdir=terraform/gcp-rs-build-ephemeral destroy
```

Optional loopback Jenkins (same one-shot job, UI only via tunnel):

```bash
gcloud compute ssh rn-rs-build-ephemeral --zone=us-central1-b --project=rural-neighbor-1 \
  --command 'sudo bash /opt/rn-rs-build/scripts/jenkins-loopback.sh start'
# operator machine, separate terminal:
gcloud compute ssh rn-rs-build-ephemeral --zone=us-central1-b --project=rural-neighbor-1 -L 18080:127.0.0.1:18080
# browser: http://127.0.0.1:18080
```

## Notes

- State prefix `terraform/rs-build-ephemeral` is dedicated; destroying this
  stack cannot touch dev/staging/prod stacks.
- The VM's service account has no Secret Manager access and (by default)
  no project IAM bindings.
- Geofence pin `2d918e8c70610df038ab4dac9d3210c57672aafb` matches
  `ci/Jenkinsfile.build` (`PY_GEO_SHA`).
