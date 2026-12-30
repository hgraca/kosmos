locals {
  # One root for every remote environment; its shape is decided here, so a new
  # environment is a row in this table, not a second copy of the files.
  profiles = {
    demo = {
      server_type       = "cpx32"
      backups           = false
      delete_protection = false
      mail              = false
      volume            = false
      dns_records       = ["demo", "*.demo"]
      txt_rrsets        = {}
    }
    staging = {
      server_type       = "cpx32"
      backups           = true
      delete_protection = true
      mail              = true
      volume            = true
      dns_records       = ["stg", "*.stg", "mail.stg"]
      txt_rrsets = {
        stg = ["v=spf1 mx -all"]
      }
    }
    prod = {
      server_type       = "cpx42"
      backups           = true
      delete_protection = true
      mail              = true
      volume            = true
      dns_records       = ["@", "*", "mail"]
      txt_rrsets = {
        "@" = [
          "v=spf1 mx -all",
          "google-site-verification=ig8aJbzle_qyMCqPhn9pz86FcSaqa59_8oXyfac9CWY",
        ]
      }
    }
  }
  profile = local.profiles[var.environment]
  # The profile's protection holds unless an explicit purge lifts it; a
  # protected server refuses its own destroy, so the purge script clears this
  # first and destroys in the same run.
  protect = local.profile.delete_protection && var.delete_protection
  labels = {
    project    = "talos-cloud"
    env        = var.environment
    managed_by = "opentofu"
  }
}

provider "hcloud" {}

resource "hcloud_ssh_key" "this" {
  name       = var.cluster_name != "" ? var.cluster_name : "talos-cloud-${var.environment}"
  public_key = trimspace(var.ssh_public_key)
  labels     = local.labels
}

# A primary IP is reserved before the server so DNS, the kubeconfig and the
# k3s TLS SAN can refer to an address known before the server exists.
resource "hcloud_primary_ip" "this" {
  name     = var.cluster_name != "" ? var.cluster_name : "talos-cloud-${var.environment}"
  type     = "ipv4"
  location = var.location
  labels   = local.labels
}

resource "hcloud_firewall" "this" {
  name   = var.cluster_name != "" ? var.cluster_name : "talos-cloud-${var.environment}"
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

  dynamic "rule" {
    for_each = local.profile.mail ? toset(["25", "465", "993", "995"]) : toset([])
    content {
      direction   = "in"
      protocol    = "tcp"
      port        = rule.value
      source_ips  = ["0.0.0.0/0", "::/0"]
      description = "Mail (${rule.value})"
    }
  }

  rule {
    direction   = "in"
    protocol    = "icmp"
    source_ips  = ["0.0.0.0/0", "::/0"]
    description = "ICMP"
  }
}

# The data directory lives on a volume, so `make rebuild-<env>` can replace the
# server without losing a member's data; `purge-<env>` deletes the volume too.
resource "hcloud_volume" "storage" {
  count             = local.profile.volume ? 1 : 0
  name              = "${var.cluster_name != "" ? var.cluster_name : "talos-cloud-${var.environment}"}-storage"
  size              = var.volume_size
  location          = var.location
  labels            = local.labels
  delete_protection = local.protect
}

# Attached by its own resource so the server can read the volume's id into its
# cloud-init without a dependency cycle; cloud-init waits for the device.
resource "hcloud_volume_attachment" "storage" {
  count     = local.profile.volume ? 1 : 0
  volume_id = hcloud_volume.storage[0].id
  server_id = hcloud_server.this.id
  automount = false
}

resource "hcloud_server" "this" {
  name         = var.cluster_name != "" ? var.cluster_name : "talos-cloud-${var.environment}"
  image        = var.image
  server_type  = var.server_type != "" ? var.server_type : local.profile.server_type
  location     = var.location
  ssh_keys     = [hcloud_ssh_key.this.id]
  firewall_ids = [hcloud_firewall.this.id]
  labels       = local.labels

  public_net {
    ipv4_enabled = true
    ipv4         = hcloud_primary_ip.this.id
    ipv6_enabled = false
  }

  backups            = local.profile.backups
  delete_protection  = local.protect
  rebuild_protection = local.protect

  user_data = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    k3s_channel = var.k3s_channel
    tls_san     = hcloud_primary_ip.this.ip_address
    volume_id   = local.profile.volume ? hcloud_volume.storage[0].id : ""
  })
}

data "hcloud_zone" "this" {
  name = var.domain
}

data "hcloud_zone_rrsets" "all" {
  zone = data.hcloud_zone.this.name
}

locals {
  # An hcloud_zone_rrset owns the whole record set, so creating one silently
  # replaces existing A records. Refuse instead of clobbering the zone.
  conflicting_a_rrsets = [
    for r in data.hcloud_zone_rrsets.all.rrsets : r.name
    if contains(local.profile.dns_records, r.name) && r.type == "A" && length([
      for rec in r.records : rec.value if rec.value != hcloud_primary_ip.this.ip_address
    ]) > 0
  ]

  # Same for the TXT sets: refuse to replace one that carries a record this
  # table does not list. The provider formats the values as the API stores them.
  conflicting_txt_rrsets = [
    for r in data.hcloud_zone_rrsets.all.rrsets : r.name
    if r.type == "TXT" && contains(keys(local.profile.txt_rrsets), r.name) && length([
      for rec in r.records : rec.value
      if !contains([for v in local.profile.txt_rrsets[r.name] : provider::hcloud::txt_record(v)], rec.value)
    ]) > 0
  ]
}

# The environment's own records in the shared zone: `demo` and `*.demo` for the
# demo, `stg` and `*.stg` for staging, the apex and `*` for production.
resource "hcloud_zone_rrset" "records" {
  for_each = toset(local.profile.dns_records)

  zone    = data.hcloud_zone.this.name
  name    = each.value
  type    = "A"
  records = [{ value = hcloud_primary_ip.this.ip_address }]

  lifecycle {
    precondition {
      condition     = length(local.conflicting_a_rrsets) == 0
      error_message = "Refusing to overwrite existing A records for ${join(", ", local.profile.dns_records)} in ${var.domain}: ${join(", ", local.conflicting_a_rrsets)}"
    }
  }
}

# The mail domains' TXT record sets: the sender policy (SPF), which Inbuxa
# no longer publishes — one owner per rrset — and, in production, the Google
# Postmaster domain verification.
resource "hcloud_zone_rrset" "txt" {
  for_each = local.profile.txt_rrsets

  zone = data.hcloud_zone.this.name
  name = each.key
  type = "TXT"
  # Sets keep their TTL only when it is set here;
  # unset resets them to the zone default (7200).
  ttl     = 300
  records = [for value in each.value : { value = provider::hcloud::txt_record(value) }]

  lifecycle {
    precondition {
      condition     = length(local.conflicting_txt_rrsets) == 0
      error_message = "Refusing to overwrite existing TXT records in ${var.domain}: ${join(", ", local.conflicting_txt_rrsets)}"
    }
  }
}

# The sets already exist where a mail server was seeded: Inbuxa published
# them, and create refuses an existing rrset. Adopt what is there; a fresh
# environment has none and the resource creates it.
import {
  for_each = {
    for r in data.hcloud_zone_rrsets.all.rrsets : r.name => r
    if r.type == "TXT" && contains(keys(local.profile.txt_rrsets), r.name)
  }
  to = hcloud_zone_rrset.txt[each.key]
  id = "${data.hcloud_zone.this.name}/${each.key}/TXT"
}

# The mail host's reverse DNS: outbound mail is judged by it, so the address
# mail leaves from resolves to the MX host the environment's SPF names.
resource "hcloud_rdns" "mail" {
  count = local.profile.mail ? 1 : 0

  primary_ip_id = hcloud_primary_ip.this.id
  ip_address    = hcloud_primary_ip.this.ip_address
  dns_ptr       = "mail.${var.public_domain}"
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
      # cloud-init waits up to 30 minutes for the data volume before k3s
      # installs, so this wait must outlast it: 420 attempts of 5s is 35 min.
      for attempt in $(seq 1 420); do
        if scp -q -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$KNOWN_HOSTS" \
            -i "$SSH_PRIVATE_KEY_PATH" \
            "root@$SERVER_IP:/etc/rancher/k3s/k3s.yaml" "$${tmp}" 2>/dev/null; then
          break
        fi
        if [ "$${attempt}" -eq 420 ]; then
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

  depends_on = [hcloud_server.this, hcloud_volume_attachment.storage]
}
