# A customer root for one cluster. Run the onboarding deployment (coplane/platform
# onboarding/azure) first, with namePrefix set to name_prefix below.

terraform {
  required_version = ">= 1.9"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "= 4.81.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Partial configuration, given at init (README.md, Usage).
  backend "azurerm" {}
}

provider "azurerm" {
  # Set, so an apply never lands in whichever subscription the Azure CLI has selected.
  subscription_id = "00000000-0000-0000-0000-000000000000"

  features {
    resource_group {
      prevent_deletion_if_contains_resources = true
    }
  }
}

module "platform" {
  # A consumer pins a release:
  # source = "git::https://github.com/coplane/terraform-azurerm-coplane-platform.git?ref=v0.1.0"
  source = "../.."

  name               = "acme"
  name_prefix        = "coplane"
  apps_domain        = "acme.apps.example.com"
  kubernetes_version = "1.36"

  cluster_admin_principal_ids = ["00000000-0000-0000-0000-000000000000"]
}

output "platform_settings" {
  value = module.platform.platform_settings
}

output "bootstrap" {
  value = module.platform.bootstrap
}

output "apps_name_servers" {
  value = module.platform.apps_name_servers
}
