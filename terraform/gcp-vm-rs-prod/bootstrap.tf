# Declarative bootstrap archive bucket for rn-rs-prod-vm.
#
# The VM has no SSH login path (IAP/OS Login intentionally not granted
# to the operator). Rollout therefore runs as root from the instance
# startup-script: download a pinned deploy-assets archive from this
# bucket via the VM service account (metadata server), verify its
# SHA-256, extract, and run deploy-prod.sh. No secret value, PAT,
# kubeconfig, or interactive shell is involved.
#
# Bucket is dedicated to this stack. Objects are content-addressed by
# asset SHA. Uploads are performed out-of-band by the build/overlay
# owner (see README runbook); Terraform only creates the bucket and
# grants. TF never reads object contents, so no payload enters state.

resource "google_storage_bucket" "rs_prod_bootstrap" {
  name                        = var.bootstrap_bucket_name
  location                    = var.region
  uniform_bucket_level_access = true
  force_destroy               = false
  public_access_prevention    = "enforced"

  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      age = 90
    }
  }

  labels = {
    environment = "rs-prod"
    purpose     = "bootstrap-archive"
    managed_by  = "terraform"
  }
}

# VM SA: read archives + write run-state objects under status/.
resource "google_storage_bucket_iam_member" "rs_prod_bootstrap_vm_sa" {
  bucket = google_storage_bucket.rs_prod_bootstrap.name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.rs_prod_vm_sa.email}"
}
