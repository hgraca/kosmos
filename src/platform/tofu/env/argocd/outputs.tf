output "argocd_namespace" {
  description = "Namespace Argo CD runs in."
  value       = local.argocd_namespace
}

output "root_application" {
  description = "Name of the app-of-apps root Application."
  value       = "talos-cloud-${var.environment}-root"
}
