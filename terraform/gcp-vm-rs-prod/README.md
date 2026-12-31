# Rust production-like VM (rn-rs-prod-vm) — single-node k3s

Single production-like VM for the Rust backend (owner decision: "集群要搭建，但是只用1台服务器， 还是要有scale up的能力"). One GCE VM runs a single-node k3s cluster: control plane and workload share the same host. The six Rust units, PostgreSQL (PostGIS) and Redis run as pods on this node. **No second VM, no Cloud SQL, no load balancer** in this stack.

This stack creates infrastructure. Application assets are owned by `ruralneighbour-rs` (overlay `prod` + `deploy-prod.sh`); rollout has two auditable paths: the Jenkins `rs-deploy-prod` SSH path (primary, once IAP/Jenkins credentials exist) and the **declarative bootstrap tail** in this stack (fallback when no login path exists): the instance startup-script downloads a pinned archive from the dedicated bootstrap bucket via the VM SA, verifies SHA-256, and runs `deploy-prod.sh` as root on boot. No interactive shell, no new IAM grant, no public ingress is involved.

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

GHCR pull contract (overlay owner): the normal path is Jenkins `rs-deploy-prod` exchanging `github-gh-token` on the agent for a ~5-minute `repository:kudjason/rn-rs:pull` token and creating `ghcr-secret` server-side; the PAT itself never reaches the VM. For the startup-script fallback there is no SSH stdin, so one of these must be ready before `bootstrap_enabled=true`: (a) a dedicated Secret Manager key `rs-prod-ghcr-pull` holding a pull-only token (VM SA accessor; never in metadata/state/logs), read by a bootstrap pre-step that creates `ghcr-secret` before `deploy-prod.sh`; or (b) the legacy `ghcr-ghcrio` recreated (read-only `read:packages`) plus `terraform apply -var grant_ghcr_pull=true`. Until then `deploy-prod.sh` fails closed at the pull-secret step. Never reuse a write-scoped PAT. The bootstrap tail itself stores no credential.

Then verify:

```bash
gcloud compute instances describe rn-rs-prod-vm --zone=us-central1-b --project=rural-neighbor-1
gcloud compute ssh rn-rs-prod-vm --zone=us-central1-b --project=rural-neighbor-1 --tunnel-through-iap --command="sudo k3s kubectl get nodes; k3s --version"
```

## Declarative bootstrap (startup-script rollout)

Pinned inputs (variables, defaults shown for the current rollout):

- `bootstrap_asset_sha` = ruralneighbour-rs deploy-assets commit (contains `deploy/`, `crates/*/migrations/`)
- `bootstrap_image_sha` / `bootstrap_image_digest` = image code SHA + immutable GHCR digest from `rs-build-and-push` (must be ancestor of asset SHA)
- `bootstrap_archive_sha256` = SHA-256 of `assets-<asset_sha>.tar.gz` (required when enabled; computed by uploader, pinned at apply)
- `bootstrap_enabled` = false until archive + digest + GHCR credential are ready

Build + upload the archive (overlay owner; deterministic listing, no `.git`):

```bash
SHA=90d61f6809e3a3dcfc154bdc3cbf83e9efb944b1
git -C ruralneighbour-rs archive "$SHA" deploy crates | gzip -9 > /tmp/assets-$SHA.tar.gz
sha256sum /tmp/assets-$SHA.tar.gz
gcloud storage cp /tmp/assets-$SHA.tar.gz gs://rn-rs-prod-bootstrap-rural-neighbor-1/assets-$SHA.tar.gz --project=rural-neighbor-1
```

Then pin the digest and enable (review the plan: bucket+grant add, instance metadata update only — no replacement):

```bash
terraform apply -var bootstrap_enabled=true -var bootstrap_archive_sha256=<64hex-from-above>
# metadata change takes effect on next boot; restart only this VM:
gcloud compute instances reset rn-rs-prod-vm --zone=us-central1-b --project=rural-neighbor-1
```

On-VM behaviour (idempotent): hostname guard (`rn-rs-prod-vm` only) → download via VM SA (metadata token, `gcloud` if present) → SHA-256 verify → extract to `/opt/ruralneighbour-rs-bootstrap` → wait for k3s API → `REPO_ROOT=<extract> VM_IP=<external> bash deploy/dev/deploy-prod.sh <digest>` → stamp `/data/.rn-rs-prod-bootstrap-stamp` (asset+image+digest). Matching stamp on later boots = no-op. Non-sensitive phase lines go to the serial console (`BOOTSTRAP_STATUS …`) and `/var/log/rn-rs-prod-bootstrap.log`; a 50-line tail is best-effort uploaded to `status/<asset-sha>.txt` in the same bucket. No secret value is ever printed, stored in metadata/state, or included in status. Rollback: revert `bootstrap_enabled`/SHAs in TF, re-apply, reboot this VM only; app-level rollback follows the overlay gateway order (previous ingress first).

Destroy (the data disk has `prevent_destroy`; remove that block first if you really mean to delete the Postgres data):

```bash
terraform destroy
```
