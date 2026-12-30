variable "name" {
  description = "The cluster's name in coplane/platform (clusters/<name>), e.g. acme"
  type        = string
}

variable "name_prefix" {
  description = "The onboarding deployment's namePrefix: finds its resource groups (rg-<prefix>, -network, -apps) and identities, and prefixes everything created here. Also the AKS cluster's name"
  type        = string
  default     = "coplane"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}[a-z0-9]$", var.name_prefix))
    error_message = "Lowercase letters, digits and hyphens, 4-32 characters: the Log Analytics workspace name needs at least 4."
  }
}

variable "onboarding" {
  description = "Who creates the resource groups, identities and role assignments: template, the customer's onboarding deployment (coplane/platform onboarding/azure), or terraform, this module, for a customer whose own engineers apply it (README.md, Onboarding in Terraform)"
  type        = string
  default     = "template"

  validation {
    condition     = contains(["template", "terraform"], var.onboarding)
    error_message = "template or terraform."
  }
}

variable "location" {
  description = "Region of the resource groups this module creates. Only with onboarding = terraform; otherwise the region is the onboarding resource groups'"
  type        = string
  default     = null

  validation {
    condition     = var.onboarding == "template" || var.location != null
    error_message = "onboarding = terraform needs a location."
  }
}

variable "contributor_role_definition_id" {
  description = "Resource ID of the role ASO and the cluster get on the apps resource group and subnets, with onboarding = terraform. Default: a role the module creates, Contributor without writes to networks, network security groups, route tables or role assignments. A customer can pass its own restricted Contributor"
  type        = string
  default     = null

  validation {
    condition     = var.contributor_role_definition_id == null || can(regex("(?i)^(/subscriptions/[^/]+)?/providers/Microsoft.Authorization/roleDefinitions/[0-9a-f-]{36}$", var.contributor_role_definition_id))
    error_message = "A role definition resource ID: /providers/Microsoft.Authorization/roleDefinitions/<guid>, optionally under /subscriptions/<id>."
  }
}

variable "tags" {
  description = "Extra tags on every resource, e.g. ones the customer's policies require"
  type        = map(string)
  default     = {}
}

# ─── Network ─────────────────────────────────────────────────────────────────

variable "ingress_mode" {
  description = "Ingress for a new cluster: agc_public uses Application Gateway for Containers with WAF. aks_private uses AKS application routing with an internal load balancer."
  type        = string
  default     = "agc_public"
  nullable    = false

  validation {
    condition     = contains(["agc_public", "aks_private"], var.ingress_mode)
    error_message = "Choose agc_public or aks_private. Private AGC is not supported."
  }
}

variable "ingress_private_ip" {
  description = "Fixed private address of the internal load balancer, in the node subnet, for the customer's DNS to point at. Only with ingress_mode = aks_private. Default: the subnet's last usable address"
  type        = string
  default     = null

  validation {
    condition     = var.ingress_private_ip == null || can(cidrhost("${var.ingress_private_ip}/32", 0))
    error_message = "ingress_private_ip is an IPv4 address, such as 10.20.3.254."
  }

  validation {
    condition     = var.ingress_private_ip == null || var.ingress_mode == "aks_private"
    error_message = "ingress_private_ip needs ingress_mode = aks_private."
  }
}

variable "ingress_certificates" {
  description = "Serve the apps with certificates the customer issues and renews in their own Key Vault, such as through its DigiCert integration, instead of a wildcard cert-manager requests. Each app has its own certificate, named after the first label of its hostname: acme-demo-staging covers acme-demo-staging.<apps_domain>. The private keys are exportable. The vault uses Azure RBAC, and the cluster's network reaches it. The gateway's identity gets Key Vault Secrets User on these certificates' secrets only. Needs ingress_mode = aks_private, onboarding = terraform and apps_dns_zone_enabled = false"
  type = object({
    key_vault_id = string
    names        = set(string)
  })
  default = null

  validation {
    condition     = var.ingress_certificates == null || can(regex("^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft.KeyVault/vaults/[^/]+$", var.ingress_certificates.key_vault_id))
    error_message = "ingress_certificates.key_vault_id is a Key Vault's resource ID."
  }

  validation {
    condition = var.ingress_certificates == null || try(
      length(var.ingress_certificates.names) > 0 &&
      alltrue([for name in var.ingress_certificates.names : can(regex("^[a-z][a-z0-9]*(-[a-z0-9]+)*$", name)) && length(name) <= 47]),
    false)
    error_message = "ingress_certificates.names holds at least one name. Each is the first label of an app's hostname: lowercase letters, digits and single hyphens, at most 47 characters."
  }

  validation {
    condition     = var.ingress_certificates == null || (var.ingress_mode == "aks_private" && var.onboarding == "terraform")
    error_message = "ingress_certificates needs ingress_mode = aks_private and onboarding = terraform."
  }

  validation {
    condition     = var.ingress_certificates == null || !var.apps_dns_zone_enabled
    error_message = "ingress_certificates needs apps_dns_zone_enabled = false. The public zone and cert-manager's access to it only serve Let's Encrypt."
  }
}

variable "network" {
  description = "The customer's own subnets, for a landing zone: the module then creates no VNet. Each subnet must be in the provider's subscription. Delegate Postgres to Microsoft.DBforPostgreSQL/flexibleServers. Only agc_public requires an ingress subnet of at least /24 delegated to Microsoft.ServiceNetworking/trafficControllers. Private endpoints for the registries and the model account go in private_endpoints, and route_table_id is the node subnet's, which the cluster's identity can read"
  type = object({
    nodes             = string
    postgres          = string
    ingress           = optional(string)
    private_endpoints = string
    route_table_id    = optional(string)
  })
  default = null

  validation {
    condition = var.network == null || alltrue([
      for id in concat([var.network.nodes, var.network.postgres, var.network.private_endpoints], var.network.ingress == null ? [] : [var.network.ingress]) :
      can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft.Network/virtualNetworks/[^/]+/subnets/[^/]+$", id))
    ])
    error_message = "Each subnet is a resource ID: /subscriptions/<id>/resourceGroups/<group>/providers/Microsoft.Network/virtualNetworks/<vnet>/subnets/<subnet>."
  }

  validation {
    condition     = var.network == null || var.ingress_mode != "agc_public" || try(var.network.ingress, null) != null
    error_message = "agc_public requires network.ingress in a customer network."
  }

  validation {
    condition     = try(var.network.route_table_id, null) == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft.Network/routeTables/[^/]+$", var.network.route_table_id))
    error_message = "route_table_id is a resource ID: /subscriptions/<id>/resourceGroups/<group>/providers/Microsoft.Network/routeTables/<name>."
  }

  validation {
    condition     = var.network == null || var.onboarding == "terraform"
    error_message = "network needs onboarding = terraform: the onboarding template creates its own network."
  }
}

variable "private_dns_zone_ids" {
  description = "The customer's central private DNS zones, by resource ID, with network. postgres (a zone ending in .postgres.database.azure.com) is required. Private endpoints register in registry (privatelink.azurecr.io), openai (privatelink.openai.azure.com), blob and vault for app resources; leave one out if the customer's Azure Policy registers that zone's records. Terraform doesn't update an endpoint's zone after creating it, so changing registry or openai later means replacing those private endpoints. aks (privatelink.<region>.azmk8s.io) holds a private API server's name instead of a zone AKS creates"
  type = object({
    postgres = optional(string)
    registry = optional(string)
    openai   = optional(string)
    blob     = optional(string)
    vault    = optional(string)
    aks      = optional(string)
  })
  default = {}

  validation {
    condition = alltrue([
      for id in values(var.private_dns_zone_ids) :
      id == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft.Network/privateDnsZones/[^/]+$", id))
    ])
    error_message = "Each zone is a resource ID: /subscriptions/<id>/resourceGroups/<group>/providers/Microsoft.Network/privateDnsZones/<zone>."
  }

  validation {
    condition     = var.network == null || var.private_dns_zone_ids.postgres != null
    error_message = "network needs private_dns_zone_ids.postgres."
  }

  validation {
    condition = var.network != null || alltrue([
      for key in ["postgres", "registry", "openai", "blob", "vault"] : var.private_dns_zone_ids[key] == null
    ])
    error_message = "Only private_dns_zone_ids.aks applies without network: the module creates the Postgres zone and no private endpoints."
  }
}

variable "vnet_cidr" {
  description = "The cluster's VNet when the module creates it (no network), at least a /20: nodes take the first /22, then Postgres the 9th /24 and ingress the 10th"
  type        = string
  default     = "10.0.0.0/16"

  validation {
    condition     = can(cidrhost(var.vnet_cidr, 0)) && tonumber(split("/", var.vnet_cidr)[1]) <= 20
    error_message = "A CIDR block of /20 or larger."
  }
}

variable "pod_cidr" {
  description = "Overlay range pods get addresses from. Must not overlap the VNet or networks peered with it"
  type        = string
  default     = "10.244.0.0/16"
}

variable "service_cidr" {
  description = "Range Kubernetes services get addresses from. Must not overlap the VNet or pod_cidr"
  type        = string
  default     = "10.245.0.0/16"
}

variable "outbound_type" {
  description = "How nodes reach the internet: loadBalancer, or userDefinedRouting through the customer's firewall, which needs network and a route table on the node subnet"
  type        = string
  default     = "loadBalancer"

  validation {
    condition     = var.outbound_type == "loadBalancer" || (var.outbound_type == "userDefinedRouting" && var.network != null)
    error_message = "loadBalancer, or userDefinedRouting with network."
  }
}

# ─── Cluster ─────────────────────────────────────────────────────────────────

variable "kubernetes_version" {
  description = "Kubernetes minor version of the control plane and nodes, e.g. 1.36. Raising it upgrades both. Patches are applied automatically in the maintenance window"
  type        = string

  validation {
    condition     = can(regex("^1\\.[0-9]+$", var.kubernetes_version))
    error_message = "A minor version such as 1.36."
  }
}

variable "sku_tier" {
  description = "AKS pricing tier. Standard has the uptime SLA; Free is for sandboxes"
  type        = string
  default     = "Standard"

  validation {
    condition     = contains(["Free", "Standard", "Premium"], var.sku_tier)
    error_message = "One of Free, Standard, Premium."
  }
}

variable "private_cluster_enabled" {
  description = "Serve the Kubernetes API only inside the VNet. When false, it is public and limited to api_authorized_ip_ranges"
  type        = bool
  default     = true
}

variable "api_authorized_ip_ranges" {
  description = "CIDRs that may reach a public Kubernetes API. Ignored for a private cluster"
  type        = list(string)
  default     = []

  validation {
    condition     = var.private_cluster_enabled || length(var.api_authorized_ip_ranges) > 0
    error_message = "A public API server needs at least one authorized IP range."
  }
}

variable "zones" {
  description = "Availability zones for nodes. Empty for regions or subscriptions without zones"
  type        = list(string)
  default     = ["1", "2", "3"]
}

variable "system_node_pool" {
  description = "Nodes for AKS's own system pods only"
  type = object({
    vm_size   = optional(string, "Standard_D4ds_v6")
    min_count = optional(number, 2)
    max_count = optional(number, 3)
  })
  default = {}
}

variable "app_node_pool" {
  description = "Nodes for platform controllers and apps"
  type = object({
    vm_size   = optional(string, "Standard_D4ds_v6")
    min_count = optional(number, 2)
    max_count = optional(number, 6)
  })
  default = {}
}

variable "maintenance_window" {
  description = "Weekly window in which AKS applies Kubernetes patches and node image updates. At least 4 hours"
  type = object({
    day_of_week    = optional(string, "Sunday")
    start_time     = optional(string, "02:00")
    utc_offset     = optional(string, "+00:00")
    duration_hours = optional(number, 4)
  })
  default = {}

  validation {
    condition     = var.maintenance_window.duration_hours >= 4 && var.maintenance_window.duration_hours <= 24
    error_message = "duration_hours must be between 4 and 24."
  }
}

variable "cluster_admin_principal_ids" {
  description = "Entra object IDs (users, groups or service principals) with cluster admin in Kubernetes"
  type        = list(string)
  default     = []
}

variable "log_retention_days" {
  description = "How long control plane audit, sign-in, ingress and WAF logs are kept"
  type        = number
  default     = 365
}

# ─── Apps ────────────────────────────────────────────────────────────────────

variable "apps_domain" {
  description = "Apps are served at <app>-<customer>[-<env>].<apps_domain>"
  type        = string
}

variable "apps_dns_zone_enabled" {
  description = "Create a public DNS zone for apps_domain, with a wildcard record to the ingress, to be delegated from its parent by hand. Turn it off when the customer serves the domain from its own DNS"
  type        = bool
  default     = true
}

variable "waf_mode" {
  description = "Prevention blocks what the rules match; Detection only logs it"
  type        = string
  default     = "Prevention"

  validation {
    condition     = contains(["Prevention", "Detection"], var.waf_mode)
    error_message = "Prevention or Detection."
  }
}

variable "registry_sku" {
  description = "Container registry tier"
  type        = string
  default     = "Standard"

  validation {
    condition     = contains(["Basic", "Standard", "Premium"], var.registry_sku)
    error_message = "One of Basic, Standard, Premium."
  }

  validation {
    condition     = var.network == null || var.registry_sku == "Premium"
    error_message = "With network the registries are reached through private endpoints, which need Premium."
  }
}

variable "database" {
  description = "Size, zone and backup window of app databases, which the platform creates in the cluster"
  type = object({
    sku                   = optional(string, "Standard_D2ds_v5")
    tier                  = optional(string, "GeneralPurpose")
    zone                  = optional(string, "1")
    backup_retention_days = optional(number, 7)
  })
  default = {}
}

variable "vault_retention_days" {
  description = "How many days Azure keeps a deleted app Key Vault or secret. Azure fixes it when a vault is created, so set it before the first app is deployed"
  type        = number
  default     = 30

  validation {
    condition     = var.vault_retention_days >= 7 && var.vault_retention_days <= 90 && floor(var.vault_retention_days) == var.vault_retention_days
    error_message = "A whole number of days from 7 to 90."
  }
}

variable "model" {
  description = "The Azure OpenAI deployment apps call, or null for none. location defaults to the cluster's region"
  type = object({
    location        = optional(string)
    deployment_name = optional(string, "default")
    name            = optional(string, "gpt-4.1-mini")
    version         = optional(string, "2025-04-14")
    sku             = optional(string, "GlobalStandard")
    capacity        = optional(number, 10)
  })
  default = {}
}

variable "platform_repository" {
  description = "Repository in the cluster's registry that Argo CD pulls coplane/platform's config from, as a Helm OCI repository"
  type        = string
  default     = "platform"
}

variable "app_push_subjects" {
  description = "GitHub OIDC subjects that may push app images and move release tags, by credential name. coplane's repos use GitHub's ID-based subjects, repo:coplane@167843566/<repo>@<repo id>:environment:<env> (coplane deploy prints them)"
  type        = map(string)
  default     = {}
}

variable "bundle_push_subject" {
  description = "GitHub OIDC subject that may publish the platform bundle. Default: coplane/platform's publish-config-<name> environment, by GitHub's ID-based subject"
  type        = string
  default     = null
}

variable "argocd" {
  description = "The Argo CD AKS extension: its pinned version, and whether to run Redis highly available (needs four nodes)"
  type = object({
    extension_version = optional(string, "1.0.20")
    high_availability = optional(bool, true)
  })
  default = {}
}

variable "release_sync" {
  description = "Copy releases in from the registries CoPlane publishes this customer's releases to, when nothing outside the network can push to the cluster's registries (README, Release sync)"
  type = object({
    # CoPlane's tenant, and the identity there with AcrPull on both source registries.
    tenant_id = string
    client_id = string
    # Login servers, <name>.azurecr.io.
    apps_registry     = string
    platform_registry = string
    schedule          = optional(string, "*/2 * * * *")
  })
  default = null

  validation {
    condition = var.release_sync == null || alltrue([
      for server in [try(var.release_sync.apps_registry, ""), try(var.release_sync.platform_registry, "")] :
      can(regex("^[a-z0-9]+\\.azurecr\\.io$", server))
    ])
    error_message = "release_sync's registries are login servers, <name>.azurecr.io."
  }

  validation {
    condition = var.release_sync == null || alltrue([
      for id in [try(var.release_sync.tenant_id, ""), try(var.release_sync.client_id, "")] :
      can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", id))
    ])
    error_message = "release_sync's tenant_id and client_id are GUIDs."
  }

  validation {
    condition     = var.release_sync == null || (length(var.app_push_subjects) == 0 && var.bundle_push_subject == null)
    error_message = "With release_sync, releases reach the registries only through the sync: leave out app_push_subjects and bundle_push_subject."
  }
}
