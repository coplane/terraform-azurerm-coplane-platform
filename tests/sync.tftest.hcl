# The release sync, planned against mocked providers like onboarding.tftest.hcl.

mock_provider "azurerm" {
  mock_resource "azurerm_kubernetes_cluster" {
    defaults = {
      id               = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-coplane/providers/Microsoft.ContainerService/managedClusters/coplane"
      oidc_issuer_url  = "https://eastus2.oic.prod-aks.azure.com/tenant/cluster/"
      kubelet_identity = [{ object_id = "00000000-0000-0000-0000-000000000005", client_id = "00000000-0000-0000-0000-000000000006", user_assigned_identity_id = "" }]
    }
  }

  mock_data "azurerm_client_config" {
    defaults = {
      subscription_id = "00000000-0000-0000-0000-000000000001"
      tenant_id       = "00000000-0000-0000-0000-000000000002"
    }
  }

  mock_data "azurerm_resource_group" {
    defaults = {
      location = "eastus2"
      id       = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-coplane"
    }
  }

  mock_data "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-coplane/providers/Microsoft.ManagedIdentity/userAssignedIdentities/coplane-x"
      principal_id = "00000000-0000-0000-0000-000000000003"
      client_id    = "00000000-0000-0000-0000-000000000004"
    }
  }
}

mock_provider "random" {}

variables {
  name               = "acme"
  apps_domain        = "acme.apps.example.com"
  kubernetes_version = "1.36"
}

run "no_sync_by_default" {
  command = plan

  plan_options {
    target = [azurerm_federated_identity_credential.sync, terraform_data.sync]
  }

  assert {
    condition     = length(azurerm_federated_identity_credential.sync) == 0 && length(terraform_data.sync) == 0
    error_message = "Without release_sync nothing syncs."
  }

  assert {
    condition     = output.release_sync_subjects.issuer == "" && length(output.release_sync_subjects.subjects) == 0
    error_message = "Without release_sync there are no subjects to trust."
  }
}

run "sync" {
  command = plan

  plan_options {
    target = [azurerm_federated_identity_credential.sync, azurerm_federated_identity_credential.push, terraform_data.sync]
  }

  override_resource {
    target          = azurerm_kubernetes_cluster.this
    override_during = plan
    values          = { oidc_issuer_url = "https://eastus2.oic.prod-aks.azure.com/tenant/cluster/" }
  }

  override_resource {
    target          = azurerm_container_registry.apps
    override_during = plan
    values          = { login_server = "coplaneacme.azurecr.io" }
  }

  override_resource {
    target          = azurerm_container_registry.platform
    override_during = plan
    values          = { login_server = "coplaneacmecfg1.azurecr.io" }
  }

  variables {
    release_sync = {
      tenant_id         = "11111111-1111-1111-1111-111111111111"
      client_id         = "22222222-2222-2222-2222-222222222222"
      apps_registry     = "coplaneacmeapps.azurecr.io"
      platform_registry = "coplaneacmecfg.azurecr.io"
    }
  }

  assert {
    condition = (
      azurerm_federated_identity_credential.sync["apps"].subject == "system:serviceaccount:platform-sync:sync-apps" &&
      azurerm_federated_identity_credential.sync["platform"].subject == "system:serviceaccount:platform-sync:sync-platform" &&
      azurerm_federated_identity_credential.sync["apps"].issuer == "https://eastus2.oic.prod-aks.azure.com/tenant/cluster/"
    )
    error_message = "Each push identity trusts only its own CronJob's service account."
  }

  assert {
    condition     = length(azurerm_federated_identity_credential.push) == 0
    error_message = "A synced cluster's push identities trust no GitHub job, not even publish-config's default."
  }

  assert {
    condition     = toset(output.release_sync_subjects.subjects) == toset(["system:serviceaccount:platform-sync:sync-apps", "system:serviceaccount:platform-sync:sync-platform"])
    error_message = "CoPlane's identity is told to trust both service accounts."
  }

  assert {
    condition = alltrue([
      for object in local.sync_objects : object.kind != "CronJob" || (
        object.spec.concurrencyPolicy == "Forbid" &&
        object.spec.jobTemplate.spec.template.spec.containers[0].securityContext.readOnlyRootFilesystem &&
        strcontains(object.spec.jobTemplate.spec.template.spec.containers[0].image, "@sha256:")
      )
    ])
    error_message = "The CronJobs never overlap, run read-only and pin their image."
  }

  assert {
    condition = toset([
      for object in local.sync_objects : "${object.metadata.name}=${object.spec.jobTemplate.spec.template.spec.containers[0].env[0].value}"
      if object.kind == "CronJob"
    ]) == toset(["sync-apps=coplaneacmeapps.azurecr.io", "sync-platform=coplaneacmecfg.azurecr.io"])
    error_message = "Each CronJob copies from its own source registry."
  }

  assert {
    condition = toset([
      for object in local.sync_objects : "${object.metadata.name}=${object.spec.jobTemplate.spec.template.spec.containers[0].env[1].value}"
      if object.kind == "CronJob"
    ]) == toset(["sync-apps=coplaneacme.azurecr.io", "sync-platform=coplaneacmecfg1.azurecr.io"])
    error_message = "Each CronJob writes only its own registry."
  }

  assert {
    condition     = length(split("---\n", local.sync_manifest)) == 7
    error_message = "The manifest holds the namespace, script, policy and two service accounts and CronJobs."
  }
}

run "sync_needs_login_servers" {
  command = plan

  plan_options {
    target = [azurerm_federated_identity_credential.sync]
  }

  variables {
    release_sync = {
      tenant_id         = "11111111-1111-1111-1111-111111111111"
      client_id         = "22222222-2222-2222-2222-222222222222"
      apps_registry     = "https://coplaneacmeapps.azurecr.io"
      platform_registry = "coplaneacmecfg.azurecr.io"
    }
  }

  expect_failures = [var.release_sync]
}

run "sync_excludes_github_pushes" {
  command = plan

  plan_options {
    target = [azurerm_federated_identity_credential.sync]
  }

  variables {
    app_push_subjects = { invoices-prod = "repo:coplane@1/invoices@2:environment:prod" }
    release_sync = {
      tenant_id         = "11111111-1111-1111-1111-111111111111"
      client_id         = "22222222-2222-2222-2222-222222222222"
      apps_registry     = "coplaneacmeapps.azurecr.io"
      platform_registry = "coplaneacmecfg.azurecr.io"
    }
  }

  expect_failures = [var.release_sync]
}
