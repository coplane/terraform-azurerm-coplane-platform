# ─── Registries ──────────────────────────────────────────────────────────────
# Two registries, so app builds can't write the platform's configuration, which Argo CD
# applies with cluster admin. Onboarding grants the app push identity AcrPush on rg-<prefix>
# and the bundle push identity AcrPush on rg-<prefix>-delivery, each holding one registry.

# App images (apps/<repo>), which the nodes pull and Image Updater follows.
resource "azurerm_container_registry" "apps" {
  name                   = "${replace(var.name_prefix, "-", "")}${random_string.suffix.result}"
  location               = local.resource_groups.platform.location
  resource_group_name    = local.resource_groups.platform.name
  sku                    = var.registry_sku
  admin_enabled          = false
  anonymous_pull_enabled = false
  # In a customer's network only its private endpoint serves it.
  public_network_access_enabled = !local.private_endpoints
  tags                          = local.tags
}

moved {
  from = azurerm_container_registry.this
  to   = azurerm_container_registry.apps
}

# The platform's configuration: Helm charts Argo CD pulls as OCI artifacts.
resource "azurerm_container_registry" "platform" {
  name                   = "${replace(var.name_prefix, "-", "")}cfg${random_string.suffix.result}"
  location               = local.resource_groups.delivery.location
  resource_group_name    = local.resource_groups.delivery.name
  sku                    = var.registry_sku
  admin_enabled          = false
  anonymous_pull_enabled = false
  # In a customer's network only its private endpoint serves it.
  public_network_access_enabled = !local.private_endpoints
  tags                          = local.tags
}

resource "azurerm_role_assignment" "registry_pull_nodes" {
  scope                = azurerm_container_registry.apps.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_kubernetes_cluster.this.kubelet_identity[0].object_id
  principal_type       = "ServicePrincipal"
}

# Image Updater runs as Argo CD's identity and reads app tags here.
resource "azurerm_role_assignment" "registry_pull_argocd" {
  scope                = azurerm_container_registry.apps.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.argocd.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "platform_registry_pull_argocd" {
  scope                = azurerm_container_registry.platform.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.argocd.principal_id
  principal_type       = "ServicePrincipal"
}
