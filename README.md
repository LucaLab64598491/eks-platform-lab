# AWS EKS Platform Engineering Lab (`eks-platform-lab`)

A modular, multi-layer Infrastructure as Code (IaC) and GitOps reference implementation provisioning a production-patterned **Amazon EKS (Kubernetes v1.37)** cluster, **Envoy Gateway (Kubernetes Gateway API)** backed by an AWS Network Load Balancer, **ArgoCD** continuous delivery, and full-stack Prometheus/Grafana observability using **Terraform**, **Helm**, and **Kubernetes manifests**.

---

## Architecture Overview

To mirror enterprise Platform Engineering practices and enforce clean blast-radius separation, the infrastructure is split into two decoupled Terraform state layers:

```mermaid
flowchart TB
    subgraph AWS["AWS Cloud (eu-central-1)"]
        subgraph VPC["Multi-AZ VPC (10.0.0.0/16)"]
            subgraph Pub["Public Subnets (2 AZs)"]
                IGW["Internet Gateway"]
                NAT["Single NAT Gateway"]
                NLB["AWS Network Load Balancer<br/>(internet-facing)"]
            end
            subgraph Priv["Private Subnets (2 AZs)"]
                subgraph EKS["EKS 1.37 Managed Node Group (EC2 Spot: t3.medium / t3a.medium)"]
                    Core["Core Add-ons<br/>vpc-cni · coredns · kube-proxy · eks-pod-identity-agent"]
                    Ing["Envoy Gateway<br/>Gateway API (Layer 2 Helm)"]
                    Obs["kube-prometheus-stack<br/>Prometheus · Grafana (Layer 2 Helm)"]
                    GitOps["ArgoCD + metrics-server<br/>(Layer 2 Helm)"]
                    ESO["External Secrets Operator<br/>(EKS Pod Identity)"]
                    App["podinfo (03-workloads)<br/>HTTPRoute · HPA · PDB · NetPol"]
                end
            end
        end
        CP["EKS Control Plane (v1.37)"]
        SSM["AWS SSM Parameter Store<br/>(/eks-platform-lab/*)"]
    end

    TF1["01-cluster<br/>(Layer 1 Terraform State)"] -->|provisions| VPC
    TF1 -->|provisions| CP
    TF1 -->|outputs & remote state| TF2["02-platform-addons<br/>(Layer 2 Terraform State)"]
    TF2 -->|deploys via Helm| Ing
    TF2 -->|deploys via Helm| Obs
    TF2 -->|deploys via Helm| GitOps
    TF2 -->|deploys via Helm| ESO
    ESO -->|reads SecureString| SSM
    ESO -->|syncs Secret| Obs
    GitOps -->|syncs from Git| App
    IGW --> NLB --> Ing -->|HTTPRoute| App
    Priv -->|outbound via| NAT --> IGW
```

```text
eks-platform-lab/
├── .github/workflows/
│   └── ci.yml                  # Terraform fmt, validate, tflint, and Trivy IaC scan
├── 00-bootstrap/               # Layer 0: S3 Remote State Bucket (native S3 locking)
│   ├── versions.tf             # Terraform & AWS provider constraints
│   ├── variables.tf            # Region & bucket prefix variables
│   ├── main.tf                 # Versioned, encrypted, private S3 state bucket
│   └── outputs.tf              # Exports bucket name & backend init helpers
├── 01-cluster/                 # Layer 1: Core Cloud & Kubernetes Control Plane
│   ├── versions.tf             # Terraform >= 1.10, S3 backend, AWS provider & default tags
│   ├── variables.tf            # Region & cluster configuration variables
│   ├── vpc.tf                  # Multi-AZ VPC (2 public + 2 private subnets, single NAT GW)
│   ├── eks.tf                  # EKS 1.37 control plane, Pod Identity, Spot Managed Node Group
│   └── outputs.tf              # Exports region, cluster endpoint, CA data, and kubectl helper
├── 02-platform-addons/         # Layer 2: In-Cluster Platform Services (via Helm)
│   ├── providers.tf            # S3 remote state + dynamic EKS auth for Helm/K8s/kubectl
│   ├── variables.tf            # Remote state bucket & region variables
│   ├── gateway.tf              # Envoy Gateway + GatewayClass/Gateway + internet-facing AWS NLB
│   ├── gitops.tf               # ArgoCD + root Application bootstrapping 03-workloads/
│   ├── metrics-server.tf       # Kubernetes metrics-server for HPA & kubectl top
│   ├── secrets.tf              # External Secrets Operator + EKS Pod Identity + SSM Parameter Store
│   └── observability.tf        # kube-prometheus-stack (Prometheus + Grafana)
├── 03-workloads/               # Layer 3: GitOps-Managed Application Workloads
│   └── podinfo/                # Deployment, Service, HTTPRoute, HPA, PDB, NetworkPolicy, ServiceMonitor
├── docs/
│   └── grafana_k8s_overview.png
└── README.md
```

---

## Key Design Decisions

* **State & Lifecycle Separation (`00-bootstrap` → `01-cluster` → `02-platform-addons`):** Decoupling core AWS networking/compute from Kubernetes Helm releases prevents Terraform provider circular dependencies during initial cluster creation and allows platform add-ons to iterate independently. Both layers use an S3 remote backend with Terraform 1.10+ native S3 state locking (`use_lockfile = true`), eliminating DynamoDB table overhead.
* **EKS Standard Support Alignment (v1.37):** Deployed on Kubernetes `1.37` (Amazon Linux 2023 nodes with `containerd`) to remain inside AWS's Standard Support tier (\$0.10/hr control plane) and avoid Extended Support surcharges (\$0.60/hr).
* **FinOps-Conscious Compute & Networking:**
  * Worker nodes run on **EC2 Spot** capacity (`t3.medium` / `t3a.medium` across two Availability Zones) to cut compute costs by ~60–70% while maintaining multi-AZ resilience.
  * VPC uses a **single NAT Gateway** (`single_nat_gateway = true`) for private subnet outbound traffic, avoiding redundant per-AZ NAT charges in non-production environments.
* **Zero-Static-Credential Authentication:** Layer 2 dynamically authenticates `helm` and `kubernetes` providers against the EKS API via `data.aws_eks_cluster_auth` and `terraform_remote_state`—eliminating hardcoded kubeconfig dependencies.
* **Kubernetes Gateway API over Legacy Ingress:** Uses **Envoy Gateway** (`GatewayClass`, `Gateway`, `EnvoyProxy`) instead of the retired `kubernetes/ingress-nginx` controller (archived March 2026), providing role-oriented traffic management and clean separation between cluster-level NLB infrastructure and application `HTTPRoute`s.
* **GitOps Delivery & Spot Resilience (`03-workloads/`):** ArgoCD continuously reconciles the `podinfo` workload from Git (`prune: true`, `selfHeal: true`). The workload pairs a `HorizontalPodAutoscaler` (backed by `metrics-server`), a `PodDisruptionBudget` (`minAvailable: 1`) to survive Spot node interruptions, zone topology spread constraints, non-root/read-only container security contexts, and a namespace-scoped `NetworkPolicy`.
* **Zero-Hardcoded Secrets (ESO + EKS Pod Identity):** **External Secrets Operator** authenticates via **EKS Pod Identity** (`pods.eks.amazonaws.com`, least-privilege IAM scoped to `/eks-platform-lab/*`) to sync Grafana credentials from **AWS SSM Parameter Store** (`SecureString`, \$0.00/mo) into Kubernetes Secrets—avoiding static IAM keys and Secrets Manager per-secret fees.
* **Right-Sized Observability:** `kube-prometheus-stack` is tuned with explicit CPU/memory requests (`100m`/`256Mi` for Grafana, `200m`/`512Mi` for Prometheus) and a 2-day retention window so Prometheus and Grafana run smoothly alongside ingress and cluster DaemonSets without memory pressure.
* **Automated IaC Quality & Security Gates:** GitHub Actions runs `terraform fmt -check`, `terraform validate`, `tflint`, and `trivy` configuration scanning across both layers on every push and pull request.

---

## Prerequisites

* **AWS CLI v2** configured with an active IAM / AWS SSO profile
* **Terraform** `>= 1.10.0` (required for native S3 `use_lockfile` state locking)
* **kubectl** `>= 1.31`
* **Helm** `>= 3.14`

---

## Deployment Guide

### 1. Authenticate with AWS
```bash
export AWS_PROFILE="<your-aws-sso-profile>"
aws sso login
aws sts get-caller-identity
```

### 2. Bootstrap Remote State (`00-bootstrap`) — One-Time
Creates the encrypted, versioned S3 bucket for Terraform remote state:
```bash
cd 00-bootstrap
terraform init
terraform apply
STATE_BUCKET=$(terraform output -raw state_bucket_name)
```

### 3. Provision Layer 1 (`01-cluster`)
Builds the VPC, IAM roles, EKS 1.37 control plane, core EKS add-ons (`vpc-cni`, `coredns`, `kube-proxy`, `eks-pod-identity-agent`), and Spot worker nodes (~10–12 minutes):

```bash
cd ../01-cluster
terraform init -backend-config="bucket=${STATE_BUCKET}" -backend-config="region=eu-central-1"
terraform apply
```

Configure local `kubectl` access and verify node readiness:
```bash
aws eks update-kubeconfig --region eu-central-1 --name luca-eks-lab
kubectl get nodes -o wide
```

### 4. Bootstrap Layer 2 (`02-platform-addons`)
Deploys **Envoy Gateway** (creating `GatewayClass`, `Gateway`, and an internet-facing AWS Network Load Balancer), **ArgoCD** (which automatically syncs `03-workloads/podinfo`), **metrics-server**, **External Secrets Operator**, and **kube-prometheus-stack** (~3–4 minutes):

```bash
cd ../02-platform-addons
terraform init -backend-config="bucket=${STATE_BUCKET}" -backend-config="region=eu-central-1"
terraform apply -var="state_bucket=${STATE_BUCKET}"
```

Verify Gateway NLB provisioning, ArgoCD sync, and workload health:
```bash
kubectl get gateway -n envoy-gateway-system
kubectl get svc -n envoy-gateway-system
kubectl get applications -n argocd
kubectl get pods,hpa,pdb -n apps
```

Test the live `podinfo` endpoint through the AWS NLB:
```bash
NLB_HOST=$(kubectl get gateway public-gateway -n envoy-gateway-system -o jsonpath='{.status.addresses[0].value}')
curl -i "http://${NLB_HOST}/"
```

### 5. Access Grafana & ArgoCD UIs
Retrieve the ESO-synced Grafana admin password and port-forward Grafana (`admin`):
```bash
kubectl -n monitoring get secret grafana-admin-credentials -o jsonpath="{.data.admin-password}" | base64 -d
kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80
```
Open `http://localhost:3000` and navigate to **Dashboards → Kubernetes / Compute Resources / Cluster**.

Port-forward ArgoCD (`admin` / initial secret):
```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d
kubectl port-forward -n argocd svc/argocd-server 8080:80
```

![Grafana Kubernetes Cluster Overview](docs/grafana_k8s_overview.png)

---

## Production Hardening & Trade-offs

This repository intentionally optimizes for **fast spin-up/teardown and minimal AWS spend** while keeping production patterns intact. In a multi-team production environment, the following trade-offs would be hardened:

| Area | Lab Choice (FinOps / Simplicity) | Production Hardening Path |
| :--- | :--- | :--- |
| **Node Autoscaling** | EKS Managed Node Group (EC2 Spot, `1–3` nodes) | **Karpenter** for fast bin-packing, multi-architecture Graviton consolidation, and Spot-to-On-Demand fallback |
| **TLS & DNS** | Gateway API HTTP (`:80`) on AWS NLB | **ExternalDNS** + **cert-manager** (or ACM) with HTTPS (`:443`) listener and HTTP→HTTPS redirect on `Gateway` |
| **EKS API Endpoint** | Public endpoint (`cluster_endpoint_public_access = true`) | Private-only endpoint (`cluster_endpoint_private_access = true`) behind AWS Client VPN / bastion or CI runner in VPC |
| **VPC Egress & Logs** | Single NAT Gateway; VPC Flow Logs disabled | Per-AZ NAT Gateways for AZ-fault isolation; VPC Flow Logs to S3/CloudWatch |

---

## Clean Teardown (Cost Guardrail)

Always destroy **Layer 2 first** so Kubernetes cleanly deletes the AWS Network Load Balancer and its attached security groups before Terraform removes the underlying VPC:

```bash
cd 02-platform-addons
terraform destroy

cd ../01-cluster
terraform destroy
```

---

## Roadmap / Next Iterations

* [x] Add GitHub Actions CI (`terraform fmt`, `validate`, `tflint`, `trivy`)
* [x] Add GitOps with **ArgoCD** + sample microservice (`03-workloads/`), `HTTPRoute`, `metrics-server` + HPA, `PodDisruptionBudget`, and `NetworkPolicy`
* [x] Wire **External Secrets Operator (ESO)** with **EKS Pod Identity** to pull Grafana credentials from AWS SSM Parameter Store
* [x] Migrate local Terraform state to a remote S3 backend with native S3 state locking (`use_lockfile = true`)
