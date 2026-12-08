# aks-platform

One app platform cluster (coplane/platform) in a customer's Azure subscription. The Azure
counterpart of `modules/eks-platform`. Each customer has its own root,
`azure/customers/<customer>/main.tf`, that calls this module with a few values;
`azure/customers/sandbox` is the example.

It runs after the customer's onboarding deployment (coplane/platform `onboarding/azure`),
which creates the platform's resource groups and the identities whose roles CoPlane isn't
allowed to grant, and grants those roles. This module finds them by `name_prefix`, which
must match the deployment's `namePrefix`:

| Created at onboarding | Used here for |
|---|---|
| `rg-<prefix>` | Everything this module creates, except the network and the platform registry |
| `rg-<prefix>-network` | The VNet, its subnets and the app databases' private DNS zone |
| `rg-<prefix>-delivery` | The platform registry, which only the bundle push identity can write to |
| `rg-<prefix>-apps` | Nothing: Azure Service Operator (ASO) creates every app's databases, storage and vaults here |
| `<prefix>-cluster` | The AKS cluster's control plane identity |
| `<prefix>-alb`, `<prefix>-cert-manager`, `<prefix>-aso` | The ALB controller, cert-manager and ASO, each federated here with its service account |

The module creates:

- A VNet with subnets for nodes, app databases (delegated to Flexible Server) and ingress
  (delegated to Application Gateway for Containers), and the private DNS zone app databases
  register in.
- AKS on the Standard tier: Entra ID with Azure RBAC for Kubernetes, local accounts off,
  OIDC issuer and workload identity, Azure CNI overlay with Cilium, private API server by
  default, automatic patch and node image upgrades in a weekly window, a system pool and an
  apps pool, both autoscaled. AKS owns a third resource group, `rg-<prefix>-nodes`.
- Two container registries: one for app images in `rg-<prefix>`, and one for the platform
  config Argo CD pulls in `rg-<prefix>-delivery`, so app builds can't write the config
  Argo CD applies with cluster admin. An identity for Argo CD's repo server, with AcrPull
  on both (Image Updater uses it to follow app tags).
- Application Gateway for Containers with its frontend and subnet association, a WAF policy
  (DRS 2.1) attached through a security policy, the app domain's DNS zone with a wildcard
  record to the frontend.
- Federated credentials for the ALB controller, cert-manager, ASO and Argo CD, and for the two
  push identities: bundle push trusts coplane/platform's `publish-config-<name>` GitHub
  environment (`bundle_push_subject`), app push trusts each subject in `app_push_subjects`
  (GitHub's ID-based subjects, `repo:<owner>@<owner id>/<repo>@<repo id>:environment:<env>`).
- An Azure OpenAI account and model deployment (optional).
- A Log Analytics workspace with the control plane's full audit, reads included (`kube-audit`), and
  sign-in (`guard`) logs and the ingress's access and WAF logs.

It never manages anything that holds customer data, or the resource group that does, so no
Terraform change can destroy app data.

## Usage

```hcl
module "platform" {
  source = "../../../modules/aks-platform"

  name               = "acme"
  name_prefix        = "coplane"
  apps_domain        = "acme.apps.coplane.com"
  kubernetes_version = "1.36"

  cluster_admin_principal_ids = ["<object ID of an Entra group of CoPlane engineers>"]
}
```

The region is the platform resource group's. The root pins the provider exactly, sets
`subscription_id` on the provider and keeps `prevent_deletion_if_contains_resources = true`.
State lives in the customer's own subscription, in the storage account the onboarding
deployment creates in `rg-<prefix>` (its `stateStorageAccount` output; coplane/platform
`onboarding/azure/README.md`, Terraform state). It accepts Entra ID sign-in only, so the
backend uses `use_azuread_auth`, and whoever applies (CoPlane's service principal, which
onboarding grants access) needs Storage Blob Data Contributor on it. A root keeps a partial
`azurerm` backend and is initialised with:

```bash
terraform init \
  -backend-config=subscription_id=<customer subscription> \
  -backend-config=resource_group_name=rg-<prefix> \
  -backend-config=storage_account_name=<stateStorageAccount> \
  -backend-config=container_name=tfstate \
  -backend-config=key=<cluster name>.tfstate \
  -backend-config=use_azuread_auth=true
```

Tested on 18 November 2026 against a fresh onboarding deployment: init, applies, blob
lease locking and versions all worked with Entra sign-in, and account-key access was refused.

## CI

CoPlane runs its roots through Digger in coplane/infra; its README describes that pipeline
and the federated credentials it signs in with. The bootstrap seed runs the command in
`AZURE_CLI_LOGIN`, if set, to sign the Azure CLI in right before `az aks command invoke`,
because a CLI signed in with a short-lived CI token can't refresh. Without it, Terraform and
the seed use the caller's `az login`.

## Order

1. The customer runs the onboarding deployment.
2. `terraform apply`. One pass: nothing waits on the cluster's contents.
3. Delegate the apps domain to `apps_name_servers` from its parent zone.
4. Bootstrap the cluster (below).
5. Copy `platform_settings` into coplane/platform `clusters/<name>/settings.yaml` and add
   `revision`, `workosClientID`, `demoWorkosOrgID` and `platformImages` by hand.

## Outputs to settings.yaml

`platform_settings` uses the settings' own keys:

| Key | From |
|---|---|
| `name`, `domain` | `var.name`, the DNS zone |
| `cloud`, `argocdServer` | `azure`, `https://kubernetes.default.svc` |
| `repoURL` | `<platform registry>/<platform_repository>`, without a scheme (see Bootstrap) |
| `appRegistry` | `<app registry>/apps/` |
| `subscriptionID`, `tenantID`, `location` | The provider's subscription and tenant, the platform resource group's region |
| `oidcIssuerURL` | The cluster's OIDC issuer |
| `appsResourceGroupID`, `platformResourceGroup` | The onboarding resource groups |
| `vnetCIDR`, `ingressSubnetCIDR`, `postgresSubnetCIDR`, `postgresSubnetID` | The network |
| `ingressID`, `ingressFrontend`, `wafPolicyID` | Application Gateway for Containers and its WAF policy |
| `certificatesClientID` | cert-manager's identity |
| `postgresDNSZoneID` | The private DNS zone app databases register in |
| `dbSku`, `dbTier`, `dbZone`, `dbBackupRetentionDays` | `var.database`, passed through |
| `modelEndpoint`, `modelDeployment`, `modelAccountID` | The OpenAI account's endpoint, deployment and resource ID; empty without a model. The platform's app definition grants each app Cognitive Services OpenAI User on `modelAccountID` |

`bootstrap` holds the client IDs the controllers are installed with (Argo CD, ALB
controller, ASO), both registries' login servers, and the app push and bundle push client IDs.

## Permissions

CoPlane's service principal applies this. Onboarding gives it Contributor, Azure Kubernetes
Service RBAC Cluster Admin and Role Based Access Control Administrator on the subscription,
with a condition that lets it assign or remove only two roles: AcrPull and Azure Kubernetes
Service RBAC Cluster Admin. It can never grant Contributor, Role Based Access Control
Administrator, Owner, User Access Administrator or any data role; apps' data roles are
granted by ASO's own restricted assignment (below).

Role assignments this module makes, all within those two:

| Role | To | Scope |
|---|---|---|
| AcrPull | Kubelet identity, Argo CD | App registry |
| AcrPull | Argo CD | Platform registry |
| Azure Kubernetes Service RBAC Cluster Admin | `cluster_admin_principal_ids` | Cluster |

Role assignments the customer's onboarding deployment makes, because CoPlane's condition
doesn't allow them:

| Role | To | Scope |
|---|---|---|
| Network Contributor | Cluster | `rg-<prefix>-network` (node subnet) |
| Network Contributor | ALB controller | `rg-<prefix>-network` (ingress subnet) |
| AppGw for Containers Configuration Manager | ALB controller | `rg-<prefix>` (the gateway) |
| Reader | ALB controller | `rg-<prefix>` (the gateway and WAF policy) |
| DNS Zone Contributor | cert-manager | `rg-<prefix>` (the app domain) |
| Contributor | ASO | `rg-<prefix>-apps` |
| Role Based Access Control Administrator, only Storage Blob Data Contributor, Key Vault Secrets User and Key Vault Secrets Officer | ASO | `rg-<prefix>-apps` |
| Role Based Access Control Administrator, only Cognitive Services OpenAI User | ASO | `rg-<prefix>` (the model account) |
| AcrPush | App push | `rg-<prefix>` (the app registry) |
| AcrPush | Bundle push | `rg-<prefix>-delivery` (the platform registry) |
| Network Contributor | ASO | `rg-<prefix>-network` (Postgres subnet and private DNS zone) |

These are granted on resource groups because onboarding runs before the resources exist.
The network has its own resource group so ASO's Network Contributor doesn't reach the WAF
policy or the public app domain. The spike also gave the ALB controller Reader on the node
resource group; Microsoft's bring-your-own deployment guide doesn't list it, so it isn't
granted, which needs checking on a new cluster.

Only the two push identities write to the registries. One app push identity serves every
app on the cluster, so one app's builds could move another app's tags; it can't reach the
platform registry.

The subscription also needs these resource providers registered: ContainerService,
ContainerRegistry, ServiceNetworking, Network, ManagedIdentity, OperationalInsights,
Insights, CognitiveServices, DBforPostgreSQL, KeyVault, Storage and KubernetesConfiguration.

## Bootstrap

`bootstrap.tf` leaves a working cluster without anything reaching its API server, so it
works when the API server is private and CoPlane has no network path into the VNet. Tested
on the sandbox (`cptest`, 17 November 2026) step by step, fixing what failed: the extension,
the seed, then Argo CD installing the controllers, gateway, certificate and kro definitions.
A clean run from an empty subscription is still to do.

1. Argo CD is the AKS extension (`azurerm_kubernetes_cluster_extension`, type
   `microsoft.argocd`, lowercase because Azure stores it so; `var.argocd.extension_version`,
   pinned, so it doesn't upgrade itself). Version 1.0.20 runs Argo CD 3.5.6, Microsoft's
   build. Its settings turn on workload identity with Argo CD's identity
   (`azure.workloadIdentity.clientId`) and carry the platform's health checks
   (`argocd/*.lua`, in step with coplane/platform `system/bootstrap/argocd-cm.yaml`), since
   the extension owns `argocd-cm`. `var.argocd.high_availability` runs Redis highly
   available, which needs four nodes. The extension gives the repo server `AZURE_CLIENT_ID`
   and the workload identity label itself; its federated credential is this module's
   (`argocd/argocd-repo-server`). Installing it takes about 10 minutes and needs the
   `Microsoft.KubernetesConfiguration` resource provider.
2. `terraform_data.seed` applies, through AKS run command, a repository Secret for the
   platform registry as a Helm OCI repository (`type: helm`, `enableOCI`, `useAzureWorkloadIdentity`,
   `url: <registry>/<platform_repository>` with no scheme) and a `system` AppProject and
   Application pulling chart `system` at `0.*`. It runs `az aks command invoke`, so the
   machine running Terraform needs the Azure CLI and `jq`, and the caller needs Azure
   Kubernetes Service RBAC Cluster Admin (CoPlane's service principal has it from
   onboarding). The azapi provider can't do this: run command on a cluster with Entra
   sign-in needs a cluster token in the request body, which would land in state. The seeded
   Application skips dry runs for missing kinds and retries, because the bundle's first sync
   uses kinds its own controllers install; Argo CD won't auto-sync a revision again after a
   failed attempt.
3. The `system` chart (published by coplane/platform's `publish-config.yml`) installs the
   controllers from their public charts (`system/clouds/azure/bootstrap/controllers.yaml`):
   cert-manager, Azure Service Operator, kro, the ALB controller and Argo CD Image Updater,
   then the rest of the platform. Each controller signs in as its identity here, so
   `platform_settings` carries their client IDs. The cluster needs outbound HTTPS to quay.io,
   registry.k8s.io, mcr.microsoft.com, ghcr.io and raw.githubusercontent.com.

Before the first apply, the platform bundle should be in the platform registry; until it is, the
seeded Application retries. Argo CD and the five controllers need more than one 2-vCPU node
besides the system pool: on a single small app node, run command's own pod couldn't be
scheduled.

`az aks command invoke` remains the break-glass path into a private cluster. Its pod runs on
the app nodes and as the caller.

