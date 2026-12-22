# ─── Network ─────────────────────────────────────────────────────────────────
# Created here, or the customer's own subnets (var.network) in a landing zone, where the
# customer's network team owns the VNet, its routes and its DNS.

locals {
  created_network = var.network == null

  # Customer subnets by name, parsed from their resource IDs.
  customer_subnets = local.created_network ? {} : {
    for key in concat(["nodes", "postgres", "private_endpoints"], local.use_agc ? ["ingress"] : []) : key => {
      subscription   = split("/", var.network[key])[2]
      resource_group = split("/", var.network[key])[4]
      vnet           = split("/", var.network[key])[8]
      name           = split("/", var.network[key])[10]
    }
  }

  subnet_ids = local.created_network ? {
    nodes             = azurerm_subnet.nodes[0].id
    postgres          = azurerm_subnet.postgres[0].id
    ingress           = one(azurerm_subnet.ingress[*].id)
    private_endpoints = null
    } : {
    nodes             = var.network.nodes
    postgres          = var.network.postgres
    ingress           = var.network.ingress
    private_endpoints = var.network.private_endpoints
  }

  vnet_cidr            = local.created_network ? var.vnet_cidr : one(data.azurerm_virtual_network.customer[0].address_space)
  nodes_subnet_cidr    = local.created_network ? one(azurerm_subnet.nodes[0].address_prefixes) : one(data.azurerm_subnet.customer["nodes"].address_prefixes)
  postgres_subnet_cidr = local.created_network ? one(azurerm_subnet.postgres[0].address_prefixes) : one(data.azurerm_subnet.customer["postgres"].address_prefixes)
  ingress_subnet_cidr  = !local.use_agc ? null : local.created_network ? one(azurerm_subnet.ingress[0].address_prefixes) : one(data.azurerm_subnet.customer["ingress"].address_prefixes)
  postgres_dns_zone_id = local.created_network ? azurerm_private_dns_zone.postgres[0].id : var.private_dns_zone_ids.postgres

  # Registries and the model account get private endpoints, and no public access, only in
  # the customer's network.
  private_endpoints = !local.created_network
}

data "azurerm_subnet" "customer" {
  for_each = local.customer_subnets

  name                 = each.value.name
  virtual_network_name = each.value.vnet
  resource_group_name  = each.value.resource_group

  lifecycle {
    precondition {
      condition     = lower(each.value.subscription) == lower(local.subscription_id)
      error_message = "Subnet ${each.value.name} is in subscription ${each.value.subscription}. Every subnet in network must be in the provider's subscription."
    }

    postcondition {
      condition     = length(self.address_prefixes) == 1
      error_message = "Subnet ${each.value.name} has more than one address range. The platform supports one range per subnet."
    }
  }
}

data "azurerm_virtual_network" "customer" {
  count = local.created_network ? 0 : 1

  name                = local.customer_subnets.nodes.vnet
  resource_group_name = local.customer_subnets.nodes.resource_group

  lifecycle {
    postcondition {
      condition     = length(self.address_space) == 1
      error_message = "VNet ${self.name} has more than one address range. The platform supports one range per VNet."
    }
  }
}

resource "azurerm_virtual_network" "this" {
  count = local.created_network ? 1 : 0

  name                = var.name_prefix
  location            = local.resource_groups.network.location
  resource_group_name = local.resource_groups.network.name
  address_space       = [var.vnet_cidr]
  tags                = local.tags
}

locals {
  # Fixed sizes whatever the VNet's size, so a /20 gets the same subnets as a /16.
  vnet_prefix = tonumber(split("/", var.vnet_cidr)[1])
}

# Nodes only: pods get overlay addresses outside the VNet.
resource "azurerm_subnet" "nodes" {
  count = local.created_network ? 1 : 0

  name                 = "nodes"
  resource_group_name  = local.resource_groups.network.name
  virtual_network_name = azurerm_virtual_network.this[0].name
  address_prefixes     = [cidrsubnet(var.vnet_cidr, 22 - local.vnet_prefix, 0)]
}

# App databases (Flexible Servers created by Azure Service Operator) join this subnet.
resource "azurerm_subnet" "postgres" {
  count = local.created_network ? 1 : 0

  name                 = "postgres"
  resource_group_name  = local.resource_groups.network.name
  virtual_network_name = azurerm_virtual_network.this[0].name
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
  count = local.use_agc && local.created_network ? 1 : 0

  name                 = "ingress"
  resource_group_name  = local.resource_groups.network.name
  virtual_network_name = azurerm_virtual_network.this[0].name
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
  count = local.created_network ? 1 : 0

  name                = "${var.name_prefix}.private.postgres.database.azure.com"
  resource_group_name = local.resource_groups.network.name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "postgres" {
  count = local.created_network ? 1 : 0

  name                  = var.name_prefix
  resource_group_name   = local.resource_groups.network.name
  private_dns_zone_name = azurerm_private_dns_zone.postgres[0].name
  virtual_network_id    = azurerm_virtual_network.this[0].id
  tags                  = local.tags
}

moved {
  from = azurerm_virtual_network.this
  to   = azurerm_virtual_network.this[0]
}

moved {
  from = azurerm_subnet.nodes
  to   = azurerm_subnet.nodes[0]
}

moved {
  from = azurerm_subnet.postgres
  to   = azurerm_subnet.postgres[0]
}

moved {
  from = azurerm_subnet.ingress
  to   = azurerm_subnet.ingress[0]
}

moved {
  from = azurerm_private_dns_zone.postgres
  to   = azurerm_private_dns_zone.postgres[0]
}

moved {
  from = azurerm_private_dns_zone_virtual_network_link.postgres
  to   = azurerm_private_dns_zone_virtual_network_link.postgres[0]
}
