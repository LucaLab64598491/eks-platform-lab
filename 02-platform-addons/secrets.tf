data "aws_caller_identity" "current" {}

locals {
  aws_region = try(data.terraform_remote_state.cluster.outputs.aws_region, "eu-central-1")
}

resource "random_password" "grafana_admin" {
  length  = 20
  special = false
}

resource "aws_ssm_parameter" "grafana_admin_password" {
  name        = "/eks-platform-lab/grafana/admin-password"
  description = "Grafana admin password synced into EKS via External Secrets Operator"
  type        = "SecureString"
  value       = random_password.grafana_admin.result
}

data "aws_iam_policy_document" "eso_pod_identity_trust" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }

    actions = [
      "sts:AssumeRole",
      "sts:TagSession",
    ]
  }
}

resource "aws_iam_role" "eso_pod_identity" {
  name               = "${data.terraform_remote_state.cluster.outputs.cluster_name}-eso-ssm-role"
  assume_role_policy = data.aws_iam_policy_document.eso_pod_identity_trust.json
}

data "aws_iam_policy_document" "eso_ssm_read" {
  statement {
    effect = "Allow"

    actions = [
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:GetParametersByPath",
    ]

    resources = [
      "arn:aws:ssm:${local.aws_region}:${data.aws_caller_identity.current.account_id}:parameter/eks-platform-lab/*",
    ]
  }
}

resource "aws_iam_role_policy" "eso_ssm_read" {
  name   = "ssm-parameter-read"
  role   = aws_iam_role.eso_pod_identity.id
  policy = data.aws_iam_policy_document.eso_ssm_read.json
}

resource "aws_eks_pod_identity_association" "eso" {
  cluster_name    = data.terraform_remote_state.cluster.outputs.cluster_name
  namespace       = "external-secrets"
  service_account = "external-secrets"
  role_arn        = aws_iam_role.eso_pod_identity.arn
}

resource "helm_release" "external_secrets" {
  name             = "external-secrets"
  repository       = "https://charts.external-secrets.io"
  chart            = "external-secrets"
  version          = "~> 2.15"
  namespace        = "external-secrets"
  create_namespace = true
  timeout          = 600

  depends_on = [aws_eks_pod_identity_association.eso]

  values = [
    yamlencode({
      serviceAccount = {
        name = "external-secrets"
      }
      resources = {
        requests = { cpu = "50m", memory = "96Mi" }
        limits   = { memory = "192Mi" }
      }
      webhook = {
        resources = {
          requests = { cpu = "25m", memory = "64Mi" }
          limits   = { memory = "128Mi" }
        }
      }
      certController = {
        resources = {
          requests = { cpu = "25m", memory = "64Mi" }
          limits   = { memory = "128Mi" }
        }
      }
    })
  ]
}

resource "kubectl_manifest" "cluster_secret_store" {
  depends_on = [helm_release.external_secrets]

  yaml_body = yamlencode({
    apiVersion = "external-secrets.io/v1"
    kind       = "ClusterSecretStore"
    metadata = {
      name = "aws-parameterstore"
    }
    spec = {
      provider = {
        aws = {
          service = "ParameterStore"
          region  = local.aws_region
        }
      }
    }
  })
}

resource "kubectl_manifest" "monitoring_namespace" {
  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Namespace"
    metadata = {
      name = "monitoring"
    }
  })
}

resource "kubectl_manifest" "grafana_external_secret" {
  depends_on = [
    kubectl_manifest.cluster_secret_store,
    kubectl_manifest.monitoring_namespace,
  ]

  yaml_body = yamlencode({
    apiVersion = "external-secrets.io/v1"
    kind       = "ExternalSecret"
    metadata = {
      name      = "grafana-admin-credentials"
      namespace = "monitoring"
    }
    spec = {
      refreshInterval = "1h"
      secretStoreRef = {
        name = "aws-parameterstore"
        kind = "ClusterSecretStore"
      }
      target = {
        name           = "grafana-admin-credentials"
        creationPolicy = "Owner"
        template = {
          data = {
            "admin-user"     = "admin"
            "admin-password" = "{{ .password }}"
          }
        }
      }
      data = [
        {
          secretKey = "password"
          remoteRef = {
            key = aws_ssm_parameter.grafana_admin_password.name
          }
        }
      ]
    }
  })
}
