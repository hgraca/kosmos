output "inbuxa_blobs_bucket" {
  description = "Bucket holding inbuxa's message blobs and files."
  value       = minio_s3_bucket.this["inbuxa-blobs"].bucket
}

output "backups_bucket" {
  description = "Bucket holding the environment's backups."
  value       = minio_s3_bucket.this["backups"].bucket
}
