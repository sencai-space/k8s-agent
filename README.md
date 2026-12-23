# k8s-agent — Sencai Kubernetes Fleet Agent (deployment artifacts)

> **Read-only mirror.** This repository is a read-only mirror published for transparency; development happens elsewhere, so issues and pull requests opened here are not processed.

Helm chart + flat-manifest deployment artifacts for the Sencai Kubernetes Fleet Agent (F2.AGT.10).

> **This repo ships NO application source code.** There is no `go.mod`, no `package.json`, no `Dockerfile` here — only a Helm chart (`helm/sencai-agent/`) and a single-file flat manifest (`manifest/sencai-agent-deployment.yaml`) that deploy the already-built container image `ghcr.io/sencai-space/sencai-k8s-agent:dev-latest`. The agent binary and its source live in the sibling repo **[`sencai-agent`](../sencai-agent)** (Go, `cmd/k8sagent/` — a separate build target/image from that repo's own host-fleet `sencai-agent` binary). The counterpart on the control-plane side is **`agent-gateway`** (Go, C2 brána, port 4400, WS + REST) — see its own README/CLAUDE.md for the fleet C2 protocol. This repo's name is easy to misread as "the agent code" — it is not; it is purely the Kubernetes-side deployment packaging for that agent.

## Overview

The Sencai K8s Agent runs as a single-replica `Deployment` in your Kubernetes cluster and reports cluster metrics (node count, pod count, namespace count, Kubernetes version) to the Sencai platform every 30 seconds.

> **Deployment, not DaemonSet.** This workload used to be a per-node DaemonSet; that was wrong. The agent reads cluster-wide state (node/pod/namespace counts via the Kubernetes API) and never anything scoped to the node it runs on — it doesn't even read its own `NODE_NAME`. A DaemonSet on an N-node cluster produced N independent registrations of the same cluster, each with its own connection token, all reporting identical numbers. One replica is correct and sufficient. See `CHANGELOG.md` for the finding that prompted the switch.

## Quick Start

### Helm (recommended)

The chart is published as an OCI artifact with the agent image tag already filled in (without `--version`, Helm takes the newest released chart):

```bash
helm install sencai-agent oci://ghcr.io/sencai-space/helm/sencai-agent \
  --namespace sencai-system \
  --create-namespace \
  --set sencai.apiUrl=https://app.sencai.space \
  --set sencai.registrationToken=<TOKEN_FROM_DASHBOARD> \
  --set sencai.clusterName=my-production-cluster
```

From a clone of this repo use `./helm/sencai-agent` instead of the OCI address and add `--set image.tag=<signed version>`: the chart in the repository has no default tag and does not render without one (see "Pinning the image"). There is no `helm repo add` repository.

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

### Token from your own Secret (GitOps), chart 0.11.0 or newer

With Argo CD, Flux, SealedSecrets or External Secrets, keep the token out of the values and out of git: create the Secret yourself in the agent's namespace (`sencai.namespace`, default `sencai-system`) and name it in `sencai.existingSecret`.

```bash
kubectl create namespace sencai-system
kubectl create secret generic sencai-registration -n sencai-system \
  --from-literal=registrationToken=<TOKEN>   # or let SealedSecrets / External Secrets create it

helm install sencai-agent oci://ghcr.io/sencai-space/helm/sencai-agent --version 0.11.0 \
  --namespace sencai-system \
  --set sencai.existingSecret=sencai-registration \
  --set sencai.clusterName=my-production-cluster
```

- The key is `registrationToken`; set `sencai.existingSecretKey` if yours differs.
- The chart then renders no registration Secret. Setting `sencai.registrationToken` as well fails the render.
- The Secret must keep existing: the agent refuses to start without the token, also after it has registered. Until the Secret exists the pod waits in `CreateContainerConfigError`.
- The token is read when the pod starts. If you replace it before the agent has registered, restart the Deployment.

**Switching an existing release.** Use a new Secret name, not `<release>-sencai-agent-secret`: that is the Secret the chart created, and the upgrade removes it (under Argo CD only with pruning on; otherwise delete it yourself). Create the new Secret first. The removal is harmless then, because the agent keeps its registration in `<release>-sencai-agent-identity`, which the chart does not manage, so it does not register again. With `--reuse-values` also pass `--set sencai.registrationToken=""`. A token that was committed to git stays in its history: revoke it in the dashboard.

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
Sencai Platform (sencai-backend, Go — k8s-agent content-type)
    │  stores: last_seen_at, node_count, pod_count, namespace_count, status
    ▼
Fleet → Kubernetes dashboard
```

This repo only produces the left-hand side of the diagram (the Deployment). The heartbeat client itself, its retry/backoff logic, and the metrics it collects are implemented in `sencai-agent` (Go, `internal/k8s/`). `agent-gateway` handles the separate host-fleet C2 channel (monitoring, patch, inventory, runbooks for on-host agents) — Kubernetes clusters go through the `k8s-agent` content-type heartbeat path shown above, not through `agent-gateway`.

Registration is `POST /api/v1/k8s-agents/register` (token in the body, no auth header); heartbeats carry `X-K8s-Agent-Token`, never `Authorization` and never the registration token. Strapi, which earlier revisions of this doc named as the backend here, was deleted on 2026-07-30 — `sencai-backend` is the only backend.

## Compatibility matrix

| Requirement | Minimum / tested |
|-------------|-------------------|
| Kubernetes | 1.24+ (uses standard `apps/v1` Deployment, `networking.k8s.io/v1` NetworkPolicy — no alpha APIs) |
| Helm | 3.14+ (CI pins `azure/setup-helm@v4` at `v3.14.0`) |
| CNI / NetworkPolicy enforcement | Requires a CNI that enforces `NetworkPolicy` egress rules (e.g. Calico, Cilium) — see Troubleshooting below if using a CNI without egress enforcement (e.g. stock kubenet/flannel) |
| Container runtime | Any (no runtime-specific assumptions in the chart) |

## RBAC

Two objects always, deliberately different in scope — plus, only when you opt
in to Secret Injection, a Role per opted-in namespace and an admission policy,
and, only when you opt in to the cluster inventory, a second ClusterRole that
holds `list` and nothing else (see "Cluster inventory" below).

### ClusterRole — read-only cluster state

| Resource | API Group | Verbs |
|----------|-----------|-------|
| nodes | core (`""`) | get, list, watch |
| pods | core (`""`) | list, watch |
| namespaces | core (`""`) | get, list, watch |

> **The agent's ServiceAccount can read the environment of every pod.** `pods` `list` and `watch`
> return the full Pod objects, so the environment variables of every container (literal values,
> and the names of the Secrets and ConfigMaps they come from), the command-line arguments, the
> volumes and the annotations of every pod in every namespace are readable with this token, by
> the agent process and by anyone who obtains the token or can run code in the agent's pod. A
> `kubectl apply`'d pod also carries a full copy of its manifest in an annotation. There is no
> Kubernetes RBAC rule that returns "pods without their env": the grant cannot be narrowed to
> counts. Treat the agent like any other cluster-wide read tool: run only a signed release, pin
> `image.tag` and `image.digest` ("Pinning the image"), keep the NetworkPolicy on, and if that
> read is not acceptable, do not install the agent (it is the price of the pod counts and, with
> the opt-in inventory, of the workload list).

No write permissions on any of these. `pods` intentionally omits `get` (SEC-259), but
read what that does and does not buy: `list` returns the FULL Pod objects, env values,
arguments, volumes and annotations included, so omitting `get` does not by itself keep any of
that away from the agent process. What keeps it from leaving the cluster is the agent's code:
the cluster inventory (below) decodes every response into structs that have no field for
env, args, volumes or annotations, and a canary test proves it. The heartbeat-only agent
never uses more than the counts. The honest limit is in "Cluster inventory".

The Kubernetes version comes from `Discovery().ServerVersion()` (the
`/version` endpoint), which needs no RBAC rule at all — it is bound to
`system:discovery` for every authenticated caller by default.

> **Removed 2026-08-08: `services` (list/watch), `deployments` (list/watch),
> `daemonsets` (get/list/watch).** This table listed all three until
> 2026-08-09 and was wrong — the grants had already been deleted from both
> the chart and the flat manifest a day earlier. A grep of `sencai-agent`'s
> `internal/k8s/collector.go` confirms it calls only `Nodes().List()`,
> `Pods(NamespaceAll).List()` and `Namespaces().List()`; nothing in that
> agent's source has ever read a Service, Deployment or DaemonSet object.
> They were unused standing privilege from day one, not a capability that
> was withdrawn.

### Role (namespace-scoped) — the agent's own identity Secret

| Resource | Verbs       | Scope                                                 |
|----------|-------------|-------------------------------------------------------|
| secrets  | get, update | `resourceNames`-restricted to the ONE identity Secret |
| secrets  | create      | cannot be name-scoped — see below                     |

Created alongside the ClusterRole by `rbac.create`. This is a `Role`, never a
`ClusterRole`: the agent's identity only ever belongs in its own namespace.

`create` is a separate rule with no `resourceNames` because Kubernetes RBAC
cannot restrict `create` by object name — the object does not exist yet for
the API server to match against. The agent's own code still only ever names
one Secret, the one in `SENCAI_IDENTITY_SECRET_NAME`. `patch` is deliberately
absent: `SaveIdentity` does a get-then-update, never a patch.

### Role per opted-in namespace — Secret Injection (optional, off by default)

| Resource | Verbs                       | Scope                                          |
|----------|-----------------------------|------------------------------------------------|
| secrets  | get, create, update, delete | each namespace in `secretInjection.namespaces` |

Secret Injection lets the platform write one secret value into one key of a
Kubernetes Secret. Nothing is granted until you list a namespace:

```yaml
secretInjection:
  enabled: true
  namespaces:
    - my-namespace
```

The chart then renders a `Role` + `RoleBinding` named
`<release>-sencai-agent-secret-injection` in each listed namespace, and sets
`SENCAI_SECRET_INJECTION_ENABLED` / `SENCAI_SECRET_INJECTION_NAMESPACES` in the
ConfigMap. The namespaces must already exist.

- **Never a ClusterRole** — the grant is exactly as wide as the namespaces you
  opt in. A ClusterRole on `secrets` would expose every Secret in the cluster,
  `kube-system`'s included, the moment one namespace was opted in.
- **Exactly four verbs** — the ones the agent's capability self-check asks the
  API server about (one SelfSubjectAccessReview each, which needs no grant). No
  `patch`, `list` or `watch`. A namespace missing any of the four is reported as
  not ready and the platform does not deliver there.
- **Not narrowed to named Secrets** — the Secret a customer injects into is
  chosen at runtime, so there is no name to put in `resourceNames`. Inside a
  listed namespace RBAC therefore allows more than the agent does. The agent
  refuses any Secret it did not create (ownership labels and annotations —
  `refused_not_owned`), and the admission policy below makes the API server
  refuse it too.

Refused at render time, with the same rules the agent applies to its own
variables: `kube-*` namespaces, the agent's own namespace (`sencai.namespace`),
names that are not DNS-1123 labels, duplicates, more than 50, `enabled: true`
with no namespaces and namespaces without `enabled: true`, and `enabled` given
as a string. A `helm upgrade` that changes any of this rolls the pod (the
Deployment carries a `checksum/config` annotation) because the agent reads its
environment only at start.

To list every namespace an agent may write Secrets into:
`kubectl get role -A -l app.kubernetes.io/component=secret-injection`.

### ValidatingAdmissionPolicy — Secret Injection ownership, enforced by the API server

Rendered with the Roles when the cluster serves
`admissionregistration.k8s.io/v1` `ValidatingAdmissionPolicy` (Kubernetes
1.30+). For requests made by **this agent's ServiceAccount only**, it refuses to
create, update or delete a Secret that does not carry the agent's ownership
contract: labels `app.kubernetes.io/managed-by=sencai-agent` and
`app.kubernetes.io/component=secret-injection`, and a `sencai.space/writer`
annotation naming that ServiceAccount. On update and delete the stored Secret
must carry it too — so a Secret a human created cannot be taken over by adding
labels. Other callers are untouched. It applies in every namespace except the
agent's own (where its unlabelled identity Secret lives), so a Role added by
hand elsewhere gets the same check.

`secretInjection.admissionPolicy.mode`: `auto` (default — render when served,
skip otherwise), `required` (refuse to install on a cluster without the API),
`off`. `helm template` has no cluster, so under `auto` it renders the policy
only with `--api-versions admissionregistration.k8s.io/v1/ValidatingAdmissionPolicy`.

Without Helm: header step 3d of `manifest/sencai-agent-deployment.yaml`,
`manifest/sencai-agent-secret-injection-rbac.yaml` (once per namespace) and
`manifest/sencai-agent-secret-injection-admission.yaml` (once, 1.30+).

## Cluster inventory (optional, off by default)

With `inventory.enabled: true` the agent reports WHAT runs in the cluster, not only how many
objects there are: nodes, namespaces, network policies, pods aggregated to workloads with the
images and digests that actually run, ingresses and, if you choose, RBAC bindings and Argo CD
Applications. The platform uses it to tell which image versions are deployed and to point at
configuration problems (a namespace without a NetworkPolicy, a binding to `cluster-admin`, a
privileged pod, an Ingress host without TLS). Chart 0.8.0.

**Off means off.** With the default values the chart renders what 0.7.2 rendered, plus six
`SENCAI_INVENTORY_*` ConfigMap keys that say "off": nothing new is read and no new permission is
granted. (The first `helm upgrade` to 0.8.0 restarts the agent pod once, because the ConfigMap
changed.) Enabling it is your decision, and it is read-only: the agent has no write verb for it.

```bash
helm upgrade --install sencai-agent ./helm/sencai-agent -n sencai-system \
  --set sencai.registrationToken=<token> --set sencai.clusterName=<name> \
  --set image.tag=<signed version> \
  --set inventory.enabled=true
```

| Value | Default | Meaning |
|---|---|---|
| `inventory.enabled` | `false` | master switch (a real boolean; the string `"true"` is refused) |
| `inventory.intervalSeconds` | `900` | 60..86400; an unchanged cluster costs one small request per interval |
| `inventory.dryRun` | `""` | `summary` or `print`: log the counts, or every chunk exactly as it would be sent, and send **nothing** |
| `inventory.namespaces.allow` / `.deny` | `[]` | exact names or a prefix ending in one `*` (`team-*`), at most 50 each; empty allow = every namespace; deny wins. A namespace you exclude is never sent, with one exception: the names of cluster-scoped objects (ClusterRole, ClusterRoleBinding and `roleRef` names) are sent as they are, also when they contain an excluded namespace's name; only RBAC subjects are masked. An allow list of exact names is read namespace by namespace. Argo CD Applications are filtered by their destination too, see [below](#argo-cd-applications-and-the-namespace-lists) |
| `inventory.sections.nodes` / `namespaces` / `workloads` | `true` | need no new permission |
| `inventory.sections.networkPolicies` / `ingresses` | `true` | need `list` on `networking.k8s.io` `networkpolicies` / `ingresses` |
| `inventory.sections.rbac` | **`false`** | `list` on `rbac.authorization.k8s.io` `clusterroles`, `clusterrolebindings`, `roles`, `rolebindings`. Off by default: subject names in bindings are personal data (a `User` can be an e-mail address) |
| `inventory.sections.argo` | **`false`** | `list` on `argoproj.io` `applications`: sync status, health, revision, project and the repository (host and path only: scheme, credentials, query and fragment are stripped). Helm values, kustomize and plugin settings of an Application are never read. A cluster without Argo CD reports `not_installed`, not an error |
| `inventory.resources`, `inventory.goMemLimit` | 256Mi / 200MiB | applied over `resources` (also over a larger value you set there) and as `GOMEMLIMIT` only while enabled; the plain agent keeps 128Mi. The defaults are built into the templates, so a release upgraded with `--reuse-values` (no `inventory` block) gets them as well |

### Argo CD Applications and the namespace lists

On a shared cluster all Applications usually live in one namespace (`argocd`), so the lists are
applied to the namespace of an Application **and** to its destination namespace
(`spec.destination.namespace`):

* an Application whose own namespace is excluded is not sent. An allow list therefore has to name
  the Argo CD namespace (for example `allow: [argocd, shop]`);
* an Application whose destination namespace is excluded is not sent: neither its name nor its
  project, repository, path or revision;
* with any list set, an Application **without** a destination namespace is not sent either: its
  manifests decide where it deploys, which the agent does not read;
* the last two are counted: the agent logs the numbers, and the `argo` section carries the reason
  `N applications left out: destination namespace excluded or not set`, shown with the section.

The lists look at the destination namespace only. An Application with an allowed destination whose
manifests name another namespace for some resources is still sent.

This needs an agent released after 0.3.14; up to that version the Application is sent with its
destination replaced by `excluded`.

**Warning: raise the image and turn the section on in two separate steps.** The old and the new
agent pod read the same ConfigMap. A container of v0.3.14 or older that restarts during the rollout
starts with the new section list and also sends the Applications that deploy into excluded
namespaces, with only the destination masked.

1. Raise the image to v0.3.15 or newer with the section off.
2. Turn the section on only when no pod older than v0.3.15 is left.
3. Turn the section off before going back to an older image. `kubectl rollout undo` restores the
   older image but not the older ConfigMap, and a `helm rollback` to an older image that keeps the
   section on has the same gap.

This shows the images of the running pods (use the namespace of your agent):

```bash
kubectl -n sencai-system get pods -l app.kubernetes.io/name=sencai-agent \
  -o 'custom-columns=POD:.metadata.name,IMAGE:.spec.containers[*].image'
```

### What leaves the cluster, and what does not

Names and structure, never material. The agent decodes each API response into structs that
have no field for anything outside this list, so it is never retained, sent or logged:

* **sent:** node name, OS/kernel/kubelet/runtime versions, architecture, Ready, provider id, the first internal IP; namespace names and their Pod Security Admission levels; per namespace the NUMBER of NetworkPolicies and whether one denies all ingress/egress; per workload (namespace, kind, name) the replica count, host-network/PID flags, service account, and per container the image, the image id and digest, pull policy, `privileged`, `runAsNonRoot`, `readOnlyRootFilesystem`, added capabilities and whether CPU/memory requests are set; per Ingress the hostnames and the NAMES of its TLS secrets; for risky RBAC bindings the binding, role and subject names and a handful of risk tags; per Argo CD Application (opt-in) its name, project, sync/health status, revision, target revision, the repository without credentials, path and destination namespace.
* **never sent, never decoded:** environment variables and their sources, arguments, commands, volumes and mounts, image pull secrets, annotations (a `kubectl apply` annotation holds a whole copy of the applied manifest), other labels, pod/host IPs, ports, probes, limits, rule contents of a NetworkPolicy (CIDRs, ports, selectors), Ingress paths, backends and annotations, the values of a role's `resourceNames`, Argo `helm.values`, kustomize and plugin settings, and the resources and operation state of an Application.
* **The inventory never lists or reads a Secret.** It has no permission for them and no code path to them (Secret Injection, if you enable it, is a separate feature with its own namespace-scoped Roles).

### Permissions

`inventory.enabled` plus `rbac.create` renders a second ClusterRole,
`<release>-sencai-agent-inventory`, with its binding to the agent's ServiceAccount. Every rule is
`list`; there is no `get`, no `watch`, no `secrets`, `configmaps` or `serviceaccounts`, no `*`.
A rule exists only for a section that is switched on, and the role is not rendered at all when
only nodes, namespaces and workloads are on. The existing ClusterRole is not touched (CI diffs
it against what 0.7.2 rendered). Listing roles does not give the agent a path to change them:
reading RBAC is not `escalate` or `bind`.

With `rbac.create: false` you grant those reads yourself (`NOTES.txt` prints them) and the
platform shows a section whose permission is missing as **forbidden**, never as clean. Without
Helm: apply `manifest/sencai-agent-inventory-rbac.yaml` (its `rbac` block is commented out until
you want it) and set the `SENCAI_INVENTORY_*` keys of the ConfigMap, header step 3e of
`manifest/sencai-agent-deployment.yaml`.

### Honest limit

A response page passes through the agent's memory before it is projected, so an attacker who
controls the agent image would see what the API server returns to it, env values of listed pods
included. The guarantee is about what the agent decodes, keeps, sends and logs, not about the
bytes that ever crossed its memory. Pin the image by digest (`image.digest`, "Pinning the image"
below) and read what is sent with `inventory.dryRun=print` before you let it go.

## Identity persistence

After its first successful registration the agent writes its own
`agentId` + `connectionToken` into a second Secret (`sencai-agent-identity`
in the flat manifest, `<release>-sencai-agent-identity` under Helm) and
prefers that identity on every subsequent start. **You never create or edit
this Secret by hand.**

It calls `/register` in three cases, not two (`sencai-agent`'s
`internal/k8s/agent.go`, `Run`):

1. **No stored identity** — the Secret does not exist yet, or holds only one
   of the two keys (see the partial-write note at the end of this section).
2. **The stored identity is rejected** — a heartbeat comes back `404`. The
   client treats `401`/`403` identically as defense-in-depth, though today's
   backend collapses both "unknown agent" and "wrong token" into `404` on
   purpose (existence-oracle-safe).
3. **The Secret could not be read at all** — a genuine Kubernetes API error
   (RBAC forbidden, API server unreachable) is logged and the agent registers
   fresh. This is the path where a *perfectly valid* stored identity still
   produces a `/register` call and a duplicate cluster record. It is a
   deliberate trade: refusing to start over a transient Secret-read glitch
   would reintroduce the unnecessary-crash failure mode this whole mechanism
   exists to close.

Why it exists: without it, *every* pod restart — rollout, node drain, OOM
kill, eviction — registered from scratch. The registration token has a
default TTL of 24 hours (hard-capped at 7 days server-side), so a restart
after that window meant a permanently rejected re-registration, a fatal
exit, and a **CrashLoopBackOff the agent could never recover from on its
own**. Every "successful" restart also minted a duplicate cluster record.

Implemented in `sencai-agent`'s `internal/k8s/identity.go` (the Secret) and
`internal/k8s/agent.go` (the loop). Re-registration after a rejected
heartbeat is bounded: at most 5 consecutive attempts, with the counter reset
by any accepted heartbeat, and at least `ReRegistrationCooldown` (5 minutes,
deliberately decoupled from the heartbeat interval) between two attempts — so
a persistently invalid token cannot flood the backend with one `/register`
per heartbeat tick.

What happens once that bound is exhausted is the part worth knowing: `Run`
returns an error and the process exits non-zero. A re-registration rejected
permanently (a 4xx) does the same immediately, without waiting for the cap.
That is a CrashLoopBackOff again — but a bounded, deliberate one, chosen so
that "the backend keeps rejecting a token it just issued" surfaces to an
operator instead of hiding in a quiet infinite retry. It is not the same
failure as the unrecoverable pre-persistence loop described above, which no
operator action short of redeploying could clear.

A partially-written Secret (only one of the two keys present) is treated as
"no identity" rather than an error, and the agent registers fresh.

## Configuration

| Parameter | Description | Default |
|-----------|-------------|---------|
| `image.repository` | Agent container image | `ghcr.io/sencai-space/sencai-k8s-agent` |
| `image.tag` | **Required.** A released, signed version such as `v0.3.9` — see "Pinning the image" | `""` |
| `image.digest` | Optional `sha256:<64 hex>`; when set the container runs `<repository>@<digest>` and `image.tag` is not used to pull | `""` |
| `image.pullPolicy` | `IfNotPresent` for a released tag; `Always` if you run a moving tag — see below | `IfNotPresent` |
| `replicaCount` | Agent pods. Keep at 1 — more just duplicates the cluster registration | `1` |
| `sencai.apiUrl` | Sencai platform API URL | `https://app.sencai.space` |
| `sencai.registrationToken` | Registration token (required unless `sencai.existingSecret` is set) | `""` |
| `sencai.existingSecret` | Name of your own Secret holding the token, in `sencai.namespace`; no Secret is rendered then | `""` |
| `sencai.existingSecretKey` | Key inside `sencai.existingSecret` | `registrationToken` |
| `sencai.clusterName` | Cluster display name (required) | `""` |
| `sencai.namespace` | Namespace for the agent and its identity Secret | `sencai-system` |
| `sencai.organisationId` | Organisation document ID (**optional** — consistency check only, see Quick Start) | `""` |
| `sencai.heartbeatIntervalSeconds` | Heartbeat frequency | `30` |
| `rbac.create` | Create ClusterRole + ClusterRoleBinding, the namespace-scoped Role + RoleBinding for the identity Secret, **and** the per-namespace Secret Injection Roles when enabled | `true` |
| `secretInjection.enabled` | Turn Secret Injection on (a YAML boolean). Requires `namespaces` | `false` |
| `secretInjection.namespaces` | Existing namespaces the agent may write injected Secrets into. Never `kube-*` or `sencai.namespace`; at most 50 | `[]` |
| `secretInjection.admissionPolicy.mode` | `auto` / `required` / `off` — the API-server-side ownership check, see RBAC | `auto` |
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
| `health.startup` / `health.liveness` / `health.readiness` | Probe timing (`initialDelaySeconds`, `periodSeconds`, `timeoutSeconds`, `failureThreshold`) | see `values.yaml` |
| `resources.limits.memory` | Memory limit per pod | `128Mi` |
| `resources.limits.cpu` | CPU limit per pod | `100m` |

### `imagePullPolicy`

The default is `IfNotPresent`: `image.tag` has no default and a released version tag never moves, so a node may keep what it pulled. If you run a **moving** tag
(`dev-latest`, a throwaway cluster only), set `image.pullPolicy=Always`: with `IfNotPresent` a node keeps the first image it ever pulled, a new build is never
deployed and `kubectl rollout status` still reports success. This cost a debugging session on 2026-08-09 (the pod ran an older build and it looked like a bug in new code).

### Pinning the image

The agent pod holds a cluster-wide read ClusterRole (and, with `secretInjection`, write access to Secrets in the namespaces you opted in), so it must run a build somebody
chose. Since VULN-13 there is **no default `image.tag`**: the chart refuses to render without one, and the flat manifest ships a placeholder that does not exist. What to use:

1. **A released, signed version.** Every release of `sencai-agent` (its release pipeline) also publishes and signs `ghcr.io/sencai-space/sencai-k8s-agent:<version>` with the same
   KMS key as the host agent. Verify it with the release's `cosign.pub` (the same one the host agent pins and `install.sh` uses, see `sencai-agent/RELEASE.md`, section 3):

   ```bash
   cosign verify --key cosign.pub ghcr.io/sencai-space/sencai-k8s-agent:v0.3.9
   docker buildx imagetools inspect ghcr.io/sencai-space/sencai-k8s-agent:v0.3.9 | sed -n 's/^Digest: *//p'   # the digest of what you just verified
   helm upgrade --install sencai-agent ./helm/sencai-agent -n sencai-system \
     --set image.tag=v0.3.9 \
     --set image.digest=sha256:<64 hex> \
     ...
   ```

   With the digest the container runs `<repository>@<digest>` and the tag is only a label. The image is public on `ghcr.io` (anonymous pull, measured 2026-11-27); an `imagePullSecret` (chart value `imagePullSecrets`) is only needed if you mirror it into a private registry.
2. **The packaged chart.** A release job of this repository packages the chart with the image tag of a release filled in and publishes it to
   `oci://ghcr.io/sencai-space/helm/sencai-agent` (`helm pull oci://ghcr.io/sencai-space/helm/sencai-agent --version <chart version>`). The chart is **not signed** with the KMS key:
   the GCP trust that lets a pipeline use it is bound to the `sencai-agent` project (an owner step). The chart holds no binary; what it starts is the image above, which you verify yourself.
3. **A moving tag** (`dev-latest`, `prod-latest`, `prod-<commit sha>`) only on a throwaway cluster: unreviewed and unsigned, and `helm install` warns about it.


For the flat manifest, replace the `image:` line with
`ghcr.io/sencai-space/sencai-k8s-agent@sha256:<64 hex>`. A malformed
`image.digest` is refused at render time. The right fix, a signed and
versioned tag, has to be published from `sencai-agent` first.

## Security

- Runs as non-root user (UID 1000)
- Read-only root filesystem
- No privilege escalation
- No host PID, network, or IPC access
- All Linux capabilities dropped
- Seccomp profile: `RuntimeDefault` (pod and container level) (SEC-264)
- Default-deny egress NetworkPolicy (SEC-265): DNS, the Sencai platform API port (derived from `sencai.apiUrl`), and the Kubernetes API server ports — nothing else. Present in the flat manifest too since 2026-08-09; before that it existed only in the chart.
- Registration token stored in Kubernetes Secret (not ConfigMap)
- Agent identity (`agentId` + `connectionToken`) in its own Secret, reachable only through a namespace-scoped `Role` restricted to that Secret's name — never a `ClusterRole`, never `patch` (see [RBAC](#rbac))

## Health probes

The agent serves two endpoints on `health.port` (8081), and both deployment
artifacts wire probes to them:

| Endpoint | Probe | Asks | Fails after |
|----------|-------|------|-------------|
| `/healthz` | liveness | Is the register→heartbeat loop advancing at all? | `max(4 × heartbeat interval, 2 min)` with no progress |
| `/readyz` | readiness | Is the agent registered **and** are its heartbeats being accepted? | no identity, or `max(3 × heartbeat interval, 90s)` with no accepted heartbeat |

Neither returns a static 200 — they answer from the agent's recorded state,
and the JSON body carries the reason.

> ⚠️ **`kubectl describe pod` does not show that body.** The kubelet's HTTP
> prober deliberately keeps the response body out of the user-facing failure
> message and emits only `HTTP probe failed with statuscode: <code>`; the
> body reaches nothing but the node's kubelet log at high verbosity. (See
> the comment referencing kubernetes/kubernetes#99425 in upstream
> `pkg/probe/http/http.go`. This is upstream Kubernetes behaviour — not
> verifiable from this repo.) A *passing* probe emits no event at all. To
> read the reason, query the endpoint yourself:
> `kubectl port-forward -n sencai-system pod/<pod> 8081:8081` and then
> `curl -s localhost:8081/readyz`. `kubectl exec` is not an option — the
> image is `FROM scratch` and has no shell.
>
> This paragraph claimed the opposite until 2026-08-09. The body is still
> worth carrying (it is what `curl` returns, and it is why neither endpoint
> is a static 200) — it is only the route to reading it that was wrong.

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

### Secret injection fails with "refusing to fetch secret material" after setting `HTTP_PROXY`

You set `HTTP_PROXY` through `extraEnv` and left `NO_PROXY` unset. Go's HTTP
transport routes plain `http://` through that proxy, so the proxy would receive
the material request, the connection token and the sealed response in
plaintext. The agent refuses instead of letting that happen quietly — the error
names the way out.

Add the in-cluster suffixes alongside the proxy:

```yaml
extraEnv:
  - name: HTTP_PROXY
    value: "http://proxy.example.com:3128"
  - name: NO_PROXY
    value: ".svc,.svc.cluster.local,.cluster.local"
```

Or point `sencai.apiUrl` at an `https://` URL, which the refusal does not apply
to. Note that the heartbeat itself is not refused — it is the operator's call —
but it carries the command, so route it the same way.

One thing this does **not** prove: excluding a `*.svc` name from the proxy does
not guarantee the request stays inside the cluster. A `type: ExternalName`
Service, or a selector-less Service with hand-written endpoints, forwards such a
name out of the cluster. The agent cannot read a Service's definition, so that
half is yours to verify.

### Heartbeat never reaches `connected` status in the dashboard

Check `kubectl get pods -n sencai-system` first — a pod that is `Running` but
not `READY 1/1` is telling you the agent itself knows it is not working.
`kubectl describe pod` will **not** quote the reason, only the probe's status
code (see [Health probes](#health-probes)); read the reason from the endpoint
itself — `kubectl port-forward -n sencai-system pod/<pod> 8081:8081` and
`curl -s localhost:8081/readyz` (not registered yet, or no heartbeat accepted
for N seconds).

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
- **Cluster inventory** — the ConfigMap keys `SENCAI_INVENTORY_*` in `templates/configmap.yaml` **and** the flat manifest's ConfigMap (same off defaults), the ClusterRole in `templates/inventory-clusterrole.yaml` **and** `manifest/sencai-agent-inventory-rbac.yaml` (the flat file ships the opt-in `rbac` block commented out between `>>> OPT-IN` / `<<< OPT-IN` markers). `scripts/check-inventory.sh` (CI step "Cluster inventory") fails on any drift, and also on a changed default ClusterRole (`helm/sencai-agent/ci/golden/clusterrole-0.7.2.yaml`). The validation in `templates/_helpers.tpl` mirrors `sencai-agent`'s `parseInventoryConfig`.
- **Secret Injection** — the per-namespace Role lives in `templates/secretinjection-rbac.yaml` **and** `manifest/sencai-agent-secret-injection-rbac.yaml`; the admission policy in `templates/secretinjection-admissionpolicy.yaml` **and** `manifest/sencai-agent-secret-injection-admission.yaml`. Two more things live outside this repo and must move with them: the validation rules in `templates/_helpers.tpl` mirror `sencai-agent`'s `parseSecretInjectionConfig`, and the label/annotation names in the policy are `sencai-agent`'s ownership contract (`internal/k8s/secretinject.go`, marked "do not rename").

Bump `helm/sencai-agent/Chart.yaml` `version` (chart packaging version) on every user-facing chart change, and `appVersion` when it tracks a new `sencai-agent` release. Record all changes under `## [Unreleased]` in `CHANGELOG.md` (Keep a Changelog format), per monorepo convention.

## Uninstall

```bash
# Helm
helm uninstall sencai-agent -n sencai-system

# Without Helm
kubectl delete -f manifest/sencai-agent-deployment.yaml
kubectl delete secret sencai-agent-secret -n sencai-system
# ...and, if you enabled Secret Injection:
kubectl delete role,rolebinding -A -l app.kubernetes.io/component=secret-injection
kubectl delete -f manifest/sencai-agent-secret-injection-admission.yaml
```

Uninstalling does not remove Secrets the agent already wrote into opted-in
namespaces. Revoke the injections in the platform first if they should go.

After uninstalling, the cluster record in the Sencai dashboard will transition to `disconnected` status on the next heartbeat timeout. Use the **Disconnect** button in the dashboard to remove it from the fleet immediately.

## CI and image overview

| | |
|---|---|
| **CI/CD** | A private CI pipeline (`.gitlab-ci.yml`). Job `helm-lint` runs on pushes to `dev`/`main`/`master` and on merge requests: `helm lint`, `helm template` render gates (including the `image.tag`-is-required check and the Secret Injection and traffic-switch renders with a set of must-fail inputs), `scripts/check-inventory.sh` and `scripts/validate-manifests.sh` (kubeconform over `manifest/`, offline). `helm lint` alone does not fail on render errors (see Troubleshooting), so the `helm template` steps are the real gate. Gitleaks runs on every pipeline, `gitleaks-history` and `trivy-fs` nightly (04:00-05:30 Europe/Prague). A manual release job packages and publishes the chart; no image is built here. |
| **Security** | Chart hardens the Deployment: non-root UID 1000, read-only rootfs, `allowPrivilegeEscalation: false`, all capabilities dropped, seccomp `RuntimeDefault`, no host PID/network/IPC, default-deny egress NetworkPolicy (SEC-265), narrowed ClusterRole verbs (SEC-259). Secret and filesystem scans come from the shared CI templates (see CI/CD above); dependency updates arrive as Renovate pull requests (`renovate.json`). |
| **Image** | No runtime image built or published from this repo. The chart's `image.repository` default (`ghcr.io/sencai-space/sencai-k8s-agent`) points to the image built (`cmd/k8sagent/`, `Dockerfile.k8sagent`) and published by the sibling `sencai-agent` repo. |
