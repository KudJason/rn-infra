data "google_compute_image" "debian" {
  name    = var.boot_image
  project = "debian-cloud"
}

# The project's APIs are already enabled and shared with staging and prod, so
# this stack does not manage them: destroying it must never disable one.

resource "google_compute_address" "rs_prod_ip" {
  name   = "rn-rs-prod-ip"
  region = var.region
}

resource "google_compute_disk" "data" {
  name = "rn-rs-prod-data"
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
  base_startup_script = replace(file("${path.module}/startup-script.sh"), "__K3S_VERSION__", var.k3s_version)

  # Declarative rollout tail: appended only when bootstrap_enabled.
  # Substituted values are non-sensitive identifiers (bucket, SHAs,
  # digest, project). The archive SHA-256 must be pinned by the
  # uploader; an empty pin aborts on-VM before extraction.
  bootstrap_tail = replace(
    replace(
      replace(
        replace(
          replace(
            replace(
              replace(
                replace(
                  replace(
                    replace(
                      replace(
                        file("${path.module}/bootstrap-tail.sh"),
                        "__BOOTSTRAP_ENABLED__", var.bootstrap_enabled ? "true" : "false",
                      ),
                      "__BOOTSTRAP_BUCKET__", var.bootstrap_bucket_name,
                    ),
                    "__BOOTSTRAP_ASSET_SHA__", var.bootstrap_asset_sha,
                  ),
                  "__BOOTSTRAP_IMAGE_SHA__", var.bootstrap_image_sha,
                ),
                "__BOOTSTRAP_IMAGE_DIGEST__", var.bootstrap_image_digest,
              ),
              "__BOOTSTRAP_ARCHIVE_SHA256__", var.bootstrap_archive_sha256,
            ),
            "__BOOTSTRAP_PROJECT__", var.project_id,
          ),
          "__BOOTSTRAP_IMAGE_ARCHIVE__", var.bootstrap_image_archive_object,
        ),
        "__BOOTSTRAP_IMAGE_ARCHIVE_SHA256__", var.bootstrap_image_archive_sha256,
      ),
      "__BOOTSTRAP_BACKUP_AFTER_HEALTH__", var.backup_after_health ? "1" : "0",
    ),
    "__BOOTSTRAP_ORIGIN_TLS_OBJECT__", var.bootstrap_origin_tls_object,
  )
  # Second pass for the TLS sha256 so the nested chain above stays
  # identical in shape to the PR6-tested form (nesting regression
  # guard is test-bootstrap-tail.sh).
  bootstrap_tail_tls = replace(
    local.bootstrap_tail,
    "__BOOTSTRAP_ORIGIN_TLS_SHA256__", var.bootstrap_origin_tls_sha256,
  )

  startup_script = "${local.base_startup_script}\n${local.bootstrap_tail_tls}"
}

# Rollout metadata changes (startup-script) require a reboot to run.
# Terraform does not restart the instance on metadata updates, so the
# operator restarts rn-rs-prod-vm explicitly after apply (documented
# runbook step). Depends_on keeps bucket+SA grants ready before any
# future instance replacement. No other VM is ever targeted.

# Single-node k3s: control plane and workload share this one VM.
# Scale-up paths (documented in README, not built now):
#   1. Vertical: stop -> change machine_type (e2-medium -> e2-standard-2)
#      -> start. Disks and static IP are untouched.
#   2. Horizontal: add a k3s agent VM in this VPC joining via K3S_URL;
#      stateless units reschedule, Postgres stays on this node.
#   3. Replicas: raise deployment replicas for stateless units.
resource "google_compute_instance" "rs_prod" {
  name         = "rn-rs-prod-vm"
  machine_type = var.machine_type
  zone         = var.zone

  # Required for the vertical scale-up path (machine_type change on
  # a running instance needs a stop).
  allow_stopping_for_update = true

  labels = {
    env   = "rs-prod"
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
    source      = google_compute_disk.data.id
    device_name = "rn-rs-prod-data" # startup-script.sh finds the disk by this name
  }

  network_interface {
    network    = google_compute_network.rs_prod.id
    subnetwork = google_compute_subnetwork.rs_prod.id
    access_config {
      nat_ip = google_compute_address.rs_prod_ip.address
    }
  }

  metadata = {
    startup-script         = local.startup_script
    enable-oslogin         = var.enable_oslogin ? "TRUE" : "FALSE"
    block-project-ssh-keys = "TRUE"
  }

  service_account {
    email = google_service_account.rs_prod_vm_sa.email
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

  tags = ["rn-rs-prod-web", "rn-rs-prod-iap-ssh", "rn-rs-prod-vm"]

  lifecycle {
    # Enable-time contract (QA B1/B2): a rollout boot must carry a real
    # pinned asset + archive hash, and offline-preloaded mode must
    # carry BOTH the OCI object and its file hash. An empty asset
    # default or a half-pinned image pair can never reach the VM.
    precondition {
      condition     = !var.bootstrap_enabled || (var.bootstrap_asset_sha != "" && var.bootstrap_archive_sha256 != "" && var.bootstrap_archive_sha256 != "0000000000000000000000000000000000000000000000000000000000000000")
      error_message = "bootstrap_enabled requires a non-empty real bootstrap_archive_sha256 for the QA-pinned asset (see bootstrap.tf bucket runbook)."
    }
    precondition {
      condition     = (var.bootstrap_image_archive_object == "" && var.bootstrap_image_archive_sha256 == "") || (var.bootstrap_image_archive_object != "" && var.bootstrap_image_archive_sha256 != "" && var.bootstrap_image_archive_sha256 != "0000000000000000000000000000000000000000000000000000000000000000")
      error_message = "Offline-preloaded mode requires bootstrap_image_archive_object AND bootstrap_image_archive_sha256 together (both empty = pull-token mode)."
    }
  }
}
