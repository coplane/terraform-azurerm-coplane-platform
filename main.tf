# One app platform cluster (coplane/platform) in a customer's Azure subscription: AKS with
# workload identity, the shared ingress, the registry and the model. The customer's
# onboarding deployment (coplane/platform onboarding/azure) creates the resource groups and
# the identities whose roles CoPlane can't grant; this module finds them by name_prefix.
# It installs Argo CD and points it at the platform bundle; Argo CD installs the rest
# (bootstrap.tf).

terraform {
  required_version = ">= 1.9"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.81"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.1"
    }
  }
}

data "azurerm_client_config" "current" {}

locals {
  subscription_id = data.azurerm_client_config.current.subscription_id
  location        = data.azurerm_resource_group.platform.location

  tags = merge(var.tags, {
    Manager  = "Terraform"
    Platform = var.name
  })
}

data "azurerm_resource_group" "platform" {
  name = "rg-${var.name_prefix}"
}

data "azurerm_resource_group" "network" {
  name = "rg-${var.name_prefix}-network"
}

data "azurerm_resource_group" "delivery" {
  name = "rg-${var.name_prefix}-delivery"
}

# Every app's databases, storage and vaults, created by Azure Service Operator. Terraform
# never manages it, so nothing here can destroy app data.
data "azurerm_resource_group" "apps" {
  name = "rg-${var.name_prefix}-apps"
}

# Shared suffix for globally unique names.
resource "random_string" "suffix" {
  length  = 6
  lower   = true
  upper   = false
  numeric = true
  special = false
}

# ─── Logs ────────────────────────────────────────────────────────────────────

resource "azurerm_log_analytics_workspace" "this" {
  name                = var.name_prefix
  location            = data.azurerm_resource_group.platform.location
  resource_group_name = data.azurerm_resource_group.platform.name
  sku                 = "PerGB2018"
  retention_in_days   = var.log_retention_days
  tags                = local.tags
}
