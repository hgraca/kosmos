variable "domain" {
  description = "The Hetzner Cloud DNS zone holding the environment's records (talos-cloud.eu)."
  type        = string
  default     = "talos-cloud.eu"
}

variable "dns_record_names" {
  description = "The A record set names this environment owns in the shared zone; the demo owns demo and *.demo, leaving @ and * to production."
  type        = list(string)
  default     = ["demo", "*.demo"]

  validation {
    condition     = length(var.dns_record_names) > 0
    error_message = "At least one DNS record name is required."
  }
}

variable "cluster_name" {
  description = "Name prefix for the server, firewall, SSH key and primary IP."
  type        = string
  default     = "talos-cloud-demo"
}

variable "server_type" {
  description = "Hetzner Cloud server type; cpx32 (4 vCPU / 8 GB) is the box, because the CX line is out of stock."
  type        = string
  default     = "cpx32"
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
