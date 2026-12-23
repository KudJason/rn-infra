# Dedicated service account for the ephemeral build VM.
# Grants NOTHING by default: no Secret Manager access, no project IAM.
# The build never needs hosted credentials -- source arrives over the
# authenticated gcloud SSH channel and the image leaves the same way.
# Logging/metrics writers are opt-in via var.manage_project_iam (default
# false) to honour "no project IAM edits" for this stack.
resource "google_service_account" "build" {
  account_id   = "rn-rs-build-ephemeral-sa"
  display_name = "RuralNeighbour ephemeral Rust build VM"
  project      = var.project_id
}

variable "manage_project_iam" {
  description = "Create log/metrics writer bindings for the build SA. Default false: this stack performs no project IAM edits unless explicitly enabled."
  type        = bool
  default     = false
}

resource "google_project_iam_member" "log_writer" {
  count   = var.manage_project_iam ? 1 : 0
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.build.email}"
}

resource "google_project_iam_member" "metric_writer" {
  count   = var.manage_project_iam ? 1 : 0
  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.build.email}"
}
