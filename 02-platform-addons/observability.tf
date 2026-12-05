resource "helm_release" "kube_prometheus_stack" {
  name             = "kube-prometheus-stack"
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  version          = "67.4.0"
  namespace        = "monitoring"
  create_namespace = false
  timeout          = 600

  depends_on = [kubectl_manifest.grafana_external_secret]

  values = [
    yamlencode({
      grafana = {
        admin = {
          existingSecret = "grafana-admin-credentials"
          userKey        = "admin-user"
          passwordKey    = "admin-password"
        }
        resources = {
          requests = { cpu = "100m", memory = "256Mi" }
          limits   = { memory = "512Mi" }
        }
      }
      prometheus = {
        prometheusSpec = {
          retention                               = "2d"
          serviceMonitorSelectorNilUsesHelmValues = false
          resources = {
            requests = { cpu = "200m", memory = "512Mi" }
            limits   = { memory = "1Gi" }
          }
        }
      }
      alertmanager = {
        enabled = false
      }
    })
  ]
}
