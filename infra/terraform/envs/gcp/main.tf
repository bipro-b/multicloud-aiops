terraform {
  required_version = ">= 1.10"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0, < 7.0"
    }
  }
  backend "gcs" {}
}

provider "google" {
  project = var.project_id
  region  = var.region
}

module "cluster" {
  source            = "../../modules/gcp-gke"
  name              = var.name
  project_id        = var.project_id
  region            = var.region
  zone              = var.zone
  api_allowed_cidrs = var.api_allowed_cidrs
  labels            = { project = var.name, env = "demo", cloud = "gcp" }
}

# ---- GitHub Actions Workload Identity Federation (keyless CI) -----------
resource "google_project_service" "iam" {
  for_each           = var.github_repo == "" ? toset([]) : toset(["iamcredentials.googleapis.com", "sts.googleapis.com"])
  service            = each.value
  disable_on_destroy = false
}

resource "google_iam_workload_identity_pool" "github" {
  count                     = var.github_repo == "" ? 0 : 1
  workload_identity_pool_id = "github-pool"
}

resource "google_iam_workload_identity_pool_provider" "github" {
  count                              = var.github_repo == "" ? 0 : 1
  workload_identity_pool_id          = google_iam_workload_identity_pool.github[0].workload_identity_pool_id
  workload_identity_pool_provider_id = "github"

  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.repository" = "assertion.repository"
  }
  attribute_condition = "assertion.repository == '${var.github_repo}'"
  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account" "github_terraform" {
  count      = var.github_repo == "" ? 0 : 1
  account_id = "github-terraform"
}

# Broad for a demo; scope down (container.admin, compute.networkAdmin, ...) for prod.
resource "google_project_iam_member" "github_terraform" {
  for_each = var.github_repo == "" ? toset([]) : toset([
    "roles/editor",
    "roles/resourcemanager.projectIamAdmin",
    "roles/iam.serviceAccountAdmin",
    "roles/iam.workloadIdentityPoolAdmin",
  ])
  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.github_terraform[0].email}"
}

resource "google_service_account_iam_member" "github_wif" {
  count              = var.github_repo == "" ? 0 : 1
  service_account_id = google_service_account.github_terraform[0].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github[0].name}/attribute.repository/${var.github_repo}"
}
