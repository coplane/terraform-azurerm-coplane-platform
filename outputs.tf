output "cluster_name" {
  value = azurerm_kubernetes_cluster.this.name
}

output "cluster_id" {
  value = azurerm_kubernetes_cluster.this.id
}

output "resource_group_name" {
  value = local.resource_groups.platform.name
}

output "apps_name_servers" {
  description = "Delegate the apps domain to these from its parent zone. Empty without apps_dns_zone_enabled"
  value       = try(azurerm_dns_zone.apps[0].name_servers, [])
}

output "get_credentials" {
  description = "Adds the cluster to kubeconfig. A private cluster is reachable only from its VNet; use az aks command invoke otherwise"
  value       = "az aks get-credentials --subscription ${local.subscription_id} --resource-group ${local.resource_groups.platform.name} --name ${azurerm_kubernetes_cluster.this.name} --context ${var.name}"
}

# What the in-cluster bootstrap needs and settings.yaml doesn't hold.
output "bootstrap" {
  value = {
    argocdClientID     = azurerm_user_assigned_identity.argocd.client_id
    ingressClientID    = local.use_agc ? local.identities["alb"].client_id : null
    operatorClientID   = local.identities["aso"].client_id
    appRegistry        = azurerm_container_registry.apps.login_server
    platformRegistry   = azurerm_container_registry.platform.login_server
    appPushClientID    = local.identities["app-push"].client_id
    bundlePushClientID = local.identities["bundle-push"].client_id
  }
}

# coplane/platform clusters/<name>/settings.yaml data. workosClientID, demoWorkosOrgID,
# platformImages and revision aren't infrastructure and are added by hand. repoURL has no
# scheme: Argo CD uses workload identity only for a Helm repository with OCI enabled.
output "platform_settings" {
  value = merge(
    # With release_sync, releases sign in as CoPlane's identities instead, from its delivery root.
    var.release_sync == null ? {
      bundlePushClientID = local.identities["bundle-push"].client_id
      appPushClientID    = local.identities["app-push"].client_id
    } : {},
    {
      name                  = var.name
      cloud                 = "azure"
      repoURL               = "${azurerm_container_registry.platform.login_server}/${var.platform_repository}"
      argocdServer          = "https://kubernetes.default.svc"
      domain                = var.apps_domain
      appRegistry           = "${azurerm_container_registry.apps.login_server}/apps/"
      subscriptionID        = local.subscription_id
      tenantID              = data.azurerm_client_config.current.tenant_id
      location              = local.resource_groups.platform.location
      oidcIssuerURL         = azurerm_kubernetes_cluster.this.oidc_issuer_url
      appsResourceGroupID   = local.resource_groups.apps.id
      platformResourceGroup = local.resource_groups.platform.name
      vnetCIDR              = local.vnet_cidr
      certificatesClientID  = local.identities["cert-manager"].client_id
      operatorClientID      = local.identities["aso"].client_id
      imageUpdaterClientID  = azurerm_user_assigned_identity.argocd.client_id
      delivery              = "pull"
      clusterName           = azurerm_kubernetes_cluster.this.name
      postgresSubnetID      = local.subnet_ids.postgres
      postgresSubnetCIDR    = local.postgres_subnet_cidr
      # Apps' network policy allows HTTPS to it. Empty in a network the module creates.
      privateEndpointSubnetCIDR = local.created_network ? "" : one(data.azurerm_subnet.customer["private_endpoints"].address_prefixes)
      postgresDNSZoneID         = local.postgres_dns_zone_id
      dbSku                     = var.database.sku
      dbTier                    = var.database.tier
      dbZone                    = var.database.zone
      dbBackupRetentionDays     = tostring(var.database.backup_retention_days)
      vaultRetentionDays        = tostring(var.vault_retention_days)
      modelEndpoint             = try(azurerm_cognitive_account.model[0].endpoint, "")
      modelDeployment           = try(azurerm_cognitive_deployment.model[0].name, "")
      modelAccountID            = try(azurerm_cognitive_account.model[0].id, "")
      ingressMode               = var.ingress_mode
    },
    local.landing_zone_settings,
    local.use_agc ? {
      ingressSubnetCIDR = local.ingress_subnet_cidr
      ingressID         = azurerm_application_load_balancer.this[0].id
      ingressFrontend   = azurerm_application_load_balancer_frontend.apps[0].name
      wafPolicyID       = azurerm_web_application_firewall_policy.apps[0].id
      ingressClientID   = local.identities["alb"].client_id
      } : {
      ingressPrivateIP = local.ingress_private_ip
      podCIDR          = var.pod_cidr
    },
    var.ingress_certificate == null ? {} : {
      # Without a version, so the gateway follows renewals.
      ingressCertificateURI      = "https://${reverse(split("/", var.ingress_certificate.key_vault_id))[0]}.vault.azure.net/certificates/${var.ingress_certificate.name}"
      ingressCertificateClientID = local.identities["gateway"].client_id
    },
  )
}

locals {
  # For app private endpoints in a customer's network (coplane/platform).
  landing_zone_settings = local.created_network ? {} : {
    for key, value in {
      privateEndpointSubnetID = local.subnet_ids.private_endpoints
      blobDNSZoneID           = var.private_dns_zone_ids.blob
      vaultDNSZoneID          = var.private_dns_zone_ids.vault
    } : key => value if value != null
  }
}

# CoPlane's identity in release_sync trusts these, with the cluster's OIDC issuer.
output "release_sync_subjects" {
  description = "The service accounts the release sync signs in to CoPlane's registries as, and the cluster's OIDC issuer they're issued by. Empty without release_sync"
  value = {
    issuer   = var.release_sync == null ? "" : azurerm_kubernetes_cluster.this.oidc_issuer_url
    subjects = values(local.sync_subjects)
  }
}
