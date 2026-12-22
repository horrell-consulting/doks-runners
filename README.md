# doks-runners

[![zizmor](https://github.com/horrell-consulting/doks-runners/actions/workflows/zizmor.yml/badge.svg)](https://github.com/horrell-consulting/doks-runners/actions/workflows/zizmor.yml)

Generic self-hosted GitHub Actions runners on **DigitalOcean Kubernetes
(DOKS)** for the repositories in the `horrell-consulting` organization: bigger machines than GitHub's
standard runners, available all the time at a low idle cost, because DOKS
doesn't charge for the control plane and the build pools scale down to zero
between jobs. Runner pods are ephemeral (one job each).

Jobs pick a size with `runs-on`:

| Label | Node | When to use it |
| --- | --- | --- |
| `doks-amd64` | `c-8`: 8 vCPU, 16 GiB, $0.25/hour | Everyday builds and tests |
| `doks-amd64-large` | `c-32`: 32 vCPU, 64 GiB, $1.00/hour | Heavy compiles, such as building Node.js from source |

Runners use ARC's default image, which is minimal: jobs install what they need
with `setup-*` actions or run in containers, and Docker is available.

> **Status:** as of 19 November 2026 the cluster is running with both build
> pools (`c-8` and `c-32`) at 0 nodes. The ARC controller and both runner
> scale sets (`doks-amd64` and `doks-amd64-large`) are registered for the
> `horrell-consulting` organization, with their listeners on the system node.
> No job has run on them yet. See [Roadmap](#roadmap).
>
> `paused` is `true` in `terraform/cluster`, which scales all node pools to 0
> nodes. Resume the cluster before you use the runners. See
> [Pause and resume](#pause-and-resume).

## Why DigitalOcean

The same idea on EKS ([eks-spot-runners](https://github.com/chorrell/eks-spot-runners))
pays $0.10/hour for the control plane, about $73/month, before any jobs run,
so it's meant to be torn down after use. On DOKS the control plane is free and
there's no NAT gateway to pay for, so an always-available setup costs roughly a
quarter as much.

## Design

| Piece | Choice | Why |
| --- | --- | --- |
| Cluster | DOKS in `sfo2`, free control plane (`ha = false`) | No hourly cluster fee; the HA control plane would add $40/month |
| System pool | One fixed `s-2vcpu-4gb` node for the runner controller | DigitalOcean recommends one fixed pool when another scales to zero |
| Build pools | CPU-Optimized `general` (`c-8`) and `large` (`c-32`), each autoscaling **0 to 1**, tainted for runner pods only | Pay only while a job runs; one runner per node |
| Runners | **Actions Runner Controller (ARC)**: one runner scale set per pool, ARC's default image, `dind` mode | Ephemeral runner pod per job; Docker builds, container jobs and service containers work |
| Repositories | Every repository in `horrell-consulting`: the scale sets register once for the organization, in its Default runner group | One scale set per pool instead of one per repository and pool. On GitHub Free the Default group is the only one, and it can't be limited to selected repositories or workflows |
| arm64 | Stays on GitHub's hosted arm64 runners | DOKS offers no ARM node sizes (checked November 2026); GitHub's are free for public repos |
| Caching | The **GitHub Actions cache**, as on hosted runners | GitHub serves it to self-hosted runners too, so there's no cache storage to run ([docker-node-minimal#351](https://github.com/chorrell/docker-node-minimal/issues/351)) |
| Infrastructure | Terraform, planned and applied by [OpenTaco](https://opentaco.dev) in GitHub Actions with state in Cloudflare R2: `terraform/cluster` for the cluster, `terraform/arc` for the ARC Helm releases | Two roots, because the Helm and Kubernetes providers shouldn't be configured from a cluster created in the same root |

CPU-Optimized sizes of 16 vCPU and up (`c-16`, `c-32`, `c-48`) are only
offered in `blr1` and `sfo2`, which is why the cluster is in `sfo2`. Pools and
their sizes are a map (`build_pools` in `terraform/cluster`, `runner_pools` in
`terraform/arc`), so adding a size is a config change.

### Scale to zero

"Scale to zero" means each build pool shrinks to **no nodes** when nothing is
running, so it costs nothing while idle:

1. While idle, the build pools have 0 nodes; only the system node runs.
2. A queued job makes ARC create a runner pod. The pod can only run on a node
   in the pool its label asks for, so it waits, and the cluster autoscaler
   adds one.
3. The pod runs one job and exits.
4. Once the node has been empty for 5 minutes (`scale_down_unneeded_time`), the
   autoscaler deletes it and the pool is back at 0.

A 30-minute job plus the 5-minute idle tail costs about $0.15 on `c-8` or
$0.60 on `c-32`. Pools that couldn't go below one node would cost $168 and
$672 a month whether anything ran or not.

**The trade-off is a cold start.** The first job after an idle period waits
for a node to be created and join the cluster, which is likely a few minutes;
DigitalOcean doesn't publish a figure, so the roadmap measures it.
Back-to-back jobs within the 5-minute window reuse the warm node.

**Scale-to-zero is half confirmed.** The Terraform provider's docs (2.108.0)
still call `min_nodes = 0` private preview, but the API accepted it on the
first apply, and both pools sit at 0 nodes. What's left to confirm,
once ARC is installed, is the other half: the autoscaler adding a node for a
pending runner pod and removing it after the idle window. If that doesn't
work, the fallback is for workflows to scale the pool up with `doctl` before
the job and back down after, even when the job fails.

## Cost model

List prices as of November 2026, from
[DOKS pricing](https://docs.digitalocean.com/products/kubernetes/details/pricing/)
and `doctl compute size list`. Nothing has been measured yet.

| Item | Monthly |
| --- | --- |
| DOKS control plane (no HA) | $0 |
| System node, `s-2vcpu-4gb` | $24 |
| Build nodes, `c-8` at $0.25/hour and `c-32` at $1.00/hour, billed per second | Per job, if the pools scale to zero: ~$0.15 or ~$0.60 for a 30-minute job |
| Caching (Actions cache, under the free 10 GB per repository) | $0 |
| NAT gateway | $0 (nodes have public IPs) |
| **Total, always available** | **$24 plus usage** |
| **Total, paused** | **$0** |

There are no spot instances on DigitalOcean, so build nodes are full price,
but only while a job runs. A node left running by mistake costs $168/month
(`c-8`) or $672/month (`c-32`), which is why scale-down has to be confirmed
before real jobs run here and each pool's `max_nodes` defaults to 1.

## Security

- **Never let pull requests from forks run here.** The runners are in the
  organization's Default runner group, which every repository can use,
  including a workflow a fork pull request adds or edits. On GitHub Free the
  group can't be limited to selected repositories or workflows. The guard is
  the organization's fork-PR approval policy, **Require approval for all
  external contributors** (set 18 November 2026), which every repository
  inherits. The GitHub provider can't manage it, so it isn't in
  github-settings. Because the repositories are public, the Default group also
  has **Allow public repositories** turned on.
- ARC authenticates with a GitHub App. The DigitalOcean API
  tokens and the App's key are GitHub Actions secrets, not in the repo.
- The build pools are tainted, so only pods that tolerate it (the runners)
  are scheduled there.
- Runner pods use ARC's `dind` mode, a **privileged** Docker daemon sidecar,
  so jobs can build images and use container jobs and services as on hosted
  runners. A job that runs here effectively has root on its build node.
  That's acceptable only because build nodes run nothing else, each runs one
  job and is removed when idle, and fork pull requests can't run without your
  approval. Only repositories in the organization can use them.
- The GitHub App only needs **Self-hosted runners: read and write** on the
  organization (and **Metadata: read-only**, which every App gets). It needs
  no repository Administration permission, which registering runners per
  repository would. Its private key is written to the cluster through a
  write-only argument, so it isn't in Terraform state; the cluster's kube
  token is in both roots' state, which is why they have an R2 bucket and token
  of their own.
- Plan comments and workflow logs are public. Terraform hides the tokens and
  the kubeconfig, but the cluster's ID does appear.

## Deploying

```text
pull request ──► OpenTaco plan + deletion policy ──► review ──► merge ──► state backup ──► apply
```

A pull request gets a plan comment for each root it changes, and **merging it
applies them**, with no separate confirmation. A plan that would delete or
replace anything fails unless the pull request allows it
(`policy/data/allowed_deletes.json`). A nightly run opens an issue if the
cluster or ARC no longer matches the code.

| Root | Creates |
| --- | --- |
| `terraform/cluster` | The cluster, system pool and build pools |
| `terraform/arc` | The ARC controller, a runner scale set per pool for the organization, and the GitHub App secret |

`terraform/cluster` applies first; `terraform/arc` reads the cluster by name.

State is in the R2 bucket `doks-runners-terraform-state`. Until December 2026
all of this ran on HCP Terraform; [MIGRATION.md](MIGRATION.md) covers the move,
and setting up the bucket and secrets.

### Cluster token

The `CLUSTER_DIGITALOCEAN_TOKEN` secret holds a personal access token for
`terraform/cluster`, created under **Account → API → Tokens**
with **Custom Scopes**:

| Resource | Scopes | Why |
| --- | --- | --- |
| kubernetes | `create`, `read`, `update`, `delete`, `access_cluster` | Manage the cluster and build pools. The provider fetches the cluster credentials during create, so `access_cluster` is required: without it the apply fails with a 403 after the cluster exists, leaving it tainted. |
| regions, sizes, actions | `read` | Required by every kubernetes scope |
| tag | `read`, `create` | The cluster and build pools are tagged `doks-runners` |
| vpc | `read` | The cluster joins the region's default VPC |

### ARC token

`terraform/arc` only reads the cluster, so `ARC_DIGITALOCEAN_TOKEN` is a
separate, read-only token:

| Resource | Scopes | Why |
| --- | --- | --- |
| kubernetes | `read`, `access_cluster` | Read the cluster and fetch its credentials for the Helm and Kubernetes providers |
| regions, sizes, actions | `read` | Required by every kubernetes scope |

A token's scopes can't be changed after it's created, so adding one means
generating a new token and replacing the secret's value. Rotate both tokens
before they expire; an expired token makes every run fail.

### GitHub App

ARC registers runners through a GitHub App owned by the `horrell-consulting`
organization. The controller installs without it; it's needed once
`runners_enabled` is set.

1. Register a GitHub App under the organization. Disable the webhook.
   Organization permissions: **Self-hosted runners: read and write**. No
   repository permissions beyond **Metadata: read-only**. Install it on the
   organization.
2. Generate a private key.
3. Set the defaults of `github_app_id` and `github_app_installation_id` in
   `terraform/arc` (not secret), and put the full PEM in the
   `ARC_APP_PRIVATE_KEY` secret.

Every secret is set twice, for Actions and for Dependabot, because Dependabot
pull requests can only read Dependabot secrets.

To rotate the key, set the new value and bump `github_app_secret_revision` in a
pull request; write-only values aren't compared, so changing the key alone does
nothing.

### Turning the runners on

1. Check the organization's fork-PR approval policy is still **Require
   approval for all external contributors** (Settings → Actions → General);
   see [Security](#security).
2. Set `runners_enabled = true` in `terraform/arc` and merge. It creates the
   GitHub App secret and one scale set per pool.

Any repository in the organization can then use `runs-on: doks-amd64` or
`runs-on: doks-amd64-large` in workflows that run on push or
`workflow_dispatch`. There's nothing to set per repository.

### Pause and resume

The `paused` variable in `terraform/cluster` controls the idle cost. When it is
`true`, all node pools have 0 nodes, and the cluster costs $0. The control
plane, the ARC configuration and the Terraform state stay.

While the cluster is paused, the ARC controller and the cluster add-ons do not
operate. Jobs for the `doks-amd64` labels stay in the queue.

Terraform alone cannot pause the cluster. DigitalOcean refuses a maximum of 0
while the system pool has a node, and the Terraform provider does not send a
node count of 0. Thus, you must use `doctl` to scale the system pool to 0 before
you merge.

To pause the cluster:

1. Make sure that no job runs on the runners.
2. Set the default of `paused` to `true` in `terraform/cluster/variables.tf`.
3. Open a pull request. Make sure that the plan shows only updates.
4. Set the node count of the system pool to 0:

   ```sh
   doctl kubernetes cluster node-pool update doks-runners system \
     --count 0 --auto-scale --min-nodes 0 --max-nodes 1 \
     --tag terraform:default-node-pool --label doks-runners/pool=system
   ```

5. Immediately set the maximum to 0. If you wait, the autoscaler can add a node
   again:

   ```sh
   doctl kubernetes cluster node-pool update doks-runners system \
     --auto-scale --min-nodes 0 --max-nodes 0 \
     --tag terraform:default-node-pool --label doks-runners/pool=system
   ```

6. Merge the pull request. Make sure that the apply passes.
7. After 30 minutes, run `doctl compute droplet list`. Make sure that no droplet
   has a name that starts with `system-`.

The two commands include the tag and the label to keep them on the pool. The
provider uses the tag to find the default pool.

The system node can stay in the `deleting` state for up to 30 minutes. The
disruption budget of `konnectivity-agent` prevents the eviction of its last pod,
because the replacement pod has no node. DigitalOcean deletes the node when the
[drain timeout](https://docs.digitalocean.com/products/kubernetes/how-to/upgrade-cluster/)
ends.

To resume the cluster, set `paused` to `false` and merge the pull request. This
does not use `doctl`. Then make sure that the pods in the `arc-systems`
namespace are ready. As of 22 December 2026, nobody has resumed the live
cluster.

DigitalOcean [permits 0 nodes in all pools](https://docs.digitalocean.com/products/kubernetes/how-to/autoscale/#scaling-to-zero)
only when the minimum and the maximum of each pool are 0.

### Kubeconfig

After the cluster's first apply, fetch a kubeconfig with:

```sh
doctl kubernetes cluster kubeconfig save doks-runners
```

## Roadmap

1. ~~Terraform: DOKS cluster, system pool, autoscaling build pool~~
   (`terraform/cluster`).
2. ~~Apply it~~ (18 November 2026; the build pool sits at 0 nodes).
3. ~~A second, `c-8` build pool for generic jobs, and the ARC controller in
   `terraform/arc`~~ (both applied 18 November 2026, with no repositories
   yet).
4. ~~Move to the `horrell-consulting` organization and switch the scale sets
   from per repository to organization scope~~ (18 November 2026).
5. ~~GitHub App and `runners_enabled`~~ (19 November 2026: both scale sets
   registered, build pools still at 0 nodes).
6. The first workflow. Confirm each pool scales up for a job and back to 0
   after it (or add the `doctl` fallback).
7. Measure cold-start time and cost per job on both labels, against
   GitHub-hosted runners.
8. Write up results here, and decide whether a custom runner image with
   common tools preinstalled is worth maintaining.

## Local development

Install [prek](https://github.com/j178/prek) (`brew install prek`) and run the
hooks before pushing:

```sh
prek install
prek run --all-files
```

The markdownlint hook needs Docker running; the Terraform hooks need
`terraform` and `trivy`.

## License

[MPL-2.0](LICENSE)
