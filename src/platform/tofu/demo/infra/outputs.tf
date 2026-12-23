output "server_ipv4" {
  description = "Public IPv4 address of the demo server."
  value       = hcloud_primary_ip.this.ip_address
}

output "domain" {
  description = "Domain the demo serves on."
  value       = var.domain
}

output "issuer_url" {
  description = "Keycloak issuer URL for this deployment."
  value       = "https://auth.${var.domain}/realms/talos-cloud"
}

output "kubeconfig_path" {
  description = "Where the fetched kubeconfig was written."
  value       = var.kubeconfig_path
}
