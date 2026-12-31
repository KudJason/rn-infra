output "vm_name" {
  description = "Rust production-like VM name"
  value       = google_compute_instance.rs_prod.name
}

output "vm_zone" {
  description = "Rust production-like VM zone"
  value       = google_compute_instance.rs_prod.zone
}

output "public_ip" {
  description = "Static external IP of the Rust production-like VM"
  value       = google_compute_address.rs_prod_ip.address
}

output "vpc_name" {
  description = "Dedicated VPC hosting the Rust production-like VM"
  value       = google_compute_network.rs_prod.name
}

output "subnet_name" {
  description = "Dedicated subnet hosting the Rust production-like VM"
  value       = google_compute_subnetwork.rs_prod.name
}

output "service_account_email" {
  description = "Dedicated VM service account"
  value       = google_service_account.rs_prod_vm_sa.email
}

output "files_bucket" {
  description = "Dedicated GCS bucket for rs-prod file storage (STORAGE_BACKEND=gcs)"
  value       = google_storage_bucket.rs_prod_files.name
}

output "backup_bucket" {
  description = "Dedicated GCS bucket for rs-prod nightly backups"
  value       = google_storage_bucket.rs_prod_backups.name
}

output "bootstrap_bucket" {
  description = "Dedicated GCS bucket for pinned bootstrap archive (assets-<sha>.tar.gz) and status objects"
  value       = google_storage_bucket.rs_prod_bootstrap.name
}

output "bootstrap_object" {
  description = "Pinned archive object name for the PR #4 wrapper asset (assets-<sha>.tar.gz)"
  value       = "assets-${var.bootstrap_asset_sha}.tar.gz"
}

output "bootstrap_image_archive_object" {
  description = "OCI image archive object for offline-preloaded mode (empty = GHCR pull-token mode)"
  value       = var.bootstrap_image_archive_object
}

output "ssh_command" {
  description = "SSH command (IAP tunneling)"
  value       = "gcloud compute ssh ${google_compute_instance.rs_prod.name} --zone=${google_compute_instance.rs_prod.zone} --project=${var.project_id} --tunnel-through-iap"
}
