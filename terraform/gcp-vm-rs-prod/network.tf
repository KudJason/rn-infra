# Dedicated VPC for the Rust production-like environment.
#
# Why a dedicated network (not the project "default" network):
# the default network carries project-wide rules that would otherwise
# expose this VM far beyond its intended surface, e.g.
#   - default-allow-ssh      0.0.0.0/0 -> tcp:22   (priority 65534)
#   - default-allow-internal 10.128.0.0/9 -> all   (priority 65534)
#   - allow-http-https       0.0.0.0/0 -> 80,443   (priority 1000)
# Firewall rules are network-scoped, so placing the VM in its own VPC
# removes it from every one of those rules without touching them.
# This stack never modifies the default network or its rules.
# Cost of a dedicated VPC is zero; the trade-off is that VPC peering
# to the default network (if ever needed) is a separate follow-up.

resource "google_compute_network" "rs_prod" {
  name                    = "rn-rs-prod-vpc"
  auto_create_subnetworks = false
  description             = "Dedicated VPC for Rust production-like single-node k3s VM (rn-rs-prod-vm). Isolated from project default network rules."
}

resource "google_compute_subnetwork" "rs_prod" {
  name          = "rn-rs-prod-subnet"
  ip_cidr_range = var.subnet_cidr
  region        = var.region
  network       = google_compute_network.rs_prod.id
  description   = "us-central1 subnet for rn-rs-prod-vm"
}

# Priority order (lower wins): IAP SSH 900 < deny-all 950 < web 1000
# is WRONG if deny sits between the two allows (web would be denied).
# Correct order: both allows (900 SSH, 910 web) beat the deny (950),
# which beats the implied deny (65535). Web was 1000 in the first
# apply and Cloudflare ingress was therefore dropped; fixed to 910.

resource "google_compute_firewall" "allow_rs_prod_web" {
  name        = "rn-rs-prod-allow-web"
  network     = google_compute_network.rs_prod.id
  priority    = 910
  description = "Rust prod-like VM: HTTP/HTTPS from Cloudflare edge only"

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }

  source_ranges = var.cloudflare_ipv4_ranges
  target_tags   = ["rn-rs-prod-web"]
}

resource "google_compute_firewall" "allow_rs_prod_iap_ssh" {
  name        = "rn-rs-prod-allow-iap-ssh"
  network     = google_compute_network.rs_prod.id
  priority    = 900
  description = "Rust prod-like VM: SSH via IAP tunneling only"

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = [var.iap_range]
  target_tags   = ["rn-rs-prod-iap-ssh"]
}

# Explicit deny-all for this VM's tags at 950: both allows (SSH 900,
# web 910) win first; every other ingress is dropped before the
# implied deny. Defense in depth if the VPC is ever peered or rules drift.
resource "google_compute_firewall" "deny_all_rs_prod_ingress" {
  name        = "rn-rs-prod-deny-all"
  network     = google_compute_network.rs_prod.id
  priority    = 950
  description = "Rust prod-like VM: deny all ingress except explicit allows above"

  deny {
    protocol = "all"
  }

  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["rn-rs-prod-web", "rn-rs-prod-iap-ssh", "rn-rs-prod-vm"]
}

# No Cloud NAT in this stack. The single VM already has a static
# external IP (access_config nat_ip), which provides both ingress
# and egress for apt/get.k3s.io/GHCR/API calls — NAT would be pure
# redundant cost (~$0.044/hr region fee + per-GB) for zero benefit.
# If a future worker VM joins without an external IP (scale-up),
# add router+NAT then, scoped to that subnet only.
