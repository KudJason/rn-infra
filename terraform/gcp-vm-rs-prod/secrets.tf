# Dedicated Secret Manager keys for the Rust production-like env.
#
# Values are NEVER managed here: this file creates empty secrets
# (replication automatic, no payload) and grants the VM SA accessor.
# Test values are added out-of-band by the operator / deploy-prod
# script (gcloud secrets versions add ... --data-file=-), never
# committed, never in Terraform state plaintext beyond the (empty)
# secret metadata. Destroying this stack deletes these keys; the
# data disk (prevent_destroy) keeps Postgres data regardless.
#
# Inventory rationale (prod-env对照, key names only):
#   Python prod app-secrets carries SECRET_KEY/JWT, DATABASE_URL,
#   STRIPE_*, PAYPAL_*, AWS_*, TWILIO/SENDGRID, GOOGLE_*, GEMINI_*,
#   INTERNAL_*, ADMIN_API_KEY — of which Rust actually consumes:
#   DATABASE_URL, REDIS_URL, RN_SERVICE_TOKEN/INTERNAL_API_KEY
#   (platform config), STRIPE_SECRET_KEY + STRIPE_WEBHOOK_SECRET +
#   STRIPE_CONNECT_DEFAULT_COUNTRY=US (payments, code-enforced),
#   GOOGLE_PLACES_API_KEY (geo), EXPO/FCM push (optional),
#   ADMIN_API_KEY (admin facade). PayPal/AWS/Twilio/SendGrid/FBO
#   have no Rust consumer and get no key here.
#
# Alignment with ruralneighbour-rs PR #2 overlay (head 04ab364):
#   required by deploy-prod.sh: rs-prod-stripe-secret-key (sk_test_),
#     rs-prod-google-places-api-key, ghcr-ghcrio (GHCR pull bootstrap)
#   optional: rs-prod-gemini-api-key, rs-prod-stripe-webhook-secret
#   TF-owned extras kept for parity/future use (overlay generates its
#     own JWT on-VM and hard-disables email/push; these keys stay
#     empty/unused until an operator adds versions):
#     rs-prod-jwt-secret, rs-prod-cf-account-id
#   ghcr-ghcrio is owned by the legacy hybrid stack's secrets.tf
#     (google_secret_manager_secret.ghcr_credentials) and is ABSENT
#     from Secret Manager today (404, no versions) — see README
#     blocker. This stack must NOT re-declare it (would collide with
#     hybrid ownership); access is granted below only once it exists,
#     via the ghcr_pull resource gated on var.grant_ghcr_pull.

locals {
  rs_prod_secrets = {
    # Stripe test secret key (sk_test_* only; deploy guard refuses live).
    "rs-prod-stripe-secret-key" = {
      description = "rs-prod Stripe test secret key (sk_test_ only)",
    }
    # Stripe webhook signing secret for the rs-prod endpoint (test mode).
    "rs-prod-stripe-webhook-secret" = {
      description = "rs-prod Stripe webhook secret (test endpoint)",
    }
    # Dedicated JWT signing secret (never the shared jwt-secret).
    "rs-prod-jwt-secret" = {
      description = "rs-prod JWT signing secret (dedicated)",
    }
    # Gemini API key (test/billing-capped key; Rust code currently has
    # no GEMINI_* consumer, kept for parity with Python prod inventory).
    "rs-prod-gemini-api-key" = {
      description = "rs-prod Gemini API key (test)",
    }
    # Google Places API key (test project / quota-capped).
    "rs-prod-google-places-api-key" = {
      description = "rs-prod Google Places API key (test)",
    }
    # Cloudflare account id for email sender (id only, no send key ->
    # notify email stays unconfigured and sends nothing).
    "rs-prod-cf-account-id" = {
      description = "rs-prod Cloudflare account id (email unconfigured)",
    }
  }
}

resource "google_secret_manager_secret" "rs_prod" {
  for_each = local.rs_prod_secrets

  secret_id = each.key
  project   = var.project_id

  replication {
    auto {}
  }

  labels = {
    environment = "rs-prod"
    managed_by  = "terraform"
  }
}

resource "google_secret_manager_secret_iam_member" "rs_prod_vm_secrets" {
  for_each = google_secret_manager_secret.rs_prod

  secret_id = each.value.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.rs_prod_vm_sa.email}"
}

# GHCR pull credential (shared, read-only scope). Owned by the legacy
# hybrid stack; this stack only grants the VM SA accessor. Gated off
# by default because ghcr-ghcrio does not exist in Secret Manager
# today (apply would 404 exactly like the first rs-prod attempt).
# Once an operator recreates ghcr-ghcrio with a read:packages-scoped
# PAT JSON ({"GHCR_USERNAME":..., "GHCR_TOKEN":...}), flip
# var.grant_ghcr_pull=true and re-apply (add-only: 1 to add).
variable "grant_ghcr_pull" {
  description = "Grant rn-rs-prod-vm-sa secretAccessor on the shared ghcr-ghcrio pull credential. Enable only after ghcr-ghcrio exists with a read-only scoped PAT."
  type        = bool
  default     = false
}

resource "google_secret_manager_secret_iam_member" "ghcr_pull" {
  count = var.grant_ghcr_pull ? 1 : 0

  secret_id = "ghcr-ghcrio"
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.rs_prod_vm_sa.email}"
}
