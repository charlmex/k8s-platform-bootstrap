# k8s-platform-bootstrap

## Kubernetes GitOps Platform Bootstrap

A Kubernetes platform bootstrap repository for deploying and managing a GitOps-based cluster foundation using **ArgoCD**, **Helm**, and Kubernetes manifests.

This project provides a reusable Kubernetes environment setup for platform services including:

* Continuous delivery with ArgoCD
* Ingress management with Traefik
* Monitoring with Prometheus and Grafana
* Log aggregation with Loki
* Security tooling with Trivy, Kyverno, and Falco
* Kubernetes-native storage with Longhorn
* Secret management with Vault

The goal of this repository is to demonstrate production-oriented Kubernetes platform engineering practices:

* GitOps-based application delivery
* Declarative infrastructure management
* Helm-based application lifecycle management
* Cluster observability
* Cloud-native security tooling
* Separation between platform components and workloads

# Architecture Overview

The repository follows a layered Kubernetes platform structure:

```
k8s-platform-bootstrap
│
├── apps/
│   ├── argo-cd/
│   ├── longhorn/
│   └── traefik/
│
├── base/
│   ├── monitoring/
│   ├── security/
│   └── vault/
│
├── clusters/
│   ├── dev/
│   ├── prod/
│   └── disabled/
│
└── README.md
```

# Platform Components

## GitOps Continuous Delivery

### ArgoCD

ArgoCD is used as the GitOps continuous delivery engine.

The Kubernetes cluster state is managed from Git, enabling:

* Automated synchronization
* Drift detection
* Self-healing deployments
* Declarative application management

Application configuration:

```
apps/argo-cd/my-app.yaml
```

Example ArgoCD Application:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: argo-platform
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/charlmex/k8s-platform-bootstrap.git
    targetRevision: master
    path: clusters/dev
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

## Ingress Management

### Traefik

Traefik provides Kubernetes ingress routing and application exposure.

Configuration:

```
apps/traefik/

clusters/dev/traefik.yaml
clusters/dev/traefik-ingressroutes.yaml
```

Capabilities:

* Kubernetes ingress routing
* Dynamic configuration
* Application exposure through custom routes

## Observability Platform

The platform includes monitoring and logging components:

* Prometheus
* Grafana
* Loki

Configuration:

```
clusters/dev/prometheus.yaml

clusters/dev/grafana.yaml
```

Capabilities:

* Cluster metrics collection
* Kubernetes monitoring
* Dashboard visualization
* Application observability
* Centralized logging

## Security Tooling

Security components included:

* Trivy Operator
* Kyverno
* Falco
* Vault

Configuration:

```
clusters/dev/trivy.yaml

clusters/disabled/
├── kyverno.yaml
├── falco.yaml
└── vault.yaml
```

Capabilities:

* Container vulnerability scanning
* Kubernetes policy enforcement
* Runtime security monitoring
* Secret management

## Storage

Longhorn provides Kubernetes-native persistent storage.

Configuration:

```
apps/longhorn/

clusters/disabled/longhorn.yaml
```

Capabilities:

* Persistent volumes
* Storage replication
* Kubernetes-native storage management

# Repository Structure

## apps/

Contains Helm-based platform applications.

Examples:

```
apps/
├── argo-cd
├── longhorn
└── traefik
```

## base/

Contains shared platform components.

Includes:

* Monitoring stack
* Security tooling
* Common Kubernetes resources

## clusters/

Contains environment-specific configurations.

Example:

```
clusters/
├── dev/
├── prod/
└── disabled/
```

This structure allows platform components to be enabled or disabled depending on cluster requirements.

# Deployment Workflow

## Prerequisites

Install:

* kubectl
* Helm
* ArgoCD
* Kubernetes cluster
* Docker (for local development)

Example local Kubernetes cluster:

```bash
minikube start --driver=docker --cpus=2 --memory=4096
```

# Install ArgoCD

Create namespace:

```bash
kubectl create namespace argocd
```

Install ArgoCD:

```bash
kubectl apply \
-n argocd \
-f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
```

Access ArgoCD:

```bash
kubectl port-forward svc/argocd-server \
-n argocd 8080:443
```

ArgoCD UI:

```
https://localhost:8080
```

Retrieve initial password:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret \
-o jsonpath="{.data.password}" | base64 -d
```

# Deploy Platform Applications

Apply the ArgoCD application:

```bash
kubectl apply -f apps/argo-cd/my-app.yaml
```

ArgoCD will synchronize the Kubernetes resources from Git and deploy the configured platform services.

# Resource Optimization

For local clusters with limited resources, ArgoCD components can be tuned:

```bash
kubectl patch deployment -n argocd argocd-repo-server \
--patch '{"spec":{"template":{"spec":{"containers":[{"name":"argocd-repo-server","resources":{"limits":{"cpu":"1","memory":"1Gi"},"requests":{"cpu":"500m","memory":"512Mi"}}}]}}}}'


kubectl patch deployment -n argocd argocd-server \
--patch '{"spec":{"template":{"spec":{"containers":[{"name":"argocd-server","resources":{"limits":{"cpu":"800m","memory":"512Mi"},"requests":{"cpu":"300m","memory":"256Mi"}}}]}}}}'
```

# Access Platform Services

Example port forwards:

## Grafana

```bash
kubectl port-forward svc/grafana \
-n monitoring 3000:80
```

Access:

```
http://localhost:3000
```

## Prometheus

```bash
kubectl port-forward svc/prometheus-server \
-n monitoring 9090:80
```

Access:

```
http://localhost:9090
```

## Traefik

```bash
kubectl port-forward svc/traefik \
-n traefik 9000:9000
```

Access:

```
http://localhost:9000
```

# Troubleshooting

## Metrics Server Issues

If Kubernetes metrics are unavailable:

```bash
kubectl apply \
-f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml
```

For local clusters:

```bash
kubectl patch deployment metrics-server \
-n kube-system \
--type='json' \
-p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
```

## Ingress Issues

If Traefik cannot find services:

Check:

* Kubernetes service exists
* Correct namespace is configured
* IngressRoute targets the correct service

# Development Notes

This repository started as a Kubernetes experimentation environment and evolved into a reusable platform bootstrap structure.

The design follows common platform engineering practices:

* Infrastructure as Code
* Git-based cluster management
* Automated reconciliation
* Declarative configuration
* Platform/workload separation

# Future Improvements

Potential improvements:

* Add GitHub Actions validation workflows
* Add Helm dependency automation
* Add Kubernetes manifest testing
* Add automated cluster provisioning
* Integrate SOPS or External Secrets
* Add ArgoCD ApplicationSets for multi-cluster deployments
* Add policy-as-code validation pipelines

# Conclusion

This project demonstrates a complete Kubernetes platform bootstrap workflow using GitOps principles.

It provides a foundation for managing Kubernetes clusters with:

* Automated deployments through ArgoCD
* Helm-managed applications
* Monitoring and observability
* Security controls
* Production-oriented platform patterns

# Author

Platform Engineering / DevOps portfolio project focused on Kubernetes operations, GitOps workflows, cloud-native infrastructure, and secure platform automation.
