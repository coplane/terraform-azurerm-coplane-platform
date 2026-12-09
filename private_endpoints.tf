# ─── Private endpoints ───────────────────────────────────────────────────────
# In a customer's network (var.network) the registries and the model account have no public
# access and are reached through private endpoints in its private endpoint subnet. Each
# endpoint registers in the customer's central zone when private_dns_zone_ids names it;
# otherwise the customer's Azure Policy is expected to register it.

locals {
  private_endpoints_by_name = local.private_endpoints ? merge(
    {
      apps-registry = {
        resource_id    = azurerm_container_registry.apps.id
        subresource    = "registry"
        resource_group = local.resource_groups.platform.name
        dns_zone_id    = var.private_dns_zone_ids.registry
      }
      platform-registry = {
        resource_id    = azurerm_container_registry.platform.id
        subresource    = "registry"
        resource_group = local.resource_groups.delivery.name
        dns_zone_id    = var.private_dns_zone_ids.registry
      }
    },
    var.model == null ? {} : {
      model = {
        resource_id    = azurerm_cognitive_account.model[0].id
        subresource    = "account"
        resource_group = local.resource_groups.platform.name
        dns_zone_id    = var.private_dns_zone_ids.openai
      }
    },
  ) : {}
}

resource "azurerm_private_endpoint" "this" {
  for_each = local.private_endpoints_by_name

  name                = "${var.name_prefix}-${each.key}"
  location            = local.location
  resource_group_name = each.value.resource_group
  subnet_id           = local.subnet_ids.private_endpoints
  tags                = local.tags

  private_service_connection {
    name                           = each.key
    private_connection_resource_id = each.value.resource_id
    subresource_names              = [each.value.subresource]
    is_manual_connection           = false
  }

  dynamic "private_dns_zone_group" {
    for_each = each.value.dns_zone_id == null ? [] : [each.value.dns_zone_id]

    content {
      name                 = "default"
      private_dns_zone_ids = [private_dns_zone_group.value]
    }
  }

  # Creating the model deployment returns the account to Accepted, which refuses endpoints.
  depends_on = [azurerm_cognitive_deployment.model]

  # Where the customer's Azure Policy registers the records, it adds its own zone group.
  lifecycle {
    ignore_changes = [private_dns_zone_group]
  }
}
