# Changelog — k8s-agent

All notable changes to the Sencai Kubernetes Fleet Agent.

Format: [Keep a Changelog](https://keepachangelog.com/) | Versioning: [Semantic Versioning](https://semver.org/)

---

## [Unreleased]

### Fixed

- **CLAUDE.md repo tree.** Added `renovate.json` to the "Architektura repozitáře" file listing, which was missing it since the config's introduction.

### Added

- **Renovate for Docker image tracking (F4.SECOPS.03).** New `renovate.json` (Helm-chart-only directory, no `package.json`/`Dockerfile` — `docker` manager only, tracks the `ghcr.io/sencai/sencai-agent` image tag referenced in `helm/sencai-agent/values.yaml` and `manifest/sencai-agent-daemonset.yaml`).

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
