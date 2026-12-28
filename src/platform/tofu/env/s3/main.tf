# Hetzner Object Storage buckets for the environments that keep platform data
# outside the cluster (staging and prod). Hetzner has no Cloud API for Object
# Storage, so the buckets are created through its S3 API with the MinIO
# provider; the access key pair comes from the Hetzner Console
# (TALOS_CLOUD_<ENV>_S3_ACCESS_KEY / _S3_SECRET_KEY) and is never in state.
#
# Every bucket is force_destroy: `make purge-<env>` wipes the environment's
# data, and the objects in these buckets go with it. Member buckets (the
# `<uuid>-<label>` namespace the S3 gateway mints) are created at runtime by the
# gateway, not here; this root owns the platform's own buckets.

provider "minio" {
  minio_server        = var.s3_endpoint
  minio_region        = var.s3_region
  minio_user          = var.s3_access_key
  minio_password      = var.s3_secret_key
  minio_ssl           = true
  skip_bucket_tagging = true
  s3_compat_mode      = true
}

locals {
  prefix = "talos-cloud-${var.environment}"
  buckets = {
    # Inbuxa stores message bodies, attachments and files as blobs in its own
    # bucket; metadata stays in the shared PostgreSQL.
    inbuxa-blobs = "${local.prefix}-inbuxa-blobs"
    # Backup destination for the environment's own exports.
    backups = "${local.prefix}-backups"
  }
}

resource "minio_s3_bucket" "this" {
  for_each = local.buckets

  bucket        = each.value
  acl           = "private"
  force_destroy = true
}
