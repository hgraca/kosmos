variable "environment" {
  description = "The environment this root provisions: demo, staging or prod."
  type        = string

  validation {
    condition     = contains(["demo", "staging", "prod"], var.environment)
    error_message = "environment must be demo, staging or prod."
  }
}

variable "domain" {
  description = "The Hetzner Cloud DNS zone holding the environment's records (talos-cloud.eu)."
  type        = string
  default     = "talos-cloud.eu"
}

variable "platform_name" {
  description = "The platform's name: the realm and the declared logins derive from it."
  type        = string
  default     = "talos-cloud"
}

variable "public_domain" {
  description = "Domain the environment serves on (src/scripts/env-domain.sh)."
  type        = string
  default     = "talos-cloud.eu"
}

variable "cluster_name" {
  description = "Name prefix for the server, firewall, SSH key and primary IP; derived from the environment when empty."
  type        = string
  default     = ""
}

variable "server_type" {
  description = "Hetzner Cloud server type; empty takes the environment's profile (demo cpx32, staging cpx32, prod cpx42)."
  type        = string
  default     = ""
}

variable "volume_size" {
  description = "Size in GB of the storage volume the environment keeps its data on."
  type        = number
  default     = 50
}

variable "delete_protection" {
  description = "Keep the environment's delete protection on; a purge sets this false so the destroy can remove the server and its volume."
  type        = bool
  default     = true
}

variable "location" {
  description = "Hetzner Cloud location (EU)."
  type        = string
  default     = "nbg1"
}

variable "image" {
  description = "Server image; must be cloud-init enabled."
  type        = string
  default     = "debian-12"
}

variable "k3s_channel" {
  description = "k3s install channel (for example stable or a pinned v1.31)."
  type        = string
  default     = "stable"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.+_-]*$", var.k3s_channel))
    error_message = "k3s_channel must be a channel or version tag (letters, digits, . + _ - only)."
  }
}

variable "ssh_public_key" {
  description = "SSH public key content installed on the server; empty only on destroy."
  type        = string
  default     = ""
}

variable "ssh_private_key_path" {
  description = "Path to the matching private key, used to fetch the kubeconfig; empty only on destroy."
  type        = string
  default     = ""
}

variable "operator_cidrs" {
  description = "Source CIDRs allowed to reach SSH (22) and the k3s API (6443)."
  type        = list(string)

  validation {
    condition     = length(var.operator_cidrs) > 0
    error_message = "At least one operator CIDR is required: SSH and the k3s API are never opened to the world."
  }
}

variable "kubeconfig_path" {
  description = "Absolute path the fetched kubeconfig is written to."
  type        = string
}
