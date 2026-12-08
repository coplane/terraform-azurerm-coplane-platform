# ─── Ingress ─────────────────────────────────────────────────────────────────
# One Application Gateway for Containers shared by every app, managed by the in-cluster ALB
# controller through coplane/platform's Gateway (system/clouds/azure/bootstrap/ingress.yaml).
# The controller's roles here and on the ingress subnet, and cert-manager's on the app
# domain, are granted at onboarding on the resource groups.

resource "azurerm_application_load_balancer" "this" {
  name                = var.name_prefix
  location            = data.azurerm_resource_group.platform.location
  resource_group_name = data.azurerm_resource_group.platform.name
  tags                = local.tags
}

resource "azurerm_application_load_balancer_frontend" "apps" {
  name                         = "apps"
  application_load_balancer_id = azurerm_application_load_balancer.this.id
  tags                         = local.tags
}

resource "azurerm_application_load_balancer_subnet_association" "this" {
  name                         = "ingress"
  application_load_balancer_id = azurerm_application_load_balancer.this.id
  subnet_id                    = azurerm_subnet.ingress.id
  tags                         = local.tags
}

# ─── WAF ─────────────────────────────────────────────────────────────────────
# coplane/platform's WebApplicationFirewallPolicy attaches this to the Gateway (wafPolicyID).
# Application Gateway for Containers supports only DRS 2.1 and Bot Manager rule sets.

resource "azurerm_web_application_firewall_policy" "apps" {
  name                = "${var.name_prefix}-waf"
  location            = data.azurerm_resource_group.platform.location
  resource_group_name = data.azurerm_resource_group.platform.name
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
  name                               = "waf"
  application_load_balancer_id       = azurerm_application_load_balancer.this.id
  location                           = data.azurerm_resource_group.platform.location
  web_application_firewall_policy_id = azurerm_web_application_firewall_policy.apps.id
  tags                               = local.tags
}

# Access and firewall logs.
resource "azurerm_monitor_diagnostic_setting" "ingress" {
  name               = "ingress"
  target_resource_id = azurerm_application_load_balancer.this.id
  # Application Gateway for Containers has no resource-specific tables: its logs go to
  # AzureDiagnostics, and "Dedicated" here would be dropped by Azure and differ on every plan.
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category_group = "allLogs"
  }
}

# ─── App hostnames ───────────────────────────────────────────────────────────
# Apps are served at <app>-<customer>[-<env>].<apps_domain>. The zone serves nothing until
# it is delegated from its parent (output apps_name_servers).

resource "azurerm_dns_zone" "apps" {
  name                = var.apps_domain
  resource_group_name = data.azurerm_resource_group.platform.name
  tags                = local.tags
}

resource "azurerm_dns_cname_record" "apps" {
  name                = "*"
  zone_name           = azurerm_dns_zone.apps.name
  resource_group_name = data.azurerm_resource_group.platform.name
  ttl                 = 300
  record              = azurerm_application_load_balancer_frontend.apps.fully_qualified_domain_name
  tags                = local.tags
}
