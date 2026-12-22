variable "cluster_digitalocean_token" {
  description = "DigitalOcean API token for this root. Manages the cluster and its node pools. Scopes are in the README."
  type        = string
  sensitive   = true
  # Kept out of state and plan files.
  ephemeral = true
}

variable "region" {
  description = "DigitalOcean region. CPU-Optimized sizes (c-16, c-32, c-48) are only offered in blr1 and sfo2."
  type        = string
  default     = "sfo2"
}

variable "kubernetes_version_prefix" {
  description = "Kubernetes minor version a new cluster starts on, e.g. \"1.37.\". Auto-upgrade applies patches; see AGENTS.md to move to a new minor."
  type        = string
  default     = "1.37."
}

variable "system_node_size" {
  description = "Droplet size for the one always-on node that runs the ARC controller and cluster add-ons."
  type        = string
  default     = "s-2vcpu-4gb"
}

variable "paused" {
  description = <<-EOT
    Scale all node pools to 0 nodes, to remove the idle cost. The cluster and the ARC configuration stay, but no runner
    can start. Set it to false to start the system node again. See "Pause and resume" in the README.
  EOT
  type        = bool
  default     = true
}

variable "build_pools" {
  description = <<-EOT
    Autoscaling build pools, keyed by pool name. Each scales between 0 and max_nodes and gets its own runs-on label in
    terraform/arc. Every node left running costs its full hourly price (c-8 $0.25, c-32 $1.00), so keep max_nodes small.
  EOT
  type = map(object({
    size      = string
    max_nodes = number
  }))
  default = {
    general = { size = "c-8", max_nodes = 1 }
    large   = { size = "c-32", max_nodes = 1 }
  }

  validation {
    condition     = alltrue([for p in values(var.build_pools) : p.max_nodes >= 1 && p.max_nodes <= 4])
    error_message = "Each pool's max_nodes must be between 1 and 4."
  }

  validation {
    condition     = alltrue([for name in keys(var.build_pools) : can(regex("^[a-z][a-z0-9-]*$", name))])
    error_message = "Pool names must be lowercase letters, digits and hyphens; they become node labels and pool names."
  }
}
