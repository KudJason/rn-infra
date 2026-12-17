# Terraform Stacks

This directory contains the Terraform stacks for RuralNeighbour infrastructure.

## Active stacks (in use — do not delete)

| Directory | Purpose | State prefix | Status |
|-----------|---------|--------------|--------|
| `gcp-vm-dev/` | Dev cluster: `rn-core-vm` (on-demand e2-medium, k3s server) + `rn-spot-mig` (zonal MIG, 1 worker) | `terraform/vm-hybrid` ⚠️ legacy prefix, kept for compatibility | ✅ In use |
| `gcp-vm-staging/` | Staging VM (single-node e2-medium, k3s) | `terraform/vm-staging` | ✅ In use |
| `gcp-vm-production/` | Production: `rn-prod-core-vm` + regional worker MIG (`rn-prod-workers-igm-v6`, autoscaled 1–3, health-checked) | `terraform/vm-production` | ✅ In use |
| `cloudflare/` | Cloudflare DNS records, WAF rules, SSL/TLS | `terraform/cloudflare` | ✅ In use (partially stubbed — see note below) |

### gcp-vm-dev/ notes (read before touching it)

`gcp-vm-dev/` was promoted out of `_deprecated/gcp-vm-hybrid/` because it is **not** retired: it owns the
whole dev cluster. Its GCS state object keeps the historical prefix `terraform/vm-hybrid` on purpose —
`cloudflare/` reads `outputs.core_vm_ip` from it (see below), so renaming the prefix would break DNS.
The state object is the identifier; the directory name is not.

Two landmines were found and fixed during the promotion (both would have replaced live resources):

1. **`var.zone` defaulted to `us-central1-a` while the live dev cluster runs in `us-central1-b`.**
   `zone` is ForceNew for the VM, the data disk, the snapshot attachment, the MIG and the template, so a
   plain `terraform apply` would have rebuilt all of them — destroying `rn-core-vm` and `rn-core-data-disk`.
   The default is now `us-central1-b`.
2. **The boot image was resolved by family (`debian-12`)**, so every refresh rolled it forward
   (`v20260310` → `v20261116`) and marked the instance template ForceNew. The image is now pinned via
   `var.boot_image`. Bumping it is a deliberate act with its own consequences: the MIG replaces the
   worker (update policy `OPPORTUNISTIC`/`SUBSTITUTE`), and the worker's boot disk holds the dev
   PostGIS local-path PV. Migrate stateful pods off the worker before touching the template.

`metadata["GHCR_TOKEN"]` and `metadata["ssh-keys"]` are ignored on the core VM because they only exist
on the live box (injected by hand / by gcloud). Removing them would break the next boot's image pull.

Known pending diff: the embedded `startup-script` in `on_demand_vm.tf` is newer than what is baked on
`rn-core-vm` — it reads GHCR credentials from Secret Manager (`ghcr-ghcrio`) instead of the
`GHCR_TOKEN` metadata key. Applying it creates that secret + its IAM binding; add a secret *version*
before the next reboot, or the boot-time image pull fails.

### cloudflare/ notes

- `cloudflare/providers.tf` reads **remote state** via `data "terraform_remote_state" "gcp_vm"`
  (`prefix = "terraform/vm-hybrid"`, GCS bucket `tf-state-rural-neighbor-1`) to resolve
  `outputs.core_vm_ip` for `dns_waf.tf` / `outputs.tf`.
- ⚠️ This is a **live runtime dependency on the GCS state object `terraform/vm-hybrid`**, not on the
  module source directory. Do not delete or rename that state object until `cloudflare/` is refactored
  to read the VM IP from another source.
- Some DNS records / zone settings are still stubbed (only the A record + proxy are wired up).

## Deprecated Modules (do not use)

| Module | Why deprecated |
|--------|----------------|
| `_deprecated/gcp-minimal-gke/` | GKE Autopilot stack; superseded by **k3s on a VM**. Never applied to the live env. Referenced only by archived scripts (`scripts/deployment/archive/gcp-complete-deployment.sh`) and archived docs. |
| ~~`gcp-vm-compose/`~~ | Single-VM Docker Compose experiment; **deleted** (never adopted, no runtime references). |

## State Backends

All stacks use the same GCS bucket `tf-state-rural-neighbor-1`:

| Stack | State prefix |
|-------|-------------|
| `gcp-vm-dev/` | `terraform/vm-hybrid` (legacy name, still live — see note above) |
| `gcp-vm-staging/` | `terraform/vm-staging` |
| `gcp-vm-production/` | `terraform/vm-production` |
| `cloudflare/` | `terraform/cloudflare` |

## CI / Scripts

There are **no** Terraform invocations in `.github/workflows/`. The only script that referenced a
now-moved module is the archived `scripts/deployment/archive/gcp-complete-deployment.sh` (dead code,
not invoked by any active pipeline).

## Auth for local plans

`gcloud` cannot write its config directory inside this sandbox. To plan against the GCS backend, use a
copy of the gcloud config plus a short-lived OAuth token:

```bash
mkdir -p .tmp-gcloud && cp -R ~/.config/gcloud/. .tmp-gcloud/
CLOUDSDK_CONFIG=$PWD/.tmp-gcloud gcloud config set account jason.jia87@gmail.com
export GOOGLE_OAUTH_ACCESS_TOKEN=$(CLOUDSDK_CONFIG=$PWD/.tmp-gcloud gcloud auth print-access-token)
cd infra/terraform/gcp-vm-dev && terraform init -reconfigure && terraform plan
rm -rf .tmp-gcloud   # contains refresh tokens
```
