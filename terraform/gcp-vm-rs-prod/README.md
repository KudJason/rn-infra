# Rust production-like VM (rn-rs-prod-vm) — single-node k3s

Single production-like VM for the Rust backend (owner decision: "集群要搭建，但是只用1台服务器， 还是要有scale up的能力"). One GCE VM runs a single-node k3s cluster: control plane and workload share the same host. The six Rust units, PostgreSQL (PostGIS) and Redis run as pods on this node. **No second VM, no Cloud SQL, no load balancer** in this stack.

This stack creates infrastructure. Application assets are owned by `ruralneighbour-rs` (overlay `prod` + `deploy-prod.sh` + PR #4 `vm-first-rollout.sh` wrapper); rollout has two auditable paths: the Jenkins `rs-deploy-prod` SSH path (primary, once IAP/Jenkins credentials exist) and the **declarative bootstrap tail** in this stack (fallback when no login path exists): the instance startup-script tail downloads the pinned assets archive from the dedicated bootstrap bucket via the VM SA, verifies SHA-256, extracts only the wrapper, and delegates to `vm-first-rollout.sh` as root on boot. No interactive shell, no new IAM grant, no public ingress is involved.

- VM: `rn-rs-prod-vm`, zone `us-central1-b`, `e2-medium` (2 vCPU / 4 GB), STANDARD (not spot), Debian 12 pinned `debian-12-bookworm-v20260310`, OS Login (`block-project-ssh-keys=TRUE`), shielded VM.
- Disks: 50 GB `pd-balanced` boot disk; separate 50 GB `pd-balanced` data disk (`prevent_destroy`) mounted at `/data` by the startup script. The disk is formatted only when it has no filesystem.
- Static IP: `rn-rs-prod-ip` (regional).
- Network: **dedicated VPC** `rn-rs-prod-vpc` + subnet `rn-rs-prod-subnet` (10.129.0.0/24). The VM is NOT in the project `default` network, so project-wide rules (`default-allow-ssh` 0.0.0.0/0:22, `default-allow-internal` 10.128.0.0/9, `allow-http-https` 0.0.0.0/0:80,443) do not apply to it and are never modified by this stack. Firewall on this VPC: SSH via IAP only (900), web 80/443 from Cloudflare only (910), explicit deny-all (950). Port 6443 is never opened. No Cloud NAT — the static external IP already provides egress; NAT returns only if a future worker joins without one.
- Identity: service account `rn-rs-prod-vm-sa` with `objectAdmin` on its two dedicated buckets and `secretAccessor` on exactly six TF-owned dedicated secrets (`secrets.tf`): `rs-prod-stripe-secret-key`, `rs-prod-stripe-webhook-secret`, `rs-prod-jwt-secret`, `rs-prod-gemini-api-key`, `rs-prod-google-places-api-key`, `rs-prod-cf-account-id`. Shared/live keys (`stripe-secret-key`, `jwt-secret`, `cf-email-sending-key`, …) are deliberately NOT granted: this environment must use test-only values and must never send real mail or take live payments. Secret values are never in Terraform — versions are added out-of-band (`gcloud secrets versions add <id> --data-file=-`) before the app deploy; DB/Redis passwords, service token and the GHCR pull secret are generated/created by the deploy script on the VM (K8s Secrets), not in Secret Manager. See `secrets.tf` for the prod-env key mapping.
- Buckets: `ruralneighbor-rs-prod-files` (file storage; RN_ENV=prod refuses `STORAGE_BACKEND=local` and requires a bucket), `rn-rs-prod-backups-rural-neighbor-1` (versioned nightly `pg_dump`, 30-day lifecycle), and `rn-rs-prod-bootstrap-rural-neighbor-1` (pinned `assets-<sha>.tar.gz` + `status/` run records; public access prevented, SA-only). None is shared with Python prod/staging.
- DNS: **none in this stack.** No Cloudflare record is created (unlike rs-dev's opt-in `dns.tf`). Exposure is gated on a separate ingress/TLS review.
- State: GCS bucket `tf-state-rural-neighbor-1`, prefix `terraform/rs-prod` (this stack's own prefix).

## Capacity and scale-up

The six units + Postgres + Redis limits sum to ~2816 MiB (requests ~960 MiB) against the 4 GB node, leaving room for k3s/Traefik/OS — the same profile rs-dev already runs. Do not copy the Python prod core (e2-standard-2 + worker MIG) onto Rust; Rust is far lighter.

Scale-up paths, in order:

1. **Vertical (preferred)**: `machine_type` e2-medium → e2-standard-2 (8 GB) → e2-standard-4. `allow_stopping_for_update=true`; stop, change, start. Disks/IP unchanged.
2. **Add a k3s worker**: a second VM in `rn-rs-prod-vpc` joining this cluster as an agent. Stateless units reschedule; Postgres (single replica, node-local PV on this VM) stays put. Note the single-node limits: local PVs are node-affine, etcd is this node's sqlite, Redis is ephemeral (`emptyDir`). Multi-node HA needs a separate design (external Postgres/HA etcd), not built here.
3. **Replicas**: raise `replicas` on stateless deployments; watch the 4 GB ceiling first.

## Usage

Prerequisites: Terraform >= 1.5.7, an authenticated gcloud login for project `rural-neighbor-1`. No project is set in gcloud config, so pass it explicitly:

```bash
export CLOUDSDK_CORE_PROJECT=rural-neighbor-1
export GOOGLE_OAUTH_ACCESS_TOKEN="$(gcloud auth print-access-token)"

cd terraform/gcp-vm-rs-prod
terraform init
terraform fmt -check
terraform validate
terraform plan -out=/tmp/rn-rs-prod.tfplan
```

Review the plan: it must be add-only (0 to change, 0 to destroy). Then:

```bash
terraform apply /tmp/rn-rs-prod.tfplan
```

Add test values to the TF-created secrets (values never committed; Stripe must be `sk_test_*`; deploy refuses live/REDACTED/empty):

```bash
# required by deploy-prod.sh (ruralneighbour-rs PR #2)
printf '%s' "$STRIPE_TEST_KEY" | gcloud secrets versions add rs-prod-stripe-secret-key --data-file=- --project=rural-neighbor-1
printf '%s' "$PLACES_TEST_KEY" | gcloud secrets versions add rs-prod-google-places-api-key --data-file=- --project=rural-neighbor-1
# optional (dedicated when present, else generated/fallback):
printf '%s' "$GEMINI_TEST_KEY" | gcloud secrets versions add rs-prod-gemini-api-key --data-file=- --project=rural-neighbor-1
printf '%s' "$STRIPE_WEBHOOK_TEST" | gcloud secrets versions add rs-prod-stripe-webhook-secret --data-file=- --project=rural-neighbor-1
```

Image source for the startup path (PR #4 wrapper, two mutually exclusive modes — no long-lived GHCR pull credential exists project-wide today, and none is faked):
- **Offline-preloaded (default first-rollout)**: Jenkins exports the exact #32 image as an OCI archive to `gs://<bootstrap-bucket>/<bootstrap_image_archive_object>`; the wrapper downloads it (VM SA), `k3s ctr images import --all-platforms`, proves the imported digest equals the pinned digest, then runs `deploy-prod.sh` with `RS_PROD_IMAGE_PRELOADED=1` (`imagePullSecrets: null`, `IfNotPresent`, digest asserted in containerd). Node-local only — a reschedule to an unpreloaded node will `ImagePullBackOff` (documented, not hidden). **Flat object name required (no `/`)**: the pinned wrapper builds the GCS JSON download path by concatenation without URL-encoding, so a slash in the object name 404s (`image-import/download-failed`, observed on the `images/…` object). Use a flat name (`rn-rs-<imagesha>-<digest12>.tar`); the nested copy may remain in the bucket but must never be pinned.
- **GHCR pull-token**: the wrapper consumes lead-delivered `RS_PROD_PULL_TOKEN_FILE` to build `ghcr-secret`, or keeps an existing dockerconfigjson secret; otherwise fails closed. The Jenkins short-lived token path requires SSH stdin and does not apply here; `ghcr-ghcrio` remains absent (404) and must not be redeclared by this stack.
The bootstrap tail stores no credential in metadata/state/logs either way.

Then verify:

```bash
gcloud compute instances describe rn-rs-prod-vm --zone=us-central1-b --project=rural-neighbor-1
gcloud compute ssh rn-rs-prod-vm --zone=us-central1-b --project=rural-neighbor-1 --tunnel-through-iap --command="sudo k3s kubectl get nodes; k3s --version"
```

## Declarative bootstrap (startup-script rollout)

Pinned inputs (variables, defaults shown for the current rollout):

- `bootstrap_asset_sha` = ruralneighbour-rs deploy-assets commit **containing PR #4 `deploy/dev/vm-first-rollout.sh`** (default is the provisional PR #4 head; re-pin the QA-approved final asset before enable)
- `bootstrap_image_sha` / `bootstrap_image_digest` = image code SHA + immutable GHCR digest from `rs-build-and-push` #32 (must be ancestor of asset SHA)
- `bootstrap_archive_sha256` = SHA-256 of `assets-<asset_sha>.tar.gz` (required when enabled; computed by uploader, pinned at apply; all-zero refused by validation)
- `bootstrap_image_archive_object` = **flat** OCI archive object in the bootstrap bucket (empty = GHCR pull-token mode; non-empty = offline-preloaded; `/` refused by validation)
- `bootstrap_image_archive_sha256` = SHA-256 of the OCI archive file, exported as `RS_PROD_IMAGE_ARCHIVE_SHA256` and verified by the wrapper before `ctr import` (fail-closed on empty/zero/mismatch)
- `bootstrap_enabled` = false until both archives + final asset SHA are ready

Build + upload both objects (overlay/Jenkins owners):

```bash
# 1) assets archive — include ci/ so Jenkinsfile.deploy-prod travels too
SHA=<QA-approved-final-asset-sha>
git -C ruralneighbour-rs archive --format=tar.gz -o /tmp/assets-$SHA.tar.gz "$SHA" -- deploy ci crates
sha256sum /tmp/assets-$SHA.tar.gz   # pin as bootstrap_archive_sha256
gcloud storage cp /tmp/assets-$SHA.tar.gz gs://rn-rs-prod-bootstrap-rural-neighbor-1/assets-$SHA.tar.gz --project=rural-neighbor-1

# 2) OCI image archive — exact Jenkins #32 digest, exported by Jenkins
#    (owner: rs-build-and-push / rs-prod-overlay; FLAT object name pinned as
#     bootstrap_image_archive_object, e.g. rn-rs-<imagesha>-<digest12>.tar —
#     no '/' prefix: wrapper path concatenation is unencoded)
#    Verify after ctr import on-VM that the index digest equals the pin.
```

Disk budget (boot 50GB + data 50GB): assets archive ~1MB, extracted tree ~5MB; OCI archive is the unknown — Jenkins must report its size before enable (typical Rust image compressed order 100–300MB, extracted in containerd similar). Boot disk also holds k3s images/OS; keep ≥10GB free for `ctr import` staging (`/tmp/rn-image.tar` + unpack). Do not enable if the OCI object is un-sized.

Then pin and enable (review the plan: metadata update only — no replacement):

```bash
terraform apply -var bootstrap_enabled=true -var bootstrap_asset_sha=<final> \
  -var bootstrap_archive_sha256=<64hex> -var bootstrap_image_archive_object=<oci-object>
# metadata change takes effect on next boot; restart only this VM:
gcloud compute instances reset rn-rs-prod-vm --zone=us-central1-b --project=rural-neighbor-1
```

On-VM behaviour: tail hostname guard (`rn-rs-prod-vm` only) → `gcloud storage cp` via VM SA (base installs `google-cloud-cli`; wrapper adds a secrets-only shim only if absent) → SHA-256 verify → extract **only** `deploy/dev/vm-first-rollout.sh` (header check for `RS_PROD_IMAGE_ARCHIVE`) → export `RS_PROD_*` → delegate. The wrapper then owns: self-download (metadata token, same bucket/object), extract to `/opt/ruralneighbour-rs`, `k3s ctr` import + digest proof (offline) **or** pull-token consume, `deploy-prod.sh <digest>` (incl. internal smoke), `run-migrations.sh --verify-only`, six-unit digest equality, marker `/var/lib/rs-prod-rollout.done`. Acceptance beyond wrapper-internal checks (six deployments Ready at actual imageID, per-unit `/ready`+`/health`, claim Job if applicable) is recorded via the wrapper status JSON + serial `RS_PROD_ROLLOUT` lines — deploy exit 0 alone is never success. Status uploaded is the wrapper whitelist JSON only (`status/<asset-sha>.json`: result/phase/detail/SHAs/digest/namespace/host/unit_digests); **no log tail is uploaded by either layer**. The wrapper marker is boot-disk local: a disk replacement re-runs rollout (idempotent deploy), a matching marker skips re-deploy but the tail still delegates (wrapper decides). Rollback: revert vars in TF, re-apply, reboot this VM only; app-level rollback follows the overlay gateway order (previous ingress first).

Destroy (the data disk has `prevent_destroy`; remove that block first if you really mean to delete the Postgres data):

```bash
terraform destroy
```
