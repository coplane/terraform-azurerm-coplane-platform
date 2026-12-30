# terraform-azurerm-coplane-platform

One app platform cluster (coplane/platform) in a customer's Azure subscription. The Azure
counterpart of coplane/infra `modules/eks-platform`. Each cluster has its own root that
calls this module with a few values; `examples/basic` is one. CoPlane's own roots live in
coplane/infra `azure/customers/<customer>`.

By default (`onboarding = "template"`) it runs after the customer's onboarding deployment
(coplane/platform `onboarding/azure`), which creates the platform's resource groups and the
identities whose roles CoPlane isn't allowed to grant, and grants those roles. A customer
whose own engineers apply the module can let it do that instead (see
[Onboarding in Terraform](#onboarding-in-terraform)), and can put the cluster in its own
network (see [Landing zone](#landing-zone)). This module finds the onboarding resources by
`name_prefix`, which must match the deployment's `namePrefix`:

| Created at onboarding | Used here for |
|---|---|
| `rg-<prefix>` | Everything this module creates, except the network and the platform registry |
| `rg-<prefix>-network` | The VNet, its subnets and the app databases' private DNS zone |
| `rg-<prefix>-delivery` | The platform registry, which only the bundle push identity can write to |
| `rg-<prefix>-apps` | Nothing: Azure Service Operator (ASO) creates every app's databases, storage and vaults here |
| `<prefix>-cluster` | The AKS cluster's control plane identity |
| `<prefix>-alb`, `<prefix>-cert-manager`, `<prefix>-aso` | The ALB controller, cert-manager and ASO, each federated here with its service account |

With the default public ingress, the module creates:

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
  sign-in (`guard`) logs and the ingress's access logs, plus its WAF logs in public mode.

It never manages anything that holds customer data, or the resource group that does, so no
Terraform change can destroy app data.

## Usage

```hcl
module "platform" {
  source = "git::https://github.com/coplane/terraform-azurerm-coplane-platform.git?ref=v0.1.0"

  name               = "acme"
  name_prefix        = "coplane"
  apps_domain        = "acme.apps.coplane.com"
  kubernetes_version = "1.36"

  cluster_admin_principal_ids = ["<object ID of an Entra group of CoPlane engineers>"]
}
```

Pin `ref` to a release tag and read the changelog before moving it. The region is the
platform resource group's. The root pins the provider exactly, sets
`subscription_id` on the provider and keeps `prevent_deletion_if_contains_resources = true`.
State lives in the customer's own subscription, in the storage account the onboarding
deployment creates in `rg-<prefix>` (its `stateStorageAccount` output; coplane/platform
`onboarding/azure/public/README.md`, What the template creates). It accepts Entra ID sign-in only, so the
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

### Kubernetes upgrades

Raise `kubernetes_version` by one minor version and apply. Terraform upgrades the control
plane, then the system pool, then the apps pool. Control planes can't be downgraded, so
upgrade a test cluster first. AKS replaces nodes one at a time and adds a spare to each pool
while it does, so allow about 10 minutes per node. An app that runs a single copy is
unavailable while its pod moves.

### vCPU quota

The subscription needs quota in the cluster's region for every node at `max_count`, plus one
spare node for upgrades. Quota is counted per VM family and for the region as a whole. The
defaults use 4-vCPU `Standard_D4ds_v6` nodes, up to 3 in the system pool and 6 in the apps
pool, so they need 40 vCPUs of the Ddsv6 family. With less, the cluster runs until it has to
add a node. Pods then stay pending, upgrades fail, and Terraform's own commands in the
cluster can't start.

## Application ingress

The default `ingress_mode = "agc_public"` keeps Application Gateway for Containers, its WAF and the public wildcard record.

For a new private cluster, set `ingress_mode = "aks_private"`. The module enables [managed Gateway API and application routing](https://learn.microsoft.com/en-us/azure/aks/app-routing-gateway-api) through AzAPI. Configure the AzAPI provider for the same tenant and subscription as AzureRM. The platform bundle requests an internal load balancer on the node subnet. This mode omits the AGC resources and Azure WAF. With `onboarding = "terraform"` it also omits the ALB controller's identity and grants. The onboarding template still creates them, and nothing uses them.

Use the `cluster-settings-aks-private` component in coplane/platform with the `ingressMode`, `ingressPrivateIP` and `podCIDR` outputs from `platform_settings`. The gateway keeps the address in `ingressPrivateIP` when its Service is recreated. The customer manages the internal wildcard record and points it at that address. By default the address is the last usable one in the node subnet. Set `ingress_private_ip` to choose another free address in that subnet, and keep it out of use by anything else. Azure reserves the subnet's first four addresses and its last one.

The gateway's access logs go to the `ContainerLogV2` table of the module's Log Analytics workspace for `log_retention_days`. The Azure Monitor agent sends them. The `cluster-settings-aks-private` component configures the agent to skip application pods and the platform's other namespaces, so their logs stay on the node. The data collection rule also drops every namespace except `platform-ingress` before storage. A customer's firewall must allow the [agent's endpoints](https://learn.microsoft.com/en-us/azure/azure-monitor/containers/kubernetes-monitoring-firewall).

The optional public DNS zone supports certificate issuance. Private mode creates no public wildcard record. If the customer manages DNS, arrange certificate issuance before the HTTPS test.

For existing clusters, apply the upgrade with the original mode first. Terraform records that mode and rejects later switches. A plan with `-target` can skip that check, so do not change `ingress_mode` with `-target`. A migration needs a separate gateway and a DNS cutover. Private AGC remains unavailable.

### Certificates from the customer's Key Vault

By default, cert-manager requests one certificate for `*.<apps_domain>` from Let's Encrypt. With `aks_private`, the customer can issue and renew the certificates in their own Key Vault instead, for example through the vault's DigiCert integration. Each app then has its own certificate, so the customer needs no wildcard:

```hcl
ingress_certificates = {
  key_vault_id = "/subscriptions/<id>/resourceGroups/<group>/providers/Microsoft.KeyVault/vaults/<vault>"
  names        = ["acme-demo-staging", "acme-tools-staging"]
}
```

A certificate's name in the vault is the first label of its app's hostname. `acme-demo-staging` covers `acme-demo-staging.<apps_domain>`.

The module turns on the Key Vault add-on with rotation and the application routing operator. NGINX stays off. The gateway follows new versions of a certificate, so a renewal needs no apply. A new app needs a new certificate, its name in `names` and an apply.

- Each certificate has an exportable private key.
- The vault uses Azure role-based access control. If the vault has no public access, the cluster's network must resolve and reach its private endpoint.
- The engineer who applies the module needs permission to grant Key Vault Secrets User on each certificate's secret. The gateway's identity gets no other access to the vault.
- Set `apps_dns_zone_enabled = false`, or the plan fails. cert-manager has no domain to validate, so it gets no access to a DNS zone.
- Set `onboarding = "terraform"`. The onboarding template does not create the gateway's identity.

Key Vault stays the source of the certificates and the private keys. AKS copies each pair into a Kubernetes Secret, `kv-gw-cert-apps-<name>`, in the namespace `platform-ingress`. Anyone whose Kubernetes role can read Secrets in that namespace can read the private keys, which includes the principals in `cluster_admin_principal_ids`. A key that must stay in a hardware security module cannot work with this option.

## Landing zone

In a customer's landing zone the network team owns the VNet, its routes and its DNS. Set
`network` to the customer's subnets and the module creates no VNet, subnets or private DNS zones:

| Subnet | For | The customer sets up |
|---|---|---|
| `nodes` | Cluster nodes (pods use overlay addresses) | A route table, with `outbound_type = "userDefinedRouting"` to send traffic through its firewall |
| `postgres` | App databases | Delegation to `Microsoft.DBforPostgreSQL/flexibleServers` |
| `ingress` (only `agc_public`) | Application Gateway for Containers, at least a /24 | Delegation to `Microsoft.ServiceNetworking/trafficControllers` |
| `private_endpoints` | Private endpoints for the registries, the model account and app resources | Nothing |

All supplied subnets must be in the provider's subscription, and the VNet and each subnet must have a
single address range: the platform's network policy takes one range for each.
`private_dns_zone_ids` names the customer's central private DNS zones. `postgres` is required. Private endpoints register in `registry`,
`openai`, `blob` and `vault`; leave a zone out where the customer's Azure Policy registers
records itself. `aks` holds a private API server's name in the customer's DNS instead of a
zone AKS creates.

With `network` the registries (which must then be Premium) and the model account have
public network access turned off and are reached through private endpoints. Nothing outside
the network can push to them, so releases reach them through the cluster's own release sync
(see [Release sync](#release-sync)). `apps_dns_zone_enabled = false` leaves out the public zone for `apps_domain`
when the customer serves the domain from its own DNS.

`platform_settings` then also carries `privateEndpointSubnetID` and the `blob` and `vault`
zones, for the platform to put app resources behind private endpoints.

## Onboarding in Terraform

With `onboarding = "terraform"` and a `location`, the module creates the resource groups
(`prevent_destroy`; no network group with `network`) and the identities itself, and grants
each identity only what it needs, at the narrowest scope. CoPlane's own application gets no
role. Whoever applies needs to create role assignments and, without
`contributor_role_definition_id`, a role definition: for example Owner or User Access
Administrator on the subscription. Role Based Access Control Administrator is enough only
with the customer's own role.

Where the table says Contributor, the module creates and grants a restricted Contributor:
Contributor without writes to networks, network security groups, route tables or role
assignments. On a subnet it can only read and join, which is all these identities need. A
customer can pass its own restricted Contributor in `contributor_role_definition_id`
instead. Each grant names its role in the subscription of its scope, so grants on zones in
another subscription stay stable across applies.

| Identity | Role | Scope |
|---|---|---|
| ASO (`<prefix>-aso`) | Restricted Contributor | `rg-<prefix>-apps`, the Postgres subnet, the private endpoint subnet |
| ASO | Role Based Access Control Administrator, with a condition: only Storage Blob Data Contributor, Key Vault Secrets User and Key Vault Secrets Officer, only to service principals | `rg-<prefix>-apps` |
| ASO | Role Based Access Control Administrator, with a condition: only Cognitive Services OpenAI User, only to service principals | The model account |
| ASO | Private DNS Zone Contributor | The `postgres`, `blob` and `vault` zones given |
| Cluster (`<prefix>-cluster`) | Restricted Contributor | The node subnet |
| Cluster | Reader | The node subnet's route table, if given |
| Cluster | Private DNS Zone Contributor | The `aks` zone, if given, for a private cluster |
| ALB controller (`<prefix>-alb`) | AppGw for Containers Configuration Manager, Reader | `rg-<prefix>` |
| ALB controller | Reader | The ingress subnet |
| cert-manager (`<prefix>-cert-manager`) | DNS Zone Contributor | The public app zone, if created |
| Gateway certificates (`<prefix>-gateway`), only with `ingress_certificates` | Key Vault Secrets User | Each certificate's secret in the customer's vault |
| App sync (`<prefix>-sync-apps`) | AcrPush | The app registry |
| Platform sync (`<prefix>-sync-platform`) | AcrPush | The platform registry |

The kubelet identity and Argo CD get AcrPull, and `cluster_admin_principal_ids` cluster
admin, in either mode. The sync identities get no GitHub credential unless
`app_push_subjects` or `bundle_push_subject` names one. With `release_sync` each trusts only its
CronJob's service account: the module refuses `app_push_subjects` and `bundle_push_subject`, and
drops the default publish-config credential.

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
| `name`, `domain` | `var.name`, `var.apps_domain` |
| `cloud`, `argocdServer` | `azure`, `https://kubernetes.default.svc` |
| `repoURL` | `<platform registry>/<platform_repository>`, without a scheme (see Bootstrap) |
| `appRegistry` | `<app registry>/apps/` |
| `subscriptionID`, `tenantID`, `location` | The provider's subscription and tenant, the platform resource group's region |
| `oidcIssuerURL` | The cluster's OIDC issuer |
| `appsResourceGroupID`, `platformResourceGroup` | The onboarding resource groups |
| `vnetCIDR`, `ingressSubnetCIDR`, `postgresSubnetCIDR`, `postgresSubnetID` | The network |
| `privateEndpointSubnetCIDR` | The private-endpoint subnet's range, which apps may reach over HTTPS; empty in a network the module creates |
| `ingressMode` | Cluster ingress mode |
| `ingressPrivateIP`, `podCIDR` (private only) | The internal load balancer's address and the proxy pod range |
| `ingressID`, `ingressFrontend`, `wafPolicyID` (public only) | Application Gateway for Containers and its WAF policy |
| `certificatesClientID` | cert-manager's identity |
| `ingressCertificateVault`, `ingressCertificateNames`, `ingressCertificateClientID` (only with `ingress_certificates`) | The customer's vault, the certificates in it, and the identity that reads them |
| `postgresDNSZoneID` | The private DNS zone app databases register in |
| `privateEndpointSubnetID` | The subnet app private endpoints go in |
| `blobDNSZoneID`, `vaultDNSZoneID` | The customer's zones that app storage and vault endpoints register in; empty where Azure Policy registers them |
| `dbSku`, `dbTier`, `dbZone`, `dbBackupRetentionDays` | `var.database`, passed through |
| `vaultRetentionDays` | `var.vault_retention_days`, passed through |
| `modelEndpoint`, `modelDeployment`, `modelAccountID` | The OpenAI account's endpoint, deployment and resource ID; empty without a model. The platform's app definition grants each app Cognitive Services OpenAI User on `modelAccountID` |

With `release_sync`, `platform_settings` has no `appPushClientID` or `bundlePushClientID`. Those
settings and the `publish*` settings come from CoPlane's delivery root instead.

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

### Resource providers

A new subscription can create a kind of resource only once its resource provider is
registered. The platform uses these: CognitiveServices, Compute (the cluster's nodes),
ContainerRegistry, ContainerService, DBforPostgreSQL, Insights, KeyVault,
KubernetesConfiguration (the Argo CD extension), ManagedIdentity, Network,
OperationalInsights, ServiceNetworking and Storage.

A root can register exactly those through its `azurerm` provider, so the customer registers
nothing:

```hcl
provider "azurerm" {
  resource_provider_registrations = "none"
  resource_providers_to_register = [
    "Microsoft.CognitiveServices", "Microsoft.Compute", "Microsoft.ContainerRegistry",
    "Microsoft.ContainerService", "Microsoft.DBforPostgreSQL", "Microsoft.Insights",
    "Microsoft.KeyVault", "Microsoft.KubernetesConfiguration", "Microsoft.ManagedIdentity",
    "Microsoft.Network", "Microsoft.OperationalInsights", "Microsoft.ServiceNetworking",
    "Microsoft.Storage",
  ]
}
```

Registering needs Contributor on the subscription. Azure Service Operator can't register
providers, because its roles are on resource groups, so the ones it uses must be registered
before an app is created; the first apply does that. A customer whose policy blocks
registration registers this list once instead, and the provider then finds them registered.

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

If a command can't start, the apply fails with the reason AKS gives, such as `Unschedulable`
with `Insufficient cpu`. AKS can still run the command later, once there's room. Applying
again is safe.

`az aks command invoke` remains the break-glass path into a private cluster. Its pod runs on
the app nodes and as the caller.

## Release sync

With `release_sync`, CoPlane publishes the customer's releases to two registries of its own,
one for app images and one for the platform configuration, and the cluster copies them into
its own registries. Use it when nothing outside the network can push to the cluster's
registries.

Two CronJobs in the `platform-sync` namespace, `sync-apps` and `sync-platform`, run every two
minutes by default (`release_sync.schedule`). The interval is how often a Job starts: a release
reaches the cluster's registry within the interval plus the copy, then Argo CD or Image Updater
picks it up on its own polling. Each one:

1. Signs in to CoPlane's registry as `release_sync.client_id`, an identity in CoPlane's
   tenant with AcrPull on both source registries. That identity trusts the CronJob's service
   account through a federated credential, so no registry password or token exists. CoPlane
   adds the credential from the `release_sync_subjects` output: the cluster's OIDC issuer and
   the two subjects.
2. Signs in to the cluster's registry as its push identity (`<prefix>-sync-apps` or
   `<prefix>-sync-platform`), through the registry's private endpoint. Each push identity
   has AcrPush on one registry only, so an app release can't change the platform
   configuration that Argo CD applies.
3. Copies, with `regctl` (`sync/sync.sh`), what the cluster runs, not the whole history:
   - `sync-apps`, in each repository under `apps/`: the `staging` and `prod` tags, and the
     `<commit>-<digest prefix>` tag that names the same image, by digest. The history stays
     in CoPlane's registry. A rollback moves a tag there, and the next run copies that image.
   - `sync-platform`, under `<platform_repository>/`: the newest `system` chart, which is a
     release. It pins every other chart's version, and its `coplane.com/charts` annotation
     lists them (`<chart>=<version>,...`). The job copies those versions first, then
     `system`, and holds `system` back while any of them fails, so Argo CD never sees a
     `system` whose charts are missing. One CoPlane registry can hold all of a customer's
     clusters' configuration, each under its own `platform_repository`.

   It never deletes anything. A failure in one repository doesn't stop the others, and the
   run then fails, so a failed Job means something didn't arrive. It checks that each copy
   kept its digest. `tests/sync.sh` runs it against two local registries (needs Docker).

`terraform_data.sync` applies the namespace, the script, the service accounts, the
CronJobs and a network policy through AKS run command, like the seed. The platform bundle
doesn't contain them: the sync delivers the bundle, so it must exist before the first bundle
does, and a broken bundle can't stop the sync that would deliver its fix. A cluster's first
bundle arrives within one run of the sync, and the seeded Application keeps retrying until
it does.

The network policy allows the pods DNS and HTTPS only. The customer's firewall must allow the
nodes HTTPS to both source registries, `<name>.azurecr.io` and their data endpoints,
`<name>.<region>.data.azurecr.io`. The job's image, `ghcr.io/regclient/regctl` (Alpine,
pinned by digest), comes from ghcr.io, which the controllers already need.

The pods run as the push identities. So anyone with cluster admin can write to the cluster's
registries, but app pods, the kubelet and Argo CD can still only pull.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9 |
| <a name="requirement_azapi"></a> [azapi](#requirement\_azapi) | ~> 2.0 |
| <a name="requirement_azurerm"></a> [azurerm](#requirement\_azurerm) | ~> 4.81 |
| <a name="requirement_random"></a> [random](#requirement\_random) | >= 3.1 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_azapi"></a> [azapi](#provider\_azapi) | ~> 2.0 |
| <a name="provider_azurerm"></a> [azurerm](#provider\_azurerm) | ~> 4.81 |
| <a name="provider_random"></a> [random](#provider\_random) | >= 3.1 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_apps_domain"></a> [apps\_domain](#input\_apps\_domain) | Apps are served at <app>-<customer>[-<env>].<apps\_domain> | `string` | n/a | yes |
| <a name="input_kubernetes_version"></a> [kubernetes\_version](#input\_kubernetes\_version) | Kubernetes minor version of the control plane and nodes, e.g. 1.36. Raising it upgrades both. Patches are applied automatically in the maintenance window | `string` | n/a | yes |
| <a name="input_name"></a> [name](#input\_name) | The cluster's name in coplane/platform (clusters/<name>), e.g. acme | `string` | n/a | yes |
| <a name="input_api_authorized_ip_ranges"></a> [api\_authorized\_ip\_ranges](#input\_api\_authorized\_ip\_ranges) | CIDRs that may reach a public Kubernetes API. Ignored for a private cluster | `list(string)` | `[]` | no |
| <a name="input_app_node_pool"></a> [app\_node\_pool](#input\_app\_node\_pool) | Nodes for platform controllers and apps | <pre>object({<br/>    vm_size   = optional(string, "Standard_D4ds_v6")<br/>    min_count = optional(number, 2)<br/>    max_count = optional(number, 6)<br/>  })</pre> | `{}` | no |
| <a name="input_app_push_subjects"></a> [app\_push\_subjects](#input\_app\_push\_subjects) | GitHub OIDC subjects that may push app images and move release tags, by credential name. coplane's repos use GitHub's ID-based subjects, repo:coplane@167843566/<repo>@<repo id>:environment:<env> (coplane deploy prints them) | `map(string)` | `{}` | no |
| <a name="input_apps_dns_zone_enabled"></a> [apps\_dns\_zone\_enabled](#input\_apps\_dns\_zone\_enabled) | Create a public DNS zone for apps\_domain, with a wildcard record to the ingress, to be delegated from its parent by hand. Turn it off when the customer serves the domain from its own DNS | `bool` | `true` | no |
| <a name="input_argocd"></a> [argocd](#input\_argocd) | The Argo CD AKS extension: its pinned version, and whether to run Redis highly available (needs four nodes) | <pre>object({<br/>    extension_version = optional(string, "1.0.20")<br/>    high_availability = optional(bool, true)<br/>  })</pre> | `{}` | no |
| <a name="input_bundle_push_subject"></a> [bundle\_push\_subject](#input\_bundle\_push\_subject) | GitHub OIDC subject that may publish the platform bundle. Default: coplane/platform's publish-config-<name> environment, by GitHub's ID-based subject | `string` | `null` | no |
| <a name="input_cluster_admin_principal_ids"></a> [cluster\_admin\_principal\_ids](#input\_cluster\_admin\_principal\_ids) | Entra object IDs (users, groups or service principals) with cluster admin in Kubernetes | `list(string)` | `[]` | no |
| <a name="input_contributor_role_definition_id"></a> [contributor\_role\_definition\_id](#input\_contributor\_role\_definition\_id) | Resource ID of the role ASO and the cluster get on the apps resource group and subnets, with onboarding = terraform. Default: a role the module creates, Contributor without writes to networks, network security groups, route tables or role assignments. A customer can pass its own restricted Contributor | `string` | `null` | no |
| <a name="input_database"></a> [database](#input\_database) | Size, zone and backup window of app databases, which the platform creates in the cluster | <pre>object({<br/>    sku                   = optional(string, "Standard_D2ds_v5")<br/>    tier                  = optional(string, "GeneralPurpose")<br/>    zone                  = optional(string, "1")<br/>    backup_retention_days = optional(number, 7)<br/>  })</pre> | `{}` | no |
| <a name="input_ingress_certificates"></a> [ingress\_certificates](#input\_ingress\_certificates) | Serve the apps with certificates the customer issues and renews in their own Key Vault, such as through its DigiCert integration, instead of a wildcard cert-manager requests. Each app has its own certificate, named after the first label of its hostname: acme-demo-staging covers acme-demo-staging.<apps\_domain>. The private keys are exportable. The vault uses Azure RBAC, and the cluster's network reaches it. The gateway's identity gets Key Vault Secrets User on these certificates' secrets only. Needs ingress\_mode = aks\_private, onboarding = terraform and apps\_dns\_zone\_enabled = false | <pre>object({<br/>    key_vault_id = string<br/>    names        = set(string)<br/>  })</pre> | `null` | no |
| <a name="input_ingress_mode"></a> [ingress\_mode](#input\_ingress\_mode) | Ingress for a new cluster: agc\_public uses Application Gateway for Containers with WAF. aks\_private uses AKS application routing with an internal load balancer. | `string` | `"agc_public"` | no |
| <a name="input_ingress_private_ip"></a> [ingress\_private\_ip](#input\_ingress\_private\_ip) | Fixed private address of the internal load balancer, in the node subnet, for the customer's DNS to point at. Only with ingress\_mode = aks\_private. Default: the subnet's last usable address | `string` | `null` | no |
| <a name="input_location"></a> [location](#input\_location) | Region of the resource groups this module creates. Only with onboarding = terraform; otherwise the region is the onboarding resource groups' | `string` | `null` | no |
| <a name="input_log_retention_days"></a> [log\_retention\_days](#input\_log\_retention\_days) | How long control plane audit, sign-in, ingress and WAF logs are kept | `number` | `365` | no |
| <a name="input_maintenance_window"></a> [maintenance\_window](#input\_maintenance\_window) | Weekly window in which AKS applies Kubernetes patches and node image updates. At least 4 hours | <pre>object({<br/>    day_of_week    = optional(string, "Sunday")<br/>    start_time     = optional(string, "02:00")<br/>    utc_offset     = optional(string, "+00:00")<br/>    duration_hours = optional(number, 4)<br/>  })</pre> | `{}` | no |
| <a name="input_model"></a> [model](#input\_model) | The Azure OpenAI deployment apps call, or null for none. location defaults to the cluster's region | <pre>object({<br/>    location        = optional(string)<br/>    deployment_name = optional(string, "default")<br/>    name            = optional(string, "gpt-4.1-mini")<br/>    version         = optional(string, "2025-04-14")<br/>    sku             = optional(string, "GlobalStandard")<br/>    capacity        = optional(number, 10)<br/>  })</pre> | `{}` | no |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | The onboarding deployment's namePrefix: finds its resource groups (rg-<prefix>, -network, -apps) and identities, and prefixes everything created here. Also the AKS cluster's name | `string` | `"coplane"` | no |
| <a name="input_network"></a> [network](#input\_network) | The customer's own subnets, for a landing zone: the module then creates no VNet. Each subnet must be in the provider's subscription. Delegate Postgres to Microsoft.DBforPostgreSQL/flexibleServers. Only agc\_public requires an ingress subnet of at least /24 delegated to Microsoft.ServiceNetworking/trafficControllers. Private endpoints for the registries and the model account go in private\_endpoints, and route\_table\_id is the node subnet's, which the cluster's identity can read | <pre>object({<br/>    nodes             = string<br/>    postgres          = string<br/>    ingress           = optional(string)<br/>    private_endpoints = string<br/>    route_table_id    = optional(string)<br/>  })</pre> | `null` | no |
| <a name="input_onboarding"></a> [onboarding](#input\_onboarding) | Who creates the resource groups, identities and role assignments: template, the customer's onboarding deployment (coplane/platform onboarding/azure), or terraform, this module, for a customer whose own engineers apply it (README.md, Onboarding in Terraform) | `string` | `"template"` | no |
| <a name="input_outbound_type"></a> [outbound\_type](#input\_outbound\_type) | How nodes reach the internet: loadBalancer, or userDefinedRouting through the customer's firewall, which needs network and a route table on the node subnet | `string` | `"loadBalancer"` | no |
| <a name="input_platform_repository"></a> [platform\_repository](#input\_platform\_repository) | Repository in the cluster's registry that Argo CD pulls coplane/platform's config from, as a Helm OCI repository | `string` | `"platform"` | no |
| <a name="input_pod_cidr"></a> [pod\_cidr](#input\_pod\_cidr) | Overlay range pods get addresses from. Must not overlap the VNet or networks peered with it | `string` | `"10.244.0.0/16"` | no |
| <a name="input_private_cluster_enabled"></a> [private\_cluster\_enabled](#input\_private\_cluster\_enabled) | Serve the Kubernetes API only inside the VNet. When false, it is public and limited to api\_authorized\_ip\_ranges | `bool` | `true` | no |
| <a name="input_private_dns_zone_ids"></a> [private\_dns\_zone\_ids](#input\_private\_dns\_zone\_ids) | The customer's central private DNS zones, by resource ID, with network. postgres (a zone ending in .postgres.database.azure.com) is required. Private endpoints register in registry (privatelink.azurecr.io), openai (privatelink.openai.azure.com), blob and vault for app resources; leave one out if the customer's Azure Policy registers that zone's records. Terraform doesn't update an endpoint's zone after creating it, so changing registry or openai later means replacing those private endpoints. aks (privatelink.<region>.azmk8s.io) holds a private API server's name instead of a zone AKS creates | <pre>object({<br/>    postgres = optional(string)<br/>    registry = optional(string)<br/>    openai   = optional(string)<br/>    blob     = optional(string)<br/>    vault    = optional(string)<br/>    aks      = optional(string)<br/>  })</pre> | `{}` | no |
| <a name="input_registry_sku"></a> [registry\_sku](#input\_registry\_sku) | Container registry tier | `string` | `"Standard"` | no |
| <a name="input_release_sync"></a> [release\_sync](#input\_release\_sync) | Copy releases in from the registries CoPlane publishes this customer's releases to, when nothing outside the network can push to the cluster's registries (README, Release sync) | <pre>object({<br/>    # CoPlane's tenant, and the identity there with AcrPull on both source registries.<br/>    tenant_id = string<br/>    client_id = string<br/>    # Login servers, <name>.azurecr.io.<br/>    apps_registry     = string<br/>    platform_registry = string<br/>    schedule          = optional(string, "*/2 * * * *")<br/>  })</pre> | `null` | no |
| <a name="input_service_cidr"></a> [service\_cidr](#input\_service\_cidr) | Range Kubernetes services get addresses from. Must not overlap the VNet or pod\_cidr | `string` | `"10.245.0.0/16"` | no |
| <a name="input_sku_tier"></a> [sku\_tier](#input\_sku\_tier) | AKS pricing tier. Standard has the uptime SLA; Free is for sandboxes | `string` | `"Standard"` | no |
| <a name="input_system_node_pool"></a> [system\_node\_pool](#input\_system\_node\_pool) | Nodes for AKS's own system pods only | <pre>object({<br/>    vm_size   = optional(string, "Standard_D4ds_v6")<br/>    min_count = optional(number, 2)<br/>    max_count = optional(number, 3)<br/>  })</pre> | `{}` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Extra tags on every resource, e.g. ones the customer's policies require | `map(string)` | `{}` | no |
| <a name="input_vault_retention_days"></a> [vault\_retention\_days](#input\_vault\_retention\_days) | How many days Azure keeps a deleted app Key Vault or secret. Azure fixes it when a vault is created, so set it before the first app is deployed | `number` | `30` | no |
| <a name="input_vnet_cidr"></a> [vnet\_cidr](#input\_vnet\_cidr) | The cluster's VNet when the module creates it (no network), at least a /20: nodes take the first /22, then Postgres the 9th /24 and ingress the 10th | `string` | `"10.0.0.0/16"` | no |
| <a name="input_waf_mode"></a> [waf\_mode](#input\_waf\_mode) | Prevention blocks what the rules match; Detection only logs it | `string` | `"Prevention"` | no |
| <a name="input_zones"></a> [zones](#input\_zones) | Availability zones for nodes. Empty for regions or subscriptions without zones | `list(string)` | <pre>[<br/>  "1",<br/>  "2",<br/>  "3"<br/>]</pre> | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_apps_name_servers"></a> [apps\_name\_servers](#output\_apps\_name\_servers) | Delegate the apps domain to these from its parent zone. Empty without apps\_dns\_zone\_enabled |
| <a name="output_bootstrap"></a> [bootstrap](#output\_bootstrap) | What the in-cluster bootstrap needs and settings.yaml doesn't hold. |
| <a name="output_cluster_id"></a> [cluster\_id](#output\_cluster\_id) | n/a |
| <a name="output_cluster_name"></a> [cluster\_name](#output\_cluster\_name) | n/a |
| <a name="output_get_credentials"></a> [get\_credentials](#output\_get\_credentials) | Adds the cluster to kubeconfig. A private cluster is reachable only from its VNet; use az aks command invoke otherwise |
| <a name="output_platform_settings"></a> [platform\_settings](#output\_platform\_settings) | coplane/platform clusters/<name>/settings.yaml data. workosClientID, demoWorkosOrgID, platformImages and revision aren't infrastructure and are added by hand. repoURL has no scheme: Argo CD uses workload identity only for a Helm repository with OCI enabled. |
| <a name="output_release_sync_subjects"></a> [release\_sync\_subjects](#output\_release\_sync\_subjects) | The service accounts the release sync signs in to CoPlane's registries as, and the cluster's OIDC issuer they're issued by. Empty without release\_sync |
| <a name="output_resource_group_name"></a> [resource\_group\_name](#output\_resource\_group\_name) | n/a |
<!-- END_TF_DOCS -->
