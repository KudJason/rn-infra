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
  description = "GCP zone for the Rust dev VM"
  type        = string
  default     = "us-central1-b"
}

variable "boot_image" {
  description = "Pinned Debian 12 image name (same pin as terraform/gcp-vm-dev). Pinned on purpose: a family lookup rolls forward on every refresh."
  type        = string
  default     = "debian-12-bookworm-v20260310"
}

variable "machine_type" {
  description = "Machine type for the Rust dev VM"
  type        = string
  default     = "e2-medium" # 2 vCPU, 4GB RAM
}

variable "boot_disk_size_gb" {
  description = "Boot disk size in GB"
  type        = number
  default     = 50
}

variable "data_disk_size_gb" {
  description = "Persistent data disk size in GB (PostgreSQL data lives here)"
  type        = number
  default     = 20
}

variable "k3s_version" {
  description = "Pinned k3s version. Bump deliberately; do not float to latest."
  type        = string
  default     = "v1.34.1+k3s1"
}

variable "enable_oslogin" {
  description = "Enable OS Login for SSH (recommended)"
  type        = bool
  default     = true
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
  description = "IAP TCP tunneling source range. SSH is intended to be reachable through IAP only (gcloud compute ssh --tunnel-through-iap)."
  type        = string
  default     = "35.235.240.0/20"
}

variable "create_dns_record" {
  description = "Create the Cloudflare A record for api-rs-dev. Requires CLOUDFLARE_API_TOKEN (and var.zone_id). Leave false when no token is available; the VM stack still applies cleanly."
  type        = bool
  default     = false
}

variable "zone_id" {
  description = "Cloudflare Zone ID for ruralneighbor.com. Only used when create_dns_record is true."
  type        = string
  default     = null
}

variable "api_token" {
  description = "Cloudflare API token. Prefer the CLOUDFLARE_API_TOKEN environment variable (same pattern as terraform/cloudflare); set via TF_VAR_api_token only if needed. Never commit a value."
  type        = string
  default     = null
  sensitive   = true
}

variable "manage_project_iam" {
  description = "Grant the VM log and metric writing at project level. Needs project IAM admin rights, which the usual operator account does not have."
  type        = bool
  default     = false
}
