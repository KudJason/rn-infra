data "google_compute_image" "debian" {
  name    = var.boot_image
  project = "debian-cloud"
}

# Ephemeral one-shot Rust build VM. Reachability (lead review, 4a213fa fix):
# - Ephemeral external IP (access_config {}): proven NAT egress for apt /
#   crates.io / registries, and a stable SSH target. This VM has no proven
#   NAT/SSH without it, and IAP is denied for the operator.
# - Tagged firewall: priority-900 allow tcp/22 ONLY from var.operator_cidr
#   (/32), then priority-950 deny-all ingress for this VM's tag. Project
#   default rules may otherwise allow SSH broadly; the deny rule wins for
#   this tag by priority, and Jenkins is never exposed (loopback bind).
# - No service account is attached (default Compute Engine SA, no scopes
#   granted by this stack); no Secret Manager access, no hosted secrets.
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

  # Ephemeral external IP: proven egress NAT + SSH target. Ingress is
  # closed by the tagged firewall below (SSH /32 only, then deny-all).
  network_interface {
    network = "default"
    access_config {}
  }

  metadata = {
    startup-script         = local.startup_script
    enable-oslogin         = var.enable_oslogin ? "TRUE" : "FALSE"
    block-project-ssh-keys = "TRUE"
  }

  scheduling {
    provisioning_model  = var.spot ? "SPOT" : "STANDARD"
    on_host_maintenance = var.spot ? "TERMINATE" : "MIGRATE"
    automatic_restart   = false
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  tags       = ["rn-rs-build-ephemeral"]
  depends_on = [google_compute_firewall.deny_all_ingress, google_compute_firewall.allow_operator_ssh]
}

# --- Firewall (tagged to this VM only) --------------------------------------
# SSH from the operator /32 only. Set var.operator_cidr=null to close SSH.
resource "google_compute_firewall" "allow_operator_ssh" {
  count       = var.operator_cidr != null ? 1 : 0
  name        = "rn-rs-build-allow-ssh"
  network     = "default"
  priority    = 900
  description = "Ephemeral Rust build VM: SSH from operator /32 only"

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = [var.operator_cidr]
  target_tags   = ["rn-rs-build-ephemeral"]
}

# Deny all other ingress ahead of the broader default-network rules.
# The SSH allow above (900) wins for :22
# from the operator. Everything else — including any Jenkins port if it
# were ever bound beyond loopback — is dropped.
resource "google_compute_firewall" "deny_all_ingress" {
  name        = "rn-rs-build-deny-all"
  network     = "default"
  priority    = 950
  description = "Ephemeral Rust build VM: deny all other ingress"

  deny {
    protocol = "all"
  }

  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["rn-rs-build-ephemeral"]
}
