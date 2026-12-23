# Rust dev VM (rn-rs-dev-vm)

Single-node k3s VM for the Rust backend rewrite, fully isolated from the
existing Python dev/staging/prod environments. This stack only creates
infrastructure; application deployment is a separate step.

- VM: `rn-rs-dev-vm`, zone `us-central1-b`, `e2-medium`, STANDARD
  (not spot), Debian 12 (pinned image `debian-12-bookworm-v20260310`),
  OS Login, shielded VM.
- Disks: 50 GB `pd-balanced` boot disk; separate 20 GB `pd-balanced`
  data disk (`prevent_destroy`) mounted at `/data` by the startup
  script. The disk is formatted only when it has no filesystem.
- Network: static IP `rn-rs-dev-ip`; tags `rn-rs-dev-web`,
  `rn-rs-dev-iap-ssh`, `rn-rs-dev-vm`. Firewall allows 80/443 only from
  Cloudflare ranges and SSH only from the IAP range. Port 6443 is never
  opened. Note: the project-wide `default-allow-ssh` and
  `allow-http-https` rules still exist and apply to all instances; this
  stack does not modify them.
- Identity: service account `rn-rs-dev-vm-sa` with log/metric writing
  and per-secret access to `stripe-secret-key`, `gemini-api-key`,
  `google-places-api-key`, `cf-account-id`, `cf-email-sending-key`.
  The shared `jwt-secret` is not granted; create a dedicated
  `rs-dev-jwt-secret` for this environment before deploying the app.
- k3s: pinned version with Traefik enabled (`startup-script.sh`).
- DNS: optional proxied Cloudflare A record
  `api-rs-dev.ruralneighbor.com` (set `create_dns_record = true`, pass
  `zone_id`, and export `CLOUDFLARE_API_TOKEN`).
- State: GCS bucket `tf-state-rural-neighbor-1`, prefix
  `terraform/rs-dev` (this stack's own prefix).

## Usage

Prerequisites: Terraform >= 1.5.7, an authenticated gcloud login for
project `rural-neighbor-1`. No project is set in gcloud config, so pass
it explicitly:

```bash
export CLOUDSDK_CORE_PROJECT=rural-neighbor-1
export GOOGLE_OAUTH_ACCESS_TOKEN="$(gcloud auth print-access-token)"

cd terraform/gcp-vm-rs-dev
terraform init
terraform fmt -check
terraform validate
terraform plan -out=/tmp/rn-rs-dev.tfplan
```

Review the plan: it must be add-only (0 to change, 0 to destroy).

```bash
terraform apply /tmp/rn-rs-dev.tfplan
```

To also create the DNS record:

```bash
export CLOUDFLARE_API_TOKEN="..."   # never commit this
terraform plan -var create_dns_record=true -var zone_id=<zone-id> -out=/tmp/rn-rs-dev.tfplan
terraform apply /tmp/rn-rs-dev.tfplan
```

Verify after apply:

```bash
gcloud compute instances describe rn-rs-dev-vm --zone=us-central1-b --project=rural-neighbor-1
gcloud compute ssh rn-rs-dev-vm --zone=us-central1-b --project=rural-neighbor-1 --tunnel-through-iap --command="sudo k3s kubectl get nodes; k3s --version"
```

Destroy (the data disk has `prevent_destroy`; remove that block first
if you really mean to delete PostgreSQL data):

```bash
terraform destroy
```
