locals {
  name = "doks-runners"

  # Runner pods select a build pool by its doks-runners/pool label and tolerate the shared taint. Nothing else lands
  # on build nodes, so the autoscaler can remove the last one as soon as the job's pod is gone.
  pool_label_key = "doks-runners/pool"
  build_taint    = { key = "doks-runners/runner", value = "true", effect = "NoSchedule" }
}

# The newest patch of the chosen minor version. Only used when the cluster is created; see ignore_changes below.
data "digitalocean_kubernetes_versions" "this" {
  version_prefix = var.kubernetes_version_prefix
}

resource "digitalocean_kubernetes_cluster" "this" {
  name    = local.name
  region  = var.region
  version = data.digitalocean_kubernetes_versions.this.latest_version
  tags    = [local.name]

  # The HA control plane costs $40/month and can't be disabled once enabled. From 1.36 the API turns it on when
  # `ha` is omitted, so it must stay explicitly false.
  ha = false

  auto_upgrade = true

  # Upgrades bring up each replacement node before draining the old one. With a single system node, upgrading
  # without surge would take the ARC controller offline until the new node joins. The extra node costs cents.
  surge_upgrade = true

  maintenance_policy {
    day        = "sunday"
    start_time = "08:00"
  }

  # Applies to every autoscaling pool. The default waits 10 minutes before removing an idle node; at $1/hour a
  # shorter tail matters more than avoiding a cold start for back-to-back jobs.
  cluster_autoscaler_configuration {
    scale_down_unneeded_time = "5m"
  }

  # The default pool: one fixed node, always on, for the ARC controller and cluster add-ons. DigitalOcean
  # recommends keeping one fixed pool when another pool scales to zero.
  #
  # When `paused` is true, this pool has 0 nodes. DigitalOcean permits 0 nodes in all pools only if each pool autoscales
  # with a minimum and a maximum of 0. node_count must be 0, not null: with null, the provider sends the old count of 1.
  node_pool {
    name       = "system"
    size       = var.system_node_size
    node_count = var.paused ? 0 : 1
    auto_scale = var.paused
    min_nodes  = 0
    max_nodes  = 0
    labels     = { "doks-runners/pool" = "system" }
  }

  # auto_upgrade installs patches in the maintenance window. Without this, every new patch DigitalOcean releases would
  # show up as drift, and the next merge would upgrade the cluster straight away.
  lifecycle {
    ignore_changes = [version]
  }
}

resource "digitalocean_kubernetes_node_pool" "build" {
  for_each = var.build_pools

  cluster_id = digitalocean_kubernetes_cluster.this.id
  name       = each.key
  size       = each.value.size
  tags       = [local.name]
  labels     = { (local.pool_label_key) = each.key }

  # Scale to zero between jobs. node_count is left unset so Terraform doesn't fight the autoscaler.
  # When `paused` is true, the maximum is also 0, and the autoscaler cannot add a node.
  auto_scale = true
  min_nodes  = 0
  max_nodes  = var.paused ? 0 : each.value.max_nodes

  # Keeps every pod off build nodes unless it tolerates this taint; only runner pods will. Without it, an add-on
  # or the ARC controller could land on a build node and keep it from scaling down, leaving it running at full price.
  taint {
    key    = local.build_taint.key
    value  = local.build_taint.value
    effect = local.build_taint.effect
  }
}
