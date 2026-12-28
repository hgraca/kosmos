output "server_ipv4" {
  description = "Public IPv4 address of the environment's server."
  value       = hcloud_primary_ip.this.ip_address
}

output "server_id" {
  description = "Hetzner Cloud id of the environment's server."
  value       = hcloud_server.this.id
}

output "domain" {
  description = "Domain the environment serves on."
  value       = var.public_domain
}

output "issuer_url" {
  description = "Keycloak issuer URL for this deployment."
  value       = "https://auth.${var.public_domain}/realms/${var.platform_name}"
}

output "kubeconfig_path" {
  description = "Where the fetched kubeconfig was written."
  value       = var.kubeconfig_path
}
