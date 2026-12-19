# CLAUDE.md — k8s-agent

Helm chart (`helm/sencai-agent`) a flat manifest (`manifest/`) pro in-cluster Kubernetes agenta v clusteru zákazníka. **Žádný aplikační kód**: binárka a image
(`sencai-k8s-agent`) se staví v repu `sencai-agent` (`cmd/k8sagent`). Agent mluví jen se `sencai-backend` (`/api/v1/k8s-agents/*`, hlavička `X-K8s-Agent-Token`) a s Kubernetes API; nezaměňovat s `agent-gateway` (host-fleet agenti).

## Ověření

- `scripts/check.sh` (`--quick` = helm lint + render gates + shellcheck; bez argumentu navíc parita chartu a manifestů `scripts/check-inventory.sh` a kubeconform `scripts/validate-manifests.sh`, ten stahuje schémata, potřebuje internet a kubeconform nebo docker). Stejný příkaz běží v CI v jobu `check` (image s helm 3.14).
- Gate `must_fail` ověřuje, že chart odmítne špatné hodnoty; `helm lint` sám o sobě chyby renderu nechytá. Neodstraňovat.
- Nic se tu nebuilduje (žádné `go.mod`, `package.json`, `Dockerfile`); release chartu je ruční pipeline `release-chart` s `IMAGE_TAG` a `CHART_VERSION`.

## Invarianty (a proč)

- **Chart a flat manifest se udržují ručně paralelně** (žádný generátor). Změna RBAC, securityContextu, NetworkPolicy, probes, inventory nebo Secret Injection patří do obou; drift chytá `scripts/check-inventory.sh`.
- **Workload je `Deployment` s `replicas: 1`**, ne DaemonSet: DaemonSet dělal jednu nezávislou registraci clusteru na node.
- **Identita agenta se persistuje do Secretu** přes Role/RoleBinding omezenou na `resourceNames`; bez toho se agent po restartu zaregistruje znovu a ve fleetu vznikne duplicita.
- **`image.tag` je povinný** (chart bez něj odmítne vyrenderovat, VULN-13) a `imagePullPolicy: Always` u pohyblivého tagu není volitelná (jinak rollout hlásí úspěch a běží starý kód).
- **V NetworkPolicy se nikdy nevynechává pole `to`/`ports`**: pravidlo bez nich je allow-all-egress. Proto prázdné `networkPolicy.kubeApiServer.ports` chart odmítne.
- **Secret Injection a Traffic switching jsou opt-in**: Role jen v uvedených namespace, `resourceNames`, verby jen `get`/`update` u `traefikservices`, nikdy ClusterRole; chart odmítne `kube-system`, `sencai-system` a duplicity.
- **Jména labelů a anotací v admission policy** jsou kontrakt s `sencai-agent/internal/k8s/secretinject.go`; pravidla v `_helpers.tpl` zrcadlí `parseSecretInjectionConfig` a `parseInventoryConfig` v `sencai-agent`. Změna jedné strany bez druhé = RBAC, které agent nepoužije, nebo policy, která mu zakáže vlastní zápisy.
- Žádný zdrojový kód se sem nepřidává; chování agenta se mění v `sencai-agent`.
- Verzování: bump `Chart.yaml` `version` při každé user-facing změně; `appVersion` jen při nové verzi agenta.

## Pasti

- Flat manifest má port platformního API natvrdo (chart ho odvozuje z `sencai.apiUrl`): srovnat s `SENCAI_API_URL`.
- Probes `/healthz`, `/readyz` existují až v image od 2026-08-09; starší image CrashLoopuje.
- Komentáře v templates a manifestech jsou anglicky (konzistence souboru).

## Podrobně

- Podrobně: `claude-workspace/repos/k8s-agent/purpose.md` (repo sencai/claude-workspace) — účel, vztah k sencai-agent a agent-gateway
- Podrobně: `claude-workspace/repos/k8s-agent/workload-identity.md` (repo sencai/claude-workspace) — Deployment a persistence identity
- Podrobně: `claude-workspace/repos/k8s-agent/secret-injection-traffic.md` (repo sencai/claude-workspace) — Secret Injection, Traffic switching
- Podrobně: `claude-workspace/repos/k8s-agent/cluster-inventory.md` (repo sencai/claude-workspace) — cluster inventory a měření
- Podrobně: `claude-workspace/repos/k8s-agent/image-pull-policy.md` (repo sencai/claude-workspace) — imagePullPolicy
- Podrobně: `claude-workspace/repos/k8s-agent/repo-layout-stack.md` (repo sencai/claude-workspace) — struktura repa, tech stack, CI
- Podrobně: `claude-workspace/repos/k8s-agent/conventions.md` (repo sencai/claude-workspace) — konvence udržování parity
- Podrobně: `claude-workspace/repos/k8s-agent/security-posture.md` (repo sencai/claude-workspace) — bezpečnostní posture chartu
- Podrobně: `claude-workspace/repos/k8s-agent/gotchas.md` (repo sencai/claude-workspace) — tabulka potíží a odkazy
