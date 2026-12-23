output "vm_name" {
  description = "Rust dev VM name"
  value       = google_compute_instance.rs_dev.name
}

output "vm_zone" {
  description = "Rust dev VM zone"
  value       = google_compute_instance.rs_dev.zone
}

output "public_ip" {
  description = "Static external IP of the Rust dev VM"
  value       = google_compute_address.rs_dev_ip.address
}

output "ssh_command" {
  description = "SSH command (IAP tunneling)"
  value       = "gcloud compute ssh ${google_compute_instance.rs_dev.name} --zone=${google_compute_instance.rs_dev.zone} --project=${var.project_id} --tunnel-through-iap"
}

output "dns_record" {
  description = "Cloudflare DNS record for the Rust dev API (only when create_dns_record = true)"
  value       = var.create_dns_record ? cloudflare_dns_record.api_rs_dev_a[0].name : null
}
