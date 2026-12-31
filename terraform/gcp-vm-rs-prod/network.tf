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

# Implied deny-all at priority 65535 is the implicit backstop; the rules
# below are the explicit allows. An explicit lowest-priority deny for
# this VM's tags is kept as belt-and-braces (mirrors the documented
# ephemeral build stack pattern) and documents intent in the console.

resource "google_compute_firewall" "allow_rs_prod_web" {
  name        = "rn-rs-prod-allow-web"
  network     = google_compute_network.rs_prod.id
  priority    = 1000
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

# Explicit deny-all for this VM's tags at 950: the IAP allow (900) wins
# for :22 from the IAP range; every other ingress (including any
# broad default-network-style source) is dropped before the implied
# deny. Defense in depth if the VPC is ever peered or rules drift.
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

# Cloud NAT for egress (apt, get.k3s.io, GHCR, Stripe/Google APIs).
# AUTO_ONLY allocates an ephemeral NAT IP; no static NAT IP is held.
# The VM also has a static external IP for ingress, so NAT here only
# covers future worker VMs without external IPs (scale-up path).
resource "google_compute_router" "rs_prod" {
  name    = "rn-rs-prod-router"
  network = google_compute_network.rs_prod.id
  region  = var.region
}

resource "google_compute_router_nat" "rs_prod" {
  name                               = "rn-rs-prod-nat"
  router                             = google_compute_router.rs_prod.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}
