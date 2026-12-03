terraform {
  required_version = ">= 1.10"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 4.0, < 5.0"
    }
  }
  backend "azurerm" {}
}

provider "azurerm" {
  features {
    resource_group {
      prevent_deletion_if_contains_resources = false # demo: nightly destroy
    }
  }
  subscription_id = var.subscription_id
}

module "cluster" {
  source            = "../../modules/azure-aks"
  name              = var.name
  location          = var.location
  api_allowed_cidrs = var.api_allowed_cidrs
  tags              = { project = var.name, env = "demo", cloud = "azure" }
}

# ---- GitHub Actions OIDC via user-assigned managed identity (no app registration needed)
resource "azurerm_resource_group" "ci" {
  count    = var.github_repo == "" ? 0 : 1
  name     = "${var.name}-ci-rg"
  location = var.location
}

resource "azurerm_user_assigned_identity" "github" {
  count               = var.github_repo == "" ? 0 : 1
  name                = "${var.name}-github-terraform"
  location            = var.location
  resource_group_name = azurerm_resource_group.ci[0].name
}

resource "azurerm_federated_identity_credential" "github" {
  for_each = var.github_repo == "" ? {} : {
    pr  = "repo:${var.github_repo}:pull_request"
    env = "repo:${var.github_repo}:environment:infra-azure"
  }
  name                = "github-${each.key}"
  resource_group_name = azurerm_resource_group.ci[0].name
  parent_id           = azurerm_user_assigned_identity.github[0].id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = "https://token.actions.githubusercontent.com"
  subject             = each.value
}

# Contributor on the subscription for a demo; scope to resource groups for prod.
resource "azurerm_role_assignment" "github" {
  count                = var.github_repo == "" ? 0 : 1
  scope                = "/subscriptions/${var.subscription_id}"
  role_definition_name = "Contributor"
  principal_id         = azurerm_user_assigned_identity.github[0].principal_id
}
