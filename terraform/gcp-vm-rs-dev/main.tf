data "google_compute_image" "debian" {
  name    = var.boot_image
  project = "debian-cloud"
}

resource "google_project_service" "enabled" {
  for_each = toset([
    "compute.googleapis.com",
    "iam.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "secretmanager.googleapis.com",
  ])
  project = var.project_id
  service = each.value
}

resource "google_compute_address" "rs_dev_ip" {
  name   = "rn-rs-dev-ip"
  region = var.region
}

resource "google_compute_disk" "data" {
  name = "rn-rs-dev-data"
  type = "pd-balanced"
  zone = var.zone
  size = var.data_disk_size_gb

  lifecycle {
    prevent_destroy = true
  }
}

locals {
  # Plain replace (not templatefile) so shell ${...} expansions in the
  # script are left untouched; only the version placeholder is substituted.
  startup_script = replace(file("${path.module}/startup-script.sh"), "__K3S_VERSION__", var.k3s_version)
}

resource "google_compute_instance" "rs_dev" {
  name         = "rn-rs-dev-vm"
  machine_type = var.machine_type
  zone         = var.zone

  labels = {
    env   = "rs-dev"
    owner = "jason"
  }

  boot_disk {
    initialize_params {
      image = data.google_compute_image.debian.self_link
      size  = var.boot_disk_size_gb
      type  = "pd-balanced"
    }
  }

  attached_disk {
    source = google_compute_disk.data.id
  }

  network_interface {
    network = "default"
    access_config {
      nat_ip = google_compute_address.rs_dev_ip.address
    }
  }

  metadata = {
    startup-script         = local.startup_script
    enable-oslogin         = var.enable_oslogin ? "TRUE" : "FALSE"
    block-project-ssh-keys = "TRUE"
  }

  service_account {
    email = google_service_account.rs_dev_vm_sa.email
    scopes = [
      "https://www.googleapis.com/auth/cloud-platform"
    ]
  }

  scheduling {
    provisioning_model  = "STANDARD"
    automatic_restart   = true
    on_host_maintenance = "MIGRATE"
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  tags = ["rn-rs-dev-web", "rn-rs-dev-iap-ssh", "rn-rs-dev-vm"]

  depends_on = [
    google_project_service.enabled,
  ]
}

# --- Firewall ---------------------------------------------------------------
# Web: 80/443 only from Cloudflare edge ranges, only to this VM's tag.
resource "google_compute_firewall" "allow_rs_dev_web" {
  name        = "rn-rs-dev-allow-web"
  network     = "default"
  priority    = 1000
  description = "Rust dev VM: HTTP/HTTPS from Cloudflare edge only"

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }

  source_ranges = var.cloudflare_ipv4_ranges
  target_tags   = ["rn-rs-dev-web"]
}

# SSH: only through IAP tunneling (gcloud compute ssh --tunnel-through-iap).
# NOTE: the project still has the pre-existing project-wide default-allow-ssh
# rule (0.0.0.0/0 -> tcp:22 on all instances). This stack does not modify it;
# tightening it is a separate, project-wide change. Port 6443 is never opened.
resource "google_compute_firewall" "allow_rs_dev_iap_ssh" {
  name        = "rn-rs-dev-allow-iap-ssh"
  network     = "default"
  priority    = 900
  description = "Rust dev VM: SSH via IAP tunneling only"

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = [var.iap_range]
  target_tags   = ["rn-rs-dev-iap-ssh"]
}
