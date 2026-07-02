# k8s-agent — Sencai Kubernetes Fleet Agent

DaemonSet-based monitoring agent for Kubernetes clusters. Part of the Sencai Fleet module (F2.AGT.10).

## Overview

The Sencai K8s Agent runs as a DaemonSet on every node in your Kubernetes cluster and reports cluster metrics (node count, pod count, namespace count, Kubernetes version) to the Sencai platform every 30 seconds.

## Quick Start

### Helm (recommended)

```bash
# 1. Add the Sencai Helm repository
helm repo add sencai https://charts.sencai.space
helm repo update

# 2. Install the agent (replace values with your actual settings)
helm install sencai-agent ./helm/sencai-agent \
  --namespace sencai-system \
  --create-namespace \
  --set sencai.apiUrl=https://app.sencai.space \
  --set sencai.registrationToken=<TOKEN_FROM_DASHBOARD> \
  --set sencai.clusterName=my-production-cluster \
  --set sencai.organisationId=<ORG_DOCUMENT_ID>
```

Obtain `registrationToken` and `organisationId` from the Sencai dashboard:
**Fleet → Kubernetes → Connect Cluster**.

### Without Helm

```bash
# 1. Create namespace
kubectl create namespace sencai-system

# 2. Create registration secret
kubectl create secret generic sencai-agent-secret \
  --from-literal=registrationToken=<TOKEN> \
  -n sencai-system

# 3. Edit manifest/sencai-agent-daemonset.yaml:
#    - Set SENCAI_API_URL, SENCAI_CLUSTER_NAME, SENCAI_ORGANISATION_ID in the ConfigMap

# 4. Apply
kubectl apply -f manifest/sencai-agent-daemonset.yaml
```

## Architecture

```
[K8s Node] sencai-agent DaemonSet Pod
    │  reads K8s API (read-only ClusterRole)
    │  every 30s heartbeat
    ▼
POST https://app.sencai.space/api/k8s-agents/<id>/heartbeat
    │  X-K8s-Agent-Token: <connection_token>
    ▼
Sencai Platform (Strapi k8s-agent CT)
    │  stores: last_seen_at, node_count, pod_count, namespace_count, status
    ▼
Fleet → Kubernetes dashboard
```

## ClusterRole Permissions

The agent requires read-only access to:

| Resource | API Group | Verbs |
|----------|-----------|-------|
| nodes | core (`""`) | get, list, watch |
| pods | core (`""`) | list, watch |
| namespaces | core (`""`) | get, list, watch |
| services | core (`""`) | list, watch |
| deployments | apps | list, watch |
| daemonsets | apps | get, list, watch |

No write permissions are required or granted. `pods`, `services`, and
`deployments` intentionally omit `get` — the agent only reports counts and
never needs to fetch a single named object's full spec (env vars, volumes,
secret references).

## Configuration

| Parameter | Description | Default |
|-----------|-------------|---------|
| `image.repository` | Agent container image | `ghcr.io/sencai/sencai-agent` |
| `image.tag` | Image tag | `dev-latest` |
| `sencai.apiUrl` | Sencai platform API URL | `https://app.sencai.space` |
| `sencai.registrationToken` | Registration token (required) | `""` |
| `sencai.clusterName` | Cluster display name (required) | `""` |
| `sencai.organisationId` | Organisation document ID (required) | `""` |
| `sencai.heartbeatIntervalSeconds` | Heartbeat frequency | `30` |
| `rbac.create` | Create ClusterRole + ClusterRoleBinding | `true` |
| `networkPolicy.create` | Create default-deny-egress NetworkPolicy (DNS + HTTPS only) | `true` |
| `networkPolicy.httpsPort` | Egress port for the Sencai platform API / agent-gateway | `443` |
| `networkPolicy.dnsPort` | Egress port for DNS resolution | `53` |
| `networkPolicy.extraEgressRules` | Extra raw egress rules (e.g. self-hosted API server CIDR) | `[]` |
| `resources.limits.memory` | Memory limit per pod | `128Mi` |
| `resources.limits.cpu` | CPU limit per pod | `100m` |

## Security

- Runs as non-root user (UID 1000)
- Read-only root filesystem
- No privilege escalation
- No host PID, network, or IPC access
- All Linux capabilities dropped
- Seccomp profile: `RuntimeDefault` (pod and container level)
- Registration token stored in Kubernetes Secret (not ConfigMap)

## Uninstall

```bash
# Helm
helm uninstall sencai-agent -n sencai-system

# Without Helm
kubectl delete -f manifest/sencai-agent-daemonset.yaml
kubectl delete secret sencai-agent-secret -n sencai-system
```

After uninstalling, the cluster record in the Sencai dashboard will transition to `disconnected` status on the next heartbeat timeout. Use the **Disconnect** button in the dashboard to remove it from the fleet immediately.
