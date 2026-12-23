# Changelog — k8s-agent

All notable changes to the Sencai Kubernetes Fleet Agent.

Format: [Keep a Changelog](https://keepachangelog.com/) | Versioning: [Semantic Versioning](https://semver.org/)

---

## [Unreleased]

Chart 0.11.0.

### Added
- The chart names its icon, the new Sencai mark (`icon:` in `Chart.yaml`, served by sencai.space; the website has to be deployed first).

### Changed
- Warning in the README, the `values.yaml` comment and both flat manifests: raise the agent image and turn the Argo CD section on in two separate steps. All agent pods read the same ConfigMap, so a container of v0.3.14 or older that restarts during the rollout would send the Applications that deploy into excluded namespaces. Turn the section on only when no pod older than v0.3.15 is left, and off before going back to an older image. Documentation only.
- Documentation of `inventory.namespaces` with `sections.argo` (values.yaml comment, README): the lists apply to the destination namespace of an Argo CD Application too. An Application that deploys into an excluded namespace, or (with any list set) has no destination namespace, is not sent and only counted. The behaviour is in the agent (releases after 0.3.14), not in the chart.

### Added
- `sencai.existingSecret` (and `sencai.existingSecretKey`, default `registrationToken`): the chart reads the registration token from a Secret you manage (SealedSecrets, External Secrets, GitOps) and renders none of its own, so the token does not have to be in values or git (VULN-105). Setting it together with `sencai.registrationToken` fails the render. Without it nothing changes. Helm only: the flat manifest already reads a Secret you create. When switching a release, use a name other than `<release>-sencai-agent-secret`, which the upgrade deletes.
- `scripts/check.sh` (helm lint, render gates, shellcheck, chart/manifest parity, kubeconform; `--quick`), CI job `check` runs it, `CODEOWNERS`, `REVIEW.md`.

### Fixed
- README install instructions: the chart is published at `oci://ghcr.io/sencai-space/helm/sencai-agent` (Quick Start said it was not published), and the commands that install from a clone need `image.tag`.
- The traefikservices check of the traffic-switching render gate used `! grep ... | grep`, which cannot fail under errexit and matched neighbouring rules; it now parses the rendered Roles and requires get/update only and no ClusterRole.

### Changed
- CI job `helm-lint` replaced by `check`; `CLAUDE.md` shortened, detail moved to claude-workspace (`repos/k8s-agent/`).

### Docs (VULN-72, 2026-11-30)
- README "RBAC", `templates/clusterrole.yaml` and the flat manifest now say plainly that the ClusterRole's `pods` `list`/`watch` return the full Pod objects, so the agent's ServiceAccount token can read the environment variables (values and secret references), arguments, volumes and annotations of every pod in the cluster; omitting `get` does not change that and the grant cannot be narrowed. What keeps those fields from leaving the cluster is the agent's code; the recommended protection is a signed release pinned by tag and digest. The old comment ("agent never needs a single named pod's full spec") read as if the rule limited what is visible.

## [0.10.2] — 2026-11-29

Chart published on the public registry `oci://ghcr.io/sencai-space/helm/sencai-agent` with the agent image `v0.3.13` as the default tag. Contents since 0.10.1: everything listed below.

### Changed (2026-11-29)
- `release-chart` also pushes the chart to the public `oci://ghcr.io/sencai-space/helm/sencai-agent` (CI variables `GHCR_USERNAME`, `GHCR_TOKEN`, protected); without the token the job says so in its log and publishes to the project registry only.

### Changed (read-only mirror note, 2026-11-27)
- `README.md`: states that the repository is a read-only mirror (public text).

### Changed (public pull locations, 2026-11-27)
- README, chart `image.repository` default and the flat manifest point to the public `ghcr.io/sencai-space/sencai-k8s-agent` and `oci://ghcr.io/sencai-space/helm/sencai-agent` instead of the private GitLab registry; no mention of the internal GitLab instance remains in the README, chart or manifest. The image is documented as public (no pull secret needed).

### Changed (documentation after the GitLab migration, 2026-11-27)
- Documentation: removed the leftovers of GitHub Actions and ghcr.io after the move to GitLab (CI description, `release-chart` job, image and chart location, note that the artefacts live in private GitLab registry projects) and fixed the stale references.

### Added (F6.FLEET.05, 2026-11-27: the cluster inventory measured on a real cluster)
- `CLAUDE.md`: a new section with the first run of the real agent against the deployed dev backend and UI (temporary k3s v1.37.2 on Hetzner, 3 000 pods in 600 workloads, then 1 684 workloads): snapshot size, chunks, cycle time and agent memory per
  load step, the SEC-259 boundary as observed (the agent's ServiceAccount can `list`/`watch` pods but not `get`, and none of the canary env, args, annotation or label values reached any of the 1 684 stored workload rows), the limits of the
  cluster itself (a Linux bridge allows 1 023 pods per node) and how to repeat it. No chart or agent change.
- Found by the same run and fixed in `orchestration@0f41682`: the `scheduler` Deployment did not carry `K8S_INVENTORY_ENABLED`, so the findings sync reported a working inventory as "Cluster inventory is off".

### Fixed (CLOUD-36 independent review, 2026-11-21)
- **M4: a ValidatingAdmissionPolicy limits the agent to changing weights** of the allowlisted TraefikServices (`templates/traffic-admissionpolicy.yaml`, `trafficSwitch.admissionPolicy.mode` auto | required | off, default auto, needs Kubernetes 1.30+). RBAC can allow `update` on a named object but not say which fields; without the policy a compromised agent token could rewrite the whole spec (point it at any Service). The policy compares the service names, kinds, ports, schemes, strategy, sticky, health-check and forwarding fields and refuses a mirroring spec; a field a future Traefik CRD adds is not covered.
- The Role now grants `list` on `endpointslices` instead of `get` on `endpoints` (agent change L4). An agent older than this release still reads Endpoints and fails the check on the new Role: upgrade chart and image together.
- Chart 0.10.1.

### Added (CLOUD-36, 2026-11-20)
- **Traffic switching opt-in** (`trafficSwitch.enabled`, `trafficSwitch.objects: [{namespace, name}]`, off by default). Renders `SENCAI_TRAFFIC_ENABLED` / `SENCAI_TRAFFIC_ALLOW` (sorted `namespace/TraefikService/name` entries) in the ConfigMap and, per namespace, a `Role` + `RoleBinding` (`traffic-rbac.yaml`) that grants `get` and `update` on `traefikservices` restricted by `resourceNames` to exactly the listed objects, plus `get` on `endpoints` (the agent checks the green Service has a ready pod). Never a ClusterRole, never `patch`/`list`/`create`/`delete`. The render refuses what the agent would refuse (`kube-*`, the agent's own namespace, bad names, duplicates, more than 50, `enabled` without objects and the reverse, a string `enabled`); CI renders it on (`ci/traffic-values.yaml`) and checks the refusals. The agent accepts the command only in a platform-signed envelope (see sencai-agent). Flat manifest: not added yet (use the chart).

### Added (CORE-22)
- The Secret Injection render gate also checks that the chart refuses an unknown `admissionPolicy.mode`, a duplicate namespace, an empty `namespaces` list and 51 namespaces (one over the cap). The chart already refused all four; they came from the older `wt/secret-injection-k8s` branch, whose guards, values, templates and manifests the dev chart (0.9.0) already contains in a different form.

### Changed (VULN-13, 2026-11-17) - BREAKING default
- **`image.tag` has no default any more and the chart refuses to render without one** (`required` in `sencai-agent.image`; chart 0.9.0). The pod holds a cluster-wide read ClusterRole, so it must run a released, signed version: `sencai-agent`'s `release.yml` now builds, pushes and signs `ghcr.io/sencai-space/sencai-k8s-agent:<version>` with the KMS key of the host agent; verify with `cosign verify --key cosign.pub` and pin `image.tag` plus `image.digest` (README, "Pinning the image"). `image.pullPolicy` defaults to `IfNotPresent` (a released tag is immutable); a moving tag still renders, with the NOTES warning, and wants `Always`. The flat manifest ships a placeholder tag that does not exist, so applying it unedited fails to pull. `ci/lint-values.yaml` sets a placeholder tag. **Upgrading from a 0.8.x chart:** pass `--set image.tag=<signed version>` (with `--reuse-values` the old `dev-latest` tag of the stored values is kept, but pass the new one anyway).
- `release.yml` (manual dispatch): packages the chart with the image tag of a release filled in and pushes it to `oci://ghcr.io/sencai-space/helm/sencai-agent`. The chart is not signed with the KMS key (the GCP trust for it is bound to the `sencai-agent` repository).

### Fixed (QA-19, 2026-11-13)
- CI: the step "Validate manifests" only printed the file names and could never fail. It is now `scripts/validate-manifests.sh`: kubeconform (pinned image `ghcr.io/yannh/kubeconform:v0.6.7`, Kubernetes 1.30.0, `-strict`) over `manifest/*.yaml`, offline, no cluster. The 15 resources of the four manifests are valid; a copy with `replicas: "one"` fails with exit 1. The workflow also runs on `pull_request` now (commits here carry `[skip ci]`, so the push-only trigger never ran the gates on the work that matters). Locally: `scripts/validate-manifests.sh` (`DOCKER_RUN_ARGS="--network host"` if the docker bridge has no internet).

### Fixed (2026-11-01, chart 0.8.0 renders on a release that has no `inventory` block; VM-302 review)

- **Bug:** `helm upgrade --reuse-values` from any chart before 0.8.0 failed to render. `--reuse-values` replaces the new chart's `values.yaml` with the old release's values, so `.Values.inventory` is absent, and `templates/configmap.yaml` (`.Values.inventory.namespaces`) and `templates/NOTES.txt` (`.namespaces.allow`, `.resources.limits.memory`, `.goMemLimit`) dereferenced it without a guard: `nil pointer evaluating interface {}.namespaces` (`helm template ci ./helm/sencai-agent -f ci/lint-values.yaml --set inventory=null`, Helm 3.14.0). The natural way to turn the inventory on from there, `--reuse-values --set inventory.enabled=true`, leaves `inventory` as just `{enabled: true}` and failed in `NOTES.txt` (`nil pointer evaluating interface {}.allow`); with NOTES bypassed it rendered `GOMEMLIMIT=200MiB` on a container that kept its 128Mi limit - a soft limit above the hard one, which is an OOM kill rather than a garbage collection.
- **Fix:** every read goes through `default dict` (`configmap.yaml`, `NOTES.txt`), and the 256Mi / 96Mi / 200m / 200MiB defaults are built into the helpers `sencai-agent.inventoryResources` and the new `sencai-agent.inventoryGoMemLimit`, not left to `values.yaml`. A value the operator does set still wins. The default render and the render with `inventory.enabled=true` are byte-identical to what the previous commit rendered (diffed).
- **CI:** `scripts/check-inventory.sh` section 3b: `--set inventory=null` must render, and byte-identically to the default render; a scratch copy of the chart whose `values.yaml` has no `inventory` block must render both off and with `--set inventory.enabled=true` (default sections, `GOMEMLIMIT` 200MiB, limit 256Mi, request 96Mi, the inventory ClusterRole), and an explicit `inventory.resources.limits.memory` / `inventory.goMemLimit` must still be applied. Verified to fail on the previous templates (`no inventory key (an old release upgraded with --reuse-values) does not render`) and to pass now.
- **Docs only:** `NOTES.txt` and the README say that with `rbac` on the subject names are sent and a User subject can be an e-mail address (personal data); `NOTES.txt` and the README say that ClusterRole, ClusterRoleBinding and `roleRef` names are sent as they are even when they contain an excluded namespace's name (design 4.5.4); "no Secret is ever listed or read" now reads "the inventory never lists or reads a Secret" (values, NOTES, README, flat manifest header); the comments on `inventory.resources` say it overrides a larger `resources`; `NOTES.txt` prints the one-restart-on-upgrade note (checksum/config) for every upgrade, not only with the inventory on.
- **Accepted debt from the independent review of VM-302/VM-303, not fixed here:** the reviewer's design-level `pods_exec` false positive for a CRD group with a matching resource name (agent side, `sencai-agent` CHANGELOG); the CI workflow was not run on these commits (`[skip ci]`, only the local container gates); `kubectl apply --dry-run=client` on the rendered manifests was not run (no cluster).

### Added (2026-11-01, Argo CD Applications in the cluster inventory; chart stays 0.8.0; VM-303)

- **What:** `inventory.sections.argo` (still `false` by default) now has its permission: when it is on, the second ClusterRole `<release>-sencai-agent-inventory` gets `argoproj.io` `applications` with the verb `list` and nothing else (`templates/inventory-clusterrole.yaml`, below the `ARGO-RULE` marker). The Helm helper `sencai-agent.inventoryExtraRBAC` counts `argo` among the sections that need a read, so `argo` alone renders the role with that one rule; `NOTES.txt` lists the rule when `rbac.create: false`. The flat file `manifest/sencai-agent-inventory-rbac.yaml` carries the same rule as a commented `>>> OPT-IN argo` block next to the `rbac` one (off until the operator removes the `# `). The chart version is not bumped (VM-302 did that, 0.8.0).
- **Needs** the agent build that carries `inventory_argo.go` (`sencai-agent` `internal/k8s`, VM-303); an older agent with `argo` configured reports the section as `disabled`. Without Argo CD installed the agent reports `not_installed` (a 404 on the list path is a complete answer with no records), with a missing permission `forbidden`; neither is an error and neither is "clean".
- **What the agent reads of an Application** (and so what the permission is for): name, namespace, project, sync status and revision, health status, the first source's repository (scheme, credentials, query and fragment stripped), target revision and path, the destination namespace and whether automated sync is configured. `spec.source.helm` (values, valuesObject, parameters), kustomize, plugin env, directory/jsonnet, annotations, `status.resources` and `status.operationState` are not decoded.
- **CI:** `scripts/check-inventory.sh` asserts the applications rule exists only with `sections.argo`, is `list` only, is absent by default and when `sections.argo=false`, and that `argo` alone renders a role with exactly that rule. The existing chart/manifest parity check covers the new rule both ways (it found 4 rules with every section on, 2 by default).
- **Docs:** `CLAUDE.md` row and paragraph, `README.md` table row and the list of what leaves the cluster.
- **Checked** (Helm v3.14.0 in a container): `scripts/check-inventory.sh` passes; the rendered role with every section on and with `argo` alone was read; the default render is unchanged from the VM-302 one. **Not checked:** `kubectl apply --dry-run=client` (no cluster), a cluster with Argo CD installed, the effect of a very large number of Applications on the 256Mi limit.

### Added (2026-11-01, cluster inventory, opt-in; chart 0.8.0; VM-302)

- **What:** the chart and the flat manifest can switch on the agent's cluster inventory (`sencai-agent` `internal/k8s/inventory*.go`): nodes, namespaces, network policies, pods aggregated to workloads with the images that run, ingresses and, if chosen, RBAC bindings. **OFF by default.** With the default values the chart renders what 0.7.2 rendered plus six `SENCAI_INVENTORY_*` keys in the ConfigMap that say "off"; the pod restarts once on the first `helm upgrade` because the ConfigMap checksum changes.
- **Values:** new top-level `inventory:` block (`enabled`, `intervalSeconds` 60..86400, `dryRun` ""/summary/print, `namespaces.allow|deny`, `sections.*`, `resources`, `goMemLimit`). `sections.rbac` and `sections.argo` default to `false`.
- **RBAC:** a SECOND ClusterRole `<release>-sencai-agent-inventory` and its binding (`templates/inventory-clusterrole.yaml`, `inventory-clusterrolebinding.yaml`), rendered only with `inventory.enabled` and `rbac.create` and a section that needs a read. Every rule is `list`: `networking.k8s.io` `networkpolicies` and `ingresses`, and (only with `sections.rbac`) `rbac.authorization.k8s.io` `clusterroles`, `clusterrolebindings`, `roles`, `rolebindings`. No `get`, no `watch`, no `secrets`, `configmaps` or `serviceaccounts`, no `*`. The existing ClusterRole is unchanged. With `rbac.create: false` nothing is rendered and `NOTES.txt` prints what to grant.
- **Memory:** while enabled `inventory.resources` (limit 256Mi, request 96Mi, cpu 200m) is laid over `resources` and `GOMEMLIMIT=200MiB` is set (before `extraEnv`, so a user value wins). The flat manifest keeps 128Mi until the operator edits it (the header says so).
- **Render-time validation** mirroring `sencai-agent`'s `parseInventoryConfig`: `enabled` must be a boolean (the string "true" is refused), interval 60..86400, `dryRun` in {"", summary, print}, every `sections.*` a boolean, unknown sections refused, `enabled` with no section refused, namespace entries an exact name or a prefix with ONE final `*` (at most 50, no duplicates). `SENCAI_INVENTORY_SECTIONS` is never rendered empty.
- **Flat manifest:** ConfigMap gets the same six keys with the same off values; header step 3e; new optional `manifest/sencai-agent-inventory-rbac.yaml` (ClusterRole + binding, the `rbac` block commented out between `>>> OPT-IN` / `<<< OPT-IN` markers).
- **CI:** new step "Cluster inventory - render gate and chart/manifest parity" running `scripts/check-inventory.sh`, with `helm/sencai-agent/ci/inventory-values.yaml` and `ci/golden/clusterrole-0.7.2.yaml`. It asserts: the default render's ClusterRole is byte-identical to 0.7.2's; no inventory role or binding by default; the inventory role holds `list` only and no secret-like kind; a rule exists only for a section that is on; `rbac.create=false` renders none; 20+ accepted/refused inputs; and that the Helm ConfigMap and ClusterRoles say the same as the flat manifest (both ways).
- **Docs:** `CLAUDE.md` replaces the SEC-259 statement ("`pods` has no `get`, so the agent reads counts only") with the real boundary (listing returns full Pod objects; the boundary is the agent's allowlist projection, proven by canary tests; the honest limit is that response pages pass through process memory, so pin the image by digest). `README.md` gains a "Cluster inventory" section and the parity bullet.
- **Checked** (Helm v3.14.0 in a container, the CI version): the default render differs from the 0.7.2 render in exactly the six ConfigMap keys (and their comment) and the `checksum/config` annotation; `scripts/check-inventory.sh` passes; each refusal was run once to confirm it fails for its own reason; `NOTES.txt` rendered through a scratch copy for the three cases (rbac on, `rbac.create=false`, dry run print). **Not checked:** `kubectl apply --dry-run=client` of the output (needs a cluster for discovery; none was used), an install or upgrade on a real cluster, the effect of 256Mi on a large cluster, Helm 4.

### Added (2026-10-28, node utilisation for capacity forecasting)

- ClusterRole in both `manifest/sencai-agent-deployment.yaml` and the Helm chart gets `metrics.k8s.io` `nodes` `list` (read-only) so the agent can report cluster CPU/memory utilisation in its heartbeat. Without metrics-server in the cluster, or with an older ClusterRole, the agent reports no usage and everything else is unchanged. Needs the agent build that carries the usage collector (`sencai-agent` `internal/k8s/usage.go`).

### Changed (2026-10-26, probes that survive a cold start of a loaded node; chart 0.7.2)

- **Why:** the dev agent had 105+ restarts in 41 days. The main cause was in the binary (it treated an ingress answer as a dead token and exited; fixed in `sencai-agent`, see its changelog), but on a freshly started VM with ~44 pods coming up, a 5 s probe timeout on a trivial handler is also marginal.
- **Added:** `startupProbe` on `/healthz` in the chart (`health.startup`, rendered only when `health.enabled`) and in the flat manifest: `periodSeconds: 10`, `timeoutSeconds: 10`, `failureThreshold: 30`, i.e. up to 5 minutes for the first answer. Liveness does not run until it has succeeded once.
- **Changed:** `timeoutSeconds` of liveness and readiness 5 -> 10 (chart defaults and flat manifest). Periods and failure thresholds are unchanged, so a genuinely wedged agent is still restarted after the same sustained failure; liveness still does not depend on the backend being reachable.
- Chart `version` 0.7.1 -> 0.7.2.
- Checked: `helm lint` (v4 on the host) with the CI lint values, `helm template` shows the `startupProbe` and no probe at all with `health.enabled=false`, all 10 documents of the flat manifest parse as YAML. Not checked: a rollout on a cluster (the dev VM is off), the effect on restart counts.

### Security (2026-10-25, the moving `dev-latest` image tag; chart 0.7.1)

- **Finding:** both the chart and the flat manifest default to `ghcr.io/sencai-space/sencai-k8s-agent:dev-latest` with `imagePullPolicy: Always`. Every pod start in a customer cluster pulls whatever was published last, unreviewed and unsigned, into a pod that holds a cluster-wide read ClusterRole (and, with Secret Injection, write access to Secrets in the opted-in namespaces).
- **What is NOT changed, and why:** the default tag stays `dev-latest`. There is no versioned tag to prescribe. Read from `sencai-agent` on `origin/main`: `ci.yml` publishes `sencai-k8s-agent` only as `dev-latest`, `prod-latest` and `prod-<commit sha>`; `release.yml` (signed, semver-tagged, cosign/KMS) builds the host-fleet image only. The registry itself could not be listed (the package is private and the `gh` token has no `read:packages`), so which `prod-<sha>` tags actually exist is unverified. A hard requirement for an explicit tag would break every existing install and name a tag that may not exist.
- **Added:** `image.digest` (optional, default empty). When set, the container runs `<repository>@<digest>` and `image.tag` is not used to pull. A value that is not `sha256:<64 lowercase hex>` fails `helm template`/`install` instead of surfacing as `InvalidImageName` on every pod start. New helper `sencai-agent.image` in `_helpers.tpl`; `deployment.yaml` uses it.
- **Added:** `templates/NOTES.txt`, printed by `helm install`/`upgrade` while `image.tag` is `latest` or ends in `-latest` and no digest is set; it names the risk and the two ways to pin.
- **Docs and comments:** warning comments next to `image:` in `values.yaml` and in the flat manifest (with the `@sha256:` replacement line), a "Pinning the image" section in `README.md`, a section in `CLAUDE.md`. The old examples that suggested pinning to `:0.2.0` are gone: no such tag exists for this image.
- Chart `version` 0.7.0 -> 0.7.1. Default behaviour is unchanged: `helm template` with the CI values renders byte-identical output to before (463 lines; 614 with Secret Injection on).
- Checked: Helm v4.2.3 (host) `helm lint`, default render identical to before, `image.digest` renders `repo@sha256:...`, four malformed digests (`sha256:abc`, upper-case hex, `latest`, `sha512:...`) refused, `helm install --dry-run=client` prints the warning for `dev-latest` and `prod-latest` and nothing for a digest, `prod-abc123` or `0.2`; Helm v3.14.0 (the CI version, in a container) `helm lint`, default render, Secret-Injection render (`Role` count and `ValidatingAdmissionPolicy`), digest render and bad-digest refusal. All 10 documents of the flat manifest still parse as YAML. Not checked: `NOTES.txt` output under Helm 3.14 (`helm template` does not render it and `install --dry-run` there needs a reachable cluster), an install on a real cluster, the registry contents.
- **Still open:** publish a signed (cosign) and versioned tag for `sencai-k8s-agent` from `sencai-agent`, document `cosign verify`, then make `image.tag` a required value. No CI step covers `image.digest` yet (changing `.github/workflows/ci.yml` was left out).

### Added

- **[2026-09-14] Secret Injection RBAC, per opted-in namespace, plus an API-server-side ownership
  check (chart 0.7.0).** `sencai-agent` has shipped `k8s_secret.apply`/`k8s_secret.delete` and its
  documentation said "the k8s-agent chart creates [the Role] per opted-in namespace", and the
  platform UI tells operators to paste `secretInjection: {enabled, namespaces, admissionPolicy}`
  into their values — but neither artifact here had any of it. An agent with the feature enabled
  reported every namespace as `rbac missing on secrets: get, create, update, delete`, and the
  pasted values were silently ignored by Helm.

  - `values.yaml`: `secretInjection.enabled` (default `false`), `secretInjection.namespaces`,
    `secretInjection.admissionPolicy.mode` (`auto` default / `required` / `off`).
  - `templates/secretinjection-rbac.yaml`: one `Role` + `RoleBinding` per listed namespace —
    `get, create, update, delete` on `secrets`, never a ClusterRole, never `patch/list/watch`.
    Rendered only with `rbac.create`.
  - `templates/secretinjection-admissionpolicy.yaml`: a `ValidatingAdmissionPolicy` + binding that,
    for this agent's ServiceAccount only, refuses to create/update/delete any Secret without the
    agent's ownership labels and a `sencai.space/writer` annotation naming it (on update/delete the
    stored Secret too), in every namespace except the agent's own. `auto` renders it when the
    cluster serves `admissionregistration.k8s.io/v1` (Kubernetes 1.30+).
  - `_helpers.tpl`: render-time validation identical to `sencai-agent`'s
    `parseSecretInjectionConfig` — DNS-1123 labels, no `kube-*`, not `sencai.namespace`, no
    duplicates, ≤ 50, enabled ⇔ non-empty, a real boolean.
  - `configmap.yaml`: `SENCAI_SECRET_INJECTION_ENABLED` / `SENCAI_SECRET_INJECTION_NAMESPACES`,
    always rendered (an upgrade that turns the feature off must clear the list, not leave it).
  - `deployment.yaml`: a `checksum/config` pod annotation, because the agent reads its environment
    only at start. ⚠️ **This changes the pod template for every existing install: the first upgrade
    to 0.7.0 rolls the agent pod once**, whatever the values.
  - Flat install: header step 3d, the two ConfigMap keys (off), and two new files,
    `manifest/sencai-agent-secret-injection-rbac.yaml` (per namespace, via `sed`; the placeholder is
    an invalid name so an unedited apply fails) and `manifest/sencai-agent-secret-injection-admission.yaml`.
  - CI: a second render gate with Secret Injection on (`ci/secret-injection-values.yaml`) that also
    asserts seven refusals still refuse — the default render never executes any of this code.

  Verified with helm v3.14.0 (the CI pin), not assumed: `helm lint` passes; the default render is
  unchanged apart from the two ConfigMap keys (`"false"`/`""`) and the checksum annotation, with one
  Role and no policy; the CI step runs green verbatim; each refusal fails with its own message
  (`kube-system`, `sencai-system`, a duplicate, `Not_A_Namespace`, a 64-char name, 51 namespaces,
  enabled without namespaces and the reverse, `enabled: "true"`, `mode: required` without the API,
  an unknown mode); 50 namespaces and a 63-char name are accepted; blank list entries are skipped;
  `rbac.create: false` renders no Secret Injection Role but still turns the feature on in the
  ConfigMap; `mode: off` renders no policy; a custom `sencai.namespace` moves both the refusal and
  the policy's ServiceAccount and exclusion with it.

  Verified live on the dev cluster (k3s v1.36.4, agent `dev-e73b09c`, backend `dev-4ce890b`),
  flat-manifest route, in a throwaway namespace removed afterwards:
  - the chart's render (`secretInjection.namespaces={si-live-test}`, VAP API declared) passes
    `kubectl apply --dry-run=server` for every object, the policy's CEL included;
  - `kubectl auth can-i` as the agent's ServiceAccount: get/create/update/delete on secrets in the
    opted-in namespace yes, patch/list/watch no, create in `default` no;
  - the agent's heartbeat switched to `enabled`, namespace `ready`, `rbacSelfCheck: ok`;
  - the policy, by impersonation: creating an unlabelled Secret, one naming another writer,
    stripping the labels off an owned Secret, taking over a human-created Secret by adding labels,
    and deleting a foreign Secret were all denied; creating and deleting an owned Secret were
    allowed; a human deleting the foreign Secret was unaffected. Stripping the labels off the
    real agent-written Secret was denied too;
  - end to end: trust → create → value → inject wrote the value into the Secret
    (`applied_created`, compared in the cluster, never printed); a new value and a second inject
    replaced it (`applied_updated`, generation 2); revoke deleted the Secret (`deleted`) and left
    nothing on the Vault path; delete and trust withdrawal followed. Neither the agent's nor the
    backend's log contained the value, raw or base64.

### Fixed

- **[2026-09-12] `HTTP_PROXY` was the chart's only `extraEnv` example, and following it now
  breaks secret injection.** `values.yaml` showed `HTTP_PROXY` with no `NO_PROXY` beside it.
  An operator copying that example routes the agent's secret-material fetch through the proxy,
  and the Go side refuses it — the proxy would receive the request, the connection token and
  the sealed response in plaintext (`sencai-agent/internal/k8s/material.go`,
  `errMaterialViaProxy`). The refusal is the correct outcome; being sent into it by our own
  documented example is not.

  Added a `NO_PROXY` example (`.svc,.svc.cluster.local,.cluster.local` — copied verbatim from
  the Go refusal message rather than composed here, so the two cannot drift) with a comment
  saying why the fetch fails closed and that `https://` is the other way out. Mirrored as a
  Troubleshooting entry in `README.md`, keyed on the error text an operator will actually see.
  Both list the three suffixes because they cover different hosts: Go's `NO_PROXY` matches by
  domain suffix, so `.svc` covers the short in-cluster name and `.svc.cluster.local` the FQDN.

  ⚠️ **What the example does NOT buy you, stated in both places:** excluding a `*.svc` name
  from the proxy is not proof the request stays in the cluster. A `type: ExternalName` Service,
  or a selector-less Service with hand-written endpoints, forwards such a name out of the
  cluster, and the agent cannot read a Service's definition to tell.

  `manifest/sencai-agent-deployment.yaml` needed no mirror — measured, not assumed: it carries
  no proxy example at all (`grep -n "PROXY\|proxy"` → no match), so there was nothing to
  correct there. Verified with the exact command CI runs,
  `helm template ci ./helm/sencai-agent -f ./helm/sencai-agent/ci/lint-values.yaml` (exit 0),
  plus a `--set-json extraEnv=[…]` render proving the documented pair produces valid env
  entries rather than just reading well as a comment.

- **[2026-09-11] The flat manifest could not pull its own image, and never said so.** The image
  lives in a private registry — measured, not assumed: an anonymous `ghcr.io` token request for
  `sencai-space/sencai-k8s-agent` returns `401`. The manifest sets no `imagePullSecrets` and its
  install steps never mentioned one, so `kubectl apply` **succeeded** and the pod then sat in
  `ImagePullBackOff` — a failure that reads like a broken manifest and is not one. Found by
  installing this file for real rather than reading it.

  New step **3c** documents creating the pull secret and adding it to the pod spec. Same shape
  and same reason as the existing step 3b (the NetworkPolicy port): the Helm chart derives it
  from `.Values.imagePullSecrets`, and a flat YAML file cannot, so it is one of the two things
  this file has to ask the installer to keep in sync by hand.

  ⚠️ **What this does NOT decide:** whether the image should be private at all. Today no
  customer can install this agent without registry credentials, which is a distribution
  decision for the owner — the sibling host-fleet agent solves the same problem with signed
  binaries on a public GCS mirror, and the Kubernetes agent has no equivalent.

  ⚠️ **Correcting an overstatement made the same day:** an earlier note claimed the manifest's
  NetworkPolicy "allows egress only on 443 while the manifest itself describes an in-cluster
  install on 8080, and the two contradict each other". They do not. Step 3b already spells out
  that the port must be edited to match `SENCAI_API_URL`, and names the in-cluster `:8080` case
  explicitly. The manifest was right and the note was wrong.


- **`helm lint` v CI nezachytilo, když `required`/`fail` v šabloně vůbec spustí — job byl proto slabší brána, než jeho jméno napovídalo.** Ověřeno empiricky (helm v3.14.0, stejná verze jako `.github/workflows/ci.yml`): `required`/`fail` v šabloně proběhne jako `[INFO]` log a `helm lint` skončí `0 chart(s) failed` — to platí i s `--strict`. Je to přesně ta třída chyby, kterou by CI mělo chytit dřív, než se dostane do produkce: SEC-265 regrese (allow-all egress z prázdného `networkPolicy.kubeApiServer.ports`, viz níže) by tímhle jobem prošla beze změny. `helm-lint` job teď navíc obsahuje krok „Helm template (render gate)" — `helm template ./helm/sencai-agent -f ./helm/sencai-agent/ci/lint-values.yaml`, který render skutečně provede a na `required`/`fail` selže. Nový `helm/sencai-agent/ci/lint-values.yaml` dodává placeholdery jen pro `sencai.registrationToken`/`sencai.clusterName` (jediná dvě pole `required` bez bezpečného defaultu) — zbytek jsou reálné defaulty z `values.yaml`, takže gate testuje to, co se skutečně nasazuje. Ověřeno oběma směry: čistý projde na nezměněném chartu, a při simulaci přesně té SEC-265 regrese (`networkPolicy.kubeApiServer.ports: []`) skončí exit 1 se stejnou hláškou, jakou by dostal `helm install`. `helm lint` krok zůstal (chytá metadata chyby v `Chart.yaml`), ale accountability za render chyby má teď „Helm template".

- **Komentář v Helm šabloně tvrdil, že flat manifest nikdy neměl NetworkPolicy.** `helm/sencai-agent/templates/networkpolicy.yaml` vysvětloval, že in-cluster nasazení funguje *„only reason … the flat manifest has never shipped a NetworkPolicy"*. To přestalo platit 2026-08-09, kdy `manifest/sencai-agent-deployment.yaml` NetworkPolicy dostal (zaznamenáno i v `k8s-agent/CLAUDE.md`). Kdo se tím komentářem řídil, hledal příčinu tam, kde nebyla — a v horším případě mohl dojít k závěru, že flat manifest síťovou politiku nepotřebuje. Ověřeno `helm lint` (0 chart(s) failed).


### Fixed

- **[2026-08-09] 🔴 Chart 0.5.0 uměl vyrenderovat NetworkPolicy, která povoluje VŠECHNO — přesný opak SEC-265 (chart 0.6.0).** Prázdný `networkPolicy.kubeApiServer.ports` vyrenderoval třetí egress pravidlo bez `ports` a — když byly prázdné i `cidrs` — bez `to`. V NetworkPolicy **není vynechané pole užší pravidlo, ale nejširší možné**: chybějící `to` znamená každý cíl, chybějící `ports` každý port. Výsledek je `- {}`, tedy allow-all-egress, v objektu, jehož jediná funkce je tomu bránit.

  **Nic to dál po cestě nezachytí** — ověřeno, ne odhadnuto: `helm lint` projde (na chyby renderu neselhává vůbec, viz gotcha níže), API server manifest **přijme** a uloží ho jako `{}` (ověřeno `kubectl apply --dry-run=server` proti živému GKE), pod zůstane `Running` a všechny metriky zelené. Jediný pozorovatelný rozdíl je, že kompromitovaný kontejner s cluster-wide read-only ClusterRole má najednou volný odchozí provoz kamkoliv.

  Stejný tvar šel vyrobit ještě čtyřmi dalšími vstupy, všechny ověřené `helm template`m: `networkPolicy.apiPort: " "` a jakákoliv prázdná položka v `kubeApiServer.ports` vyrenderovaly `port:` bez hodnoty (= **každý** TCP port, protože `NetworkPolicyPort.port` je volitelné se stejnou „chybí = všechno" sémantikou), `kubeApiServer.cidrs` s prázdnými `ports` dalo každý port na control-plane CIDR, a `extraEgressRules: [{}]` prošlo doslova jako allow-all.

  Opraveno strukturálně, ne záplatou na jeden vstup: každý port jde přes nový `sencai-agent.port` helper (musí být celé číslo 1–65535, jinak render **selže** s vysvětlením), prázdné `kubeApiServer.ports` render odmítne, a `extraEgressRules` se kontrolují na pravidlo bez `to` i bez `ports` (a na port bez hodnoty v pravidle bez `to`). Nový `networkPolicy.kubeApiServer.enabled` (default `true`) je podporovaný způsob, jak pravidlo vynechat záměrně — vypnutí je fail-closed a viditelné, na rozdíl od allow-all. Odmítnutá instalace se dá napravit, tiše odzbrojená NetworkPolicy ne, protože o ní nikdy nikdo nedostane zprávu.

- **[2026-08-09] 🔴 DNS pravidlo bylo v chartu 0.5.0 rozšířeno na libovolný cíl — exfiltrační kanál z cluster-privilegovaného podu (chart 0.6.0).** Předchozí vlna zahodila `to: [namespaceSelector: {}]` a nechala jen `ports: 53`, s odůvodněním „port 53 kamkoliv je mnohem menší grant, než vypadá". Není. DNS na libovolný cíl je funkční exfiltrační cesta (dotazy na útočníkův autoritativní server nesou data v labelech a ve flow logu vypadají jako běžné překládání jmen) a zároveň dovolí kompromitovanému agentovi překládat jména přes server, který v tomhle clusteru nikdo neřídí.

  Původní záměr toho rozšíření byl legitimní — pokrýt NodeLocal DNSCache na link-local adrese node, kterou žádný pod/namespace selector nematchne. Jenže obojí jde mít najednou: pravidlo má teď `to` se **dvěma** peery — `namespaceSelector: {}` (in-cluster CoreDNS/kube-dns; pody míří na Service ClusterIP, ta se DNATuje na pod CoreDNS dřív, než většina CNI vyhodnotí egress, takže matchovat musí ten pod) a `ipBlock: 169.254.0.0/16` (RFC 3927 link-local, kde NodeLocal DNSCache odpovídá). Ani jeden nemůže být externí resolver: selector umí vybrat jen pody **tohoto** clusteru a link-local je z definice neroutovatelný mimo link. Žádný kompromis tedy nebyl potřeba.

  Nový `networkPolicy.dnsCidrs` (default `["169.254.0.0/16"]`) pokrývá dva zbylé případy, které tohle nepokryje: NodeLocal DNSCache v kube-dns-ClusterIP režimu (cíl zůstane ClusterIP a nikdy se nedatuje — přidat jeho `/32`) a upstream resolver mimo cluster (přidat jeho `/32`). Stejná oprava provedena i ve flat manifestu, který měl DNS pravidlo rozšířené shodně.

- **[2026-08-09] Výchozí `NetworkPolicy` odřezávala agenta od dvou ze tří míst, kam potřebuje mluvit — chart s výchozími hodnotami tedy nasadil nefunkčního agenta (chart 0.5.0).** Default-deny egress povoloval jen DNS (53) a TCP/443. Propadly tím:
  1. **Kubernetes API server.** Není obecně na 443 — kubeadm/k3s/Talos ho servírují na 6443, a ClusterIP `kubernetes.default.svc` se DNATuje na ten endpoint dřív, než většina CNI vyhodnotí egress policy, takže „443 kamkoliv" ho nepokrývá. Bez přístupu na API server agent nemá co reportovat — reportování počtů nodů/podů/namespaců je jeho jediná práce. Bylo to vedené jako známý gotcha v `CLAUDE.md` s odkazem na `networkPolicy.extraEgressRules`, ale výchozí stav zůstal rozbitý; známý problém s dokumentovaným workaroundem je pořád rozbitý výchozí stav.
  2. **Platformní API na jiném portu než 443** — včetně Sencai's **vlastního** in-cluster nasazení, které míří na `http://sencai-backend.sencai.svc.cluster.local:8080`. Port 8080 nebyl v povolených portech vůbec. Že si toho nikdo nevšiml, má jedinou příčinu: flat manifest, kterým je to nasazené, žádnou NetworkPolicy neměl — oba artefakty se rozešly.

  Nový výchozí stav: DNS (53, UDP+TCP, bez `to` selectoru — pravidlo jen s `ports` platí na všechny cíle, takže funguje i s NodeLocal DNSCache na link-local adrese node, kterou žádný pod/namespace selector nematchne), platformní API na portu **odvozeném z `sencai.apiUrl`** (nový `templates/_helpers.tpl`, `sencai-agent.apiPort` — explicitní `:port`, jinak 443 pro https / 80 pro http; `helm template` s neplatnou/relativní URL fail-clouduje s vysvětlením), a kube-apiserver na `networkPolicy.kubeApiServer.ports` (výchozí `[443, 6443]`).

  **Proč porty a ne cíle:** `namespaceSelector` na `kube-system` byl zamítnut — na GKE/EKS/AKS control plane v clusteru vůbec není (není co selectovat) a na kubeadm je apiserver `hostNetwork` static pod, jehož provoz nese IP **node**, kterou pod/namespace selectory nematchnou; takové pravidlo by bylo rozbité na každém managed clusteru. Helm `lookup` živého endpointu byl zamítnut taky — vrací prázdno při `helm template`/`--dry-run` (vyrenderovaná policy by se lišila od nainstalované) a IP control plane se může změnit (rotace, HA failover), což by z funkční instalace udělalo tichý výpadek dlouho po instalaci. Kdo svůj control-plane CIDR zná, zúží ho přes `networkPolicy.kubeApiServer.cidrs`.

  `networkPolicy.httpsPort` **odstraněn**; když ho někdo nastaví, render skončí chybou s vysvětlením místo aby se override tiše ignoroval. `policyTypes` zůstává jen `Egress` — ingress default-deny by zablokoval kubeletí probes (chodí z node IP). Flat manifest dostal ekvivalentní NetworkPolicy (dřív žádnou neměl); port platformního API je v něm natvrdo, protože YAML soubor si ho odvodit neumí — hlavička souboru proto přidala krok 3b, který na to upozorňuje, a jako konkrétní příklad uvádí právě naše vlastní nasazení na 8080.

- **[2026-08-09] Chyběl `livenessProbe` i `readinessProbe` — v obou artefaktech, a to u workloadu, jehož zdokumentovaná porucha je „běží a nedělá nic".** Binárka do dneška neměla žádný HTTP povrch, takže probe nešel napsat vůbec. `sencai-agent` (`internal/k8s/health.go`, sourozenecký repo) teď servíruje `/healthz` (liveness) a `/readyz` (readiness) na `SENCAI_HEALTH_ADDR` (default `:8081`) a oba artefakty na ně míří pojmenovaným portem `health`.

  **Liveness** se ptá „postupuje register→heartbeat smyčka?" a je záměrně **nezávislá na dostupnosti backendu** — restart cizí výpadek neopraví a liveness navázaná na vzdálenou závislost udělá z jednoho incidentu fleet-wide CrashLoopBackOff. **Readiness** se ptá na to provozně zajímavé (zaregistrováno A backend přijímá heartbeaty); před tímhle workloadem není žádná Service, takže její selhání nic neodřízne — přináší viditelný, alertovatelný NotReady a gating rolloutu: s `maxUnavailable: 0`/`maxSurge: 1` se nový pod, který se nedokáže zaregistrovat, nikdy nestane Ready, takže rollout uvázne místo aby nahradil funkční pod rozbitým. Ani jeden endpoint nevrací statickou 200 — statický health je horší než žádný, protože z rozbitého stavu udělá zelené zaškrtnutí; tělo nese důvod, který ukáže `kubectl describe pod`. `exec` probe byl zamítnut: image je `FROM scratch`, znovu spuštěný potomek nevidí in-memory stav rodiče.

  `health.enabled: false` odstraní probes **a zároveň** nastaví `SENCAI_HEALTH_ADDR: ""` (obojí musí jít spolu, jinak kubelet probuje port, kde nikdo neposlouchá). ⚠️ **Probes vyžadují image z `sencai-agent`'s `cmd/k8sagent` od 2026-08-09** — se starším image je výsledek CrashLoopBackOff způsobený probes, ne agentem.

- **[2026-08-09] `sencai.organisationId` / `SENCAI_ORGANISATION_ID` bylo v `README.md`, `values.yaml` i ve flat manifestu vedené jako povinné — kód ho povinné nemá.** `sencai-agent`'s `internal/k8s/config.go` ho čte jako volitelné (fail-closed validace vyžaduje jen `SENCAI_API_URL`/`SENCAI_CLUSTER_NAME`/`SENCAI_REGISTRATION_TOKEN`), a `sencai-backend`'s `RegisterHandler` cílovou organizaci odvozuje z registračního tokenu — dodaná hodnota slouží **jen** jako konzistenční kontrola a registrace se s ní odmítne (400), pokud ukazuje na jinou organizaci než token. Pravdu má tedy kód: dokumentace opravena na „volitelné". Není to kosmetika — „povinné" pole, jehož nesprávná hodnota jediná dokáže rozbít jinak platnou registraci, posílá operátora vyplnit něco, co má nechat prázdné.

- `imagePullPolicy` přepnuta na `Always` v manifestu i v Helm values. Výchozí tag je
  `dev-latest`, tedy pohyblivý — s `IfNotPresent` si uzel nechá první stažený image
  navždy a nová verze se nikdy nenasadí. Zákeřné na tom je, že `rollout` skončí
  úspěšně a nic to neohlásí; poznáš to jedině podle toho, že se chování nezměnilo.
  Narazili jsme na to 2026-08-09 při ověřování perzistence identity: pod běžel starý
  build a chvíli to vypadalo jako chyba v novém kódu. Kdo si připne konkrétní verzi,
  může si `IfNotPresent` vrátit — u neměnného tagu je správně.


### Added

- **Namespace-scoped `Role`/`RoleBinding` pro perzistenci identity agenta (uzavírá CrashLoopBackOff nález, 2026-08-08).** Agent dřív neukládal svou registrační identitu (`agentId`+`connectionToken`) nikam mimo paměť procesu — každý restart podu (rollout, upgrade uzlu, OOM kill, evikce) se registroval od nuly. Registrační token má výchozí TTL 24 h (strop 7 dní, viz `sencai-backend/internal/k8sagent/regtoken.go`), takže restart po expiraci tokenu končil `Fatalf`/exit 1 na permanentně odmítnuté re-registraci — **CrashLoopBackOff, ze kterého se agent sám nikdy nedostal**. `sencai-agent` (`internal/k8s/identity.go`, sourozenecký repo) teď po první úspěšné registraci uloží identitu do Kubernetes Secretu ve vlastním namespace a při startu ji přednostně použije — na registraci sáhne jen když žádná uložená identita není nebo je prokazatelně neplatná (heartbeat vrátí 404). Agent na Secrety dřív neměl žádné právo; nové `Role`+`RoleBinding` (`helm/sencai-agent/templates/role.yaml`+`rolebinding.yaml`, flat manifestu `manifest/sencai-agent-deployment.yaml`) grantují **jen** `get`/`update` na jeden konkrétní, jménem omezený Secret (`resourceNames`) a samostatně `create` (Kubernetes RBAC neumí `resourceNames` omezit na `create` — objekt při vytváření ještě neexistuje, aby ho API server mohl matchnout) — nikdy ClusterRole, nikdy `patch` (agent dělá get-then-update, ne patch). Nové `SENCAI_IDENTITY_SECRET_NAME` v `ConfigMap` (Helm: release-name-prefixed `{{ .Release.Name }}-sencai-agent-identity`; flat manifest: pevné `sencai-agent-identity`) — Role/RoleBinding v obou artefaktech odkazují na identický název. Chart `version` bump `0.3.0` → `0.4.0`.

  **Re-registrace je záměrně omezená, ne neomezená smyčka.** Když heartbeat vrátí 404 (server záznam nezná), agent identitu zahodí a zaregistruje se znovu — ale opakovaná re-registrace je limitovaná stropem pokusů (5) **a** minimální prodlevou mezi pokusy (`ReRegistrationCooldown`, výchozí 5 min, nezávislá na `SENCAI_HEARTBEAT_INTERVAL`) — bez toho by smyčka „404 → registruj → 404 → registruj" každých 30 s (nebo méně, pokud operátor `SENCAI_HEARTBEAT_INTERVAL` zkrátí) zaplavovala backend. Po vyčerpání stropu agent vrátí chybu a skončí nenulovým exit kódem — vidiitelný CrashLoopBackOff, který operátor může řešit (typicky obnovení registračního tokenu), místo tichého nekonečného opakování. Viz `sencai-agent/CHANGELOG.md` pro plný popis mechanismu.

### Removed

- **Nepoužívaná RBAC oprávnění na `services`/`deployments`/`daemonsets` z `ClusterRole` odstraněna (ClusterRole, ne funkční změna).** `sencai-agent`'s `internal/k8s/collector.go` čte výhradně `Nodes().List()`, `Pods(NamespaceAll).List()` a `Namespaces().List()` — grep přímo v kódu potvrdil, že žádný jiný resource type se nikdy nečte. `list`/`watch` na `services`, `list`/`watch` na `deployments` a `get`/`list`/`watch` na `daemonsets` byly od začátku nepoužívaná standing oprávnění, nejspíš přenesená z rané verze agenta, která tyhle zdroje plánovala číst, ale nikdy nečetla. Odstraněno v Helm chartu (`templates/clusterrole.yaml`) i flat manifestu (`manifest/sencai-agent-deployment.yaml`) — `nodes`/`pods`/`namespaces` beze změny.

### Changed

- **[2026-08-09] Dokumentace srovnána se skutečným stavem chartu a manifestu (doc-only, žádná změna chování).** Ověřováno proti kódu a proti `helm template`, ne proti poznámkám — a čtyři tvrzení se ukázala jako nepravdivá:
  - **`README.md`'s tabulka „ClusterRole Permissions" pořád uváděla `services`/`deployments`/`daemonsets`**, tedy práva odstraněná o den dřív (viz „Removed" výše). README tak popisovalo širší oprávnění, než chart reálně grantoval — u bezpečnostní tabulky nejhorší možný směr chyby. Přepsáno na skutečný stav (`nodes`/`pods`/`namespaces`) a doplněno o druhý objekt, namespace-scoped `Role` pro identity Secret, který v README chyběl úplně. Historie odstranění ponechána jako datovaná poznámka pod tabulkou.
  - **`CLAUDE.md` označovalo backend heartbeatu za „Strapi content-type" a uvádělo cestu `POST /api/k8s-agents/<id>/heartbeat`.** Obojí špatně: Strapi i její databáze byly smazané 2026-07-30, a skutečná cesta má prefix `/api/v1` (ověřeno v `sencai-agent/internal/k8s/client.go`). Opraveno v `CLAUDE.md` i v README diagramu.
  - **`CLAUDE.md` dvakrát odkazovalo na repo-root `SECURITY-AUDIT.md`, který neexistuje** (`find` nenašel nic) — byl sloučen do `SECURITY-BACKLOG.md` a ten je od 2026-07-29 v `ai-context-staging/security/`. Odkazy přesměrovány.
  - **`README.md`'s Quick Start začínal `helm repo add sencai https://charts.sencai.space`.** Byl to no-op pro příkaz hned pod ním (ten instaluje z lokální cesty `./helm/sencai-agent`) a v tomhle repu **nic chart nebalí ani nepublikuje** — `ci.yml` pouští jen `helm lint`, release workflow neexistuje. Krok odstraněn; zda ta doména vůbec existuje, se v tomhle průchodu neověřovalo a je to v textu přiznané, ne zamlčené.

  Doplněno navíc: sekce o `imagePullPolicy: Always` (v `CLAUDE.md` chyběla úplně, byla jen tady v CHANGELOGu), sekce o perzistenci identity v README, a přesnější popis CI — `ci.yml` nemá `pull_request` trigger (PR tedy neproběhne CI vůbec) a jeho krok „Validate manifests" je `find … -exec echo`, který nic netvrdí a selhat nemůže.

  **Empiricky ověřeno na helm v3.19.4** (ne z poznámek): `helm lint` projde s `0 chart(s) failed` i na vstupu, kde `helm template` selže — potvrzuje gotchu, kterou `CLAUDE.md` popisuje. Fail-closed guardy v `networkpolicy.yaml` fungují, jak dokument tvrdí: prázdné `kubeApiServer.ports` i port mimo rozsah render odmítnou. Render s výchozími hodnotami dává `kind: Deployment` s `replicas: 1`, `imagePullPolicy: Always`, probes na `/healthz`+`/readyz` na portu 8081, ClusterRole jen s `nodes`/`pods`/`namespaces` a `Role` omezenou přes `resourceNames`; `sencai.apiUrl` s `:8080` se správně propíše do egress pravidla jako port 8080.

- **Workload přepnut z `DaemonSet` na `Deployment` s `replicas: 1` (nález z prvního živého multi-node nasazení, GKE `gke-sencai-dev`, 2 uzly, 2026-08-08).** Agent se zaregistroval a posílal heartbeat se správnými čísly, ale vyrobil **dva záznamy o jednom clusteru** — `document_id 88977349674f78ce094237143b2fb2dd` a `document_id e7796ed683718d470443612006f9d6a6`, oba `cluster_name: gke-sencai-dev`, `node_count: 2`, `pod_count: 73`. Příčina: DaemonSet naplánoval jeden pod na každý node, každý pod se zaregistroval nezávisle s vlastním `connection_token`. Obsah `k8s-agents` content-typu je **cluster**, ne node, a per-node nasazení nepřináší nic navíc — `sencai-agent`'s `internal/k8s/collector.go` čte výhradně clusterová data přes API server (`Nodes().List()`, `Pods(NamespaceAll).List()`, `Namespaces().List()`), agent nikde nečte vlastní `NODE_NAME`/`spec.nodeName`, takže neví (a nepotřebuje vědět), na kterém node běží. Na clusteru s 10 uzly by to bylo 10 duplicitních "clusterů" ve fleet přehledu. `manifest/sencai-agent-daemonset.yaml` → `manifest/sencai-agent-deployment.yaml` a `helm/sencai-agent/templates/daemonset.yaml` → `templates/deployment.yaml` (oba `git mv`, `kind: Deployment`, `replicas: 1`, `updateStrategy` → `strategy` s `maxUnavailable: 0`/`maxSurge: 1` — u jedné repliky drží heartbeat nepřerušený i během rolloutu). `values.yaml` doplněno o `replicaCount: 1`. Tolerations pro control-plane node (`node-role.kubernetes.io/master`/`control-plane`) ponechány v obou artefaktech — na malém/single-node clusteru může být jediný schedulovatelný node právě control-plane a tolerance nic nestojí. RBAC (`ClusterRole`) a security context beze změny. Chart `version` bump `0.2.0` → `0.3.0` (user-facing workload-kind change). Duplicitní `k8s-agent` záznamy z tohoto nálezu se čistí mimo tenhle repo, přímo v databázi.

- **DaemonSet image switched from `sencai-agent` to a new, dedicated `sencai-k8s-agent` image — the previously "deployable" image ran and did nothing.** `sencai-agent`'s `CLAUDE.md` documents the finding this closes: `ghcr.io/sencai-space/sencai-agent` is the HOST-fleet binary (`cmd/enroll.go`/`cmd/start.go`, mTLS-enrolls into `agent-gateway`) — it never once read any of the four env vars this chart/manifest sets (`SENCAI_API_URL`/`SENCAI_CLUSTER_NAME`/`SENCAI_ORGANISATION_ID`/`SENCAI_REGISTRATION_TOKEN`; `os.Getenv("SENCAI_PUSHGATEWAY_URL")` was, and remains, the only env var referenced anywhere in that binary). The DaemonSet has therefore always deployed a container that starts, reports Healthy, and does nothing at all. `sencai-agent` gained a new build target closing this gap: `cmd/k8sagent/main.go` + `internal/k8s/*` (register/heartbeat against sencai-backend's real, verified `POST /api/v1/k8s-agents/register`+`/heartbeat` contract, `k8s.io/client-go` in-cluster clientset for node/pod/namespace counts + server version), built via a new `Dockerfile.k8sagent` and published as `ghcr.io/sencai-space/sencai-k8s-agent:dev-latest` alongside the existing image (new `publish-dev` CI job in that repo — see its own CHANGELOG.md, no such job previously existed there either). `manifest/sencai-agent-daemonset.yaml` and `helm/sencai-agent/values.yaml` both updated (the two files this repo's own docs/CLAUDE.md already warn are hand-maintained in parallel, no generator) — every env var name is unchanged, so no ConfigMap/Secret template needed to change. `README.md`/`CLAUDE.md` corrected to describe the new image/binary; `renovate.json` needed no config change (it tracks whatever image name appears in the manifests generically, no hardcoded package name). Chart `version` bumped `0.1.1` → `0.2.0` (user-facing default-image change, per this repo's own versioning convention); `appVersion` left unchanged (still tracks the `sencai-agent` repo's own release cadence, not this packaging change).

### Fixed (the deployed image path did not exist — k8s-agent was undeployable, 2026-08-08)

- **Every reference pointed at `ghcr.io/sencai/sencai-agent`, which does not exist.** The
  platform's registry org is `sencai-space`, not `sencai`. Verified both directions with
  `docker manifest inspect`: `ghcr.io/sencai/sencai-agent:dev-latest` fails to resolve, while
  `ghcr.io/sencai-space/sencai-agent:dev-latest` returns a real manifest. Anyone applying this
  chart or manifest got a guaranteed `ImagePullBackOff` — the agent could never have run.
- Corrected in all 9 occurrences across 6 files: the two that are functional
  (`manifest/sencai-agent-daemonset.yaml`, `helm/sencai-agent/values.yaml`), `renovate.json`
  (which had therefore been silently tracking a nonexistent image and could never have proposed
  an update), and the documentation in `README.md`, `CLAUDE.md`, `CHANGELOG.md`.
- **Why it went unnoticed:** this repo ships no application code and has no CI that deploys the
  chart, so nothing ever resolved the reference. A one-character-class difference in a string
  that only fails at `kubectl apply` time is invisible to every check that runs here.
- Manifest re-validated after the change (7 documents: Namespace, ServiceAccount, ClusterRole,
  ClusterRoleBinding, ConfigMap, DaemonSet).
- Found while assessing readiness for the LiveSystems demo, whose "read and manage the running
  Kubernetes stack" segment depends entirely on this agent being deployable.


### Fixed

- **Missing registration Secret in Helm chart (B.4, sencai-e2e TESTING-RESULTS-COVERAGE.md).**
  `templates/daemonset.yaml` has always referenced a Secret named
  `<release>-sencai-agent-secret` (key `registrationToken`) that no template in
  the chart ever created — `helm install`/`helm template` rendered a DaemonSet
  pointing at a nonexistent Secret, so every agent pod would get stuck in
  `CreateContainerConfigError` on a real cluster. Added
  `templates/secret.yaml`, generating that exact Secret from
  `sencai.registrationToken` (base64-encoded via `b64enc`, `Opaque` type),
  named to match what the DaemonSet already expects. The value is now also
  validated with `required` so `helm install`/`helm template` fails fast with
  a clear message instead of silently rendering a Secret with an empty token.
  (The flat manifest, `manifest/sencai-agent-daemonset.yaml`, was never
  affected — it always documented the Secret as a manual `kubectl create
  secret` step; only the Helm chart's implicit "wired via `--set`" promise
  in the README was broken.)

- **CLAUDE.md repo tree.** Added `renovate.json` to the "Architektura repozitáře" file listing, which was missing it since the config's introduction.

### Added

- **Renovate for Docker image tracking (F4.SECOPS.03).** New `renovate.json` (Helm-chart-only directory, no `package.json`/`Dockerfile` — `docker` manager only, tracks the `ghcr.io/sencai-space/sencai-agent` image tag referenced in `helm/sencai-agent/values.yaml` and `manifest/sencai-agent-daemonset.yaml`).

- **Default-deny egress NetworkPolicy (SEC-265).** New `templates/networkpolicy.yaml`
  in the Helm chart restricts DaemonSet pod egress to DNS (53) and HTTPS (443)
  only, configurable via `networkPolicy.*` values (`create`, `httpsPort`,
  `dnsPort`, `extraEgressRules`). Mitigates lateral-movement/exfiltration risk
  from the cluster-privileged agent container.

### Changed

- **Hardening: seccomp profile (SEC-264).** Added `seccompProfile: RuntimeDefault`
  to both pod-level and container-level `securityContext` in the Helm chart
  (`values.yaml`, `templates/daemonset.yaml`) and the flat manifest
  (`manifest/sencai-agent-daemonset.yaml`).
- **Hardening: narrowed ClusterRole (SEC-259).** Removed the `get` verb from
  `pods`, `services`, and `deployments` in the ClusterRole (Helm chart +
  flat manifest) — the agent only reports counts via `list`/`watch` and never
  needs a single named object's full spec. `nodes` and `daemonsets` keep `get`
  (legitimately used for capacity/self-inspection).

- **Helm chart skeleton (F2.AGT.10).** Initial `helm/sencai-agent/` Helm chart with
  Chart.yaml (apiVersion v2, version 0.1.0), values.yaml with all key configuration
  options (`image.repository`, `sencai.apiUrl`, `sencai.registrationToken`,
  `sencai.clusterName`, `rbac.create`, resource limits), DaemonSet template with
  hostPID/hostNetwork/hostIPC disabled and read-only root filesystem, ClusterRole
  with read-only permissions on nodes/pods/namespaces/services/deployments/daemonsets,
  ClusterRoleBinding, ServiceAccount, and ConfigMap templates.

- **Single-file manifest (F2.AGT.10).** `manifest/sencai-agent-daemonset.yaml` —
  flat Kubernetes manifest covering Namespace, ServiceAccount, ClusterRole,
  ClusterRoleBinding, ConfigMap, and DaemonSet for installations without Helm.
  Tolerations for master/control-plane nodes included by default.
