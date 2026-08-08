# Changelog — k8s-agent

All notable changes to the Sencai Kubernetes Fleet Agent.

Format: [Keep a Changelog](https://keepachangelog.com/) | Versioning: [Semantic Versioning](https://semver.org/)

---

## [Unreleased]

### Fixed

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
