variable "environment" {
  description = "The environment the buckets belong to: staging or prod (the demo keeps its data in-cluster)."
  type        = string

  validation {
    condition     = contains(["staging", "prod"], var.environment)
    error_message = "environment must be staging or prod: only those keep platform buckets on Hetzner Object Storage."
  }
}

variable "s3_endpoint" {
  description = "Hetzner Object Storage endpoint for the location (for example nbg1.your-objectstorage.com)."
  type        = string
  default     = "nbg1.your-objectstorage.com"
}

variable "s3_region" {
  description = "Hetzner Object Storage region name matching the endpoint (for example nbg1)."
  type        = string
  default     = "nbg1"
}

variable "s3_access_key" {
  description = "Hetzner Console-created S3 access key for the environment's project (TALOS_CLOUD_<ENV>_S3_ACCESS_KEY)."
  type        = string
  sensitive   = true
}

variable "s3_secret_key" {
  description = "Hetzner Console-created S3 secret key for the environment's project (TALOS_CLOUD_<ENV>_S3_SECRET_KEY)."
  type        = string
  sensitive   = true
}
