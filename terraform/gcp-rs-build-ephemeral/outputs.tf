output "vm_name" {
  description = "Ephemeral build VM name"
  value       = google_compute_instance.build.name
}

output "vm_zone" {
  description = "Ephemeral build VM zone"
  value       = google_compute_instance.build.zone
}

output "machine_type" {
  description = "Build VM machine type"
  value       = google_compute_instance.build.machine_type
}

output "ssh_command" {
  description = "SSH command (authenticated gcloud channel; OS Login, no public Jenkins)"
  value       = "gcloud compute ssh ${google_compute_instance.build.name} --zone=${google_compute_instance.build.zone} --project=${var.project_id}"
}

output "cleanup_command" {
  description = "Destroy the ephemeral VM and everything this stack created"
  value       = "terraform -chdir=terraform/gcp-rs-build-ephemeral destroy"
}
