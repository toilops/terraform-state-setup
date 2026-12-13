terraform {
  # 1.9 for input validations that reference other variables. The S3 backend's
  # native locking (use_lockfile), which this bucket is built for, needs 1.11
  # in the configuration that stores its state here.
  required_version = ">= 1.9"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0"
    }
  }
}
