locals {
  labels = {
    project    = "talos-cloud"
    env        = "demo"
    managed_by = "opentofu"
  }
}

provider "hcloud" {}

resource "hcloud_ssh_key" "this" {
  name       = var.cluster_name
  public_key = trimspace(var.ssh_public_key)
  labels     = local.labels
}

# A primary IP is reserved before the server so DNS, the kubeconfig and the
# k3s TLS SAN can refer to an address known before the server exists.
resource "hcloud_primary_ip" "this" {
  name     = var.cluster_name
  type     = "ipv4"
  location = var.location
  labels   = local.labels
}

resource "hcloud_firewall" "this" {
  name   = var.cluster_name
  labels = local.labels

  rule {
    direction   = "in"
    protocol    = "tcp"
    port        = "22"
    source_ips  = var.operator_cidrs
    description = "SSH from the operator"
  }

  rule {
    direction   = "in"
    protocol    = "tcp"
    port        = "6443"
    source_ips  = var.operator_cidrs
    description = "k3s API from the operator"
  }

  rule {
    direction   = "in"
    protocol    = "tcp"
    port        = "80"
    source_ips  = ["0.0.0.0/0", "::/0"]
    description = "HTTP"
  }

  rule {
    direction   = "in"
    protocol    = "tcp"
    port        = "443"
    source_ips  = ["0.0.0.0/0", "::/0"]
    description = "HTTPS"
  }

  rule {
    direction   = "in"
    protocol    = "icmp"
    source_ips  = ["0.0.0.0/0", "::/0"]
    description = "ICMP"
  }
}

resource "hcloud_server" "this" {
  name         = var.cluster_name
  image        = var.image
  server_type  = var.server_type
  location     = var.location
  ssh_keys     = [hcloud_ssh_key.this.id]
  firewall_ids = [hcloud_firewall.this.id]
  labels       = local.labels

  public_net {
    ipv4_enabled = true
    ipv4         = hcloud_primary_ip.this.id
    ipv6_enabled = false
  }

  # Ephemeral demo: no automated backups and no delete protection, so
  # `make demo-down` tears everything down cleanly.
  backups            = false
  delete_protection  = false
  rebuild_protection = false

  user_data = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    k3s_channel = var.k3s_channel
    tls_san     = hcloud_primary_ip.this.ip_address
  })

  lifecycle {
    ignore_changes = [user_data]
  }
}

data "hcloud_zone" "this" {
  name = var.domain
}

data "hcloud_zone_rrsets" "all" {
  zone = data.hcloud_zone.this.name
}

locals {
  # An hcloud_zone_rrset owns the whole record set, so creating one silently
  # replaces existing @ / * A records. Refuse instead of clobbering the zone.
  conflicting_a_rrsets = [
    for r in data.hcloud_zone_rrsets.all.rrsets : r.name
    if contains(["@", "*"], r.name) && r.type == "A" && length([
      for rec in r.records : rec.value if rec.value != hcloud_primary_ip.this.ip_address
    ]) > 0
  ]
}

resource "hcloud_zone_rrset" "apex" {
  zone    = data.hcloud_zone.this.name
  name    = "@"
  type    = "A"
  records = [{ value = hcloud_primary_ip.this.ip_address }]

  lifecycle {
    precondition {
      condition     = length(local.conflicting_a_rrsets) == 0
      error_message = "Refusing to overwrite existing A records for @ or * in ${var.domain}: ${join(", ", local.conflicting_a_rrsets)}"
    }
  }
}

# One wildcard covers the fixed hosts (auth, git, ...) and every per-user site.
resource "hcloud_zone_rrset" "wildcard" {
  zone    = data.hcloud_zone.this.name
  name    = "*"
  type    = "A"
  records = [{ value = hcloud_primary_ip.this.ip_address }]

  lifecycle {
    precondition {
      condition     = length(local.conflicting_a_rrsets) == 0
      error_message = "Refusing to overwrite existing A records for @ or * in ${var.domain}: ${join(", ", local.conflicting_a_rrsets)}"
    }
  }
}

resource "terraform_data" "kubeconfig" {
  triggers_replace = [hcloud_server.this.id]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    # Paths and addresses travel as environment values, never spliced into the
    # command text, so a quote in a configured path cannot run shell syntax.
    environment = {
      KUBECONFIG_PATH      = var.kubeconfig_path
      SSH_PRIVATE_KEY_PATH = var.ssh_private_key_path
      SERVER_IP            = hcloud_primary_ip.this.ip_address
      KNOWN_HOSTS          = "${var.kubeconfig_path}.known_hosts"
    }
    command = <<-EOT
      set -euo pipefail
      umask 077
      mkdir -p "$(dirname "$KUBECONFIG_PATH")"
      tmp="$(mktemp)"
      trap 'rm -f "$${tmp}"' EXIT
      for attempt in $(seq 1 60); do
        if scp -q -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$KNOWN_HOSTS" \
            -i "$SSH_PRIVATE_KEY_PATH" \
            "root@$SERVER_IP:/etc/rancher/k3s/k3s.yaml" "$${tmp}" 2>/dev/null; then
          break
        fi
        if [ "$${attempt}" -eq 60 ]; then
          printf 'ERROR: k3s kubeconfig did not appear on the server in time\n' >&2
          exit 1
        fi
        sleep 5
      done
      sed -E "s#https://127\.0\.0\.1:6443#https://$SERVER_IP:6443#" \
        "$${tmp}" > "$KUBECONFIG_PATH"
      chmod 600 "$KUBECONFIG_PATH"
    EOT
  }

  depends_on = [hcloud_server.this]
}
