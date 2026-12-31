variable "project_id" {
  description = "GCP Project ID"
  type        = string
  default     = "rural-neighbor-1"
}

variable "region" {
  description = "GCP region"
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "GCP zone for the Rust production-like VM (single-node k3s)"
  type        = string
  default     = "us-central1-b"
}

variable "boot_image" {
  description = "Pinned Debian 12 image name (same pin as terraform/gcp-vm-dev and gcp-vm-rs-dev). Pinned on purpose: a family lookup rolls forward on every refresh."
  type        = string
  default     = "debian-12-bookworm-v20260310"
}

variable "machine_type" {
  description = "Machine type for the single-node Rust prod-like VM. e2-medium (2 vCPU / 4 GB) is the proven rs-dev profile for the six Rust units + Postgres + Redis; scale vertically to e2-standard-2 (8 GB) without changing disks or IP. See README capacity notes."
  type        = string
  default     = "e2-medium"
}

variable "boot_disk_size_gb" {
  description = "Boot disk size in GB"
  type        = number
  default     = 50
}

variable "data_disk_size_gb" {
  description = "Persistent data disk size in GB (PostgreSQL data lives here; /data mount)"
  type        = number
  default     = 50
}

variable "k3s_version" {
  description = "Pinned k3s version. Bump deliberately; do not float to latest."
  type        = string
  default     = "v1.34.1+k3s1"
}

variable "enable_oslogin" {
  description = "Enable OS Login for SSH (recommended; paired with block-project-ssh-keys)"
  type        = bool
  default     = true
}

variable "subnet_cidr" {
  description = "Primary range of the dedicated rs-prod subnet. Must not overlap the default network range 10.128.0.0/20."
  type        = string
  default     = "10.129.0.0/24"
}

variable "cloudflare_ipv4_ranges" {
  description = "Cloudflare IPv4 ranges allowed to reach the origin on 80/443 (same list as terraform/gcp-vm-dev)"
  type        = list(string)
  default = [
    "173.245.48.0/20",
    "103.21.244.0/22",
    "103.22.200.0/22",
    "103.31.4.0/22",
    "141.101.64.0/18",
    "108.162.192.0/18",
    "190.93.240.0/20",
    "188.114.96.0/20",
    "197.234.240.0/22",
    "198.41.128.0/17",
    "162.158.0.0/15",
    "104.16.0.0/13",
    "104.24.0.0/14",
    "172.64.0.0/13",
    "131.0.72.0/22"
  ]
}

variable "iap_range" {
  description = "IAP TCP tunneling source range. SSH is reachable through IAP only (gcloud compute ssh --tunnel-through-iap)."
  type        = string
  default     = "35.235.240.0/20"
}

variable "prod_files_bucket_name" {
  description = "GCS bucket for rs-prod file storage (profile photos via STORAGE_BACKEND=gcs). Must be globally unique and empty at plan time."
  type        = string
  default     = "ruralneighbor-rs-prod-files"
}

variable "prod_backup_bucket_name" {
  description = "GCS bucket for rs-prod nightly pg_dump backups"
  type        = string
  default     = "rn-rs-prod-backups-rural-neighbor-1"
}

variable "manage_project_iam" {
  description = "Grant the VM log and metric writing at project level. Needs project IAM admin rights, which the usual operator account does not have. Leave false."
  type        = bool
  default     = false
}
