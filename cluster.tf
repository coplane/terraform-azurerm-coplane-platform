# ─── Cluster ─────────────────────────────────────────────────────────────────

resource "azurerm_kubernetes_cluster" "this" {
  name                = var.name_prefix
  location            = local.resource_groups.platform.location
  resource_group_name = local.resource_groups.platform.name
  node_resource_group = "rg-${var.name_prefix}-nodes"
  dns_prefix          = var.name_prefix
  kubernetes_version  = var.kubernetes_version
  sku_tier            = var.sku_tier
  tags                = local.tags

  oidc_issuer_enabled       = true
  workload_identity_enabled = true
  local_account_disabled    = true
  image_cleaner_enabled     = true

  image_cleaner_interval_hours = 48

  # A private API server is reached through AKS run command, never the Terraform
  # kubernetes provider (README.md, "Bootstrap").
  private_cluster_enabled             = var.private_cluster_enabled
  private_cluster_public_fqdn_enabled = false
  # A landing zone's central zone, so the customer's own DNS resolves the API server.
  private_dns_zone_id = var.private_cluster_enabled ? coalesce(var.private_dns_zone_ids.aks, "System") : null
  run_command_enabled = true

  dynamic "api_server_access_profile" {
    for_each = var.private_cluster_enabled ? [] : [1]

    content {
      authorized_ip_ranges = var.api_authorized_ip_ranges
    }
  }

  azure_active_directory_role_based_access_control {
    tenant_id          = data.azurerm_client_config.current.tenant_id
    azure_rbac_enabled = true
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [local.identities["cluster"].id]
  }

  automatic_upgrade_channel = "patch"
  node_os_upgrade_channel   = "NodeImage"

  maintenance_window_auto_upgrade {
    frequency   = "Weekly"
    interval    = 1
    day_of_week = var.maintenance_window.day_of_week
    start_time  = var.maintenance_window.start_time
    utc_offset  = var.maintenance_window.utc_offset
    duration    = var.maintenance_window.duration_hours
  }

  maintenance_window_node_os {
    frequency   = "Weekly"
    interval    = 1
    day_of_week = var.maintenance_window.day_of_week
    start_time  = var.maintenance_window.start_time
    utc_offset  = var.maintenance_window.utc_offset
    duration    = var.maintenance_window.duration_hours
  }

  # Platform controllers and tenant apps run on the apps pool.
  default_node_pool {
    name                         = "system"
    orchestrator_version         = var.kubernetes_version
    vm_size                      = var.system_node_pool.vm_size
    auto_scaling_enabled         = true
    min_count                    = var.system_node_pool.min_count
    max_count                    = var.system_node_pool.max_count
    zones                        = var.zones
    vnet_subnet_id               = local.subnet_ids.nodes
    only_critical_addons_enabled = true
    os_sku                       = "AzureLinux"
    temporary_name_for_rotation  = "systemtmp"
    tags                         = local.tags

    upgrade_settings {
      max_surge = "10%"
    }
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    outbound_type       = var.outbound_type
    pod_cidr            = var.pod_cidr
    service_cidr        = var.service_cidr
    dns_service_ip      = cidrhost(var.service_cidr, 10)
  }

  # Collects the private gateway's access logs (ingress.tf).
  dynamic "oms_agent" {
    for_each = local.use_agc ? [] : [1]

    content {
      log_analytics_workspace_id      = azurerm_log_analytics_workspace.this.id
      msi_auth_for_monitoring_enabled = true
    }
  }

  # Together these copy the gateway's certificate from the customer's vault, and again after
  # each renewal. Application routing's own NGINX stays off.
  dynamic "key_vault_secrets_provider" {
    for_each = var.ingress_certificate == null ? [] : [1]

    content {
      secret_rotation_enabled = true
    }
  }

  dynamic "web_app_routing" {
    for_each = var.ingress_certificate == null ? [] : [1]

    content {
      dns_zone_ids             = []
      default_nginx_controller = "None"
    }
  }

  lifecycle {
    ignore_changes = [default_node_pool[0].node_count]
  }

  # AKS checks its identity's access to the node subnet and DNS zone when it creates the cluster.
  depends_on = [azurerm_role_assignment.cluster]
}

resource "azurerm_kubernetes_cluster_node_pool" "apps" {
  name                  = "apps"
  kubernetes_cluster_id = azurerm_kubernetes_cluster.this.id
  orchestrator_version  = var.kubernetes_version
  mode                  = "User"
  vm_size               = var.app_node_pool.vm_size
  auto_scaling_enabled  = true
  min_count             = var.app_node_pool.min_count
  max_count             = var.app_node_pool.max_count
  zones                 = var.zones
  vnet_subnet_id        = local.subnet_ids.nodes
  os_sku                = "AzureLinux"
  tags                  = local.tags

  upgrade_settings {
    max_surge = "10%"
  }

  lifecycle {
    ignore_changes = [node_count]
  }
}

# ─── People ──────────────────────────────────────────────────────────────────
# With Azure RBAC for Kubernetes, Azure role assignments decide who can do what in the
# cluster. Cluster admin is the only cluster role CoPlane's service principal may grant.

resource "azurerm_role_assignment" "cluster_admin" {
  for_each = toset(var.cluster_admin_principal_ids)

  scope                = azurerm_kubernetes_cluster.this.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = each.value
}

# ─── Control plane logs ──────────────────────────────────────────────────────
# Every request to the Kubernetes API, reads included, so the customer can see what anyone
# looked at, such as a Secret (kube-audit; kube-audit-admin leaves reads out), and who
# signed in (guard). Reads make this the workspace's largest log.

resource "azurerm_monitor_diagnostic_setting" "cluster" {
  name                           = "control-plane"
  target_resource_id             = azurerm_kubernetes_cluster.this.id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.this.id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category = "kube-audit"
  }

  enabled_log {
    category = "guard"
  }
}
