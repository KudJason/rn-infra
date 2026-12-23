# DNS for the Rust dev environment: api-rs-dev.ruralneighbor.com.
# Only created when create_dns_record = true and a Cloudflare token is
# available via CLOUDFLARE_API_TOKEN (provider auto-reads it; same pattern
# as terraform/cloudflare and scripts/update-cloudflare-dns.sh).
resource "cloudflare_dns_record" "api_rs_dev_a" {
  count = var.create_dns_record ? 1 : 0

  zone_id = var.zone_id
  name    = "api-rs-dev"
  type    = "A"
  content = google_compute_address.rs_dev_ip.address
  proxied = true
  ttl     = 1 # Auto
  comment = "Rust dev API gateway - points to rn-rs-dev-vm"
}

# SSL mode note: terraform/cloudflare documents the zone as "Flexible"
# (edge terminates TLS, Cloudflare connects to origin over plain HTTP).
# Under Flexible the origin needs no certificate, but traffic between
# Cloudflare and the VM is unencrypted. Verify the live zone mode in the
# Cloudflare dashboard (SSL/TLS -> Overview) before exposing real data;
# switch to Full (Strict) and install an Origin CA certificate on the
# VM's Traefik ingress if confidentiality in transit is required.
