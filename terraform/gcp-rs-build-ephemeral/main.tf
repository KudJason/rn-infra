data "google_compute_image" "debian" {
  name    = var.boot_image
  project = "debian-cloud"
}

# Ephemeral one-shot Rust build VM. Isolated by design:
# - NO public IP (no access_config): outbound-only NAT is enough for apt /
#   crates.io / container registries; nothing inbound is reachable.
# - NO firewall rules are managed by this stack; the VM tag below selects
#   no allow rule, so even the project default rules do not expose it
#   beyond OS Login SSH (which requires an authenticated gcloud session).
# - Jenkins (if used) binds 127.0.0.1 only and is reached through an SSH
#   local forward; there is no public controller and no hosted secret.
# - auto_delete boot disk + scheduled self-shutdown bound the lifetime;
#   `terraform destroy` removes everything this stack created.

locals {
  startup_script = replace(
    file("${path.module}/startup-script.sh"),
    "__AUTO_DELETE_HOURS__",
    tostring(var.auto_delete_hours),
  )
}

resource "google_compute_instance" "build" {
  name         = "rn-rs-build-ephemeral"
  machine_type = var.machine_type
  zone         = var.zone

  labels = {
    env     = "rs-build-ephemeral"
    owner   = "jason"
    purpose = "rust-image-build"
  }

  boot_disk {
    auto_delete = true
    initialize_params {
      image = data.google_compute_image.debian.self_link
      size  = var.boot_disk_size_gb
      type  = "pd-balanced"
    }
  }

  # Deliberately NO access_config: no external IP, no inbound surface.
  network_interface {
    network = "default"
  }

  metadata = {
    startup-script         = local.startup_script
    enable-oslogin         = var.enable_oslogin ? "TRUE" : "FALSE"
    block-project-ssh-keys = "TRUE"
  }

  service_account {
    email = google_service_account.build.email
    # Narrowest useful scope set. No Secret Manager, no storage admin.
    scopes = [
      "https://www.googleapis.com/auth/logging.write",
      "https://www.googleapis.com/auth/monitoring.write",
      "https://www.googleapis.com/auth/devstorage.read_only",
    ]
  }

  scheduling {
    provisioning_model = var.spot ? "SPOT" : "STANDARD"
    on_host_maintenance = var.spot ? "TERMINATE" : "MIGRATE"
    automatic_restart   = false
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  tags = ["rn-rs-build-ephemeral"]
}
