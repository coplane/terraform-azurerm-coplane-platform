# One app platform cluster (coplane/platform) in a customer's Azure subscription: AKS with
# workload identity, the shared ingress, the registry and the model. The customer's
# onboarding deployment (coplane/platform onboarding/azure) creates the resource groups and
# the identities whose roles CoPlane can't grant; this module finds them by name_prefix.
# It installs Argo CD and points it at the platform bundle; Argo CD installs the rest
# (bootstrap.tf).

terraform {
  required_version = ">= 1.9"

  required_providers {
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.0"
    }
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
  onboarded_in_terraform = var.onboarding == "terraform"

  subscription_id = data.azurerm_client_config.current.subscription_id
  location        = local.resource_groups.platform.location

  tags = merge(var.tags, {
    Manager  = "Terraform"
    Platform = var.name
  })

  resource_group_names = {
    platform = "rg-${var.name_prefix}"
    network  = "rg-${var.name_prefix}-network"
    delivery = "rg-${var.name_prefix}-delivery"
    # Every app's databases, storage and vaults, created by Azure Service Operator. Terraform
    # never manages what's in it, so nothing here can destroy app data.
    apps = "rg-${var.name_prefix}-apps"
  }

  # With the customer's own network there's nothing to put in a network group.
  created_resource_groups = { for key, name in local.resource_group_names : key => name if !(key == "network" && var.network != null) }

  resource_groups = {
    for key, group in merge(data.azurerm_resource_group.onboarded, azurerm_resource_group.this) :
    key => { name = group.name, location = group.location, id = group.id }
  }
}

data "azurerm_resource_group" "onboarded" {
  for_each = local.onboarded_in_terraform ? {} : local.resource_group_names

  name = each.value
}

# Never destroyed by Terraform: the apps group holds app data.
resource "azurerm_resource_group" "this" {
  for_each = local.onboarded_in_terraform ? local.created_resource_groups : {}

  name     = each.value
  location = var.location
  tags     = local.tags

  lifecycle {
    prevent_destroy = true
  }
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
  location            = local.resource_groups.platform.location
  resource_group_name = local.resource_groups.platform.name
  sku                 = "PerGB2018"
  retention_in_days   = var.log_retention_days
  tags                = local.tags
}
