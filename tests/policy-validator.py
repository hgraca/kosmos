#!/usr/bin/env python3

import os
import sys
import yaml


def error(msg):
    print(f"POLICY VIOLATION: {msg}")
    sys.exit(1)


def load_yaml(path):
    with open(path, "r") as f:
        return yaml.safe_load(f)


def validate_images(compose, policy):
    services = compose.get("services", {})
    forbid_tags = policy["images"]["forbid_tags"]

    for name, svc in services.items():
        image = svc.get("image")
        if not image:
            continue

        if ":" not in image:
            error(f"{name} must use fixed image tag")

        tag = image.split(":")[-1]
        if tag in forbid_tags:
            error(f"{name} uses forbidden tag '{tag}'")


def validate_ports(compose, policy):
    services = compose.get("services", {})
    ingress_rule = policy["services"]["ingress"]
    allowed = ingress_rule["only_service_with_published_ports"]
    forbidden = ingress_rule["forbid_published_ports_for"]

    for name, svc in services.items():
        ports = svc.get("ports")
        if not ports:
            continue

        if name != allowed:
            error(f"{name} exposes ports but only '{allowed}' may do so")

        if name in forbidden:
            error(f"{name} must not expose ports")


def validate_restart_policy(compose, policy):
    if not policy["services"]["require_restart_policy"]:
        return

    for name, svc in compose.get("services", {}).items():
        if "restart" not in svc:
            error(f"{name} missing restart policy")


def validate_healthcheck(compose, policy):
    if not policy["services"]["require_healthcheck"]:
        return

    for name, svc in compose.get("services", {}).items():
        if "healthcheck" not in svc:
            error(f"{name} missing healthcheck")

        test = svc.get("healthcheck", {}).get("test")
        if not test:
            error(f"{name} healthcheck missing test")

        cmd = " ".join(test) if isinstance(test, list) else str(test)
        for var in ("$POSTGRES_USER", "$REDIS_PASSWORD"):
            if var in cmd:
                error(f"{name} healthcheck uses non-expanded {var}")


def validate_resource_limits(compose, policy):
    if not policy["services"]["require_resource_limits"]:
        return

    for name, svc in compose.get("services", {}).items():
        deploy = svc.get("deploy", {})
        resources = deploy.get("resources", {})
        limits = resources.get("limits")
        if not limits:
            error(f"{name} missing resource limits")


def validate_privileged(compose, policy):
    if not policy["services"]["forbid_privileged"]:
        return

    for name, svc in compose.get("services", {}).items():
        if svc.get("privileged"):
            error(f"{name} is privileged")


def validate_host_network(compose, policy):
    if not policy["services"]["forbid_host_network"]:
        return

    for name, svc in compose.get("services", {}).items():
        if svc.get("network_mode") == "host":
            error(f"{name} uses host network mode")


def validate_networks(compose, policy):
    defined_networks = set(compose.get("networks", {}).keys())
    required = set(policy["network"]["required_networks"])

    missing = required - defined_networks
    if missing:
        error(f"Missing required networks: {missing}")

    segmentation = policy["network"]["segmentation_rules"]
    services = compose.get("services", {})

    for name, rules in segmentation.items():
        svc = services.get(name)
        if not svc:
            continue

        svc_networks = set(svc.get("networks", []))

        for must in rules.get("must_connect", []):
            if must not in svc_networks:
                error(f"{name} must connect to {must}")

        for forbidden in rules.get("must_not_connect", []):
            if forbidden in svc_networks:
                error(f"{name} must NOT connect to {forbidden}")

        if policy["network"]["forbid_service_connected_to_all_networks"]:
            if svc_networks == defined_networks:
                error(f"{name} connected to all networks (violates zero-trust)")


def validate_volumes(compose, policy):
    if not policy["volumes"]["require_named_volumes"]:
        return

    defined = set(compose.get("volumes", {}).keys())

    for name, svc in compose.get("services", {}).items():
        volumes = svc.get("volumes", [])
        for v in volumes:
            if isinstance(v, str):
                src = v.split(":")[0]
                if src not in defined:
                    error(f"{name} uses anonymous or undefined volume {src}")


def validate_secrets(compose, policy):
    if not policy["security"]["require_secrets_externalized"]:
        return

    for name, svc in compose.get("services", {}).items():
        env = svc.get("environment", {})
        if isinstance(env, list):
            continue

        for key, value in env.items():
            if value is None:
                continue
            if isinstance(value, str) and value.strip() == "":
                error(f"{name} has empty value for {key}")

            if isinstance(value, str) and "${" not in value:
                lowered = key.lower()
                if any(tok in lowered for tok in ["password", "secret", "key", "token"]):
                    error(f"{name} hardcodes secret in {key}")


def main():
    compose_path = os.path.join(os.path.dirname(__file__), "..", ".infra", "docker-compose.yml")
    compose = load_yaml(compose_path)
    policy_path = os.path.join(os.path.dirname(__file__), "policy.yaml")
    policy = load_yaml(policy_path)

    validate_images(compose, policy)
    validate_ports(compose, policy)
    validate_restart_policy(compose, policy)
    validate_healthcheck(compose, policy)
    validate_resource_limits(compose, policy)
    validate_privileged(compose, policy)
    validate_host_network(compose, policy)
    validate_networks(compose, policy)
    validate_volumes(compose, policy)
    validate_secrets(compose, policy)

    print("Policy validation passed.")


if __name__ == "__main__":
    main()
