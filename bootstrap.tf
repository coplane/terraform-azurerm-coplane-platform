# ─── Bootstrap ───────────────────────────────────────────────────────────────
# Argo CD comes from the AKS extension, which Azure Resource Manager installs without
# touching the API server, so this works on a private cluster with no network path to it.
# Terraform then seeds three objects through AKS run command (also Resource Manager, with
# the Azure CLI, which Terraform therefore needs): the registry connection, and the system
# project and Application that pull the platform bundle coplane/platform publishes there. Argo CD installs everything else from that bundle,
# including the other controllers (coplane/platform system/clouds/azure/bootstrap).

locals {
  # The extension owns argocd-cm, so the platform's Argo CD settings are passed through it.
  # Kept in step with coplane/platform system/bootstrap/argocd-cm.yaml, which other clusters use.
  argocd_settings = {
    "redis-ha.enabled" = tostring(var.argocd.high_availability)
    # The extension's defaults (512 MiB for the application controller) are too small once it
    # watches the controllers' kinds: it was OOM-killed on the sandbox.
    "controller.resources.requests.memory"                                                        = "1Gi"
    "controller.resources.limits.memory"                                                          = "2Gi"
    "repoServer.resources.requests.memory"                                                        = "512Mi"
    "repoServer.resources.limits.memory"                                                          = "1Gi"
    "azure.workloadIdentity.enabled"                                                              = "true"
    "azure.workloadIdentity.clientId"                                                             = azurerm_user_assigned_identity.argocd.client_id
    "configs.cm.resource\\.customizations\\.health\\.platform\\.coplane\\.com_PlanarAppResources" = file("${path.module}/argocd/health-PlanarAppResources.lua")
    "configs.cm.resource\\.customizations\\.health\\.gateway\\.networking\\.k8s\\.io_HTTPRoute"   = templatefile("${path.module}/argocd/health-HTTPRoute.lua.tftpl", { require_programmed = local.use_agc })
  }

  repository = "${azurerm_container_registry.platform.login_server}/${var.platform_repository}"

  # Replaced by the platform bundle's own system project and Application on their first sync.
  seed = <<-EOT
    apiVersion: v1
    kind: Secret
    metadata:
      name: platform-registry
      namespace: argocd
      labels:
        argocd.argoproj.io/secret-type: repository
    stringData:
      type: helm
      name: platform
      url: ${local.repository}
      enableOCI: "true"
      useAzureWorkloadIdentity: "true"
    ---
    apiVersion: argoproj.io/v1alpha1
    kind: AppProject
    metadata:
      name: system
      namespace: argocd
    spec:
      sourceRepos: ["${local.repository}"]
      destinations:
        - server: https://kubernetes.default.svc
          namespace: "*"
      clusterResourceWhitelist:
        - group: "*"
          kind: "*"
    ---
    apiVersion: argoproj.io/v1alpha1
    kind: Application
    metadata:
      name: system
      namespace: argocd
    spec:
      project: system
      source:
        repoURL: ${local.repository}
        chart: system
        targetRevision: 0.*
      destination:
        server: https://kubernetes.default.svc
      syncPolicy:
        automated:
          prune: true
          selfHeal: true
        # The bundle uses kinds its own controllers install, so the first syncs apply what
        # they can and retry the rest.
        syncOptions: [SkipDryRunOnMissingResource=true]
        retry:
          limit: 20
          backoff: {duration: 30s, factor: 2, maxDuration: 5m}
  EOT
}

resource "azurerm_kubernetes_cluster_extension" "argocd" {
  name                   = "argocd"
  cluster_id             = azurerm_kubernetes_cluster.this.id
  extension_type         = "microsoft.argocd"
  version                = var.argocd.extension_version
  release_namespace      = "argocd"
  configuration_settings = local.argocd_settings

  # AKS refuses an extension install while a node pool is still being created.
  depends_on = [azurerm_kubernetes_cluster_node_pool.apps, azapi_update_resource.application_routing]
}

# The caller needs Azure Kubernetes Service RBAC Cluster Admin on the cluster: CoPlane's
# service principal has it from onboarding, an engineer from cluster_admin_principal_ids.
# Seeded with the Azure CLI, which gets the Entra cluster token run command requires; the
# azapi provider would need that token in its request body, and so in state.
resource "terraform_data" "seed" {
  triggers_replace = [azurerm_kubernetes_cluster.this.id, sha256(local.seed)]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = merge(local.apply_environment, { MANIFEST = local.seed })
    command     = local.apply_command
  }

  depends_on = [azurerm_kubernetes_cluster_extension.argocd]
}

locals {
  apply_environment = {
    SUBSCRIPTION   = local.subscription_id
    RESOURCE_GROUP = local.resource_groups.platform.name
    CLUSTER        = azurerm_kubernetes_cluster.this.name
  }

  # Applies $MANIFEST with kubectl through AKS run command.
  apply_command = <<-EOT
    set -euo pipefail
    # CI signs the CLI in here, just before it's needed: its sign-in from GitHub's token
    # can't be refreshed, and this runs late in a cluster's first apply. An engineer is
    # already signed in with az login.
    if [ -n "$${AZURE_CLI_LOGIN:-}" ]; then "$AZURE_CLI_LOGIN"; fi
    dir=$(mktemp -d)
    trap 'rm -rf "$dir"' EXIT
    printf '%s' "$MANIFEST" > "$dir/manifest.yaml"
    cd "$dir"
    result=$(az aks command invoke --subscription "$SUBSCRIPTION" -g "$RESOURCE_GROUP" -n "$CLUSTER" \
      --command "kubectl apply -f manifest.yaml" --file manifest.yaml -o json)
    jq -r .logs <<<"$result"
    [ "$(jq -r .exitCode <<<"$result")" = 0 ]
  EOT
}
