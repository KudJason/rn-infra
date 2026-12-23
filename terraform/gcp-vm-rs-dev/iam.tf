resource "google_service_account" "rs_dev_vm_sa" {
  account_id   = "rn-rs-dev-vm-sa"
  display_name = "RuralNeighbour Rust Dev VM"
  project      = var.project_id
}

# Log and metric writing only. No project-wide secret access.
resource "google_project_iam_member" "rs_dev_vm_log_writer" {
  count   = var.manage_project_iam ? 1 : 0
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.rs_dev_vm_sa.email}"
}

resource "google_project_iam_member" "rs_dev_vm_metric_writer" {
  count   = var.manage_project_iam ? 1 : 0
  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.rs_dev_vm_sa.email}"
}

# Additive per-secret access: only the individually named secrets below.
# The shared jwt-secret is deliberately NOT granted; this environment gets
# its own JWT secret (rs-dev-jwt-secret) which must be created separately
# before any application can read it.
locals {
  rs_dev_secret_ids = toset([
    "stripe-secret-key",
    "gemini-api-key",
    "google-places-api-key",
    "cf-account-id",
    "cf-email-sending-key",
  ])
}

resource "google_secret_manager_secret_iam_member" "rs_dev_vm_secrets" {
  for_each = local.rs_dev_secret_ids

  secret_id = each.value
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.rs_dev_vm_sa.email}"
}
