locals {
  argocd_namespace = "argocd"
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

# Argo CD is installed once here; from then on the `argocd` Application in
# gitops/<env>/apps reconciles the same release and manages Argo CD itself.
resource "helm_release" "argo_cd" {
  name             = "argo-cd"
  namespace        = local.argocd_namespace
  create_namespace = true
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argo_cd_chart_version
  wait             = true
  timeout          = 600

  values = [yamlencode({
    configs = {
      params = {
        # Traefik terminates TLS in front of Argo CD.
        "server.insecure" = true
      }
    }
  })]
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

  depends_on = [helm_release.argo_cd]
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
          syncPolicy = {
            automated = { prune = true, selfHeal = true }
            # No CreateNamespace: the namespace baseline above owns the namespace.
            syncOptions = ["CreateNamespace=false"]
          }
        }
      }
    }
  })

  depends_on = [helm_release.argo_cd, kubectl_manifest.namespace_policy]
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

  depends_on = [helm_release.argo_cd, kubernetes_secret.repo_talos_cloud, kubectl_manifest.namespace_policy]
}
