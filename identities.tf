# ─── Identities ──────────────────────────────────────────────────────────────
# The cluster and the in-cluster controllers each sign in to Azure as their own managed
# identity. Those whose roles CoPlane can't grant (Network Contributor, Contributor and so on)
# are created and granted by the customer's onboarding deployment, named <name_prefix>-<key>;
# only Argo CD's, which needs just AcrPull, is created here. Each controller federates with
# its Kubernetes service account, which the bootstrap installs it with (README.md). The two
# push identities (AcrPush) federate with the GitHub Actions jobs allowed to push.

locals {
  onboarded_identities = toset(["cluster", "alb", "cert-manager", "aso", "app-push", "bundle-push"])

  controllers = {
    alb          = { namespace = "azure-alb-system", service_account = "alb-controller-sa" }
    cert-manager = { namespace = "cert-manager", service_account = "cert-manager" }
    aso          = { namespace = "azureserviceoperator-system", service_account = "azureserviceoperator-default" }
    argocd       = { namespace = "argocd", service_account = "argocd-repo-server" }
    # Image Updater reads the registry as Argo CD's identity (AcrPull).
    image-updater = { namespace = "argocd", service_account = "argocd-image-updater-controller" }
  }

  # Exact subjects, one per app repo and environment, so only those CI jobs can push.
  push_credentials = merge(
    { for name, subject in var.app_push_subjects : "app-${name}" => { identity = "app-push", subject = subject } },
    { bundle = { identity = "bundle-push", subject = coalesce(var.bundle_push_subject, "repo:coplane@167843566/platform@1408721221:environment:publish-config-${var.name}") } },
  )

  controller_identity_ids = merge(
    { for key, identity in data.azurerm_user_assigned_identity.onboarded : key => identity.id if contains(keys(local.controllers), key) },
    { argocd = azurerm_user_assigned_identity.argocd.id, image-updater = azurerm_user_assigned_identity.argocd.id },
  )
}

data "azurerm_user_assigned_identity" "onboarded" {
  for_each = local.onboarded_identities

  name                = "${var.name_prefix}-${each.key}"
  resource_group_name = data.azurerm_resource_group.platform.name
}

resource "azurerm_user_assigned_identity" "argocd" {
  name                = "${var.name_prefix}-argocd"
  location            = data.azurerm_resource_group.platform.location
  resource_group_name = data.azurerm_resource_group.platform.name
  tags                = local.tags
}

resource "azurerm_federated_identity_credential" "controller" {
  for_each = local.controllers

  name                      = each.key
  user_assigned_identity_id = local.controller_identity_ids[each.key]
  issuer                    = azurerm_kubernetes_cluster.this.oidc_issuer_url
  subject                   = "system:serviceaccount:${each.value.namespace}:${each.value.service_account}"
  audience                  = ["api://AzureADTokenExchange"]
}

resource "azurerm_federated_identity_credential" "push" {
  for_each = local.push_credentials

  name                      = each.key
  user_assigned_identity_id = data.azurerm_user_assigned_identity.onboarded[each.value.identity].id
  issuer                    = "https://token.actions.githubusercontent.com"
  subject                   = each.value.subject
  audience                  = ["api://AzureADTokenExchange"]
}
