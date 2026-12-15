# State lives in the R2 bucket doks-runners-terraform-state, which holds only this repository's two roots. The state holds the cluster's kubeconfig,
# so the bucket and its R2 token aren't shared with another repository. The endpoint comes from AWS_ENDPOINT_URL_S3 and
# the R2 token from AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY. use_lockfile takes the state lock with a conditional
# write to <key>.tflock.
terraform {
  backend "s3" {
    bucket       = "doks-runners-terraform-state"
    key          = "cluster/terraform.tfstate"
    region       = "auto"
    use_lockfile = true

    # R2 is S3-compatible but not AWS: skip the AWS-only checks.
    use_path_style              = true
    skip_credentials_validation = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
    skip_s3_checksum            = true
  }
}
