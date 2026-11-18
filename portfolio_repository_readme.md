# AWS EKS Platform Engineering Lab (`eks-platform-lab`)

A modular, multi-layer Infrastructure as Code (IaC) reference implementation provisioning a production-patterned **Amazon EKS (Kubernetes v1.37)** cluster, AWS Network Load Balancer ingress, and full-stack Prometheus/Grafana observability using **Terraform** and **Helm**.

---

## Architecture Overview

To mirror enterprise Platform Engineering practices and enforce clean blast-radius separation, the infrastructure is split into two decoupled Terraform state layers:

```text
eks-platform-lab/
├── 01-cluster/                 # Layer 1: Core Cloud & Kubernetes Control Plane
│   ├── versions.tf             # Terraform & AWS provider constraints + default tags
│   ├── variables.tf            # Region & cluster configuration variables
│   ├── vpc.tf                  # Multi-AZ VPC (2 public + 2 private subnets, single NAT GW)
│   ├── eks.tf                  # EKS 1.37 control plane, Pod Identity, Spot Managed Node Group
│   └── outputs.tf              # Exports cluster endpoint, CA data, and kubectl helper
│
├── 02-platform-addons/         # Layer 2: In-Cluster Platform Services (via Helm)
│   ├── providers.tf            # Reads Layer 1 remote state; dynamic EKS auth for Helm/K8s
│   ├── ingress.tf              # ingress-nginx controller + internet-facing AWS NLB
│   └── observability.tf        # kube-prometheus-stack (Prometheus + Grafana)
│
└── docs/                       # Architecture notes & Grafana telemetry screenshots
```

---

## Key Design Decisions

* **State & Lifecycle Separation (`01-cluster` vs. `02-platform-addons`):** Decoupling core AWS networking/compute from Kubernetes Helm releases prevents Terraform provider circular dependencies during initial cluster creation and allows platform add-ons to iterate independently.
* **EKS Standard Support Alignment (v1.37):** Deployed on Kubernetes `1.37` (Amazon Linux 2023 nodes with `containerd`) to remain inside AWS's Standard Support tier ($0.10/hr control plane) and avoid Extended Support surcharges ($0.60/hr).
* **FinOps-Conscious Compute & Networking:**
  * Worker nodes run on **EC2 Spot** capacity (`t3.medium` / `t3a.medium` across two Availability Zones) to cut compute costs by ~60–70% while maintaining multi-AZ resilience.
  * VPC uses a **single NAT Gateway** (`single_nat_gateway = true`) for private subnet outbound traffic, avoiding redundant per-AZ NAT charges in non-production environments.
* **Zero-Static-Credential Authentication:** Layer 2 dynamically authenticates `helm` and `kubernetes` providers against the EKS API via `data.aws_eks_cluster_auth` and `terraform_remote_state`—eliminating hardcoded kubeconfig dependencies.
* **Right-Sized Observability:** `kube-prometheus-stack` is tuned with explicit CPU/memory requests and a 2-day retention window so Prometheus and Grafana run smoothly alongside ingress and security DaemonSets (`amazon-guardduty`, `aws-node`, `coredns`) without memory pressure.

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
Deploys `ingress-nginx` (automatically provisioning an AWS Network Load Balancer) and `kube-prometheus-stack` (~3–4 minutes):

```bash
cd ../02-platform-addons
terraform init
terraform apply
```

Verify ingress controller NLB provisioning and monitoring pods:
```bash
kubectl get svc -n ingress-nginx
kubectl get pods -n monitoring
```

### 4. Access Grafana Telemetry
Port-forward the Grafana service locally and log in (`admin` / `admin`):
```bash
kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80
```
Open `http://localhost:3000` and navigate to **Dashboards → Kubernetes / Compute Resources / Cluster**.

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

* [ ] Add Layer 3 (`03-workloads/`) with a sample microservice, `Ingress` routing rule, and `HorizontalPodAutoscaler` (HPA) backed by `metrics-server`
* [ ] Migrate local Terraform state to a remote S3 backend with DynamoDB state locking
* [ ] Integrate ExternalDNS and cert-manager for automated TLS termination on the NLB