# ─── Onboarding in Terraform ─────────────────────────────────────────────────
# With onboarding = terraform the customer's engineers apply this module, so it grants the
# roles the onboarding template otherwise grants. Each is scoped to the one resource or group
# that needs it. CoPlane's own application gets nothing here. Kubelet and Argo CD's AcrPull
# and cluster admin are granted in registry.tf and cluster.tf in either mode.

locals {
  role_ids = {
    rbac_administrator        = "f58310d9-a9f6-439a-9e8d-f62e7b41a168"
    reader                    = "acdd72a7-3385-48ef-bd42-f606fba81ae7"
    dns_zone_contributor      = "befefa01-2a29-4197-83a8-272ff33ce314"
    private_dns_contributor   = "b12aa53e-6015-4669-85d0-8515ebb3ae7f"
    alb_configuration_manager = "fbc52c3f-28ad-4303-a892-8a056630b8f1"
    acr_push                  = "8311e382-0749-4cb8-b61a-304f252e45ec"
    storage_blob_contributor  = "ba92f5b4-2d11-453d-a403-e96b0029c9fe"
    key_vault_secrets_user    = "4633458b-17de-408a-b874-0445c86b69e6"
    key_vault_secrets_officer = "b86a8fe4-44ce-4948-aee5-eccb2c155cd7"
    cognitive_openai_user     = "5e0bd9bd-7b93-4f28-af87-19fc36ad61bd"
  }

  # Assignments name roles by GUID, and the resource builds the full ID in the scope's
  # subscription, as Azure reports it back. Otherwise a grant on a zone in another
  # subscription plans a replacement on every apply. Only the customer's zones can be in
  # another subscription.
  contributor_role = var.contributor_role_definition_id != null ? reverse(split("/", var.contributor_role_definition_id))[0] : one(azurerm_role_definition.contributor[*].role_definition_id)

  # ASO may grant only these roles, only to service principals (each app's own managed
  # identity), and remove only assignments that match.
  grant_condition = <<-EOT
    ((!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {ROLE_IDS} AND @Request[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'})) AND ((!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})) OR (@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {ROLE_IDS} AND @Resource[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'}))
  EOT

  app_data_role_ids = [local.role_ids.storage_blob_contributor, local.role_ids.key_vault_secrets_user, local.role_ids.key_vault_secrets_officer]

  # Zones ASO registers app databases and app private endpoints in.
  # Keyed on the inputs: the module's own Postgres zone has no ID until it's created.
  aso_dns_zones = merge(
    { postgres = local.postgres_dns_zone_id },
    { for key in ["blob", "vault"] : key => var.private_dns_zone_ids[key] if var.private_dns_zone_ids[key] != null },
  )

  onboarding_assignments = !local.onboarded_in_terraform ? {} : merge(
    {
      aso-apps = {
        identity = "aso", role = local.contributor_role, scope = local.resource_groups.apps.id
      }
      aso-postgres-subnet = {
        identity = "aso", role = local.contributor_role, scope = local.subnet_ids.postgres
      }
      aso-grant-app-data = {
        identity  = "aso", role = local.role_ids.rbac_administrator, scope = local.resource_groups.apps.id
        condition = replace(trimspace(local.grant_condition), "ROLE_IDS", join(", ", local.app_data_role_ids))
      }
      cluster-nodes-subnet = {
        identity = "cluster", role = local.contributor_role, scope = local.subnet_ids.nodes
      }
      app-push = {
        identity = "app-push", role = local.role_ids.acr_push, scope = azurerm_container_registry.apps.id
      }
      bundle-push = {
        identity = "bundle-push", role = local.role_ids.acr_push, scope = azurerm_container_registry.platform.id
      }
    },
    local.use_agc ? {
      alb-configuration = {
        identity = "alb", role = local.role_ids.alb_configuration_manager, scope = local.resource_groups.platform.id
      }
      # The controller reads the association subnet to reconcile it. Terraform creates the
      # association, so the controller needs no join, despite Microsoft's guide.
      alb-ingress-subnet = {
        identity = "alb", role = local.role_ids.reader, scope = local.subnet_ids.ingress
      }
      alb-reader = {
        identity = "alb", role = local.role_ids.reader, scope = local.resource_groups.platform.id
      }
    } : {},
    local.created_network ? {} : {
      aso-private-endpoint-subnet = {
        identity = "aso", role = local.contributor_role, scope = local.subnet_ids.private_endpoints
      }
    },
    # AKS only reads the route table; the customer's network team owns its routes.
    try(var.network.route_table_id, null) == null ? {} : {
      cluster-route-table = {
        identity = "cluster", role = local.role_ids.reader, scope = var.network.route_table_id
      }
    },
    # Only the module's own zone needs no grant on a created network: AKS creates and links it.
    !var.private_cluster_enabled || var.private_dns_zone_ids.aks == null ? {} : {
      cluster-api-dns = {
        identity     = "cluster", role = local.role_ids.private_dns_contributor, scope = var.private_dns_zone_ids.aks
        subscription = split("/", var.private_dns_zone_ids.aks)[2]
      }
    },
    { for key, id in local.aso_dns_zones : "aso-dns-${key}" => {
      identity     = "aso", role = local.role_ids.private_dns_contributor, scope = id
      subscription = local.created_network ? local.subscription_id : split("/", id)[2]
    } },
    var.model == null ? {} : {
      aso-grant-model = {
        identity  = "aso", role = local.role_ids.rbac_administrator, scope = azurerm_cognitive_account.model[0].id
        condition = replace(trimspace(local.grant_condition), "ROLE_IDS", local.role_ids.cognitive_openai_user)
      }
    },
    var.apps_dns_zone_enabled ? {
      cert-manager-dns = {
        identity = "cert-manager", role = local.role_ids.dns_zone_contributor, scope = azurerm_dns_zone.apps[0].id
      }
    } : {},
    # A certificate's private key is the secret of the same name.
    var.ingress_certificates == null ? {} : {
      for name in var.ingress_certificates.names : "gateway-certificate-${name}" => {
        identity     = "gateway", role = local.role_ids.key_vault_secrets_user
        scope        = "${var.ingress_certificates.key_vault_id}/secrets/${name}"
        subscription = split("/", var.ingress_certificates.key_vault_id)[2]
      }
    },
  )
}

resource "azurerm_role_assignment" "onboarding" {
  for_each = { for key, grant in local.onboarding_assignments : key => grant if grant.identity != "cluster" }

  scope              = each.value.scope
  role_definition_id = "/subscriptions/${try(each.value.subscription, local.subscription_id)}/providers/Microsoft.Authorization/roleDefinitions/${each.value.role}"
  principal_id       = local.identities[each.value.identity].principal_id
  principal_type     = "ServicePrincipal"
  description        = "CoPlane platform: ${each.key}"
  condition          = try(each.value.condition, null)
  condition_version  = try(each.value.condition, null) == null ? null : "2.0"
}

# Apart from the others, so the cluster waits only on its own identity's grants.
resource "azurerm_role_assignment" "cluster" {
  for_each = { for key, grant in local.onboarding_assignments : key => grant if grant.identity == "cluster" }

  scope              = each.value.scope
  role_definition_id = "/subscriptions/${try(each.value.subscription, local.subscription_id)}/providers/Microsoft.Authorization/roleDefinitions/${each.value.role}"
  principal_id       = local.identities[each.value.identity].principal_id
  principal_type     = "ServicePrincipal"
  description        = "CoPlane platform: ${each.key}"
  condition          = try(each.value.condition, null)
  condition_version  = try(each.value.condition, null) == null ? null : "2.0"
}

moved {
  from = azurerm_role_assignment.onboarding["cluster-nodes-subnet"]
  to   = azurerm_role_assignment.cluster["cluster-nodes-subnet"]
}

moved {
  from = azurerm_role_assignment.onboarding["cluster-route-table"]
  to   = azurerm_role_assignment.cluster["cluster-route-table"]
}

moved {
  from = azurerm_role_assignment.onboarding["cluster-api-dns"]
  to   = azurerm_role_assignment.cluster["cluster-api-dns"]
}

# Built-in Contributor's notActions, plus writes to networks, network security groups, route tables or role
# assignments: on a subnet it can only read and join. Used where no
# contributor_role_definition_id is given.
resource "azurerm_role_definition" "contributor" {
  count = local.onboarded_in_terraform && var.contributor_role_definition_id == null ? 1 : 0

  name        = "CoPlane Platform Contributor (${var.name_prefix}, ${local.subscription_id})"
  scope       = "/subscriptions/${local.subscription_id}"
  description = "Contributor for the CoPlane platform's identities, without network or access writes."

  permissions {
    actions = ["*"]
    not_actions = [
      "Microsoft.Authorization/*/Delete",
      "Microsoft.Authorization/*/Write",
      "Microsoft.Authorization/elevateAccess/Action",
      "Microsoft.Blueprint/blueprintAssignments/write",
      "Microsoft.Blueprint/blueprintAssignments/delete",
      "Microsoft.Compute/galleries/share/action",
      "Microsoft.Purview/consents/write",
      "Microsoft.Purview/consents/delete",
      "Microsoft.Resources/deploymentStacks/manageDenySetting/action",
      "Microsoft.Subscription/cancel/action",
      "Microsoft.Subscription/enable/action",
      "Microsoft.Network/virtualNetworks/write",
      "Microsoft.Network/virtualNetworks/delete",
      "Microsoft.Network/virtualNetworks/subnets/write",
      "Microsoft.Network/virtualNetworks/subnets/delete",
      "Microsoft.Network/virtualNetworks/virtualNetworkPeerings/write",
      "Microsoft.Network/virtualNetworks/virtualNetworkPeerings/delete",
      "Microsoft.Network/networkSecurityGroups/write",
      "Microsoft.Network/networkSecurityGroups/delete",
      "Microsoft.Network/networkSecurityGroups/securityRules/write",
      "Microsoft.Network/networkSecurityGroups/securityRules/delete",
      "Microsoft.Network/routeTables/write",
      "Microsoft.Network/routeTables/delete",
      "Microsoft.Network/routeTables/routes/write",
      "Microsoft.Network/routeTables/routes/delete",
    ]
  }

  assignable_scopes = ["/subscriptions/${local.subscription_id}"]
}
