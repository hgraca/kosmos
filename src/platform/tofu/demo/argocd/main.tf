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
# gitops/demo/apps reconciles the same release and manages Argo CD itself.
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

resource "kubernetes_secret" "repo_kosmos" {
  metadata {
    name      = "repo-kosmos"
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

# The app-of-apps root: everything below it is reconciled by Argo CD.
resource "kubectl_manifest" "root_app" {
  yaml_body = yamlencode({
    apiVersion = "argoproj.io/v1alpha1"
    kind       = "Application"
    # Non-cascading teardown: keep the controller alive.
    metadata = {
      name      = "kosmos-demo-root"
      namespace = local.argocd_namespace
    }
    spec = {
      project = "default"
      source = {
        repoURL        = var.repo_url
        targetRevision = var.revision
        path           = var.apps_path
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

  depends_on = [helm_release.argo_cd, kubernetes_secret.repo_kosmos]
}
