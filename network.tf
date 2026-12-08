# ─── Network ─────────────────────────────────────────────────────────────────

resource "azurerm_virtual_network" "this" {
  name                = var.name_prefix
  location            = data.azurerm_resource_group.network.location
  resource_group_name = data.azurerm_resource_group.network.name
  address_space       = [var.vnet_cidr]
  tags                = local.tags
}

locals {
  # Fixed sizes whatever the VNet's size, so a /20 gets the same subnets as a /16.
  vnet_prefix = tonumber(split("/", var.vnet_cidr)[1])
}

# Nodes only: pods get overlay addresses outside the VNet.
resource "azurerm_subnet" "nodes" {
  name                 = "nodes"
  resource_group_name  = data.azurerm_resource_group.network.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [cidrsubnet(var.vnet_cidr, 22 - local.vnet_prefix, 0)]
}

# App databases (Flexible Servers created by Azure Service Operator) join this subnet.
resource "azurerm_subnet" "postgres" {
  name                 = "postgres"
  resource_group_name  = data.azurerm_resource_group.network.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [cidrsubnet(var.vnet_cidr, 24 - local.vnet_prefix, 8)]
  # Azure adds this when the first Flexible Server joins the subnet.
  service_endpoints = ["Microsoft.Storage"]

  delegation {
    name = "postgres"

    service_delegation {
      name    = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "ingress" {
  name                 = "ingress"
  resource_group_name  = data.azurerm_resource_group.network.name
  virtual_network_name = azurerm_virtual_network.this.name
  # Application Gateway for Containers needs at least a /24.
  address_prefixes = [cidrsubnet(var.vnet_cidr, 24 - local.vnet_prefix, 9)]

  delegation {
    name = "ingress"

    service_delegation {
      name    = "Microsoft.ServiceNetworking/trafficControllers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_private_dns_zone" "postgres" {
  name                = "${var.name_prefix}.private.postgres.database.azure.com"
  resource_group_name = data.azurerm_resource_group.network.name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "postgres" {
  name                  = var.name_prefix
  resource_group_name   = data.azurerm_resource_group.network.name
  private_dns_zone_name = azurerm_private_dns_zone.postgres.name
  virtual_network_id    = azurerm_virtual_network.this.id
  tags                  = local.tags
}
