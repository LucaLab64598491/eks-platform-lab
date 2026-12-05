# AWS EKS Platform Engineering Lab (`eks-platform-lab`)

A modular, multi-layer Infrastructure as Code (IaC) reference implementation provisioning a production-patterned **Amazon EKS (Kubernetes v1.37)** cluster, **Envoy Gateway (Kubernetes Gateway API)** backed by an AWS Network Load Balancer, and full-stack Prometheus/Grafana observability using **Terraform** and **Helm**.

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
                end
            end
        end
        CP["EKS Control Plane (v1.37)"]
    end

    TF1["01-cluster<br/>(Layer 1 Terraform State)"] -->|provisions| VPC
    TF1 -->|provisions| CP
    TF1 -->|outputs & remote state| TF2["02-platform-addons<br/>(Layer 2 Terraform State)"]
    TF2 -->|deploys via Helm| Ing
    TF2 -->|deploys via Helm| Obs
    IGW --> NLB --> Ing
    Priv -->|outbound via| NAT --> IGW
```

```text
eks-platform-lab/
├── .github/workflows/
│   └── ci.yml                  # Terraform fmt, validate, tflint, and Trivy IaC scan
├── 01-cluster/                 # Layer 1: Core Cloud & Kubernetes Control Plane
│   ├── versions.tf             # Terraform & AWS provider constraints + default tags
│   ├── variables.tf            # Region & cluster configuration variables
│   ├── vpc.tf                  # Multi-AZ VPC (2 public + 2 private subnets, single NAT GW)
│   ├── eks.tf                  # EKS 1.37 control plane, Pod Identity, Spot Managed Node Group
│   └── outputs.tf              # Exports region, cluster endpoint, CA data, and kubectl helper
├── 02-platform-addons/         # Layer 2: In-Cluster Platform Services (via Helm)
│   ├── providers.tf            # Reads Layer 1 remote state; dynamic EKS auth for Helm/K8s
│   ├── gateway.tf              # Envoy Gateway + GatewayClass/Gateway + internet-facing AWS NLB
│   └── observability.tf        # kube-prometheus-stack (Prometheus + Grafana)
├── docs/
│   └── grafana_k8s_overview.png
└── README.md
```

---

## Key Design Decisions

* **State & Lifecycle Separation (`01-cluster` vs. `02-platform-addons`):** Decoupling core AWS networking/compute from Kubernetes Helm releases prevents Terraform provider circular dependencies during initial cluster creation and allows platform add-ons to iterate independently.
* **EKS Standard Support Alignment (v1.37):** Deployed on Kubernetes `1.37` (Amazon Linux 2023 nodes with `containerd`) to remain inside AWS's Standard Support tier (\$0.10/hr control plane) and avoid Extended Support surcharges (\$0.60/hr).
* **FinOps-Conscious Compute & Networking:**
  * Worker nodes run on **EC2 Spot** capacity (`t3.medium` / `t3a.medium` across two Availability Zones) to cut compute costs by ~60–70% while maintaining multi-AZ resilience.
  * VPC uses a **single NAT Gateway** (`single_nat_gateway = true`) for private subnet outbound traffic, avoiding redundant per-AZ NAT charges in non-production environments.
* **Zero-Static-Credential Authentication:** Layer 2 dynamically authenticates `helm` and `kubernetes` providers against the EKS API via `data.aws_eks_cluster_auth` and `terraform_remote_state`—eliminating hardcoded kubeconfig dependencies.
* **Kubernetes Gateway API over Legacy Ingress:** Uses **Envoy Gateway** (`GatewayClass`, `Gateway`, `EnvoyProxy`) instead of the retired `kubernetes/ingress-nginx` controller (archived March 2026), providing role-oriented traffic management and clean separation between cluster-level NLB infrastructure and application `HTTPRoute`s.
* **Right-Sized Observability:** `kube-prometheus-stack` is tuned with explicit CPU/memory requests (`100m`/`256Mi` for Grafana, `200m`/`512Mi` for Prometheus) and a 2-day retention window so Prometheus and Grafana run smoothly alongside ingress and cluster DaemonSets without memory pressure.
* **Automated IaC Quality & Security Gates:** GitHub Actions runs `terraform fmt -check`, `terraform validate`, `tflint`, and `trivy` configuration scanning across both layers on every push and pull request.

---

## Prerequisites

* **AWS CLI v2** configured with an active IAM / AWS SSO profile
* **Terraform** `>= 1.6.0`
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

### 2. Provision Layer 1 (`01-cluster`)
Builds the VPC, IAM roles, EKS 1.37 control plane, core EKS add-ons (`vpc-cni`, `coredns`, `kube-proxy`, `eks-pod-identity-agent`), and Spot worker nodes (~10–12 minutes):

```bash
cd 01-cluster
terraform init
terraform apply
```

Configure local `kubectl` access and verify node readiness:
```bash
aws eks update-kubeconfig --region eu-central-1 --name luca-eks-lab
kubectl get nodes -o wide
```

### 3. Bootstrap Layer 2 (`02-platform-addons`)
Deploys **Envoy Gateway** (creating `GatewayClass`, `Gateway`, and an internet-facing AWS Network Load Balancer) and `kube-prometheus-stack` (~3–4 minutes):

```bash
cd ../02-platform-addons
terraform init
terraform apply
```

Verify Gateway NLB provisioning and monitoring pods:
```bash
kubectl get gateway -n envoy-gateway-system
kubectl get svc -n envoy-gateway-system
kubectl get pods -n monitoring
```

### 4. Access Grafana Telemetry
Port-forward the Grafana service locally and log in (`admin` / `admin`):
```bash
kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80
```
Open `http://localhost:3000` and navigate to **Dashboards → Kubernetes / Compute Resources / Cluster**.

![Grafana Kubernetes Cluster Overview](docs/grafana_k8s_overview.png)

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
* [ ] Add GitOps with **ArgoCD** + sample microservice (`03-workloads/`), `Ingress`, `metrics-server` + HPA, `PodDisruptionBudget`, and `NetworkPolicy`
* [ ] Wire **External Secrets Operator (ESO)** with **EKS Pod Identity** to pull Grafana/app secrets from AWS Secrets Manager
* [ ] Migrate local Terraform state to a remote S3 backend with state locking
