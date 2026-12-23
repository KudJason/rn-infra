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
  description = "Zone for the ephemeral Rust build VM"
  type        = string
  default     = "us-central1-b"
}

variable "boot_image" {
  description = "Pinned Debian 12 image (same pin as gcp-vm-dev/gcp-vm-rs-dev). Pinned on purpose: a family lookup rolls forward on every refresh."
  type        = string
  default     = "debian-12-bookworm-v20260310"
}

variable "machine_type" {
  description = "Machine type. e2-standard-4 (4 vCPU / 16 GB) gives cargo release linking comfortable headroom; e2-medium (2 vCPU / 4 GB) was the failing profile on the 4 GB Jenkins host."
  type        = string
  default     = "e2-standard-4"
}

variable "boot_disk_size_gb" {
  description = "Boot disk size in GB (cargo target + docker layers need room; 100 GB is ample)"
  type        = number
  default     = 100
}

variable "spot" {
  description = "Use SPOT provisioning (cheapest; preemptible). Set false for STANDARD non-preemptible if a build must survive preemption."
  type        = bool
  default     = true
}

variable "auto_delete_hours" {
  description = "Self-destruct deadline in hours from boot. startup-script schedules a shutdown at this hour so a forgotten VM cannot bill indefinitely."
  type        = number
  default     = 6
}

variable "enable_oslogin" {
  description = "Enable OS Login for SSH (gcloud compute ssh --tunnel-through-iap friendly in this project; direct SSH also works where OS Login is configured project-wide)"
  type        = bool
  default     = true
}

variable "operator_cidr" {
  description = "REQUIRED operator source CIDR for SSH ingress, e.g. \"203.0.113.7/32\". The build VM accepts SSH only from this address; all other ingress is denied by the high-priority deny rule. No default on purpose: the lead must supply the current egress IP."
  type        = string
  default     = null

  validation {
    condition     = var.operator_cidr == null || can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}/32$", var.operator_cidr))
    error_message = "operator_cidr must be a single-host /32 CIDR (or null to disable SSH ingress entirely)."
  }
}

variable "jenkins_image" {
  description = "Pinned Jenkins controller image (Registry HEAD confirmed HTTP 200 by lead). Host Java 21 is the alternative; the container path pins this exact tag."
  type        = string
  default     = "jenkins/jenkins:2.555.3-lts-jdk21"
}

variable "rust_compiler_image" {
  description = "Pinned Rust compiler image. MUST equal RUST_IMAGE in ruralneighbour-rs ci/Jenkinsfile.build (Registry HEAD confirmed HTTP 200 by lead)."
  type        = string
  default     = "rust:1.99.1-bookworm"
}
