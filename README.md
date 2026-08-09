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
  --set sencai.clusterName=my-production-cluster
```

Obtain `registrationToken` from the Sencai dashboard:
**Fleet → Kubernetes → Connect Cluster**.

`sencai.organisationId` is **optional** and normally left unset: the
registration token already determines the target organisation
authoritatively server-side. Supplying it is only a consistency check —
the backend rejects the registration with a `400` if it resolves to a
different organisation than the token's — so a wrong value cannot
redirect the cluster anywhere, it can only break a valid registration.
(This README, `values.yaml` and the flat manifest all called it "required"
until chart 0.5.0. The agent has never required it.)

### Without Helm

```bash
# 1. Create namespace
kubectl create namespace sencai-system

# 2. Create registration secret
kubectl create secret generic sencai-agent-secret \
  --from-literal=registrationToken=<TOKEN> \
  -n sencai-system

# 3. Edit manifest/sencai-agent-deployment.yaml:
#    - Set SENCAI_API_URL and SENCAI_CLUSTER_NAME in the ConfigMap
#      (SENCAI_ORGANISATION_ID is optional — see the Helm note above)
#    - If SENCAI_API_URL uses a port other than 443, set that port in the
#      NetworkPolicy's "Sencai platform API" egress rule too. The chart
#      derives this from sencai.apiUrl automatically; a flat YAML file
#      cannot, and a port missing there is a port the agent cannot reach.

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
| `sencai.organisationId` | Organisation document ID (**optional** — consistency check only, see Quick Start) | `""` |
| `sencai.heartbeatIntervalSeconds` | Heartbeat frequency | `30` |
| `rbac.create` | Create ClusterRole + ClusterRoleBinding | `true` |
| `networkPolicy.create` | Create default-deny-egress NetworkPolicy (DNS + platform API + Kubernetes API server) | `true` |
| `networkPolicy.apiPort` | Egress port for the Sencai platform API. Empty = derive from `sencai.apiUrl` | `""` |
| `networkPolicy.dnsPort` | Egress port for DNS resolution | `53` |
| `networkPolicy.dnsCidrs` | DNS destinations beyond "any pod in this cluster". Default is the link-local range NodeLocal DNSCache answers from | `["169.254.0.0/16"]` |
| `networkPolicy.kubeApiServer.enabled` | Emit the Kubernetes API server egress rule. Set `false` to omit it — this is the supported way to drop it, emptying `ports` is refused | `true` |
| `networkPolicy.kubeApiServer.ports` | Ports the Kubernetes API server may be reached on. Must be non-empty while enabled | `[443, 6443]` |
| `networkPolicy.kubeApiServer.cidrs` | Narrow the above to specific control-plane CIDRs. Empty = any destination on those ports | `[]` |
| `networkPolicy.extraEgressRules` | Extra raw egress rules (e.g. an egress proxy) | `[]` |
| `health.enabled` | Serve `/healthz`+`/readyz` and attach the probes | `true` |
| `health.port` | Port for the agent's probe listener | `8081` |
| `health.liveness` / `health.readiness` | Probe timing (`initialDelaySeconds`, `periodSeconds`, `timeoutSeconds`, `failureThreshold`) | see `values.yaml` |
| `resources.limits.memory` | Memory limit per pod | `128Mi` |
| `resources.limits.cpu` | CPU limit per pod | `100m` |

## Security

- Runs as non-root user (UID 1000)
- Read-only root filesystem
- No privilege escalation
- No host PID, network, or IPC access
- All Linux capabilities dropped
- Seccomp profile: `RuntimeDefault` (pod and container level) (SEC-264)
- Default-deny egress NetworkPolicy (SEC-265): DNS, the Sencai platform API port (derived from `sencai.apiUrl`), and the Kubernetes API server ports — nothing else. Present in the flat manifest too since 2026-08-09; before that it existed only in the chart.
- Registration token stored in Kubernetes Secret (not ConfigMap)

## Health probes

The agent serves two endpoints on `health.port` (8081), and both deployment
artifacts wire probes to them:

| Endpoint | Probe | Asks | Fails after |
|----------|-------|------|-------------|
| `/healthz` | liveness | Is the register→heartbeat loop advancing at all? | `max(4 × heartbeat interval, 2 min)` with no progress |
| `/readyz` | readiness | Is the agent registered **and** are its heartbeats being accepted? | no identity, or `max(3 × heartbeat interval, 90s)` with no accepted heartbeat |

Neither returns a static 200 — they answer from the agent's recorded state,
and the JSON body carries the reason (visible in `kubectl describe pod`).
Liveness is deliberately **independent of backend reachability**: restarting
a pod cannot fix a platform outage, and a liveness probe wired to a remote
dependency turns one incident into a fleet-wide CrashLoopBackOff. Readiness
is the one that reflects "this agent is doing its job", and with
`maxUnavailable: 0` / `maxSurge: 1` it also stops a rollout from replacing a
working pod with one that cannot register.

> **Image requirement:** the endpoints exist only in images built from
> `sencai-agent`'s `cmd/k8sagent` at or after 2026-08-09. Deploying these
> probes against an older image produces a CrashLoopBackOff caused by the
> probes themselves. Set `health.enabled: false` (chart) or delete both
> probe blocks (flat manifest) if you must pin an older image.

## Troubleshooting

### Agent can't reach the Kubernetes API server after enabling the NetworkPolicy

**Fixed by default in chart 0.5.0** — the policy now allows egress to the
Kubernetes API server ports (443 and 6443) out of the box. Before that it
allowed only DNS and 443, which broke API-server access on every cluster
serving it on 6443 (kubeadm, k3s, Talos) and left the agent with nothing to
report. If you have narrowed `networkPolicy.kubeApiServer.cidrs` and the
agent logs API-server connection errors:

1. Identify the real control-plane endpoint (`kubectl get endpoints kubernetes -n default`) — note this is the endpoint IP:port, not the `kubernetes` Service's ClusterIP, because most CNIs evaluate egress policy after DNAT.
2. Add it to `networkPolicy.kubeApiServer.cidrs`, or clear the list to allow any destination on those ports.
3. Re-run `helm upgrade`.

Why the default is port-scoped rather than destination-scoped: on GKE/EKS/AKS
the control plane runs outside the cluster (no pod for a `namespaceSelector`
to match), and on self-managed clusters the apiserver is a `hostNetwork`
static pod whose traffic carries the node IP, which pod selectors also do not
match. A Helm `lookup` of the live endpoint was rejected too — it renders
empty under `helm template`/`--dry-run`, and a control-plane IP change later
would silently turn a working install into an outage.

If you don't need the hardened egress posture at all (e.g. isolated test cluster), set `networkPolicy.create: false` — but this is not recommended for production, per SEC-265.

### `helm template`/`upgrade` fails with "networkPolicy.kubeApiServer.ports is empty"

Working as intended, as of chart 0.6.0. An egress rule with no ports means
*every* port in Kubernetes, not none — so an empty list here used to render a
rule with neither `to` nor `ports`, which the API server reads as **allow all
egress**. That silently disabled the entire policy: `helm lint` passed,
`kubectl apply` succeeded, the pod stayed Running, and nothing anywhere
reported that the agent's egress restrictions were gone.

To drop the API-server rule deliberately, set
`networkPolicy.kubeApiServer.enabled: false`. That leaves the agent unable to
reach the API server unless another rule covers it — a visible failure, which
is the point. The same guard rejects a non-numeric or out-of-range port
anywhere in the policy, and an `extraEgressRules` entry that constrains
neither destination nor port.

### DNS stopped resolving after upgrading to chart 0.6.0

Chart 0.5.0 allowed port 53 to *any* destination. That is an exfiltration
channel out of a cluster-privileged pod (queries to an attacker-controlled
authoritative server carry arbitrary data in the labels and look like ordinary
name resolution in flow logs), so 0.6.0 scopes the rule to in-cluster
resolvers plus the link-local range NodeLocal DNSCache answers from. Both
CoreDNS/kube-dns and a standard NodeLocal DNSCache keep working untouched.

Two setups need one entry added to `networkPolicy.dnsCidrs`:

- **NodeLocal DNSCache in kube-dns-ClusterIP mode** — the destination stays
  the kube-dns Service ClusterIP and is never DNAT'd to a pod, so no selector
  matches it. Add that ClusterIP as a `/32`.
- **An upstream resolver outside the cluster** — add its `/32`. Prefer
  forwarding through CoreDNS instead, which needs no change here.

Do not set `0.0.0.0/0`; that restores the exact hole the scoping removed.

### Agent can't reach the platform API on a non-443 port

The chart derives the allowed egress port from `sencai.apiUrl`, so an
in-cluster backend such as `http://sencai-backend.sencai.svc.cluster.local:8080`
works with no extra configuration. Override with `networkPolicy.apiPort`
only when the port on the wire differs from the port in the URL (an egress
proxy, for instance).

In the **flat manifest** this is the one thing you must keep in sync by hand:
edit the NetworkPolicy's "Sencai platform API" egress rule whenever you change
`SENCAI_API_URL`'s port.

### Heartbeat never reaches `connected` status in the dashboard

Check `kubectl get pods -n sencai-system` first — a pod that is `Running` but
not `READY 1/1` is telling you the agent itself knows it is not working, and
`kubectl describe pod` will quote the readiness body's reason (not registered
yet, or no heartbeat accepted for N seconds).

Then check that `sencai.apiUrl` and `sencai.registrationToken` are set
correctly (`sencai.organisationId` is optional and, if set to the wrong
organisation, is itself a cause of rejected registrations), and that the
NetworkPolicy allows egress to `sencai.apiUrl`'s port.

## Contributing / keeping the chart and flat manifest in sync

The Helm chart (`helm/sencai-agent/`) and the flat manifest (`manifest/sencai-agent-deployment.yaml`) are **hand-maintained in parallel** — nothing generates one from the other. When changing:

- **RBAC verbs** — update `templates/clusterrole.yaml` **and** the ClusterRole block in the flat manifest.
- **Security context / seccomp / capabilities** — update `templates/deployment.yaml` **and** the flat manifest's pod spec.
- **NetworkPolicy** — both artifacts now ship one (the flat manifest gained its equivalent on 2026-08-09). The chart derives the platform-API port from `sencai.apiUrl`; the flat manifest hardcodes it, so any change to the allowed ports must be made in both, and the flat manifest's header must keep telling operators to match it to their own `SENCAI_API_URL`.
- **Probes / health** — update `templates/deployment.yaml` **and** the flat manifest's container spec, and keep `SENCAI_HEALTH_ADDR` in both ConfigMaps pointing at the same port the probes target.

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
