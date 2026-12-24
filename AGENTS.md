# AGENTS.md

Generic self-hosted GitHub Actions runners on DigitalOcean Kubernetes (DOKS)
for every repository in the horrell-consulting organization: always available at a low idle cost,
with `c-8` and `c-32` build pools (`runs-on: doks-amd64` and
`doks-amd64-large`) that scale to zero between jobs. See [README.md](README.md) for the design,
cost model and roadmap. The AWS version of the same idea is
[eks-spot-runners](https://github.com/chorrell/eks-spot-runners).

## Structure

```text
├── terraform/
│   ├── cluster/                # DOKS cluster, fixed system pool, build pools (map, each 0–N, tainted)
│   └── arc/                    # ARC controller, org-scoped scale set per pool (dind), GitHub App secret
├── .terraform-version          # Terraform version for CI and for local version managers
├── digger.yml                  # OpenTaco: one project per root (cluster, then arc) and their plan and apply steps
├── policy/                     # Deletion guard (Conftest), its tests, and allowed_deletes.json
├── MIGRATION.md                # How state moved from HCP Terraform to R2
├── .envrc.example              # Environment for local plans
├── .pre-commit-config.yaml     # gitleaks, markdownlint-cli2 (Docker), hygiene hooks, zizmor, terraform fmt/validate/trivy
├── .markdownlint.yaml          # MD013 (line length) disabled
├── AGENTS.md / CLAUDE.md       # Agent guidance; CLAUDE.md only imports AGENTS.md
├── LICENSE                     # MPL-2.0
└── .github/
    ├── CODEOWNERS              # * @chorrell
    ├── dependabot.yml          # `tooling` group (Actions + pre-commit) plus a separate terraform entry for /terraform/*
    ├── zizmor.yml              # chorrell/* may be tag-pinned; everything else hash-pinned
    └── workflows/              # Stubs calling chorrell/workflows (opentaco, opentaco-drift, terraform, markdownlint, pre-commit, zizmor, automerge)
```

## Rules

- **Merging applies.** OpenTaco plans each root a PR changes, in a comment, and
  applies those roots when it merges, with no separate confirmation. Read both
  plans first: a bad value can leave a $1/hour build node running. Don't apply
  from a laptop, except to repair state. A change to `digger.yml`, `policy/`
  or `.terraform-version` plans and applies both roots; a PR that changes neither
  those nor `terraform/` gets no plan.
- **The Terraform version** is an exact version in `.terraform-version`. The
  Terraform workflows read this file, and mise can read it on a laptop.
  Dependabot does not update it. To upgrade, change the file in a PR and read
  both plans.
- **Plan comments and workflow logs are public.** Don't print anything from
  state, and don't put `import` blocks in a PR: an import plan shows the
  cluster's endpoint and IP address. Import from a laptop, as in
  [MIGRATION.md](MIGRATION.md).
- **Deletes fail the plan** (`policy/deletes.rego`), replaces included. Allow one
  on purpose by adding its address to `policy/data/allowed_deletes.json` in the
  same PR, and take it out in a follow-up.
- **Terraform ignores the cluster's version.** Auto-upgrade installs patches in
  the Sunday window. To move to a new minor version, bump
  `kubernetes_version_prefix` and remove `ignore_changes` in one PR, then put
  `ignore_changes` back in the next.
- **Pull requests from forks can't plan:** they get no secrets, so `OpenTaco`
  fails. Push an outside contribution to a branch here instead.
- **Keep the always-on cost low.** The only things running between jobs are
  the free control plane and one small system node. No HA control plane
  (`ha = false` must stay explicit: from Kubernetes 1.36 the API enables it
  when omitted, it costs $40/month, and it can't be turned off), no load
  balancers, no always-on build nodes. If a change adds a cost that runs while
  idle, call it out in the PR.
- **`paused` in `terraform/cluster` scales all pools to 0 nodes.** Before you
  merge a change to `true`, scale the system pool to 0 with `doctl`, or the apply
  fails with a 422 error. This is an exception to the rule that only Terraform
  changes the cluster. Do not change
  `terraform/arc` while it is `true`: Helm waits for pods that cannot start, and
  the apply fails. Do not create a new cluster while it is `true`. See "Pause
  and resume" in the README.
- **Every build pool must scale to zero.** A node left running costs its
  full price: $168/month for `c-8`, $672/month for `c-32`. Don't set
  `node_count` on build pools (it fights the autoscaler) and keep `max_nodes`
  small. If autoscaler scale-to-zero isn't reliable, workflows scale the pool
  with `doctl` and must scale it back down even when the job fails.
- **Pool names tie the two roots together.** `build_pools` (cluster) and
  `runner_pools` (arc) use the same keys; the key is the node label value
  runner pods select. The label key and the shared taint are repeated in both
  roots' locals; change them together.
- **Region is `sfo2`** because CPU-Optimized sizes of 16 vCPU and up are only
  offered there and in `blr1`. Check `doctl compute size list` before
  changing the region or build size.
- **Keep the cluster and the in-cluster resources in separate roots.**
  `terraform/cluster` creates the cluster; Helm and Kubernetes provider
  resources go in another root that reads the cluster through a data source.
- **The runners are generic.** Don't tailor the cluster or runner config to
  one repository's build. Repositories bring their own tools (`setup-*`
  actions or containers) and use the GitHub Actions cache; there's no shared
  cache storage.
- **amd64 builds here; arm64 stays on GitHub's hosted arm runners** unless
  DigitalOcean offers ARM droplets.
- **Never run fork pull requests on these runners.** Workflows that use them
  run on push or `workflow_dispatch`, but a fork PR brings its own workflow
  files, and the runners are privileged. What actually enforces this is the
  organization's fork-PR approval policy, "all external contributors", which
  every repository inherits. The runners are in the organization's Default
  runner group, which GitHub Free can't limit to selected repositories or
  workflows, so every repository in the organization can use them. Don't set
  `runners_enabled` unless that policy is in place.
- **The tokens' scopes are listed in the README's Deploying section**, one
  table per root. If a change needs a new DigitalOcean API scope, update
  that table in the same PR. The `terraform/arc` token stays read-only.
- **Runner scale sets keep `minRunners = 0`** and each pool's `max_runners`
  at or below its `max_nodes`. An idle runner holds a build node up. Runner
  pods get their pool's node selector and the shared toleration but no resource
  requests: a request larger than the node leaves the pod pending with no
  node added.
- **The GitHub App private key only goes through `data_wo`.** Never pass it in
  `helm_release` values or `set`, which are stored in state. Bump
  `github_app_secret_revision` when the key changes.
- **Upgrading ARC isn't a plain chart bump.** Each removal below is a delete the
  policy has to allow. Helm can't upgrade ARC's CRDs, so
  a new `arc_chart_version` means removing the scale sets, then the
  controller, then the `actions.github.com` CRDs if they changed, and
  reinstalling. Keep both charts on the same version. Dependabot doesn't track
  the chart version.
- Don't use `kubernetes_manifest` for ARC's custom resources: it fails at plan
  time while the CRDs don't exist yet.
- **No secrets in the repo.** ARC uses a GitHub App. Its key, the DigitalOcean
  tokens and the R2 state token are Actions secrets, each repeated as a
  Dependabot secret; `opentaco.yml` lists them. The stubs pass the key through
  `toJSON` because the shared workflow takes single-line values only.
- **The state bucket is this repository's alone.** Both states hold the
  cluster's kubeconfig, so don't share the bucket or its token.
  Variable files with values (`*.auto.tfvars`) are gitignored. Don't create
  DigitalOcean resources outside Terraform.
- Commit `.terraform.lock.hcl` locked for both `linux_amd64` (CI) and
  `darwin_arm64`: `terraform providers lock -platform=linux_amd64 -platform=darwin_arm64`.
- Cost figures in the README are estimates with a date; replace them with
  measured numbers as builds run, and say which are which.
- **Reusable workflows live in [chorrell/workflows](https://github.com/chorrell/workflows).**
  Workflows here are stubs that call them by tag (`@v1`). Third-party actions
  are pinned by commit hash with a version comment; zizmor enforces this.
  Reference same-repository workflows with `$/` syntax, not `./`.
- **Repository settings aren't configured here.** Merge settings, rulesets and
  required status checks live in
  [horrell-consulting/github-settings](https://github.com/horrell-consulting/github-settings)
  (`repos.yaml`). Don't change them in the GitHub UI.
- Run `prek run --all-files` before pushing (markdownlint needs Docker; the
  Terraform hooks need `terraform` and `trivy`, and CI skips them).
- Dependabot opens one monthly `tooling` PR for Actions and pre-commit hooks,
  auto-merged when every update is minor or patch. Terraform updates arrive in
  their own PR, auto-merged only when they're minor or patch and no root's plan
  has a change.
- Commits and PR titles use conventional commits (`feat: ...`, `ci: ...`,
  `chore(deps): ...`). Branch from `main` with a `feature/` prefix. PRs are
  squash-merged, so keep PR bodies short and focused on intent.
