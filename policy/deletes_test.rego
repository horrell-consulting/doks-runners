# Run with: conftest verify --policy policy --data policy/data
package main

import rego.v1

pool := "digitalocean_kubernetes_node_pool.build[\"large\"]"

change(type, address, actions) := {
	"mode": "managed",
	"type": type,
	"address": address,
	"change": {"actions": actions},
}

test_delete_fails if {
	count(deny) == 1 with input as {"resource_changes": [change("digitalocean_kubernetes_node_pool", pool, ["delete"])]}
}

test_replace_fails if {
	count(deny) == 1 with input as {"resource_changes": [change("digitalocean_kubernetes_node_pool", pool, ["delete", "create"])]}
}

test_create_before_destroy_replace_fails if {
	count(deny) == 1 with input as {"resource_changes": [change("digitalocean_kubernetes_node_pool", pool, ["create", "delete"])]}
}

test_update_passes if {
	count(deny) == 0 with input as {"resource_changes": [change("digitalocean_kubernetes_node_pool", pool, ["update"])]}
}

test_create_passes if {
	count(deny) == 0 with input as {"resource_changes": [change("digitalocean_kubernetes_node_pool", pool, ["create"])]}
}

test_forget_passes if {
	count(deny) == 0 with input as {"resource_changes": [change("digitalocean_kubernetes_node_pool", pool, ["forget"])]}
}

test_allowed_delete_passes if {
	count(deny) == 0 with input as {"resource_changes": [change("digitalocean_kubernetes_node_pool", pool, ["delete"])]}
		with data.allowed_deletes as [pool]
}
