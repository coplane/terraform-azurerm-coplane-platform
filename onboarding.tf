# ─── Onboarding in Terraform ─────────────────────────────────────────────────
# With onboarding = terraform the customer's engineers apply this module, so it grants the
# roles the onboarding template otherwise grants. Each is scoped to the one resource or group
# that needs it. CoPlane's own application gets nothing here. Kubelet and Argo CD's AcrPull
# and cluster admin are granted in registry.tf and cluster.tf in either mode.

locals {
  role_ids = {
    contributor               = "b24988ac-6180-42a0-ab88-20f7382dd24c"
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

  built_in_role = { for key, id in local.role_ids : key => "/subscriptions/${local.subscription_id}/providers/Microsoft.Authorization/roleDefinitions/${id}" }

  contributor_role = coalesce(var.contributor_role_definition_id, local.built_in_role.contributor)

  # ASO may grant only these roles, only to service principals (each app's own managed
  # identity), and remove only assignments that match.
  grant_condition = <<-EOT
    ((!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {ROLE_IDS} AND @Request[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'})) AND ((!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})) OR (@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {ROLE_IDS} AND @Resource[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'}))
  EOT

  app_data_role_ids = [local.role_ids.storage_blob_contributor, local.role_ids.key_vault_secrets_user, local.role_ids.key_vault_secrets_officer]

  # Zones ASO registers app databases and app private endpoints in.
  aso_dns_zones = {
    for key, id in {
      postgres = local.postgres_dns_zone_id
      blob     = var.private_dns_zone_ids.blob
      vault    = var.private_dns_zone_ids.vault
    } : key => id if id != null
  }

  onboarding_assignments = !local.onboarded_in_terraform ? {} : merge(
    {
      aso-apps = {
        identity = "aso", role = local.contributor_role, scope = local.resource_groups.apps.id
      }
      aso-postgres-subnet = {
        identity = "aso", role = local.contributor_role, scope = local.subnet_ids.postgres
      }
      aso-grant-app-data = {
        identity  = "aso", role = local.built_in_role.rbac_administrator, scope = local.resource_groups.apps.id
        condition = replace(trimspace(local.grant_condition), "ROLE_IDS", join(", ", local.app_data_role_ids))
      }
      cluster-nodes-subnet = {
        identity = "cluster", role = local.contributor_role, scope = local.subnet_ids.nodes
      }
      alb-configuration = {
        identity = "alb", role = local.built_in_role.alb_configuration_manager, scope = local.resource_groups.platform.id
      }
      # Microsoft's bring-your-own deployment guide grants the controller join on the
      # association subnet; the contributor role allows join but no subnet writes.
      alb-ingress-subnet = {
        identity = "alb", role = local.contributor_role, scope = local.subnet_ids.ingress
      }
      alb-reader = {
        identity = "alb", role = local.built_in_role.reader, scope = local.resource_groups.platform.id
      }
      app-push = {
        identity = "app-push", role = local.built_in_role.acr_push, scope = azurerm_container_registry.apps.id
      }
      bundle-push = {
        identity = "bundle-push", role = local.built_in_role.acr_push, scope = azurerm_container_registry.platform.id
      }
    },
    local.created_network ? {} : {
      aso-private-endpoint-subnet = {
        identity = "aso", role = local.contributor_role, scope = local.subnet_ids.private_endpoints
      }
    },
    try(var.network.route_table_id, null) == null ? {} : {
      cluster-route-table = {
        identity = "cluster", role = local.contributor_role, scope = var.network.route_table_id
      }
    },
    # Only the module's own zone needs no grant on a created network: AKS creates and links it.
    var.private_dns_zone_ids.aks == null ? {} : {
      cluster-api-dns = {
        identity = "cluster", role = local.built_in_role.private_dns_contributor, scope = var.private_dns_zone_ids.aks
      }
    },
    { for key, id in local.aso_dns_zones : "aso-dns-${key}" => {
      identity = "aso", role = local.built_in_role.private_dns_contributor, scope = id
    } },
    var.model == null ? {} : {
      aso-grant-model = {
        identity  = "aso", role = local.built_in_role.rbac_administrator, scope = azurerm_cognitive_account.model[0].id
        condition = replace(trimspace(local.grant_condition), "ROLE_IDS", local.role_ids.cognitive_openai_user)
      }
    },
    var.apps_dns_zone_enabled ? {
      cert-manager-dns = {
        identity = "cert-manager", role = local.built_in_role.dns_zone_contributor, scope = azurerm_dns_zone.apps[0].id
      }
    } : {},
  )
}

resource "azurerm_role_assignment" "onboarding" {
  for_each = local.onboarding_assignments

  scope              = each.value.scope
  role_definition_id = each.value.role
  principal_id       = local.identities[each.value.identity].principal_id
  principal_type     = "ServicePrincipal"
  description        = "CoPlane platform: ${each.key}"
  condition          = try(each.value.condition, null)
  condition_version  = try(each.value.condition, null) == null ? null : "2.0"
}
