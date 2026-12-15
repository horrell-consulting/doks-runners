# Moving off HCP Terraform

Done on 2026-12-15: both roots were imported into R2, the PR merged and applied no changes, and the first drift run found
no drift. Still to do: step 7.

This repository's plans and applies ran on HCP Terraform until December 2026, when they moved to GitHub Actions with
[OpenTaco](https://opentaco.dev) in backendless mode, and the state moved to a Cloudflare R2 bucket.
[AGENTS.md](AGENTS.md) describes the result; this file records how to get there.

The HCP state isn't carried over: it's rebuilt by importing the live cluster and ARC. Nothing is destroyed. Stop if any
plan shows a destroy or a replace.

Run the import from a laptop, not from the pull request. An import plan prints every attribute, including the cluster's
API endpoint and IP address, and this repository's plan comments and logs are public.

## 1. State bucket

In the Cloudflare dashboard, under **R2 object storage**:

1. **Create bucket** `doks-runners-terraform-state`: automatic location with no jurisdiction (the workflows use the
   default endpoint), Standard storage class, and no public access.
2. On its **Settings** page, under **Object Lifecycle Rules**, add a rule that deletes objects with the prefix
   `backups/` 90 days after upload. The prefix matters: without it the rule would delete the live state.
3. Under **Bucket lock rules**, add a rule for the prefix `backups/` with 90 days' retention. Only that prefix: a lock
   on the live state would block every apply.
4. Under **Account Details**, **Manage** API tokens and create an **Account API token** with **Object Read & Write**,
   applied to `doks-runners-terraform-state` only. Save the access key ID and secret access key in your password
   manager; the page shows them once.

The bucket and token aren't shared because both states hold the cluster's admin kubeconfig, and R2 tokens can be limited
to a bucket but not to a folder within one.

## 2. Secrets

Add these as both Actions and Dependabot secrets, piping each value from the password manager into
`gh secret set --app actions` and `--app dependabot`, so it's never printed:

- `R2_STATE_ACCESS_KEY_ID` and `R2_STATE_SECRET_ACCESS_KEY`: the token from step 1
- `R2_STATE_ENDPOINT`: `https://<account id>.r2.cloudflarestorage.com`
- `CLUSTER_DIGITALOCEAN_TOKEN` and `ARC_DIGITALOCEAN_TOKEN`: the two tokens described in the README
- `ARC_APP_PRIVATE_KEY`: the PEM key of the `horrell-consulting-arc` GitHub App

Then copy `.envrc.example` to `.envrc`, fill it in the same way, and load it for the steps below.

If this checkout has been used with HCP Terraform, delete the `.terraform` directory in both roots first. It remembers the
HCP backend, so `terraform init` fails, and the workspace name, which would put the state at a different path in R2.

## 3. Check the CI plan

Re-run the pull request's `opentaco` run. Its state is still empty, so it plans to create everything: 3 to add for
`cluster` and 6 to add for `arc`. That's expected, and proves every secret works. Don't merge yet. An apply would stop
at the empty-state check in `scripts/plan-guard.sh`.

## 4. Import the cluster

From this branch, in `terraform/cluster`. This writes the import blocks, which are gitignored because they name the
live cluster:

```sh
doctl kubernetes cluster get doks-runners -o json | jq -r '
  .[0]
  | "import {\n  to = digitalocean_kubernetes_cluster.this\n  id = \"\(.id)\"\n}",
    (.node_pools[] | select(.name != "system")
      | "import {\n  to = digitalocean_kubernetes_node_pool.build[\"\(.name)\"]\n  id = \"\(.id)\"\n}")
' > imports-migration.tf
```

The `system` pool comes in with the cluster, so it has no import block of its own.

```sh
terraform init
terraform plan -out=import.tfplan    # expect: 3 to import, 0 to add, 0 to destroy
terraform apply import.tfplan
rm imports-migration.tf import.tfplan
terraform plan                       # expect: no changes
```

If the import plan shows changes, read them before applying. `version` must not be one of them.

## 5. Import ARC

Check that no job is running. This should list nothing:

```sh
kubectl --context do-sfo2-doks-runners get ephemeralrunners -n arc-runners
```

In `terraform/arc`:

```sh
cat > imports-migration.tf <<'EOF'
import {
  to = kubernetes_namespace_v1.controller
  id = "arc-systems"
}

import {
  to = kubernetes_namespace_v1.runners
  id = "arc-runners"
}

import {
  to = helm_release.controller
  id = "arc-systems/arc"
}

import {
  for_each = toset(["doks-amd64", "doks-amd64-large"])
  to       = helm_release.runners[each.key]
  id       = "arc-runners/${each.key}"
}
EOF
terraform init
terraform plan -out=import.tfplan    # expect: 5 to import, 1 to add, 3 to change, 0 to destroy
```

- **To add:** the `arc-github-app` secret. It isn't imported, because an import would read the App's private key into
  state in plain text. It exists already, so delete it just before the apply, which creates it again.
- **To change:** the three Helm releases, in place. Helm doesn't record which repository a chart came from, so Terraform
  adds it and upgrades each release to the same chart and values.

```sh
kubectl --context do-sfo2-doks-runners delete secret arc-github-app -n arc-runners
terraform apply import.tfplan
rm imports-migration.tf import.tfplan
terraform plan                       # expect: no changes
```

If the apply fails after the delete, run `terraform plan` and `terraform apply` again; the runners can't register until
the secret is back. Then check both listeners are running:

```sh
kubectl --context do-sfo2-doks-runners get pods -n arc-systems
```

## 6. Merge

Re-run the pull request's `opentaco` run. Both plans should now show no changes. Once the repository's ruleset requires
`OpenTaco` instead of the HCP Terraform checks, merge. The merge's `opentaco` run backs up both states to `backups/` and
applies no changes. Then run `opentaco-drift.yml` once from the Actions tab; it should find no drift.

## 7. Tidy up

- [ ] Delete the `doks-runners-cluster` and `doks-runners-arc` workspaces in HCP Terraform. Don't reconnect them first:
  their state is out of date, so an apply from them would undo changes made since.
