# ─── Identities ──────────────────────────────────────────────────────────────
# The cluster and the in-cluster controllers each sign in to Azure as their own managed
# identity. With onboarding = template, those whose roles CoPlane can't grant are created and
# granted by the customer's onboarding deployment, named <name_prefix>-<name>; with
# onboarding = terraform they're created here and granted in onboarding.tf. Argo CD's, which
# needs only AcrPull, is always created here. Each controller federates with its Kubernetes
# service account, which the bootstrap installs it with (README.md). The two push identities
# (AcrPush) federate with the CI jobs allowed to push.

locals {
  # Key => name suffix. In a customer's own onboarding the push identities are its registry
  # sync jobs', which copy releases in from CoPlane's registry.
  onboarded_identities = merge({
    cluster      = "cluster"
    cert-manager = "cert-manager"
    aso          = "aso"
    app-push     = local.onboarded_in_terraform ? "sync-apps" : "app-push"
    bundle-push  = local.onboarded_in_terraform ? "sync-platform" : "bundle-push"
    }, local.use_agc ? {
    alb = "alb"
    } : {}, var.ingress_certificates == null ? {} : {
    gateway = "gateway"
  })

  identities = {
    for key, identity in merge(data.azurerm_user_assigned_identity.onboarded, azurerm_user_assigned_identity.onboarded) :
    key => { id = identity.id, client_id = identity.client_id, principal_id = identity.principal_id }
  }

  controllers = merge({
    cert-manager = { namespace = "cert-manager", service_account = "cert-manager" }
    aso          = { namespace = "azureserviceoperator-system", service_account = "azureserviceoperator-default" }
    argocd       = { namespace = "argocd", service_account = "argocd-repo-server" }
    # Image Updater reads the registry as Argo CD's identity (AcrPull).
    image-updater = { namespace = "argocd", service_account = "argocd-image-updater-controller" }
    }, local.use_agc ? {
    alb = { namespace = "azure-alb-system", service_account = "alb-controller-sa" }
    } : {}, var.ingress_certificates == null ? {} : {
    gateway = { namespace = "platform-ingress", service_account = "apps-gateway-certificate" }
  })

  # Exact subjects, one per app repo and environment, so only those CI jobs can push.
  push_credentials = merge(
    { for name, subject in var.app_push_subjects : "app-${name}" => { identity = "app-push", subject = subject } },
    # CoPlane's platform publishes straight to a cluster it onboards with the template; a
    # customer's sync job signs in its own way.
    local.bundle_push_subject == null ? {} : { bundle = { identity = "bundle-push", subject = local.bundle_push_subject } },
  )

  # A synced cluster's push identities trust only its sync service accounts (sync.tf).
  bundle_push_subject = (
    var.release_sync != null ? null :
    local.onboarded_in_terraform ? var.bundle_push_subject :
    coalesce(var.bundle_push_subject, "repo:coplane@167843566/platform@1408721221:environment:publish-config-${var.name}")
  )

  controller_identity_ids = merge(
    { for key, identity in local.identities : key => identity.id if contains(keys(local.controllers), key) },
    { argocd = azurerm_user_assigned_identity.argocd.id, image-updater = azurerm_user_assigned_identity.argocd.id },
  )
}

data "azurerm_user_assigned_identity" "onboarded" {
  for_each = local.onboarded_in_terraform ? {} : local.onboarded_identities

  name                = "${var.name_prefix}-${each.value}"
  resource_group_name = local.resource_groups.platform.name
}

resource "azurerm_user_assigned_identity" "onboarded" {
  for_each = local.onboarded_in_terraform ? local.onboarded_identities : {}

  name                = "${var.name_prefix}-${each.value}"
  location            = local.resource_groups.platform.location
  resource_group_name = local.resource_groups.platform.name
  tags                = local.tags
}

resource "azurerm_user_assigned_identity" "argocd" {
  name                = "${var.name_prefix}-argocd"
  location            = local.resource_groups.platform.location
  resource_group_name = local.resource_groups.platform.name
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
  user_assigned_identity_id = local.identities[each.value.identity].id
  issuer                    = "https://token.actions.githubusercontent.com"
  subject                   = each.value.subject
  audience                  = ["api://AzureADTokenExchange"]
}
