# A cluster in a customer's landing zone, applied by the customer's own engineers: the
# module creates the resource groups, identities and role assignments itself (no onboarding
# deployment), uses the customer's subnets and central private DNS, and sends outbound
# traffic through the customer's firewall.

terraform {
  required_version = ">= 1.9"

  required_providers {
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.0"
    }
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "= 4.81.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # The customer's own state backend.
  backend "azurerm" {}
}

provider "azapi" {
  subscription_id = "00000000-0000-0000-0000-000000000000"
}

provider "azurerm" {
  subscription_id = "00000000-0000-0000-0000-000000000000"

  features {
    resource_group {
      prevent_deletion_if_contains_resources = true
    }
  }
}

locals {
  spoke = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-spoke/providers/Microsoft.Network"
  dns   = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-private-dns/providers/Microsoft.Network/privateDnsZones"
}

module "platform" {
  # source = "git::https://github.com/coplane/terraform-azurerm-coplane-platform.git?ref=v0.2.0"
  source = "../.."

  name               = "acme-qa"
  apps_domain        = "apps.qa.acme.example"
  kubernetes_version = "1.36"

  ingress_mode = "aks_private"
  onboarding   = "terraform"
  location     = "eastus2"

  # The customer's restricted Contributor (README.md, Onboarding in Terraform).
  contributor_role_definition_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/22222222-2222-2222-2222-222222222222"

  network = {
    nodes             = "${local.spoke}/virtualNetworks/spoke/subnets/aks-nodes"
    postgres          = "${local.spoke}/virtualNetworks/spoke/subnets/postgres"
    private_endpoints = "${local.spoke}/virtualNetworks/spoke/subnets/private-endpoints"
    route_table_id    = "${local.spoke}/routeTables/spoke-to-firewall"
  }
  outbound_type = "userDefinedRouting"

  private_dns_zone_ids = {
    postgres = "${local.dns}/privatelink.postgres.database.azure.com"
    registry = "${local.dns}/privatelink.azurecr.io"
    openai   = "${local.dns}/privatelink.openai.azure.com"
    blob     = "${local.dns}/privatelink.blob.core.windows.net"
    vault    = "${local.dns}/privatelink.vaultcore.azure.net"
    aks      = "${local.dns}/privatelink.eastus2.azmk8s.io"
  }

  registry_sku          = "Premium"
  apps_dns_zone_enabled = false

  # Nothing outside the network can push to the registries, so the cluster copies releases in
  # from CoPlane's registries for this customer. CoPlane supplies these values.
  release_sync = {
    tenant_id         = "00000000-0000-0000-0000-000000000000"
    client_id         = "00000000-0000-0000-0000-000000000000"
    apps_registry     = "coplaneexampleapps.azurecr.io"
    platform_registry = "coplaneexamplecfg.azurecr.io"
  }

  cluster_admin_principal_ids = ["00000000-0000-0000-0000-000000000000"]
}

output "platform_settings" {
  value = module.platform.platform_settings
}

output "bootstrap" {
  value = module.platform.bootstrap
}

output "release_sync_subjects" {
  value = module.platform.release_sync_subjects
}
