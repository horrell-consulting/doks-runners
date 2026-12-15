# OpenTaco runs both roots in one job with one environment, so each root has its own token variable rather than
# sharing DIGITALOCEAN_TOKEN.
provider "digitalocean" {
  token = var.cluster_digitalocean_token
}
