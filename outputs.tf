output "cluster_name" {
  value = azurerm_kubernetes_cluster.this.name
}

output "cluster_id" {
  value = azurerm_kubernetes_cluster.this.id
}

output "resource_group_name" {
  value = data.azurerm_resource_group.platform.name
}

output "apps_name_servers" {
  description = "Delegate the apps domain to these from its parent zone"
  value       = azurerm_dns_zone.apps.name_servers
}

output "get_credentials" {
  description = "Adds the cluster to kubeconfig. A private cluster is reachable only from its VNet; use az aks command invoke otherwise"
  value       = "az aks get-credentials --subscription ${local.subscription_id} --resource-group ${data.azurerm_resource_group.platform.name} --name ${azurerm_kubernetes_cluster.this.name} --context ${var.name}"
}

# What the in-cluster bootstrap needs and settings.yaml doesn't hold.
output "bootstrap" {
  value = {
    argocdClientID     = azurerm_user_assigned_identity.argocd.client_id
    ingressClientID    = data.azurerm_user_assigned_identity.onboarded["alb"].client_id
    operatorClientID   = data.azurerm_user_assigned_identity.onboarded["aso"].client_id
    appRegistry        = azurerm_container_registry.apps.login_server
    platformRegistry   = azurerm_container_registry.platform.login_server
    appPushClientID    = data.azurerm_user_assigned_identity.onboarded["app-push"].client_id
    bundlePushClientID = data.azurerm_user_assigned_identity.onboarded["bundle-push"].client_id
  }
}

# coplane/platform clusters/<name>/settings.yaml data. workosClientID, demoWorkosOrgID,
# platformImages and revision aren't infrastructure and are added by hand. repoURL has no
# scheme: Argo CD uses workload identity only for a Helm repository with OCI enabled.
output "platform_settings" {
  value = {
    name                  = var.name
    cloud                 = "azure"
    repoURL               = "${azurerm_container_registry.platform.login_server}/${var.platform_repository}"
    argocdServer          = "https://kubernetes.default.svc"
    domain                = azurerm_dns_zone.apps.name
    appRegistry           = "${azurerm_container_registry.apps.login_server}/apps/"
    subscriptionID        = local.subscription_id
    tenantID              = data.azurerm_client_config.current.tenant_id
    location              = data.azurerm_resource_group.platform.location
    oidcIssuerURL         = azurerm_kubernetes_cluster.this.oidc_issuer_url
    appsResourceGroupID   = data.azurerm_resource_group.apps.id
    platformResourceGroup = data.azurerm_resource_group.platform.name
    vnetCIDR              = var.vnet_cidr
    ingressSubnetCIDR     = one(azurerm_subnet.ingress.address_prefixes)
    ingressID             = azurerm_application_load_balancer.this.id
    ingressFrontend       = azurerm_application_load_balancer_frontend.apps.name
    wafPolicyID           = azurerm_web_application_firewall_policy.apps.id
    certificatesClientID  = data.azurerm_user_assigned_identity.onboarded["cert-manager"].client_id
    operatorClientID      = data.azurerm_user_assigned_identity.onboarded["aso"].client_id
    ingressClientID       = data.azurerm_user_assigned_identity.onboarded["alb"].client_id
    imageUpdaterClientID  = azurerm_user_assigned_identity.argocd.client_id
    delivery              = "pull"
    clusterName           = azurerm_kubernetes_cluster.this.name
    bundlePushClientID    = data.azurerm_user_assigned_identity.onboarded["bundle-push"].client_id
    appPushClientID       = data.azurerm_user_assigned_identity.onboarded["app-push"].client_id
    postgresSubnetID      = azurerm_subnet.postgres.id
    postgresSubnetCIDR    = one(azurerm_subnet.postgres.address_prefixes)
    postgresDNSZoneID     = azurerm_private_dns_zone.postgres.id
    dbSku                 = var.database.sku
    dbTier                = var.database.tier
    dbZone                = var.database.zone
    dbBackupRetentionDays = tostring(var.database.backup_retention_days)
    modelEndpoint         = try(azurerm_cognitive_account.model[0].endpoint, "")
    modelDeployment       = try(azurerm_cognitive_deployment.model[0].name, "")
    modelAccountID        = try(azurerm_cognitive_account.model[0].id, "")
  }
}
