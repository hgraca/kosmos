variable "environment" {
  description = "The environment this root bootstraps: demo, staging or prod."
  type        = string

  validation {
    condition     = contains(["demo", "staging", "prod"], var.environment)
    error_message = "environment must be demo, staging or prod."
  }
}

variable "kubeconfig_path" {
  description = "Absolute path to the kubeconfig the infra root fetched."
  type        = string
}

variable "hetzner_dns_token" {
  description = "Dedicated Hetzner DNS credential Traefik's ACME DNS-01 challenge reads."
  type        = string
  sensitive   = true
}

variable "repo_url" {
  description = "Git repository Argo CD reconciles from; the env-up script passes the checkout's origin URL."
  type        = string
}

variable "repo_token" {
  description = "Token Argo CD uses to read the repository (read-only PAT)."
  type        = string
  sensitive   = true
}

variable "revision" {
  description = "Revision (branch or tag) the root application tracks."
  type        = string
  default     = "main"
}

variable "apps_path" {
  description = "Path in the repository holding the app-of-apps Applications; empty takes gitops/<environment>/apps."
  type        = string
  default     = ""
}

variable "argo_cd_chart_version" {
  description = "Pinned argo-cd Helm chart version."
  type        = string
  default     = "10.20.12"
}
