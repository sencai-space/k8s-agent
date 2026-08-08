# CLAUDE.md — k8s-agent

Helm chart + flat-manifest deployment artefakty pro Sencai Kubernetes Fleet
Agent (F2.AGT.10). **Tento repozitář neobsahuje žádný aplikační
zdrojový kód** — jen deklarativní YAML (Helm templates + jeden flat manifest).

---

## Účel

Repo balí a distribuuje nasazení Kubernetes-side monitoring agenta jako
**jednorepliková Deployment** v clusteru zákazníka (do 2026-08-08 to byl
DaemonSet — jeden pod na každý node; ukázalo se to jako chyba, viz sekce
„Workload: Deployment, ne DaemonSet" níže). Agent čte read-only přes
Kubernetes API (počty node/pod/namespace, verzi clusteru) a posílá heartbeat
na platformu Sencai každých 30 s.

**Název repozitáře je zavádějící** — `k8s-agent` zní jako "kód agenta", ale
skutečná Go binárka a její zdrojový kód žijí v sourozeneckém repu
[`sencai-agent`](../sencai-agent) (má vlastní `go.mod`, `README.md`,
`CLAUDE.md`). Tento repo pouze:

1. Balí již vybuildovaný image `ghcr.io/sencai-space/sencai-k8s-agent:dev-latest`
   (publikovaný ze `sencai-agent`, `cmd/k8sagent/` — samostatná binárka od
   host-fleet `sencai-agent` image, viz „Nezaměňovat s `agent-gateway`" níže)
   do Helm chartu (`helm/sencai-agent/`).
2. Nabízí alternativní jednosouborový manifest bez Helmu
   (`manifest/sencai-agent-deployment.yaml`).

**Nezaměňovat s `agent-gateway`** — to je C2 brána (Go, port 4400, WS+REST)
pro **host-fleet** agenty (on-host `sencai-agent` binárka na VM/serveru).
Kubernetes clustery jdou přes jinou cestu: Strapi content-type `k8s-agent`
heartbeat endpoint (`POST /api/k8s-agents/<id>/heartbeat`), ne přes
`agent-gateway`. Viz README.md sekce Architecture pro plný data-flow diagram.

---

## Workload: Deployment, ne DaemonSet (nález z 2026-08-08)

Repo do 2026-08-08 nasazoval agenta jako `DaemonSet` — jeden pod na každý
node clusteru. Na prvním reálném multi-node nasazení (GKE, 2 uzly) se
ukázalo, že to je chyba: obsah `k8s-agents` content-typu je **cluster**, ne
node — a `sencai-agent`'s `internal/k8s/collector.go` čte výhradně
clusterová data (`Nodes().List()`, `Pods(NamespaceAll).List()`,
`Namespaces().List()` přes API server), nikdy nic node-specifického. Agent
navíc nikde nečte vlastní `NODE_NAME`/`spec.nodeName` — o tom, na kterém
node běží, nemá ponětí a ani to nepotřebuje. Dva uzly → dva pody → **dva
nezávislé registrace téhož clusteru**, každá s vlastním
`connection_token`, obě hlásící identická čísla. Na clusteru s 10 uzly by
to bylo 10 duplicitních „clusterů" ve fleet přehledu.

Workload je proto od tohoto nálezu `Deployment` s `replicas: 1` (chart
`values.yaml` klíč `replicaCount`), v obou artefaktech
(`helm/sencai-agent/templates/deployment.yaml`,
`manifest/sencai-agent-deployment.yaml` — přejmenováno z
`sencai-agent-daemonset.yaml`). Tolerations pro control-plane node zůstaly
zachované (viz komentář přímo u nich v obou souborech) — na malém/single-node
clusteru může být jediný schedulovatelný node právě control-plane.

---

## Architektura repozitáře

```text
k8s-agent/
├── helm/sencai-agent/           # Helm chart (apiVersion v2, verze 0.3.0)
│   ├── Chart.yaml
│   ├── values.yaml              # veškerá konfigurace (image, replicaCount, sencai.*, rbac, networkPolicy, resources)
│   └── templates/
│       ├── deployment.yaml      # hlavní workload (Deployment, replicas: 1), securityContext hardening
│       ├── secret.yaml          # registrationToken Secret (b64enc, required)
│       ├── clusterrole.yaml     # read-only RBAC (SEC-259 narrowed verbs)
│       ├── clusterrolebinding.yaml
│       ├── serviceaccount.yaml
│       ├── configmap.yaml       # non-secret env (SENCAI_API_URL, SENCAI_CLUSTER_NAME, ...)
│       └── networkpolicy.yaml   # default-deny egress (SEC-265)
├── manifest/
│   └── sencai-agent-deployment.yaml  # flat single-file alternativa (bez Helmu)
├── .github/workflows/ci.yml     # helm-lint job
├── renovate.json                # Docker image tag tracking pro ghcr.io/sencai-space/sencai-k8s-agent (F4.SECOPS.03)
├── CHANGELOG.md
└── README.md
```

Žádný `go.mod`, `package.json` ani `Dockerfile` v tomto repu — nic se tu
nebuilduje, jen se aplikuje na cluster.

---

## Tech stack

| Vrstva | Technologie |
|--------|------------|
| Balení | Helm chart v2, chart verze `0.3.0`, appVersion `0.1.0` |
| Alternativa bez Helmu | Flat Kubernetes manifest (`kubectl apply -f`) |
| Workload | Kubernetes `Deployment` (`apps/v1`), `replicas: 1` — do 2026-08-08 `DaemonSet`, viz sekce „Workload: Deployment, ne DaemonSet" výše |
| RBAC | `ClusterRole` + `ClusterRoleBinding` (read-only, verby zúžené o `get` na pods/services/deployments — SEC-259) |
| Síťová izolace | `NetworkPolicy` (`networking.k8s.io/v1`) — default-deny egress, jen DNS (53) + HTTPS (443) — SEC-265 |
| Image | `ghcr.io/sencai-space/sencai-k8s-agent:dev-latest` — buildovaný a publikovaný ze **sencai-agent** (`cmd/k8sagent/`, ne odsud) |
| CI | GitHub Actions, `.github/workflows/ci.yml`, job `helm-lint` (helm v3.14.0 přes `azure/setup-helm@v4`) |

---

## Konvence

- **Žádný zdrojový kód se sem nepřidává.** Pokud potřebuješ změnit chování
  agenta (heartbeat logiku, metriky, retry/backoff), jdi do `sencai-agent`,
  ne sem.
- **Helm chart a flat manifest se udržují ručně paralelně** — neexistuje
  generátor, který by je syncoval. Při každé změně:
  - RBAC verbs → uprav `templates/clusterrole.yaml` **i** ClusterRole blok
    ve flat manifestu.
  - Security context / seccomp / capabilities → uprav `templates/deployment.yaml`
    **i** pod spec ve flat manifestu.
  - NetworkPolicy → flat manifest zatím nemá ekvivalent; pokud přidáváš,
    zdokumentuj mezeru nebo ji dorovnej.
- **Verzování:** bump `helm/sencai-agent/Chart.yaml` pole `version` při každé
  user-facing změně chartu; `appVersion` bump jen když trackuje novou verzi
  `sencai-agent` binárky/image.
- **CHANGELOG.md** — Keep a Changelog formát, sekce `## [Unreleased]`, entries
  tagované interními ticket ID (SEC-259, SEC-264, SEC-265, F2.AGT.10) —
  konzistentní se `SECURITY-AUDIT.md` / `PHASE-2-PLAN.md` číslováním
  v monorepu.
- Komentáře v Helm templates a manifestu: anglicky (existující konvence
  v tomto repu — na rozdíl od monorepo-wide české preference, zde nerozbíjet
  konzistenci souboru).

---

## Bezpečnostní posture (už implementováno v chartu)

- `runAsNonRoot: true`, UID 1000
- `readOnlyRootFilesystem: true`
- `allowPrivilegeEscalation: false`
- Všechny Linux capabilities dropped
- `seccompProfile: RuntimeDefault` (pod i container level) — SEC-264
- `hostPID`/`hostNetwork`/`hostIPC` vše `false`
- Default-deny egress `NetworkPolicy` — jen DNS (53) + HTTPS (443) — SEC-265
- ClusterRole verby zúžené — `pods`/`services`/`deployments` nemají `get`,
  jen `list`/`watch` (agent reportuje jen počty, ne plné specy) — SEC-259
- Registration token v Kubernetes Secret, nikdy v ConfigMap

Při jakékoliv budoucí úpravě RBAC nebo security contextu zvaž, zda nález
nekoliduje s `SECURITY-AUDIT.md` (root monorepo) — tento chart je jedním
z míst, kde už bylo několik nálezů (SEC-259/264/265) opraveno.

---

## Gotchas

| Problém | Příčina | Řešení |
|---------|---------|--------|
| Agent nemůže dosáhnout na Kubernetes API server po zapnutí NetworkPolicy | `networkPolicy.create: true` (default) omezuje egress na DNS+HTTPS; ne všechny CNI pluginy routují přístup na apiserver mimo pod/namespace-selector egress pravidla | Přidat apiserver ClusterIP/CIDR do `networkPolicy.extraEgressRules` (viz README Troubleshooting) |
| Heartbeat se nikdy nedostane do stavu `connected` v dashboardu | Chybí nebo je špatně nastavené `sencai.apiUrl` / `sencai.registrationToken` / `sencai.organisationId` (všechny tři povinné, default `""`) | Zkontrolovat všechny tři hodnoty + NetworkPolicy HTTPS egress na host z `sencai.apiUrl` |
| Změna v Helm chartu se neprojeví ve flat manifestu (nebo naopak) | Oba soubory jsou hand-maintained, žádný generátor je nedrží v syncu | Ručně zrcadlit změnu v obou (viz sekce Konvence výše) |
| CI helm-lint projde, ale nasazení selže na produkčním clusteru | `helm lint` neověřuje kompatibilitu s konkrétní verzí Kubernetes API ani chování konkrétní CNI | Ověřit proti compatibility matrix v README (K8s 1.24+, NetworkPolicy-enforcing CNI) |

---

## Kam jinam se podívat

- **`sencai-agent`** — Go zdrojový kód agenta; `cmd/k8sagent/` je ta binárka
  publikovaná jako image, který tento chart nasazuje (`sencai-k8s-agent`,
  jiná binárka/image než hlavní host-fleet `sencai-agent`), vlastní README/CLAUDE.md
- **`agent-gateway`** — C2 brána pro **host-fleet** agenty (jiná cesta než
  Kubernetes clustery, nezaměňovat)
- Root `CLAUDE.md` (`/home/lenovo/Desktop/Sencai/code/CLAUDE.md`) — celkový
  přehled monorepa, Fleet/Agent/Ops loop sekce
