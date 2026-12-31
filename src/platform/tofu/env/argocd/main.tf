locals {
  argocd_namespace = "argocd"
  # The app module's bootstrap HelmChart CR, relative to this module. The
  # release it names (`argo-cd`) is the one the GitOps overlay later reconciles.
  argocd_chart_manifest = "${path.module}/../../../../../src/apps/argocd/k8s/helmchart.yaml"
  repo_root             = "${path.module}/../../../../.."
}

provider "helm" {
  kubernetes {
    config_path = var.kubeconfig_path
  }
}

provider "kubernetes" {
  config_path = var.kubeconfig_path
}

provider "kubectl" {
  config_path = var.kubeconfig_path
}

# The helm provider used to install Argo CD directly. The app module's
# HelmChart CR in kube-system does that now (k3s's own HelmController), so the
# release is left installed and only the tofu ownership of it is dropped.
removed {
  from = helm_release.argo_cd

  lifecycle {
    destroy = false
  }
}

# Argo CD is installed once here from src/apps/argocd/k8s/helmchart.yaml, the
# same HelmChart CR the GitOps overlay carries. On a fresh environment the CR
# does not exist yet, so it is applied and k3s's HelmController installs the
# release; on an existing one the overlay already owns the CR and this is a
# no-op. Nothing tracks the CR in tofu state afterwards — Argo CD manages
# itself from the overlay.
resource "terraform_data" "argocd_bootstrap" {
  # A rebuilt server brings a new kubeconfig; replacing this resource reruns
  # the bootstrap against the fresh cluster.
  triggers_replace = sha256(try(file(var.kubeconfig_path), ""))

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      kubectl --kubeconfig "$KUBECONFIG_PATH" create namespace ${local.argocd_namespace} --dry-run=client -o yaml | kubectl --kubeconfig "$KUBECONFIG_PATH" apply -f -
      if ! kubectl --kubeconfig "$KUBECONFIG_PATH" -n kube-system get helmchart.helm.cattle.io argo-cd >/dev/null 2>&1 &&
        ! kubectl --kubeconfig "$KUBECONFIG_PATH" -n ${local.argocd_namespace} get deployment argo-cd-server >/dev/null 2>&1; then
        kubectl --kubeconfig "$KUBECONFIG_PATH" apply -f "$CHART_MANIFEST"
      fi
      for _ in $(seq 1 120); do
        kubectl --kubeconfig "$KUBECONFIG_PATH" get crd applications.argoproj.io >/dev/null 2>&1 && break
        sleep 2
      done
      kubectl --kubeconfig "$KUBECONFIG_PATH" -n ${local.argocd_namespace} rollout status deployment/argo-cd-server --timeout=300s
    EOT
    environment = {
      KUBECONFIG_PATH = var.kubeconfig_path
      CHART_MANIFEST  = local.argocd_chart_manifest
    }
  }
}

# The egress fence runs before the repository Secret and the root resources,
# on every apply: a replaced chart must never hand a credential to a
# repo-server running without the policy.
resource "terraform_data" "argocd_fence" {
  triggers_replace = timestamp()

  depends_on = [terraform_data.argocd_bootstrap]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      fence_node="$(
        TALOS_CLOUD_ENV="$TALOS_CLOUD_ENV" bash -c '. "$1/src/scripts/env-common.sh" && env_node_cidr' _ "$REPO_ROOT"
      )" || { echo "ERROR: cannot read the node address from the cloud-init template" >&2; exit 1; }
      TALOS_CLOUD_NODE_CIDR="$fence_node" \
        TALOS_CLOUD_EDGE_CIDR="$fence_node" \
        TALOS_CLOUD_TRAEFIK_NAMESPACE=traefik \
        KUBECONFIG_PATH="$KUBECONFIG_PATH" \
        "$REPO_ROOT/src/apps/argocd/scripts/apply-bootstrap-fence.sh"
    EOT
    environment = {
      KUBECONFIG_PATH = var.kubeconfig_path
      REPO_ROOT       = local.repo_root
      TALOS_CLOUD_ENV = var.environment
    }
  }
}

# Traefik's ACME DNS-01 challenge reads its dedicated DNS token from this
# secret; the provisioning token never reaches the cluster.
resource "kubernetes_namespace" "traefik" {
  metadata {
    name = "traefik"
  }
}

resource "kubernetes_secret" "traefik_hetzner_dns" {
  metadata {
    name      = "traefik-hetzner-dns"
    namespace = kubernetes_namespace.traefik.metadata[0].name
  }
  type = "Opaque"
  data = {
    HETZNER_API_TOKEN = var.hetzner_dns_token
  }
}

resource "kubernetes_secret" "repo_talos_cloud" {
  metadata {
    name      = "repo-talos-cloud"
    namespace = local.argocd_namespace
    labels = {
      "argocd.argoproj.io/secret-type" = "repository"
    }
  }
  type = "Opaque"
  data = {
    type     = "git"
    url      = var.repo_url
    username = "x-access-token"
    password = var.repo_token
  }

  depends_on = [terraform_data.argocd_bootstrap, terraform_data.argocd_fence]
}

# The shared workload namespace baseline (Pod Security labels, quota, limits)
# from src/platform/k8s. OpenTofu applies it before the root application so no
# Application can admit a pod into a bare namespace. The namespace is created
# first: the quota and LimitRange inside it reject a concurrent apply.
data "kubectl_file_documents" "namespace_baseline" {
  content = templatefile("${path.module}/../../../../../src/platform/k8s/namespace.yaml", {
    TALOS_CLOUD_NAMESPACE = "talos-cloud"
  })
}

locals {
  baseline_docs = [
    for doc in data.kubectl_file_documents.namespace_baseline.documents :
    {
      kind = yamldecode(doc).kind
      name = yamldecode(doc).metadata.name
      body = doc
    }
  ]
  baseline_namespace_doc = [for d in local.baseline_docs : d.body if d.kind == "Namespace"][0]
  baseline_policy_docs = {
    for d in local.baseline_docs : d.name => d.body if d.kind != "Namespace"
  }
}

resource "kubectl_manifest" "namespace" {
  yaml_body = local.baseline_namespace_doc
}

resource "kubectl_manifest" "namespace_policy" {
  for_each  = local.baseline_policy_docs
  yaml_body = each.value

  depends_on = [kubectl_manifest.namespace]
}

# One Application per gitops/<env>/manifests/<namespace>/<app-name>/ directory.
# OpenTofu owns it for one reason: it must track the same revision as the root
# application (var.revision), which a committed ApplicationSet cannot know.
resource "kubectl_manifest" "manifests_appset" {
  yaml_body = yamlencode({
    apiVersion = "argoproj.io/v1alpha1"
    kind       = "ApplicationSet"
    metadata = {
      name      = "${var.environment}-manifests"
      namespace = local.argocd_namespace
    }
    spec = {
      goTemplate        = true
      goTemplateOptions = ["missingkey=error"]
      generators = [{
        git = {
          repoURL     = var.repo_url
          revision    = var.revision
          directories = [{ path = "gitops/${var.environment}/manifests/*/*" }]
        }
      }]
      template = {
        # Namespace-prefixed: an Application is cluster-scoped, so two overlays
        # with the same app name in different namespaces must not collide.
        metadata = { name = "{{index .path.segments 3}}-{{index .path.segments 4}}" }
        spec = {
          project = "default"
          source = {
            repoURL        = var.repo_url
            targetRevision = var.revision
            path           = "{{.path.path}}"
          }
          destination = {
            server    = "https://kubernetes.default.svc"
            namespace = "{{index .path.segments 3}}"
          }
          # Runtime rollers annotate Deployment templates (keycloak theme hash,
          # sites core-db hash, maps-routing graph version, seeder hashes).
          ignoreDifferences = [
            {
              group = "apps"
              kind  = "Deployment"
              jsonPointers = [
                "/spec/template/metadata/annotations/talos-cloud-theme-hash",
                "/spec/template/metadata/annotations/talos-cloud-sites-core-db-hash",
                "/spec/template/metadata/annotations/talos-cloud-graph-version",
                "/spec/template/metadata/annotations/talos-cloud-gateway-token-hash",
                "/spec/template/metadata/annotations/talos-cloud-sessions-hash",
                "/spec/template/metadata/annotations/talos-cloud-signup-hash",
                "/spec/template/metadata/annotations/talos-cloud-storage-hash",
              ]
            },
            {
              group = "apps"
              kind  = "Deployment"
              name  = "nextcloud"
              jsonPointers = [
                "/spec/template/metadata/annotations/talos-cloud-config-hash",
              ]
            },
          ]
          syncPolicy = {
            automated = { prune = true, selfHeal = true }
            # No CreateNamespace: the namespace baseline above owns the namespace.
            syncOptions = ["CreateNamespace=false", "RespectIgnoreDifferences=true"]
          }
        }
      }
    }
  })

  depends_on = [terraform_data.argocd_bootstrap, terraform_data.argocd_fence, kubectl_manifest.namespace_policy]
}

# The app-of-apps root: everything below it is reconciled by Argo CD.
resource "kubectl_manifest" "root_app" {
  yaml_body = yamlencode({
    apiVersion = "argoproj.io/v1alpha1"
    kind       = "Application"
    # Non-cascading teardown: keep the controller alive.
    metadata = {
      name      = "talos-cloud-${var.environment}-root"
      namespace = local.argocd_namespace
    }
    spec = {
      project = "default"
      source = {
        repoURL        = var.repo_url
        targetRevision = var.revision
        path           = var.apps_path != "" ? var.apps_path : "gitops/${var.environment}/apps"
        directory      = { recurse = false }
      }
      destination = {
        server    = "https://kubernetes.default.svc"
        namespace = local.argocd_namespace
      }
      syncPolicy = {
        automated   = { prune = true, selfHeal = true }
        syncOptions = ["CreateNamespace=false"]
      }
    }
  })

  depends_on = [terraform_data.argocd_bootstrap, terraform_data.argocd_fence, kubernetes_secret.repo_talos_cloud, kubectl_manifest.namespace_policy]
}
