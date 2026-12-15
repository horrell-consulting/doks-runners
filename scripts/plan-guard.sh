#!/usr/bin/env bash
# Checks a Terraform plan before OpenTaco reports or applies it. digger.yml runs it in each root (terraform/*):
#
#   plan-guard.sh <planfile>   after `digger plan`, with the plan OpenTaco just made ($DIGGER_PLANFILE)
#   plan-guard.sh --fresh      before `digger apply` when a PR merges, which plans again: back up the state, then
#                              make that plan and check it
#
# --fresh also refuses to apply against empty state, which would try to create a second cluster or reinstall ARC (a
# missing or misnamed state object in R2, or a merge before the state was rebuilt).
#
# Every plan goes through the deletion guard in policy/ (Conftest). When PLAN_GUARD_NO_CHANGES is true (Dependabot
# PRs, set by the shared workflow), a plan with any change fails too, so auto-merge leaves it for review.
#
# Drift detection reuses the plan steps but only reports, so the shared drift workflow sets PLAN_GUARD_SKIP to true.
set -euo pipefail

if [ "${PLAN_GUARD_SKIP:-false}" = "true" ]; then
  exit 0
fi

name=$(basename "$PWD")

# Terraform and the AWS CLI read the R2 credentials from the job environment.
: "${AWS_ACCESS_KEY_ID:?}" "${AWS_SECRET_ACCESS_KEY:?}"
json="${RUNNER_TEMP:?}/${name}-plan.json"

if [ "${1:?usage: plan-guard.sh <planfile> | --fresh}" = "--fresh" ]; then
  if [ -z "$(terraform state list)" ]; then
    echo "::error title=Empty state::${name}: the state is empty, so apply would try to create every resource again. Check the backend key."
    exit 1
  fi
  # R2 has no object versioning, so keep a copy of the state as it was before each apply, next to it in the bucket.
  # The bucket's lifecycle rule expires backups/ after 90 days, and its lock rule stops anyone deleting one sooner.
  bucket=$(sed -n 's/^ *bucket *= *"\(.*\)"$/\1/p' backend.tf)
  key=$(sed -n 's/^ *key *= *"\(.*\)"$/\1/p' backend.tf)
  backup="s3://${bucket}/backups/${key%/terraform.tfstate}/$(date -u +%Y%m%dT%H%M%SZ)-${GITHUB_SHA:0:12}.tfstate"
  # R2 takes region "auto", and rejects the checksums newer AWS CLIs send by default.
  terraform state pull | AWS_DEFAULT_REGION=auto AWS_REQUEST_CHECKSUM_CALCULATION=when_required \
    AWS_RESPONSE_CHECKSUM_VALIDATION=when_required aws s3 cp --only-show-errors - "$backup"
  echo "${name}: state backed up to ${backup}"

  plan_file="${RUNNER_TEMP}/${name}.tfplan"
  terraform plan -input=false -lock=false -out="$plan_file" > /dev/null
else
  plan_file=$1
fi

terraform show -json "$plan_file" > "$json"
conftest test "$json" --policy "${GITHUB_WORKSPACE:?}/policy" --data "${GITHUB_WORKSPACE}/policy/data" --no-color

if [ "${PLAN_GUARD_NO_CHANGES:-false}" = "true" ]; then
  changes=$(jq '[.resource_changes[]? | select(.change.actions != ["no-op"] and .change.actions != ["read"])] | length' "$json")
  if [ "$changes" -gt 0 ]; then
    echo "::error title=Plan has changes::${name}: ${changes} resource change(s) on a Dependabot PR. Review the plan before merging."
    exit 1
  fi
  echo "${name}: no changes"
fi
