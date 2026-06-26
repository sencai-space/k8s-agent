# Changelog — k8s-agent

All notable changes to the Sencai Kubernetes Fleet Agent.

Format: [Keep a Changelog](https://keepachangelog.com/) | Versioning: [Semantic Versioning](https://semver.org/)

---

## [Unreleased]

### Added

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
