terraform {
  required_version = ">= 1.5.7"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 5.0"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "5.12.0"
    }
  }

  backend "gcs" {
    bucket = "tf-state-rural-neighbor-1"
    prefix = "terraform/rs-dev"
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

# Cloudflare provider automatically reads CLOUDFLARE_API_TOKEN from the
# environment (same pattern as terraform/cloudflare). Never pass the token
# as a Terraform variable.
provider "cloudflare" {
  api_token = try(var.api_token, null)
}
