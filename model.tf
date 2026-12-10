# ─── Model ───────────────────────────────────────────────────────────────────
# One Azure OpenAI account and deployment that every app on the cluster calls with its own
# identity; no keys exist. ASO grants each app identity OpenAI User on it, the only role its
# onboarding grant on the platform resource group allows.

locals {
  model_name = "${var.name_prefix}-openai-${random_string.suffix.result}"
}

resource "azurerm_cognitive_account" "model" {
  count = var.model == null ? 0 : 1

  name                  = local.model_name
  location              = coalesce(var.model.location, local.location)
  resource_group_name   = local.resource_groups.platform.name
  kind                  = "OpenAI"
  sku_name              = "S0"
  custom_subdomain_name = local.model_name
  local_auth_enabled    = false
  # In a customer's network only its private endpoint serves it.
  public_network_access_enabled = !local.private_endpoints
  tags                          = local.tags
}

resource "azurerm_cognitive_deployment" "model" {
  count = var.model == null ? 0 : 1

  name                 = var.model.deployment_name
  cognitive_account_id = azurerm_cognitive_account.model[0].id

  model {
    format  = "OpenAI"
    name    = var.model.name
    version = var.model.version
  }

  sku {
    name     = var.model.sku
    capacity = var.model.capacity
  }
}
