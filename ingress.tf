locals {
  use_agc            = var.ingress_mode == "agc_public"
  ingress_private_ip = local.use_agc ? null : coalesce(var.ingress_private_ip, cidrhost(local.nodes_subnet_cidr, -2))
}

# Changing controllers requires a parallel gateway and a DNS cutover.
resource "terraform_data" "ingress_mode" {
  input = var.ingress_mode
  lifecycle {
    ignore_changes = [input]
    postcondition {
      condition     = self.input == var.ingress_mode
      error_message = "Changing ingress_mode in place is unsupported. Plan a separate gateway migration."
    }
  }
}

resource "azapi_update_resource" "application_routing" {
  count = local.use_agc ? 0 : 1

  type        = "Microsoft.ContainerService/managedClusters@2026-03-01"
  resource_id = azurerm_kubernetes_cluster.this.id
  body = {
    properties = {
      ingressProfile = {
        gatewayAPI = { installation = "Standard" }
        webAppRouting = {
          gatewayAPIImplementations = {
            appRoutingIstio = { mode = "Enabled" }
          }
        }
      }
    }
  }

  lifecycle {
    precondition {
      condition     = cidrhost("${local.ingress_private_ip}/${split("/", local.nodes_subnet_cidr)[1]}", 0) == cidrhost(local.nodes_subnet_cidr, 0)
      error_message = "ingress_private_ip must be in the node subnet, ${local.nodes_subnet_cidr}."
    }
    precondition {
      condition     = !contains([for host in [0, 1, 2, 3, -1] : cidrhost(local.nodes_subnet_cidr, host)], local.ingress_private_ip)
      error_message = "Azure reserves the first four addresses and the last address of ${local.nodes_subnet_cidr}. Choose another ingress_private_ip."
    }
  }

  depends_on = [azurerm_kubernetes_cluster_node_pool.apps]
}

# The gateway writes its access logs to stdout. coplane/platform's agent settings keep other
# pods' logs on the node. This filter drops any that still arrive, before they are stored.
resource "azurerm_monitor_data_collection_rule" "gateway_logs" {
  count = local.use_agc ? 0 : 1

  name                = "${var.name_prefix}-gateway-logs"
  location            = local.resource_groups.platform.location
  resource_group_name = local.resource_groups.platform.name
  tags                = local.tags

  data_sources {
    extension {
      name           = "ContainerInsightsExtension"
      extension_name = "ContainerInsights"
      streams        = ["Microsoft-ContainerLogV2"]
      extension_json = jsonencode({
        dataCollectionSettings = {
          interval               = "1m"
          namespaceFilteringMode = "Off"
          enableContainerLogV2   = true
        }
      })
    }
  }

  destinations {
    log_analytics {
      name                  = "workspace"
      workspace_resource_id = azurerm_log_analytics_workspace.this.id
    }
  }

  data_flow {
    streams       = ["Microsoft-ContainerLogV2"]
    destinations  = ["workspace"]
    transform_kql = "source | where PodNamespace == 'platform-ingress'"
  }
}

resource "azurerm_monitor_data_collection_rule_association" "gateway_logs" {
  count = local.use_agc ? 0 : 1

  # The agent looks for this name.
  name                    = "ContainerInsightsExtension"
  target_resource_id      = azurerm_kubernetes_cluster.this.id
  data_collection_rule_id = azurerm_monitor_data_collection_rule.gateway_logs[0].id
}

resource "azurerm_application_load_balancer" "this" {
  count = local.use_agc ? 1 : 0

  name                = var.name_prefix
  location            = local.resource_groups.platform.location
  resource_group_name = local.resource_groups.platform.name
  tags                = local.tags
}

resource "azurerm_application_load_balancer_frontend" "apps" {
  count = local.use_agc ? 1 : 0

  name                         = "apps"
  application_load_balancer_id = azurerm_application_load_balancer.this[0].id
  tags                         = local.tags
}

resource "azurerm_application_load_balancer_subnet_association" "this" {
  count = local.use_agc ? 1 : 0

  name                         = "ingress"
  application_load_balancer_id = azurerm_application_load_balancer.this[0].id
  subnet_id                    = local.subnet_ids.ingress
  tags                         = local.tags
}

# ─── WAF ─────────────────────────────────────────────────────────────────────
# coplane/platform's WebApplicationFirewallPolicy attaches this to the Gateway (wafPolicyID).
# Application Gateway for Containers supports only DRS 2.1 and Bot Manager rule sets.

resource "azurerm_web_application_firewall_policy" "apps" {
  count = local.use_agc ? 1 : 0

  name                = "${var.name_prefix}-waf"
  location            = local.resource_groups.platform.location
  resource_group_name = local.resource_groups.platform.name
  tags                = local.tags

  policy_settings {
    enabled = true
    mode    = var.waf_mode
  }

  managed_rules {
    managed_rule_set {
      type    = "Microsoft_DefaultRuleSet"
      version = "2.1"
    }
  }
}

resource "azurerm_application_load_balancer_security_policy" "apps" {
  count = local.use_agc ? 1 : 0

  name                               = "waf"
  application_load_balancer_id       = azurerm_application_load_balancer.this[0].id
  location                           = local.resource_groups.platform.location
  web_application_firewall_policy_id = azurerm_web_application_firewall_policy.apps[0].id
  tags                               = local.tags
}

# Access and firewall logs.
resource "azurerm_monitor_diagnostic_setting" "ingress" {
  count = local.use_agc ? 1 : 0

  name               = "ingress"
  target_resource_id = azurerm_application_load_balancer.this[0].id
  # Application Gateway for Containers has no resource-specific tables: its logs go to
  # AzureDiagnostics, and "Dedicated" here would be dropped by Azure and differ on every plan.
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category_group = "allLogs"
  }
}

# ─── App hostnames ───────────────────────────────────────────────────────────
# Apps are served at <app>-<customer>[-<env>].<apps_domain>. The zone serves nothing until
# it is delegated from its parent (output apps_name_servers). A customer that serves the
# domain from its own DNS turns it off (apps_dns_zone_enabled).

resource "azurerm_dns_zone" "apps" {
  count = var.apps_dns_zone_enabled ? 1 : 0

  name                = var.apps_domain
  resource_group_name = local.resource_groups.platform.name
  tags                = local.tags
}

resource "azurerm_dns_cname_record" "apps" {
  count = local.use_agc && var.apps_dns_zone_enabled ? 1 : 0

  name                = "*"
  zone_name           = azurerm_dns_zone.apps[0].name
  resource_group_name = local.resource_groups.platform.name
  ttl                 = 300
  record              = azurerm_application_load_balancer_frontend.apps[0].fully_qualified_domain_name
  tags                = local.tags
}

moved {
  from = azurerm_dns_zone.apps
  to   = azurerm_dns_zone.apps[0]
}

moved {
  from = azurerm_dns_cname_record.apps
  to   = azurerm_dns_cname_record.apps[0]
}

moved {
  from = azurerm_application_load_balancer.this
  to   = azurerm_application_load_balancer.this[0]
}

moved {
  from = azurerm_application_load_balancer_frontend.apps
  to   = azurerm_application_load_balancer_frontend.apps[0]
}

moved {
  from = azurerm_application_load_balancer_subnet_association.this
  to   = azurerm_application_load_balancer_subnet_association.this[0]
}

moved {
  from = azurerm_web_application_firewall_policy.apps
  to   = azurerm_web_application_firewall_policy.apps[0]
}

moved {
  from = azurerm_application_load_balancer_security_policy.apps
  to   = azurerm_application_load_balancer_security_policy.apps[0]
}

moved {
  from = azurerm_monitor_diagnostic_setting.ingress
  to   = azurerm_monitor_diagnostic_setting.ingress[0]
}
