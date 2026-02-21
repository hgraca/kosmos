package kosmos

# Policy mirrors the existing python validator checks.

# -----------------------------
# Helpers
# -----------------------------

services := input.services

network_names := {name | input.networks[name]}

service_networks(name) = nets {
  svc := services[name]
  is_array(svc.networks)
  nets := {n | n := svc.networks[_]}
}

service_networks(name) = nets {
  svc := services[name]
  is_object(svc.networks)
  nets := {n | svc.networks[n]}
}

has_ports(name) {
  svc := services[name]
  ports := svc.ports
  count(ports) > 0
}

image_tag(image) = tag {
  not contains(image, "@")
  parts := split(image, ":")
  count(parts) > 1
  tag := parts[count(parts) - 1]
}

uses_latest_tag(name) {
  svc := services[name]
  image := svc.image
  image_tag(image) == "latest"
}

missing_fixed_tag(name) {
  svc := services[name]
  image := svc.image
  not contains(image, ":")
  not contains(image, "@")
}

is_postgres_service(name) {
  svc := services[name]
  startswith(svc.image, "postgres:")
}

is_redis_service(name) {
  svc := services[name]
  startswith(svc.image, "redis:")
}

volume_defined(name) {
  input.volumes[name]
}

volume_source(vol) = src {
  is_string(vol)
  parts := split(vol, ":")
  src := parts[0]
}

volume_is_anonymous(vol) {
  is_string(vol)
  parts := split(vol, ":")
  count(parts) == 1
  not volume_defined(parts[0])
}

volume_undefined_named(vol) {
  is_string(vol)
  parts := split(vol, ":")
  count(parts) > 1
  not volume_defined(parts[0])
}

volume_is_undefined_long(vol) {
  is_object(vol)
  vol.type == "volume"
  not volume_defined(vol.source)
}

# -----------------------------
# Deny rules
# -----------------------------

deny[msg] {
  name := key
  input.services[key]
  missing_fixed_tag(name)
  msg := sprintf("%s must use fixed image tag", [name])
}

deny[msg] {
  name := key
  input.services[key]
  uses_latest_tag(name)
  msg := sprintf("%s uses forbidden tag 'latest'", [name])
}

deny[msg] {
  name := key
  input.services[key]
  has_ports(name)
  name != "traefik"
  msg := sprintf("%s exposes ports but only 'traefik' may do so", [name])
}

deny[msg] {
  name := key
  input.services[key]
  has_ports(name)
  is_postgres_service(name)
  msg := sprintf("%s must not expose ports", [name])
}

deny[msg] {
  name := key
  input.services[key]
  has_ports(name)
  is_redis_service(name)
  msg := sprintf("%s must not expose ports", [name])
}

deny[msg] {
  name := key
  input.services[key]
  not services[name].restart
  msg := sprintf("%s missing restart policy", [name])
}

deny[msg] {
  name := key
  input.services[key]
  not services[name].healthcheck
  msg := sprintf("%s missing healthcheck", [name])
}

deny[msg] {
  name := key
  input.services[key]
  not services[name].deploy.resources.limits
  msg := sprintf("%s missing resource limits", [name])
}

deny[msg] {
  name := key
  input.services[key]
  services[name].privileged == true
  msg := sprintf("%s is privileged", [name])
}

deny[msg] {
  name := key
  input.services[key]
  services[name].network_mode == "host"
  msg := sprintf("%s uses host network mode", [name])
}

deny[msg] {
  missing := {n | n := {"proxy_net", "app_net", "data_net"}[_]; not input.networks[n]}
  count(missing) > 0
  msg := sprintf("Missing required networks: %v", [missing])
}

# Segmentation: map policy names to current service names
segment_name(name) = svc_name {
  name == "traefik"
  svc_name := "traefik"
}
segment_name(name) = svc_name {
  name == "postgres"
  svc_name := "db"
}
segment_name(name) = svc_name {
  name == "redis"
  svc_name := "cache"
}
segment_name(name) = svc_name {
  name == "nextcloud"
  svc_name := "app"
}
segment_name(name) = svc_name {
  name == "authentik"
  svc_name := "authentik"
}

segmentation_rules := {
  "traefik": {"must": {"proxy_net", "app_net"}, "must_not": {"data_net"}},
  "postgres": {"must": {"data_net"}, "must_not": {"proxy_net"}},
  "redis": {"must": {"data_net"}, "must_not": {"proxy_net"}},
  "nextcloud": {"must": {"app_net", "data_net"}, "must_not": {}},
  "authentik": {"must": {"app_net"}, "must_not": {}}
}

deny[msg] {
  rule_name := rule
  segmentation_rules[rule]
  svc_key := segment_name(rule_name)
  services[svc_key]
  nets := service_networks(svc_key)
  must := segmentation_rules[rule_name].must
  missing := must - nets
  count(missing) > 0
  msg := sprintf("%s must connect to %v", [svc_key, missing])
}

deny[msg] {
  rule_name := rule
  segmentation_rules[rule]
  svc_key := segment_name(rule_name)
  services[svc_key]
  nets := service_networks(svc_key)
  forbidden := segmentation_rules[rule_name].must_not
  overlap := nets & forbidden
  count(overlap) > 0
  msg := sprintf("%s must NOT connect to %v", [svc_key, overlap])
}

deny[msg] {
  name := key
  input.services[key]
  nets := service_networks(name)
  nets == network_names
  msg := sprintf("%s connected to all networks (violates zero-trust)", [name])
}

deny[msg] {
  name := key
  input.services[key]
  vols := services[name].volumes
  vol := vols[_]
  volume_is_anonymous(vol)
  msg := sprintf("%s uses anonymous volume", [name])
}

deny[msg] {
  name := key
  input.services[key]
  vols := services[name].volumes
  vol := vols[_]
  volume_undefined_named(vol)
  msg := sprintf("%s uses undefined volume %s", [name, volume_source(vol)])
}

deny[msg] {
  name := key
  input.services[key]
  vols := services[name].volumes
  vol := vols[_]
  volume_is_undefined_long(vol)
  msg := sprintf("%s uses undefined volume %s", [name, vol.source])
}
