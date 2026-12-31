terraform {
  required_version = ">= 1.5.7"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 5.0"
    }
  }

  # Dedicated state prefix: destroying this stack touches nothing else.
  # Existing prefixes (vm-production, vm-staging, vm-hybrid, rs-dev,
  # rs-build-ephemeral, cloudflare) are never reused by this stack.
  backend "gcs" {
    bucket = "tf-state-rural-neighbor-1"
    prefix = "terraform/rs-prod"
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}
