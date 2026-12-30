terraform {
  required_version = ">= 1.10.0"

  required_providers {
    # Kept so OpenTofu can read the state holding the removed helm_release.
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.0"
    }
    kubectl = {
      source  = "alekc/kubectl"
      version = "~> 2.0"
    }
  }
}
