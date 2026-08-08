# k8s-agent — Sencai Kubernetes Fleet Agent (deployment artifacts)

Helm chart + flat-manifest deployment artifacts for the Sencai Kubernetes Fleet Agent (F2.AGT.10).

> **This repo ships NO application source code.** There is no `go.mod`, no `package.json`, no `Dockerfile` here — only a Helm chart (`helm/sencai-agent/`) and a single-file flat manifest (`manifest/sencai-agent-deployment.yaml`) that deploy the already-built container image `ghcr.io/sencai-space/sencai-k8s-agent:dev-latest`. The agent binary and its source live in the sibling repo **[`sencai-agent`](../sencai-agent)** (Go, `cmd/k8sagent/` — a separate build target/image from that repo's own host-fleet `sencai-agent` binary). The counterpart on the control-plane side is **`agent-gateway`** (Go, C2 brána, port 4400, WS + REST) — see its own README/CLAUDE.md for the fleet C2 protocol. This repo's name is easy to misread as "the agent code" — it is not; it is purely the Kubernetes-side deployment packaging for that agent.

## Overview

The Sencai K8s Agent runs as a single-replica `Deployment` in your Kubernetes cluster and reports cluster metrics (node count, pod count, namespace count, Kubernetes version) to the Sencai platform every 30 seconds.

> **Deployment, not DaemonSet.** This workload used to be a per-node DaemonSet; that was wrong. The agent reads cluster-wide state (node/pod/namespace counts via the Kubernetes API) and never anything scoped to the node it runs on — it doesn't even read its own `NODE_NAME`. A DaemonSet on an N-node cluster produced N independent registrations of the same cluster, each with its own connection token, all reporting identical numbers. One replica is correct and sufficient. See `CHANGELOG.md` for the finding that prompted the switch.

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

# 3. Edit manifest/sencai-agent-deployment.yaml:
#    - Set SENCAI_API_URL, SENCAI_CLUSTER_NAME, SENCAI_ORGANISATION_ID in the ConfigMap

# 4. Apply
kubectl apply -f manifest/sencai-agent-deployment.yaml
```

> **Drift risk:** the Helm chart and the flat manifest are maintained **by hand, in parallel** — there is no generation step that keeps them in sync. If you change RBAC verbs, security context, or the NetworkPolicy in one, mirror the change in the other (see Contributing below).

## Architecture

```text
[K8s Cluster] sencai-agent Deployment Pod (replicas: 1)
    │  reads K8s API (read-only ClusterRole)
    │  every 30s heartbeat
    ▼
POST https://app.sencai.space/api/v1/k8s-agents/<id>/heartbeat
    │  X-K8s-Agent-Token: <connection_token>
    ▼
Sencai Platform (sencai-backend Go k8s-agent CT — Strapi is deprecated/stopped)
    │  stores: last_seen_at, node_count, pod_count, namespace_count, status
    ▼
Fleet → Kubernetes dashboard
```

This repo only produces the left-hand side of the diagram (the Deployment). The heartbeat client itself, its retry/backoff logic, and the metrics it collects are implemented in `sencai-agent` (Go). `agent-gateway` handles the separate host-fleet C2 channel (monitoring, patch, inventory, runbooks for on-host agents) — Kubernetes clusters go through the `k8s-agent` content-type heartbeat path shown above (sencai-backend/Go — Strapi is deprecated/stopped), not through `agent-gateway`.

## Compatibility matrix

| Requirement | Minimum / tested |
|-------------|-------------------|
| Kubernetes | 1.24+ (uses standard `apps/v1` Deployment, `networking.k8s.io/v1` NetworkPolicy — no alpha APIs) |
| Helm | 3.14+ (CI pins `azure/setup-helm@v4` at `v3.14.0`) |
| CNI / NetworkPolicy enforcement | Requires a CNI that enforces `NetworkPolicy` egress rules (e.g. Calico, Cilium) — see Troubleshooting below if using a CNI without egress enforcement (e.g. stock kubenet/flannel) |
| Container runtime | Any (no runtime-specific assumptions in the chart) |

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
secret references). (SEC-259)

## Configuration

| Parameter | Description | Default |
|-----------|-------------|---------|
| `image.repository` | Agent container image | `ghcr.io/sencai-space/sencai-k8s-agent` |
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
- Seccomp profile: `RuntimeDefault` (pod and container level) (SEC-264)
- Default-deny egress NetworkPolicy: only DNS (53) + HTTPS (443) allowed (SEC-265)
- Registration token stored in Kubernetes Secret (not ConfigMap)

## Troubleshooting

### Agent can't reach the Kubernetes API server after enabling the NetworkPolicy

`values.yaml` ships `networkPolicy.create: true` by default, which restricts pod egress to DNS (53) and HTTPS (443) toward the Sencai platform. Access to the in-cluster API server (needed for the ClusterRole-granted reads) normally goes over a separate path that most CNI plugins do not subject to pod/namespace-selector egress rules — but **not all CNIs behave this way**. If the agent pod logs API-server connection errors after install:

1. Identify your API server's ClusterIP/CIDR (`kubectl get svc kubernetes -n default`).
2. Add it to `networkPolicy.extraEgressRules`, e.g.:
   ```yaml
   networkPolicy:
     extraEgressRules:
       - to:
           - ipBlock:
               cidr: 10.0.0.1/32
         ports:
           - protocol: TCP
             port: 6443
   ```
3. Re-run `helm upgrade`.

If you don't need the hardened egress posture at all (e.g. isolated test cluster), set `networkPolicy.create: false` — but this is not recommended for production, per SEC-265.

### Heartbeat never reaches `connected` status in the dashboard

Check that `sencai.apiUrl`, `sencai.registrationToken`, and `sencai.organisationId` are all set correctly (all three are required, empty by default) and that the NetworkPolicy allows HTTPS egress to `sencai.apiUrl`'s host if it differs from the default.

## Contributing / keeping the chart and flat manifest in sync

The Helm chart (`helm/sencai-agent/`) and the flat manifest (`manifest/sencai-agent-deployment.yaml`) are **hand-maintained in parallel** — nothing generates one from the other. When changing:

- **RBAC verbs** — update `templates/clusterrole.yaml` **and** the ClusterRole block in the flat manifest.
- **Security context / seccomp / capabilities** — update `templates/deployment.yaml` **and** the flat manifest's pod spec.
- **NetworkPolicy** — the flat manifest currently has no NetworkPolicy equivalent; note this explicitly in your PR if you add one, or document the gap.

Bump `helm/sencai-agent/Chart.yaml` `version` (chart packaging version) on every user-facing chart change, and `appVersion` when it tracks a new `sencai-agent` release. Record all changes under `## [Unreleased]` in `CHANGELOG.md` (Keep a Changelog format), per monorepo convention.

## Uninstall

```bash
# Helm
helm uninstall sencai-agent -n sencai-system

# Without Helm
kubectl delete -f manifest/sencai-agent-deployment.yaml
kubectl delete secret sencai-agent-secret -n sencai-system
```

After uninstalling, the cluster record in the Sencai dashboard will transition to `disconnected` status on the next heartbeat timeout. Use the **Disconnect** button in the dashboard to remove it from the fleet immediately.

## GitHub Overview

![CI](https://github.com/sencai-space/k8s-agent/actions/workflows/ci.yml/badge.svg)

| | |
|---|---|
| **CI/CD** | GitHub Actions `ci.yml` on push to `dev`: single `helm-lint` job (`helm lint ./helm/sencai-agent` via `azure/setup-helm@v4`, Helm v3.14.0) plus a flat-manifest file enumeration check. No image build/push step — this repo has no image of its own to publish. |
| **Security** | Chart hardens the Deployment: non-root UID 1000, read-only rootfs, `allowPrivilegeEscalation: false`, all capabilities dropped, seccomp `RuntimeDefault`, no host PID/network/IPC, default-deny egress NetworkPolicy (SEC-265), narrowed ClusterRole verbs (SEC-259). Repo-level Dependency Audit / Gitleaks workflows may currently be failing org-wide for unrelated billing/licensing reasons (see monorepo `CLAUDE.md` known issues) — out of scope for this doc pass. |
| **Image** | No runtime image built or published from this repo. The chart's `image.repository` default (`ghcr.io/sencai-space/sencai-k8s-agent`) points to the image built (`cmd/k8sagent/`, `Dockerfile.k8sagent`) and published by the sibling `sencai-agent` repo. |
