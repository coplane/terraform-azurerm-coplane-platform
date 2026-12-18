# ─── Release sync ────────────────────────────────────────────────────────────
# In a network where nothing outside can push to the cluster's registries, CoPlane publishes
# the customer's releases to its own registries instead, and two CronJobs in the cluster copy
# them in. Each runs as one push identity, which can write only its own registry, so an app
# release still can't change the platform's configuration. It reads CoPlane's registry as
# CoPlane's identity, which trusts this cluster's service account directly, so no credential
# is stored anywhere.
#
# Applied through run command like the seed, and never part of the platform bundle: it's what
# delivers the bundle, so it exists before the first one and a broken bundle can't stop it.

locals {
  sync_namespace = "platform-sync"

  # The registry each CronJob writes, the push identity that can, and where it copies from.
  syncs = var.release_sync == null ? {} : {
    apps = {
      identity = "app-push"
      prefix   = "apps/"
      source   = var.release_sync.apps_registry
      target   = azurerm_container_registry.apps.login_server
    }
    # CoPlane's registry may hold the configuration of each of the customer's clusters, each
    # under its own platform_repository.
    platform = {
      identity = "bundle-push"
      prefix   = "${var.platform_repository}/"
      source   = var.release_sync.platform_registry
      target   = azurerm_container_registry.platform.login_server
    }
  }

  sync_subjects = { for key, sync in local.syncs : key => "system:serviceaccount:${local.sync_namespace}:sync-${key}" }

  # regctl's Alpine image, for its shell and wget.
  sync_image = "ghcr.io/regclient/regctl:v0.12.0-alpine@sha256:9e642a78893563b4c1d067b7bd2b633a49159811558028ac96218519eb211a24"

  sync_objects = [for object in concat(
    [
      {
        apiVersion = "v1"
        kind       = "Namespace"
        metadata = {
          name   = local.sync_namespace
          labels = { "pod-security.kubernetes.io/enforce" = "restricted" }
        }
      },
      {
        apiVersion = "v1"
        kind       = "ConfigMap"
        metadata   = { name = "sync", namespace = local.sync_namespace }
        data       = { "sync.sh" = file("${path.module}/sync/sync.sh") }
      },
      # DNS, and HTTPS: Entra ID and CoPlane's registries through the customer's firewall, and
      # the cluster's own registries through their private endpoints.
      {
        apiVersion = "cilium.io/v2"
        kind       = "CiliumNetworkPolicy"
        metadata   = { name = "sync", namespace = local.sync_namespace }
        spec = {
          endpointSelector = {}
          egress = [
            {
              toEndpoints = [{ matchLabels = { "k8s:io.kubernetes.pod.namespace" = "kube-system", "k8s-app" = "kube-dns" } }]
              toPorts     = [{ ports = [{ port = "53", protocol = "ANY" }] }]
            },
            {
              toCIDR  = ["0.0.0.0/0"]
              toPorts = [{ ports = [{ port = "443", protocol = "TCP" }] }]
            },
          ]
        }
      },
    ],
    flatten([for key, sync in local.syncs : [
      {
        apiVersion = "v1"
        kind       = "ServiceAccount"
        metadata = {
          name        = "sync-${key}"
          namespace   = local.sync_namespace
          annotations = { "azure.workload.identity/client-id" = local.identities[sync.identity].client_id }
        }
      },
      {
        apiVersion = "batch/v1"
        kind       = "CronJob"
        metadata   = { name = "sync-${key}", namespace = local.sync_namespace }
        spec = {
          schedule                   = var.release_sync.schedule
          concurrencyPolicy          = "Forbid"
          startingDeadlineSeconds    = 300
          successfulJobsHistoryLimit = 1
          failedJobsHistoryLimit     = 3
          jobTemplate = {
            spec = {
              backoffLimit          = 0
              activeDeadlineSeconds = 1800
              template = {
                metadata = { labels = { "azure.workload.identity/use" = "true" } }
                spec = {
                  serviceAccountName = "sync-${key}"
                  restartPolicy      = "Never"
                  securityContext = {
                    runAsNonRoot   = true
                    runAsUser      = 65534
                    runAsGroup     = 65534
                    seccompProfile = { type = "RuntimeDefault" }
                  }
                  containers = [{
                    name    = "sync"
                    image   = local.sync_image
                    command = ["/bin/sh", "/sync/sync.sh"]
                    env = [
                      { name = "SOURCE", value = sync.source },
                      { name = "TARGET", value = sync.target },
                      { name = "PREFIX", value = sync.prefix },
                      { name = "MODE", value = key },
                      { name = "SOURCE_TENANT_ID", value = var.release_sync.tenant_id },
                      { name = "SOURCE_CLIENT_ID", value = var.release_sync.client_id },
                      { name = "REGCTL_CONFIG", value = "/tmp/regctl.json" },
                    ]
                    resources = {
                      requests = { cpu = "50m", memory = "64Mi" }
                      limits   = { memory = "512Mi" }
                    }
                    securityContext = {
                      allowPrivilegeEscalation = false
                      readOnlyRootFilesystem   = true
                      capabilities             = { drop = ["ALL"] }
                    }
                    volumeMounts = [
                      { name = "script", mountPath = "/sync", readOnly = true },
                      { name = "tmp", mountPath = "/tmp" },
                    ]
                  }]
                  volumes = [
                    { name = "script", configMap = { name = "sync" } },
                    { name = "tmp", emptyDir = { sizeLimit = "1Gi" } },
                  ]
                }
              }
            }
          }
        }
      },
    ]]),
  ) : object if var.release_sync != null]

  sync_manifest = join("---\n", [for object in local.sync_objects : yamlencode(object)])
}

# Each push identity trusts its CronJob's service account; CoPlane's identity trusts both
# (output release_sync_subjects).
resource "azurerm_federated_identity_credential" "sync" {
  for_each = local.syncs

  name                      = "sync-${each.key}"
  user_assigned_identity_id = local.identities[each.value.identity].id
  issuer                    = azurerm_kubernetes_cluster.this.oidc_issuer_url
  subject                   = local.sync_subjects[each.key]
  audience                  = ["api://AzureADTokenExchange"]
}

resource "terraform_data" "sync" {
  count = var.release_sync == null ? 0 : 1

  triggers_replace = [azurerm_kubernetes_cluster.this.id, sha256(local.sync_manifest)]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = merge(local.apply_environment, { MANIFEST = local.sync_manifest })
    command     = local.apply_command
  }

  depends_on = [azurerm_federated_identity_credential.sync]
}
