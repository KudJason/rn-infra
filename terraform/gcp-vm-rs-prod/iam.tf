resource "google_service_account" "rs_prod_vm_sa" {
  account_id   = "rn-rs-prod-vm-sa"
  display_name = "RuralNeighbour Rust Prod-like VM"
  project      = var.project_id
}

# Log and metric writing only. No project-wide secret access.
resource "google_project_iam_member" "rs_prod_vm_log_writer" {
  count   = var.manage_project_iam ? 1 : 0
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.rs_prod_vm_sa.email}"
}

resource "google_project_iam_member" "rs_prod_vm_metric_writer" {
  count   = var.manage_project_iam ? 1 : 0
  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.rs_prod_vm_sa.email}"
}

# File storage bucket (STORAGE_BACKEND=gcs in RN_ENV=prod refuses to
# boot without it). Dedicated to this environment; never shared with
# Python prod (ruralneighbor-prod-files) or staging buckets.
resource "google_storage_bucket" "rs_prod_files" {
  name                        = var.prod_files_bucket_name
  location                    = var.region
  uniform_bucket_level_access = true
  force_destroy               = false

  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      age = 90
    }
  }

  lifecycle_rule {
    action {
      type = "AbortIncompleteMultipartUpload"
    }
    condition {
      age = 1
    }
  }

  labels = {
    environment = "rs-prod"
    managed_by  = "terraform"
  }
}

resource "google_storage_bucket_iam_member" "rs_prod_files_vm_sa_admin" {
  bucket = google_storage_bucket.rs_prod_files.name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.rs_prod_vm_sa.email}"
}

# Nightly pg_dump bucket. Versioning on so a bad dump cannot overwrite
# the last good one within the retention window.
resource "google_storage_bucket" "rs_prod_backups" {
  name                        = var.prod_backup_bucket_name
  location                    = "US"
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  force_destroy               = false

  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      age = 30
    }
  }

  versioning {
    enabled = true
  }

  labels = {
    environment = "rs-prod"
    managed_by  = "terraform"
  }
}

resource "google_storage_bucket_iam_member" "rs_prod_backups_vm_sa_admin" {
  bucket = google_storage_bucket.rs_prod_backups.name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.rs_prod_vm_sa.email}"
}

# Dedicated rs-prod secrets are owned by secrets.tf (created here so
# apply never races a missing secret). This stack grants the VM SA
# accessor on those TF-owned keys only. Deliberately NOT granted:
#   - the shared/live keys (stripe-secret-key, gemini-api-key,
#     google-places-api-key, cf-account-id, cf-email-sending-key,
#     jwt-secret) — reusing a live key in a test environment would
#     create real payment/email side effects;
#   - mail sending key (cf-email-sending-key) — email must not send
#     real mail from this environment (lead decision). The notify
#     unit treats a missing CF_EMAIL_SENDING_KEY as unconfigured
#     (sender returns false), so boot is unaffected.
# Secret VALUES are never in Terraform: versions are added out-of-band
# by operators/deploy script (see secrets.tf). Without a version the
# app read fails closed. The grants themselves live in secrets.tf
# alongside the TF-owned secret resources (single owner, no drift).
