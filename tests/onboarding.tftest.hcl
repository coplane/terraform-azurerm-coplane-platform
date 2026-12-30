# Plans against mocked providers, targeted at what these tests check: the mocks can't fill in
# the kubelet identity AKS creates, which registry.tf grants AcrPull.

mock_provider "azurerm" {
  mock_resource "azurerm_kubernetes_cluster" {
    defaults = {
      id               = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-coplane/providers/Microsoft.ContainerService/managedClusters/coplane"
      oidc_issuer_url  = "https://eastus2.oic.prod-aks.azure.com/tenant/cluster/"
      kubelet_identity = [{ object_id = "00000000-0000-0000-0000-000000000005", client_id = "00000000-0000-0000-0000-000000000006", user_assigned_identity_id = "" }]
    }
  }

  mock_data "azurerm_client_config" {
    defaults = {
      subscription_id = "00000000-0000-0000-0000-000000000001"
      tenant_id       = "00000000-0000-0000-0000-000000000002"
    }
  }

  mock_data "azurerm_resource_group" {
    defaults = {
      location = "eastus2"
      id       = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-coplane"
    }
  }

  mock_data "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-coplane/providers/Microsoft.ManagedIdentity/userAssignedIdentities/coplane-x"
      principal_id = "00000000-0000-0000-0000-000000000003"
      client_id    = "00000000-0000-0000-0000-000000000004"
    }
  }

  mock_data "azurerm_subnet" {
    defaults = {
      address_prefixes = ["10.20.1.0/24"]
    }
  }

  mock_data "azurerm_virtual_network" {
    defaults = {
      address_space = ["10.20.0.0/16"]
    }
  }

  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-coplane/providers/Microsoft.ManagedIdentity/userAssignedIdentities/coplane-x"
      principal_id = "00000000-0000-0000-0000-000000000003"
      client_id    = "00000000-0000-0000-0000-000000000004"
    }
  }
}

mock_provider "random" {}
mock_provider "azapi" {}


variables {
  name               = "acme"
  apps_domain        = "acme.apps.example.com"
  kubernetes_version = "1.36"
}

run "template_onboarding_keeps_todays_resources" {
  command = plan

  plan_options {
    target = [
      azurerm_resource_group.this, azurerm_virtual_network.this, azurerm_subnet.nodes, azurerm_private_dns_zone.postgres,
      azurerm_private_endpoint.this, azurerm_role_assignment.onboarding, azurerm_role_assignment.cluster, azurerm_federated_identity_credential.push,
      azurerm_container_registry.apps, azurerm_container_registry.platform, azurerm_cognitive_account.model,
    ]
  }


  assert {
    condition     = length(azurerm_virtual_network.this) == 1 && length(azurerm_subnet.nodes) == 1
    error_message = "Without network the module creates the VNet and subnets."
  }

  assert {
    condition     = length(azurerm_role_assignment.onboarding) == 0 && length(azurerm_role_assignment.cluster) == 0 && length(azurerm_resource_group.this) == 0 && length(azurerm_user_assigned_identity.onboarded) == 0
    error_message = "With onboarding = template the module creates no groups, identities or onboarding grants."
  }

  assert {
    condition     = length(azurerm_private_endpoint.this) == 0 && azurerm_container_registry.apps.public_network_access_enabled
    error_message = "Without network the registries are public and have no private endpoints."
  }

  assert {
    condition     = contains(keys(azurerm_federated_identity_credential.push), "bundle")
    error_message = "CoPlane's platform publishes the bundle to a template-onboarded cluster."
  }
}

run "landing_zone" {
  command = plan

  plan_options {
    target = [
      azurerm_resource_group.this, azurerm_virtual_network.this, azurerm_subnet.nodes, azurerm_private_dns_zone.postgres,
      azurerm_private_endpoint.this, azurerm_role_assignment.onboarding, azurerm_role_assignment.cluster, azurerm_federated_identity_credential.push,
      azurerm_container_registry.apps, azurerm_container_registry.platform, azurerm_cognitive_account.model,
    ]
  }


  variables {
    onboarding                     = "terraform"
    location                       = "eastus2"
    contributor_role_definition_id = "/subscriptions/00000000-0000-0000-0000-000000000001/providers/Microsoft.Authorization/roleDefinitions/11111111-1111-1111-1111-111111111111"
    outbound_type                  = "userDefinedRouting"
    registry_sku                   = "Premium"
    apps_dns_zone_enabled          = false

    network = {
      nodes             = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-spoke/providers/Microsoft.Network/virtualNetworks/spoke/subnets/aks"
      postgres          = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-spoke/providers/Microsoft.Network/virtualNetworks/spoke/subnets/postgres"
      ingress           = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-spoke/providers/Microsoft.Network/virtualNetworks/spoke/subnets/agc"
      private_endpoints = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-spoke/providers/Microsoft.Network/virtualNetworks/spoke/subnets/pe"
      route_table_id    = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-spoke/providers/Microsoft.Network/routeTables/spoke"
    }

    private_dns_zone_ids = {
      postgres = "/subscriptions/00000000-0000-0000-0000-000000000009/resourceGroups/rg-dns/providers/Microsoft.Network/privateDnsZones/privatelink.postgres.database.azure.com"
      registry = "/subscriptions/00000000-0000-0000-0000-000000000009/resourceGroups/rg-dns/providers/Microsoft.Network/privateDnsZones/privatelink.azurecr.io"
      blob     = "/subscriptions/00000000-0000-0000-0000-000000000009/resourceGroups/rg-dns/providers/Microsoft.Network/privateDnsZones/privatelink.blob.core.windows.net"
      aks      = "/subscriptions/00000000-0000-0000-0000-000000000009/resourceGroups/rg-dns/providers/Microsoft.Network/privateDnsZones/privatelink.eastus2.azmk8s.io"
    }
  }

  assert {
    condition     = length(azurerm_virtual_network.this) == 0 && length(azurerm_private_dns_zone.postgres) == 0
    error_message = "With network the module creates no VNet or private DNS zone."
  }

  assert {
    condition     = toset(keys(azurerm_resource_group.this)) == toset(["apps", "delivery", "platform"])
    error_message = "With the customer's network there's no network resource group."
  }

  assert {
    condition     = toset(keys(azurerm_private_endpoint.this)) == toset(["apps-registry", "model", "platform-registry"])
    error_message = "Both registries and the model account get private endpoints."
  }

  assert {
    condition     = !azurerm_container_registry.apps.public_network_access_enabled && !azurerm_container_registry.platform.public_network_access_enabled && !azurerm_cognitive_account.model[0].public_network_access_enabled
    error_message = "Registries and the model account have no public access in a customer's network."
  }

  assert {
    condition     = length(azurerm_private_endpoint.this["model"].private_dns_zone_group) == 0 && length(azurerm_private_endpoint.this["apps-registry"].private_dns_zone_group) == 1
    error_message = "An endpoint registers only in a zone the customer named."
  }

  assert {
    condition = toset(concat(keys(azurerm_role_assignment.onboarding), keys(azurerm_role_assignment.cluster))) == toset([
      "aso-apps", "aso-postgres-subnet", "aso-private-endpoint-subnet", "aso-grant-app-data", "aso-grant-model",
      "aso-dns-postgres", "aso-dns-blob",
      "cluster-nodes-subnet", "cluster-route-table", "cluster-api-dns",
      "alb-configuration", "alb-reader", "alb-ingress-subnet",
      "app-push", "bundle-push",
    ])
    error_message = "The onboarding grants are the documented set."
  }

  assert {
    condition = alltrue([
      for key in ["aso-apps", "aso-postgres-subnet", "aso-private-endpoint-subnet", "cluster-nodes-subnet"] :
      merge(azurerm_role_assignment.onboarding, azurerm_role_assignment.cluster)[key].role_definition_id == var.contributor_role_definition_id
    ]) && length(azurerm_role_definition.contributor) == 0
    error_message = "The customer's contributor role is used wherever the restricted Contributor would be."
  }

  assert {
    condition     = azurerm_role_assignment.cluster["cluster-route-table"].role_definition_id == "/subscriptions/00000000-0000-0000-0000-000000000001/providers/Microsoft.Authorization/roleDefinitions/acdd72a7-3385-48ef-bd42-f606fba81ae7"
    error_message = "The cluster only reads the route table."
  }

  assert {
    condition     = azurerm_role_assignment.onboarding["alb-ingress-subnet"].role_definition_id == "/subscriptions/00000000-0000-0000-0000-000000000001/providers/Microsoft.Authorization/roleDefinitions/acdd72a7-3385-48ef-bd42-f606fba81ae7"
    error_message = "The ingress controller only reads the ingress subnet."
  }

  assert {
    condition = alltrue([
      for key in ["aso-dns-postgres", "aso-dns-blob", "cluster-api-dns"] :
      merge(azurerm_role_assignment.onboarding, azurerm_role_assignment.cluster)[key].role_definition_id == "/subscriptions/00000000-0000-0000-0000-000000000009/providers/Microsoft.Authorization/roleDefinitions/b12aa53e-6015-4669-85d0-8515ebb3ae7f"
    ])
    error_message = "A grant on a zone in another subscription names its role in that subscription, as Azure reports it."
  }

  assert {
    condition = alltrue([
      strcontains(azurerm_role_assignment.onboarding["aso-grant-app-data"].condition, "{ba92f5b4-2d11-453d-a403-e96b0029c9fe, 4633458b-17de-408a-b874-0445c86b69e6, b86a8fe4-44ce-4948-aee5-eccb2c155cd7}"),
      strcontains(azurerm_role_assignment.onboarding["aso-grant-model"].condition, "{5e0bd9bd-7b93-4f28-af87-19fc36ad61bd}"),
      strcontains(azurerm_role_assignment.onboarding["aso-grant-app-data"].condition, "PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'}"),
      !strcontains(azurerm_role_assignment.onboarding["aso-grant-app-data"].condition, "ROLE_IDS"),
    ])
    error_message = "ASO may grant only app data roles, and only to service principals."
  }

  assert {
    condition     = length(azurerm_federated_identity_credential.push) == 0
    error_message = "A customer's sync jobs sign in their own way: no GitHub credential by default."
  }

  assert {
    condition     = alltrue([for endpoint in azurerm_private_endpoint.this : endpoint.subnet_id == var.network.private_endpoints])
    error_message = "Private endpoints go in the customer's private endpoint subnet."
  }

  assert {
    condition     = azurerm_role_assignment.onboarding["aso-dns-postgres"].scope == var.private_dns_zone_ids.postgres && azurerm_role_assignment.cluster["cluster-nodes-subnet"].scope == var.network.nodes
    error_message = "Grants are scoped to the customer's own subnets and zones."
  }
}

run "landing_zone_needs_premium_registries" {
  command = plan

  variables {
    onboarding = "terraform"
    location   = "eastus2"
    network = {
      nodes             = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/a"
      postgres          = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/b"
      ingress           = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/c"
      private_endpoints = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/d"
    }
    private_dns_zone_ids = { postgres = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/privateDnsZones/p" }
  }

  expect_failures = [var.registry_sku]
}

run "terraform_onboarding_needs_location" {
  command = plan

  variables {
    onboarding = "terraform"
  }

  expect_failures = [var.location]
}

run "terraform_onboarding_defaults_to_a_restricted_contributor" {
  command = plan

  plan_options {
    target = [azurerm_role_definition.contributor, azurerm_role_assignment.onboarding, azurerm_role_assignment.cluster]
  }

  override_resource {
    target          = azurerm_role_definition.contributor
    override_during = plan
    values          = { role_definition_id = "22222222-2222-2222-2222-222222222222" }
  }

  variables {
    onboarding               = "terraform"
    location                 = "eastus2"
    private_cluster_enabled  = false
    api_authorized_ip_ranges = ["203.0.113.0/24"]
    private_dns_zone_ids = {
      aks = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-dns/providers/Microsoft.Network/privateDnsZones/privatelink.eastus2.azmk8s.io"
    }
  }

  assert {
    condition = alltrue([
      for key in ["aso-apps", "aso-postgres-subnet", "cluster-nodes-subnet"] :
      endswith(merge(azurerm_role_assignment.onboarding, azurerm_role_assignment.cluster)[key].role_definition_id, "/roleDefinitions/22222222-2222-2222-2222-222222222222")
    ])
    error_message = "Without the customer's role, the module's restricted Contributor is granted."
  }

  assert {
    condition = alltrue([
      for action in ["Microsoft.Authorization/*/Write", "Microsoft.Network/virtualNetworks/subnets/write", "Microsoft.Network/routeTables/routes/write"] :
      contains(azurerm_role_definition.contributor[0].permissions[0].not_actions, action)
    ])
    error_message = "The module's Contributor can't write subnets, routes or role assignments."
  }

  assert {
    condition     = contains(azurerm_role_definition.contributor[0].permissions[0].not_actions, "Microsoft.Resources/deploymentStacks/manageDenySetting/action")
    error_message = "The module's Contributor keeps everything built-in Contributor denies."
  }

  assert {
    condition     = !contains(keys(azurerm_role_assignment.cluster), "cluster-api-dns")
    error_message = "A public cluster's identity gets no grant on the API server zone."
  }
}

run "zones_need_network" {
  command = plan

  variables {
    private_dns_zone_ids = { blob = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/privateDnsZones/b" }
  }

  expect_failures = [var.private_dns_zone_ids]
}

run "landing_zone_needs_single_range_subnets" {
  command = plan

  plan_options {
    target = [data.azurerm_subnet.customer]
  }

  override_data {
    target = data.azurerm_subnet.customer["postgres"]
    values = { address_prefixes = ["10.20.1.0/24", "10.30.1.0/24"] }
  }

  variables {
    onboarding   = "terraform"
    location     = "eastus2"
    registry_sku = "Premium"
    network = {
      nodes             = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/a"
      postgres          = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/b"
      ingress           = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/c"
      private_endpoints = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/d"
    }
    private_dns_zone_ids = { postgres = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/privateDnsZones/p" }
  }

  expect_failures = [data.azurerm_subnet.customer]
}

run "landing_zone_needs_subnets_in_its_subscription" {
  command = plan

  plan_options {
    target = [data.azurerm_subnet.customer]
  }

  variables {
    onboarding   = "terraform"
    location     = "eastus2"
    registry_sku = "Premium"
    network = {
      nodes             = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/a"
      postgres          = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/b"
      ingress           = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/c"
      private_endpoints = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/d"
    }
    private_dns_zone_ids = { postgres = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/privateDnsZones/p" }
  }

  expect_failures = [data.azurerm_subnet.customer]
}

run "landing_zone_needs_terraform_onboarding" {
  command = plan

  variables {
    network = {
      nodes             = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/a"
      postgres          = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/b"
      ingress           = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/c"
      private_endpoints = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/d"
    }
    private_dns_zone_ids = { postgres = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/privateDnsZones/p" }
    registry_sku         = "Premium"
  }

  expect_failures = [var.network]
}

run "zone_ids_are_resource_ids" {
  command = plan

  variables {
    private_dns_zone_ids = { aks = "privatelink.eastus2.azmk8s.io" }
  }

  expect_failures = [var.private_dns_zone_ids]
}

run "public_ingress_by_default" {
  command = plan
  plan_options {
    target = [azurerm_dns_cname_record.apps, azurerm_application_load_balancer_security_policy.apps, azapi_update_resource.application_routing, azurerm_subnet.ingress]
  }
  assert {
    condition     = length(azurerm_dns_cname_record.apps) == 1 && length(azurerm_application_load_balancer_security_policy.apps) == 1 && length(azurerm_subnet.ingress) == 1 && length(azapi_update_resource.application_routing) == 0
    error_message = "The public default retains AGC, its WAF, subnet and wildcard record."
  }
}

run "private_aks_landing_zone" {
  command = plan
  plan_options {
    target = [data.azurerm_subnet.customer, azurerm_dns_cname_record.apps, azurerm_application_load_balancer_security_policy.apps, azurerm_application_load_balancer_subnet_association.this, azurerm_monitor_diagnostic_setting.ingress, azapi_update_resource.application_routing, azurerm_monitor_data_collection_rule_association.gateway_logs, azurerm_role_assignment.onboarding, azurerm_federated_identity_credential.controller]
  }
  variables {
    ingress_mode = "aks_private"
    onboarding   = "terraform"
    location     = "eastus2"
    registry_sku = "Premium"
    network = {
      nodes             = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/nodes"
      postgres          = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/postgres"
      private_endpoints = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/pe"
    }
    private_dns_zone_ids = { postgres = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/privateDnsZones/p.postgres.database.azure.com" }
  }
  assert {
    condition = (
      length(azurerm_dns_cname_record.apps) == 0 && length(azurerm_dns_zone.apps) == 1 &&
      length(azurerm_application_load_balancer.this) == 0 && length(azurerm_application_load_balancer_frontend.apps) == 0 &&
      length(azurerm_web_application_firewall_policy.apps) == 0 && length(azurerm_monitor_diagnostic_setting.ingress) == 0 &&
      !contains(keys(data.azurerm_subnet.customer), "ingress")
    )
    error_message = "Private routing needs no public app record, AGC, WAF or ingress subnet. Keep DNS for ACME."
  }
  assert {
    condition = (
      !contains(keys(azurerm_user_assigned_identity.onboarded), "alb") &&
      !contains(keys(azurerm_federated_identity_credential.controller), "alb") &&
      alltrue([for key in keys(azurerm_role_assignment.onboarding) : !startswith(key, "alb-")])
    )
    error_message = "Private routing must omit the ALB identity, federation and grants."
  }
  assert {
    condition = (
      azapi_update_resource.application_routing[0].body.properties.ingressProfile.gatewayAPI.installation == "Standard" &&
      azapi_update_resource.application_routing[0].body.properties.ingressProfile.webAppRouting.gatewayAPIImplementations.appRoutingIstio.mode == "Enabled"
    )
    error_message = "AKS must own the Gateway API definitions and routing controller."
  }
  assert {
    condition     = local.ingress_private_ip == "10.20.1.254"
    error_message = "The gateway takes the node subnet's last usable address by default."
  }
  assert {
    condition = (
      azurerm_monitor_data_collection_rule_association.gateway_logs[0].name == "ContainerInsightsExtension" &&
      one(azurerm_monitor_data_collection_rule.gateway_logs[0].data_flow).transform_kql == "source | where PodNamespace == 'platform-ingress'"
    )
    error_message = "Only the gateway's logs are stored."
  }
}

run "private_agc_is_not_available" {
  command = plan
  variables {
    ingress_mode = "agc_private"
  }
  expect_failures = [var.ingress_mode]
}

run "public_landing_zone_needs_agc_subnet" {
  command = plan
  variables {
    onboarding   = "terraform"
    location     = "eastus2"
    registry_sku = "Premium"
    network = {
      nodes             = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/a"
      postgres          = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/b"
      private_endpoints = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/d"
    }
    private_dns_zone_ids = { postgres = "/subscriptions/x/resourceGroups/g/providers/Microsoft.Network/privateDnsZones/p" }
  }
  expect_failures = [var.network]
}

run "private_ip_outside_node_subnet" {
  command = plan
  plan_options {
    target = [azapi_update_resource.application_routing]
  }
  variables {
    ingress_private_ip = "10.20.2.10"
    ingress_mode       = "aks_private"
    onboarding         = "terraform"
    location           = "eastus2"
    registry_sku       = "Premium"
    network = {
      nodes             = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/nodes"
      postgres          = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/postgres"
      private_endpoints = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/pe"
    }
    private_dns_zone_ids = { postgres = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/privateDnsZones/p.postgres.database.azure.com" }
  }
  expect_failures = [azapi_update_resource.application_routing]
}

run "private_ip_reserved_at_start" {
  command = plan
  plan_options {
    target = [azapi_update_resource.application_routing]
  }
  variables {
    ingress_private_ip = "10.20.1.3"
    ingress_mode       = "aks_private"
    onboarding         = "terraform"
    location           = "eastus2"
    registry_sku       = "Premium"
    network = {
      nodes             = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/nodes"
      postgres          = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/postgres"
      private_endpoints = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/pe"
    }
    private_dns_zone_ids = { postgres = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/privateDnsZones/p.postgres.database.azure.com" }
  }
  expect_failures = [azapi_update_resource.application_routing]
}

run "private_ip_reserved_at_end" {
  command = plan
  plan_options {
    target = [azapi_update_resource.application_routing]
  }
  variables {
    ingress_private_ip = "10.20.1.255"
    ingress_mode       = "aks_private"
    onboarding         = "terraform"
    location           = "eastus2"
    registry_sku       = "Premium"
    network = {
      nodes             = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/nodes"
      postgres          = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/postgres"
      private_endpoints = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/pe"
    }
    private_dns_zone_ids = { postgres = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/privateDnsZones/p.postgres.database.azure.com" }
  }
  expect_failures = [azapi_update_resource.application_routing]
}

run "private_ip_first_usable" {
  command = plan
  plan_options {
    target = [azapi_update_resource.application_routing]
  }
  variables {
    ingress_private_ip = "10.20.1.4"
    ingress_mode       = "aks_private"
    onboarding         = "terraform"
    location           = "eastus2"
    registry_sku       = "Premium"
    network = {
      nodes             = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/nodes"
      postgres          = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/postgres"
      private_endpoints = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/virtualNetworks/v/subnets/pe"
    }
    private_dns_zone_ids = { postgres = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/g/providers/Microsoft.Network/privateDnsZones/p.postgres.database.azure.com" }
  }
  assert {
    condition     = local.ingress_private_ip == "10.20.1.4"
    error_message = "The first address that Azure doesn't reserve is accepted."
  }
}

run "private_ip_needs_private_mode" {
  command = plan
  plan_options {
    target = [azapi_update_resource.application_routing]
  }
  variables {
    ingress_private_ip = "10.20.1.10"
  }
  expect_failures = [var.ingress_private_ip]
}

run "customer_certificate" {
  command = plan
  plan_options {
    target = [
      azapi_update_resource.application_routing,
      azurerm_dns_zone.apps,
      azurerm_federated_identity_credential.controller,
      azurerm_role_assignment.onboarding,
    ]
  }
  variables {
    ingress_mode          = "aks_private"
    onboarding            = "terraform"
    location              = "eastus2"
    apps_dns_zone_enabled = false
    ingress_certificates = {
      key_vault_id = "/subscriptions/00000000-0000-0000-0000-000000000009/resourceGroups/g/providers/Microsoft.KeyVault/vaults/certificates"
      names        = ["acme-demo-staging", "acme-tools-staging"]
    }
  }
  assert {
    condition = (
      toset([for key, role in azurerm_role_assignment.onboarding : role.scope if startswith(key, "gateway-certificate")]) == toset([
        for name in ["acme-demo-staging", "acme-tools-staging"] :
        "/subscriptions/00000000-0000-0000-0000-000000000009/resourceGroups/g/providers/Microsoft.KeyVault/vaults/certificates/secrets/${name}"
      ]) &&
      azurerm_role_assignment.onboarding["gateway-certificate-acme-demo-staging"].role_definition_id == "/subscriptions/00000000-0000-0000-0000-000000000009/providers/Microsoft.Authorization/roleDefinitions/4633458b-17de-408a-b874-0445c86b69e6"
    )
    error_message = "The gateway reads these certificates, not the rest of the customer's vault."
  }
  assert {
    condition     = azurerm_federated_identity_credential.controller["gateway"].subject == "system:serviceaccount:platform-ingress:apps-gateway-certificate"
    error_message = "Only the gateway's service account signs in as its identity."
  }
  assert {
    condition = (
      one(azurerm_kubernetes_cluster.this.web_app_routing).default_nginx_controller == "None" &&
      one(azurerm_kubernetes_cluster.this.key_vault_secrets_provider).secret_rotation_enabled
    )
    error_message = "The operator and rotation are on, and NGINX is off."
  }
  assert {
    condition     = length(azurerm_dns_zone.apps) == 0 && !contains(keys(azurerm_role_assignment.onboarding), "cert-manager-dns")
    error_message = "cert-manager has no domain to validate, so there is no public zone and no access to one."
  }
}

run "no_customer_certificate_by_default" {
  command = plan
  plan_options {
    target = [azapi_update_resource.application_routing, azurerm_federated_identity_credential.controller]
  }
  variables {
    ingress_mode = "aks_private"
    onboarding   = "terraform"
    location     = "eastus2"
  }
  assert {
    condition = (
      length(azurerm_kubernetes_cluster.this.web_app_routing) == 0 &&
      length(azurerm_kubernetes_cluster.this.key_vault_secrets_provider) == 0 &&
      !contains(keys(azurerm_federated_identity_credential.controller), "gateway")
    )
    error_message = "Without ingress_certificates, nothing changes on existing clusters."
  }
}

run "customer_certificate_needs_private_mode" {
  command = plan
  plan_options {
    target = [azapi_update_resource.application_routing]
  }
  variables {
    onboarding            = "terraform"
    location              = "eastus2"
    apps_dns_zone_enabled = false
    ingress_certificates = {
      key_vault_id = "/subscriptions/00000000-0000-0000-0000-000000000009/resourceGroups/g/providers/Microsoft.KeyVault/vaults/certificates"
      names        = ["acme-demo-staging"]
    }
  }
  expect_failures = [var.ingress_certificates]
}

run "customer_certificate_needs_terraform_onboarding" {
  command = plan
  plan_options {
    target = [azapi_update_resource.application_routing]
  }
  variables {
    ingress_mode          = "aks_private"
    onboarding            = "template"
    apps_dns_zone_enabled = false
    ingress_certificates = {
      key_vault_id = "/subscriptions/00000000-0000-0000-0000-000000000009/resourceGroups/g/providers/Microsoft.KeyVault/vaults/certificates"
      names        = ["acme-demo-staging"]
    }
  }
  expect_failures = [var.ingress_certificates]
}

run "customer_certificate_needs_no_public_zone" {
  command = plan
  plan_options {
    target = [azapi_update_resource.application_routing]
  }
  variables {
    ingress_mode = "aks_private"
    onboarding   = "terraform"
    location     = "eastus2"
    ingress_certificates = {
      key_vault_id = "/subscriptions/00000000-0000-0000-0000-000000000009/resourceGroups/g/providers/Microsoft.KeyVault/vaults/certificates"
      names        = ["acme-demo-staging"]
    }
  }
  expect_failures = [var.ingress_certificates]
}

run "customer_certificates_are_named_after_hostnames" {
  command = plan
  plan_options {
    target = [azapi_update_resource.application_routing]
  }
  variables {
    ingress_mode          = "aks_private"
    onboarding            = "terraform"
    location              = "eastus2"
    apps_dns_zone_enabled = false
    ingress_certificates = {
      key_vault_id = "/subscriptions/00000000-0000-0000-0000-000000000009/resourceGroups/g/providers/Microsoft.KeyVault/vaults/certificates"
      names        = ["acme-demo-staging.apps.example.com"]
    }
  }
  expect_failures = [var.ingress_certificates]
}
