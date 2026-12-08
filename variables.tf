variable "name" {
  description = "The cluster's name in coplane/platform (clusters/<name>), e.g. acme"
  type        = string
}

variable "name_prefix" {
  description = "The onboarding deployment's namePrefix: finds its resource groups (rg-<prefix>, -network, -apps) and identities, and prefixes everything created here. Also the AKS cluster's name"
  type        = string
  default     = "coplane"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,30}[a-z0-9]$", var.name_prefix))
    error_message = "Lowercase letters, digits and hyphens, 3-32 characters."
  }
}

variable "tags" {
  description = "Extra tags on every resource, e.g. ones the customer's policies require"
  type        = map(string)
  default     = {}
}

# ─── Network ─────────────────────────────────────────────────────────────────

variable "vnet_cidr" {
  description = "The cluster's VNet, at least a /20: nodes take the first /22, then Postgres the 9th /24 and ingress the 10th"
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
  description = "How nodes reach the internet. Only loadBalancer for now: the others need a route table or NAT gateway on the node subnet, which this module doesn't create"
  type        = string
  default     = "loadBalancer"

  validation {
    condition     = var.outbound_type == "loadBalancer"
    error_message = "Only loadBalancer: userDefinedRouting and the NAT gateway modes need the node subnet's routing set up first, which this module doesn't do yet."
  }
}

# ─── Cluster ─────────────────────────────────────────────────────────────────

variable "kubernetes_version" {
  description = "Kubernetes minor version, e.g. 1.36. Patches are applied automatically in the maintenance window"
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
  description = "Apps are served at <app>-<customer>[-<env>].<apps_domain>, delegated from its parent zone by hand"
  type        = string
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
