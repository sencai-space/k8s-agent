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

1. Balí již vybuildovaný image `registry.gitlab.livesystems.cz/sencai/sencai-agent/sencai-k8s-agent:dev-latest`
   (publikovaný ze `sencai-agent`, `cmd/k8sagent/` — samostatná binárka od
   host-fleet `sencai-agent` image, viz „Nezaměňovat s `agent-gateway`" níže)
   do Helm chartu (`helm/sencai-agent/`).
2. Nabízí alternativní jednosouborový manifest bez Helmu
   (`manifest/sencai-agent-deployment.yaml`).

**Nezaměňovat s `agent-gateway`** — to je C2 brána (Go, port 4400, WS+REST)
pro **host-fleet** agenty (on-host `sencai-agent` binárka na VM/serveru).
Kubernetes clustery jdou přes úplně jinou cestu: `sencai-backend`'s
`k8s-agent` content-type, tedy `POST /api/v1/k8s-agents/register` +
`POST /api/v1/k8s-agents/{id}/heartbeat` (hlavička `X-K8s-Agent-Token`),
**ne** přes `agent-gateway`. Viz README.md sekce Architecture pro plný
data-flow diagram.

> Tenhle odstavec do 2026-08-09 mluvil o „Strapi content-type" a uváděl
> cestu `POST /api/k8s-agents/<id>/heartbeat` — obojí bylo špatně. Strapi
> i její databáze byly smazané 2026-07-30 (viz monorepo `CLAUDE.md`) a
> skutečná cesta má prefix `/api/v1` (ověřeno v
> `sencai-agent/internal/k8s/client.go`, ne z poznámek).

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

## Perzistence identity agenta — Role/RoleBinding (nález z 2026-08-08)

Přepnutí na jednu repliku výše vyřešilo duplicitní registrace napříč uzly,
ale nechalo otevřenou příbuznou díru: agent si registrační identitu
(`agentId`+`connectionToken`) neukládal nikam mimo paměť procesu.
**Každý** restart podu — rollout, upgrade uzlu, OOM kill, evikce, cokoliv —
se registroval od nuly. Registrační token má výchozí TTL 24 h (strop
7 dní), takže restart po expiraci tokenu znamenal permanentně odmítnutou
re-registraci → `Fatalf` → exit 1 → **CrashLoopBackOff, ze kterého se agent
sám nikdy nedostal**. I "úspěšný" restart navíc znamenal nový duplicitní
záznam clusteru na serveru (tenhle půl problému řeší server, ne agent).

`sencai-agent`'s `internal/k8s/identity.go` po první úspěšné registraci
uloží identitu do Kubernetes Secretu ve **vlastním namespace** agenta a při
každém startu ji přednostně načte — na `/register` sáhne jen tehdy, když
žádná uložená identita není, nebo je prokazatelně neplatná (heartbeat
vrátí 404, viz `sencai-backend/internal/k8sagent/handler.go`'s
`HeartbeatHandler` — kolabuje "neznámý agent" i "špatný token" do stejné
404, existence-oracle-safe by design). Detail mechanismu a bounded
re-registrace (strop pokusů + cooldown, aby opakovaná 404 nezaplavila
backend) je v `sencai-agent/CHANGELOG.md`.

Agent na Secrety dřív **neměl žádné právo** — proto nová `Role`+
`RoleBinding` v obou artefaktech (`helm/sencai-agent/templates/role.yaml`+
`rolebinding.yaml`, flat manifestu `manifest/sencai-agent-deployment.yaml`),
zúžená stejnou disciplínou jako SEC-259 výše:

- **Namespace-scoped `Role`, nikdy `ClusterRole`** — identita agenta patří
  výhradně do jeho vlastního namespace.
- **`resourceNames`** omezuje `get`/`update` na jeden konkrétní, jménem
  pojmenovaný Secret (`sencai-agent-identity` ve flat manifestu,
  `{{ .Release.Name }}-sencai-agent-identity` v Helmu — stejná hodnota,
  kterou dostává `SENCAI_IDENTITY_SECRET_NAME` v `ConfigMap`).
- **`create`** je samostatné pravidlo bez `resourceNames` — Kubernetes RBAC
  neumí omezit `create` podle jména objektu (objekt při vytváření ještě
  neexistuje, aby ho API server mohl matchnout). Přesto agentův kód nikdy
  nevytvoří nic jiného než ten jeden Secret pojmenovaný přesně podle
  `SENCAI_IDENTITY_SECRET_NAME`.
- **`patch` záměrně chybí** — `SaveIdentity` dělá get-then-update, ne
  patch.

---

## Secret Injection — RBAC per namespace + admission policy (chart 0.7.0, 2026-09-14)

`sencai-agent` umí `k8s_secret.apply`/`delete` (zapsat jednu hodnotu do jednoho
klíče Kubernetes Secretu) a jeho dokumentace i UI platformy tvrdily, že práva
k tomu vyrábí tenhle chart. Nevyráběl je a UI snippet `secretInjection:` Helm
tiše ignoroval. Agent se zapnutou funkcí hlásil každý namespace jako
`rbac missing on secrets`.

- **Opt-in per namespace, výchozí vypnuto.** `secretInjection.enabled` +
  `namespaces` → v každém namespace `Role`+`RoleBinding` s přesně
  `get, create, update, delete` na `secrets`. Nikdy `ClusterRole`, nikdy
  `patch/list/watch` — to jsou právě ta čtyři slovesa, na která se agent ptá
  přes SelfSubjectAccessReview.
- **Role nejde zúžit na jména Secretů** (Secret si zákazník volí za běhu),
  takže uvnitř namespace RBAC dovolí víc než agent. Hranici po Secretu drží
  agent (`refused_not_owned`) a — na Kubernetes 1.30+ — `ValidatingAdmissionPolicy`:
  pro požadavky SA agenta API server odmítne CREATE/UPDATE/DELETE Secretu bez
  vlastnických labelů a anotace `sencai.space/writer` rovné té SA (u UPDATE a
  DELETE musí nést kontrakt i uložený objekt). Platí ve všech namespace kromě
  vlastního (tam leží identity Secret bez labelů).
- **Render odmítne totéž co agent**: `kube-*`, vlastní namespace, ne-DNS-1123,
  duplicity, > 50, `enabled` bez namespaces a naopak, `enabled` jako string.
  ⚠️ Pravidla jsou kopie `parseSecretInjectionConfig` — měnit jen společně.
- **`checksum/config` na podu** — agent čte env jen při startu. Důsledek:
  **první upgrade na 0.7.0 jednou restartuje pod agenta** i beze změny values.
- `admissionPolicy.mode: auto` rozhoduje podle `.Capabilities` — na `helm
  install` z discovery, v `helm template` (bez clusteru) policy chybí, dokud
  nepředáš `--api-versions admissionregistration.k8s.io/v1/ValidatingAdmissionPolicy`.
  CI to dělá. Kdo čte výstup `helm template` a policy nevidí, díval se bez
  toho flagu.
- Namespace musí existovat — Helm neumí vyrobit Role v neexistujícím
  namespace a chart namespace záměrně nezakládá (opt-in se týká existujícího
  workloadu, ne nového místa).

---

## Traffic switching — Role per namespace s resourceNames (CLOUD-36, 2026-11-20)

`sencai-agent` umí `k8s_traffic.switch`/`rollback`: váhy `<name>-blue`/`<name>-green` jednoho Traefik `TraefikService`, jen v podepsané obálce od platformy a jen pro objekty z lokálního allowlistu. Chart k tomu má opt-in `trafficSwitch.{enabled,objects}` (výchozí vypnuto): ConfigMap `SENCAI_TRAFFIC_*` a v každém namespace `Role`+`RoleBinding` (`traffic-rbac.yaml`) s `get, update` na `traefikservices` zúženě přes `resourceNames` a `get` na `endpoints`. Nikdy ClusterRole, nikdy `patch`/`list`/`create`/`delete`. Render odmítne `kube-*`, vlastní namespace, špatná jména, duplicity, > 50 a nesoulad `enabled`/`objects` (kopie `parseTrafficConfig` v sencai-agent, měnit jen společně); CI to hlídá (`ci/traffic-values.yaml`). Flat manifest zatím nemá. Každý traffic příkaz navíc chce důvěru admina organizace v platformě.

---

## Cluster inventory — volitelná druhá ClusterRole (chart 0.8.0, VM-302, 2026-11-01)

`sencai-agent` (`cmd/k8sagent`, `internal/k8s/inventory*.go`) umí s `SENCAI_INVENTORY_ENABLED=true` hlásit, CO v clusteru
běží (uzly, namespacy, network policies, pody agregované na workloady s image a digestem, ingressy, volitelně RBAC
bindingy a Argo CD Applications). Smlouva: „cluster inventory“ (M3). Chart a flat manifest k tomu mají jen **opt-in** blok.

- **Výchozí vypnuto, výchozí render = 0.7.2.** `inventory.enabled: false` vyrenderuje totéž co 0.7.2 plus šest klíčů
  `SENCAI_INVENTORY_*` v ConfigMapě (a nový `checksum/config`, takže **první `helm upgrade` na 0.8.0 jednou restartuje
  pod**). Existující `clusterrole.yaml` se nemění ani o bajt: `helm/sencai-agent/ci/golden/clusterrole-0.7.2.yaml` je
  jeho vyrenderovaná podoba z 0.7.2 a `scripts/check-inventory.sh` proti ní diffuje (změníš-li ClusterRole schválně,
  přepiš golden ve stejném commitu).
- **Druhá ClusterRole** `<release>-sencai-agent-inventory` + binding (`templates/inventory-clusterrole*.yaml`) se vyrenderuje
  jen při `inventory.enabled` **a** `rbac.create` **a** zapnuté sekci, která potřebuje čtení navíc (rozhoduje jediný helper
  `sencai-agent.inventoryExtraRBAC`). Samé nodes/namespaces/workloads žádnou roli nevyrobí (pody, uzly i namespacy už
  `clusterrole.yaml` dává). S `rbac.create: false` role nevznikne a `NOTES.txt` vypíše, co musí operátor udělit; agent pak
  hlásí sekci jako **forbidden**, nikdy jako čistou.
- **Každé nové sloveso má zdůvodnění** (tabulka níže). Jen `list`, nikdy `get`/`watch`, `secrets`, `configmaps`,
  `serviceaccounts`, `replicasets`, `jobs`, `deployments`, `statefulsets`, `daemonsets`, `services`, `*` — `check-inventory.sh`
  to hlídá nad vyrenderovanou rolí.

| Pravidlo (jen ve druhé ClusterRole) | Sloveso | Proč právě to | Zapíná |
|---|---|---|---|
| `networking.k8s.io` `networkpolicies` | `list` | počet politik a default-deny každého namespace potřebuje politiky všech namespaců; clusterový list = ClusterRole. Agent čte jen DÉLKU `ingress`/`egress`, ne pravidla | `sections.networkPolicies` |
| `networking.k8s.io` `ingresses` | `list` | hostnames a JMÉNA TLS secretů (Secret se nečte) | `sections.ingresses` |
| `rbac.authorization.k8s.io` `clusterroles`, `clusterrolebindings`, `roles`, `rolebindings` | `list` | kdo drží cluster-admin a podobné; role jsou potřeba, aby šlo rozřešit `roleRef` bindingu. Čtení RBAC není `escalate`/`bind` | `sections.rbac` (**výchozí vypnuto**: jména subjektů jsou osobní údaje) |
| `argoproj.io` `applications` | `list` | sync stav, health a revize Argo CD Applications pro ověření „oprava je nasazená“ (VM-303) | `sections.argo` (**výchozí vypnuto**) |

- **Hranice už NENÍ „pods nemá get“.** Tvrzení SEC-259 „agent čte jen počty, takže pods nemá `get`“ platilo, dokud agent
  počítal; `list` ale vrací CELÉ objekty Podu včetně hodnot `env`, `args`, volumes a anotací. Skutečná hranice je tahle:
  (1) RBAC dál nemá `get`, žádné secrets/configmaps/serviceaccounts a nová slovesa jsou `list` za opt-in hodnotami;
  (2) **hranicí je kód agenta**: inventář dekóduje JSON do allowlist struktur (`sencai-agent/internal/k8s/inventory_project.go`
  a projekční struktury v `inventory_{netpol,ingress,rbac,argo}.go`), které nemají pole pro env/args/volumes/anotace; dokazují to
  canary testy (`TestProjectionNeverLeaks`, `TestProjectionIgnoresInjectedKeys`), golden wire polí a import tripwire;
  (3) **poctivý limit**: stránka odpovědi na chvíli projde pamětí procesu, takže útočník, který ovládá image agenta, uvidí
  to, co API server agentovi vrátí — proto `image.digest` (viz „Pohyblivý tag“ níže). `dryRun: print` ukáže zákazníkovi přesně, co by šlo ven.
- **Validace při renderu zrcadlí agenta** (`parseInventoryConfig`): `enabled` je skutečný bool, `intervalSeconds` 60..86400,
  `dryRun` ∈ {"", summary, print}, každé `sections.*` bool, `enabled` bez jediné sekce selže, namespace entry =
  přesný název nebo prefix s jednou koncovou `*`, ≤ 50, bez duplicit. Pravidla jsou kopie — měnit jen společně.
  **`SENCAI_INVENTORY_SECTIONS` se nikdy nevyrenderuje prázdné** (agent bere set-ale-prázdné jako chybu konfigurace);
  při vypnutém inventáři se všemi sekcemi vypnutými spadne na výchozí seznam.
- **Paměť:** při zapnutí se `inventory.resources` (limit 256Mi) přeloží přes `resources` (i přes větší hodnotu, kterou uživatel
  nastavil v `resources`) a přidá `GOMEMLIMIT` (před `extraEnv`, takže ho uživatel přebije). Flat manifest nechává 128Mi, dokud
  je operátor neupraví (poznámka v hlavičce).
- ⚠️ **`helm upgrade --reuse-values` z chartu před 0.8.0:** `--reuse-values` nahradí `values.yaml` nového chartu hodnotami
  starého releasu, takže tam blok `inventory` vůbec není (a po `--reuse-values --set inventory.enabled=true` je to jen
  `{enabled: true}`). Šablony proto čtou `.Values.inventory` přes `default dict` a výchozí hodnoty 256Mi/96Mi/`200MiB` jsou
  **zabudované v helperech** (`sencai-agent.inventoryResources`, `sencai-agent.inventoryGoMemLimit`), ne jen ve `values.yaml`.
  Nový přímý přístup `.Values.inventory.x` bez `default dict` je regrese: chyba renderu na starém releasu, nebo `GOMEMLIMIT` nad
  128Mi limitem (soft limit nad hard limitem = OOM kill). Hlídá to sekce 3b v `scripts/check-inventory.sh` (kopie chartu bez bloku
  `inventory` ve `values.yaml`, protože `--set` z nich blok odebrat a znovu částečně nastavit neumí).
- **Flat manifest:** ConfigMap má šest klíčů se stejnými off hodnotami, `manifest/sencai-agent-inventory-rbac.yaml` je
  volitelný (`kubectl apply`), `rbac` (a `argo`) blok je v něm ZAKOMENTOVANÝ mezi značkami `>>> OPT-IN` / `<<< OPT-IN`
  — neapplikovaný soubor nic nedává, aplikovaný dává jen výchozí sekce.
- **Parita hlídá `scripts/check-inventory.sh`** (CI krok „Cluster inventory“, lokálně
  `HELM="docker run --rm -v $PWD:/w:ro -w /w alpine/helm:3.14.0" scripts/check-inventory.sh`): golden ClusterRole, žádná
  inventářová role ve výchozím renderu, role = jen `list`, žádná role při `rbac.create=false`, šest klíčů shodných s flat
  manifestem, pravidla role shodná s flat souborem (výchozí sekce aktivní, opt-in po odkomentování), a `must_fail` případy.
  ⚠️ `helm lint` na chybách renderu neselhává, bránou je tenhle skript.
- `ci/inventory-values.yaml` je jen pro CI (rbac + argo zapnuto).
- **Argo CD (VM-303, 2026-11-01):** pravidlo `argoproj.io` `applications` `list` se vyrenderuje jen se `sections.argo` (pod řádkem
  `ARGO-RULE` v `inventory-clusterrole.yaml`; helper `sencai-agent.inventoryExtraRBAC` ho počítá mezi sekce, které roli potřebují, takže
  samotné `argo` roli vyrobí s tímhle jediným pravidlem). Ve flat souboru je blok zakomentovaný (`>>> OPT-IN argo`). Agent CRD, která
  neexistuje, hlásí `not_installed` (404 = úplná odpověď bez záznamů), ne chybu; chybějící oprávnění je `forbidden`. **Co z Application
  neodchází:** `spec.source.helm` (values, valuesObject, parameters), kustomize, plugin env, directory/jsonnet, anotace, `status.resources`,
  `operationState` a vše z dalších zdrojů než prvního — agent to nedekóduje (`TestArgoNeverDecodesHelmValues`); z URL repozitáře se
  odstraní scheme, přihlašovací údaje, query a fragment (`git.example/x.git`) a když agent neumí poznat, kde končí userinfo (heslo se
  syrovým `/`, `?`, `#`), repozitář vůbec nehlásí. Destinační namespace vyloučený filtrem se hlásí jako `excluded`.

## Cluster inventory na reálném clusteru — měření a hranice (F6.FLEET.05, 2026-11-27)

Do 2026-11-27 běžel inventář jen proti syntetickým datům a testům (`sencai-agent/internal/k8s/inventory_scale_test.go`, k3d harness). Tohle je první běh **skutečného agenta
proti nasazenému backendu a skutečnému UI**. Číst jako měření jednoho pokusu, ne jako záruku: zdroje chyb jsou vypsané níž.

**Sestava.** Dočasný k3s `v1.37.2+k3s1` (embedded etcd) na Hetzner `cx43` (8 vCPU, 16 GB; `cx53` Hetzner nepřidělil) v hel1: control-plane + 1 až 3 workery, po testu smazané. Agent
`sencai-k8s-agent` `dev-latest` (`sha256:9b5a0c19…`, postavený 2026-11-17), chart `0.10.1` z `origin/dev` `ed4ed4f`, **všech sedm sekcí zapnuto** (včetně `rbac` a `argo`), `intervalSeconds: 60`
(minimum charta; výchozí je 900). Backend `dev` (`sencai-backend` `K8S_INVENTORY_ENABLED=true`) přes SSH reverzní tunel z vývojářského stroje (dev je za VPN), **časy proto zahrnují
tunel**. Zátěž: 30 namespaců, Deploymenty s podem `pause` (dva kontejnery, čtyři proměnné prostředí, anotace), později 1 080 jednopodových Deploymentů.

| Stav clusteru | Pody | Workloady | JSON podů z API serveru | Snapshot (záznamů / bajtů / chunků) | Cyklus s odesláním | Cyklus beze změny | RSS agenta |
|---|---|---|---|---|---|---|---|
| prázdný cluster | 5 | 4 | 74 kB | 19 / 5,7 kB / 1 | 0,6 s | 0,2 s | 38 MiB |
| 600 podů | 604 | 600 | 7,2 MB | 679 / 573 kB / 1 | 1,9 s | 1,0 s | 49 MiB (peak) |
| 1 200 podů | 1 204 | 600 | 14,8 MB | 680 / 573 kB / 1 | 2,6 až 3,2 s | 2,1 s | 49 MiB |
| **3 000 podů** | 3 004 | 600 | 36,1 MB | 681 / 573 kB / 1 | 5,4 až 5,5 s | 4,6 až 4,8 s | **52,7 MiB (peak)** |
| 1 680 workloadů | 1 684 | 1 684 | 17,0 MB | 1 761 / 1,17 MB / **2** | 4,5 až 5,3 s | 2,9 s | ≤ 52,7 MiB |

- **Velikost snapshotu roste s počtem WORKLOADŮ, ne podů:** 3 000 podů v 600 workloadech poslalo stejných 573 kB jako 600 podů. Záznam má 0,7 až 0,85 kB. Chunk má strop 700 KiB
  (`chunkBudgetBytes`), takže 2 chunky přišly až kolem 1 000 workloadů. **Nezměněný cluster nic neposílá** (786 B, 0 chunků), ale cyklus ho musí celý přečíst: ~1,5 ms na pod, tedy
  4,6 s při 3 000 podech. Při 60 s intervalu je to ~8 % času, při výchozích 900 s zanedbatelné.
- **Stránkování:** pody se čtou po `pageSizePods = 250` (12 požadavků po ~3 MB při 3 000 podech), jedna stránka nikdy nad `maxPageBytes` 32 MiB. Agent drží stránku, ne cluster: **36 MB JSON podů
  prošlo agentem s peakem 52,7 MiB RSS** (limit chartu 256 Mi, `GOMEMLIMIT` 200 MiB), bez restartu a bez OOM. Čtecí API backendu vrací sekce po 25 řádcích, **nejvýš po 100** (101 a víc = 400),
  tedy 1 684 workloadů = 17 stránek po ~104 kB (0,33 s); UI jich ukazuje 25 na stránku (68 stránek workloadů, 185 stránek 4 602 nálezů).
- **Stropy v kódu, kterých tenhle pokus nedosáhl** (`inventory_wire.go`): 20 000 workloadů, 50 000 kontejnerů, 200 chunků, snapshot 24 MiB. Extrapolace 0,67 kB na záznam dává u 20 000 workloadů
  ~13 MB a ~19 chunků, tedy pod všemi stropy. **Je to extrapolace, ne měření**: reálné pody na tom nešly (viz níž), horní hranici kryje jen syntetický test z repa (10 000 podů).

**Hranice SEC-259 — co se na reálném clusteru potvrdilo.**
1. **RBAC** (`kubectl auth can-i` jako ServiceAccount agenta): `list`/`watch` pods, `list` nodes, networkpolicies, ingresses, rolebindings a (cluster)role(binding)s; **`get` na pody ne**, žádné
   secrets, configmaps, serviceaccounts, deployments ani replicasets, žádné `create`/`delete`, `pods/exec` ani `pods/log`. Starší věta „agent čte jen počty, takže pods nemá `get`“ platí jen pro `get`:
   `list` vrací celé objekty podů, takže hranici nedrží RBAC, ale kód.
2. **Kód** (allowlist projekce): do podů jsem dal značkovací hodnoty (env `APP_NAME`, `ENVIRONMENT`, `LOG_LEVEL`, `FEATURE_FLAGS`, argument sidecaru `--mode=sidecar`, anotace `owner`, hodnoty labelů
   `team-*`). Po průchodu agent → backend jsem přečetl **všech 17 stránek / 1 684 uložených workloadů a žádná z těch hodnot v odpovědi není**. Klíče řádku workloadu: `automountToken, containers,
   controllerInferred, environmentId, firstSeenAt, hostNetwork, hostPid, kind, lastSeenAt, name, namespace, pods, serviceAccount`; klíče kontejneru: `capabilitiesAdd, digest, digestKind, image, imageId,
   init, name, pinned, platform, pods, privileged, pullPolicy, readOnlyRootFs, registry, repository, requestsSet, runAsNonRoot, tag`. To je důkaz o tom, co backend UKLÁDÁ; co agent po drátě posílá,
   se na reálném clusteru neměřilo (jen `dryRun: print` by to ukázal), takže tvrzení „po drátě nic navíc“ dál drží testy z repa, ne tenhle pokus.

**Limity clusteru, které pokus našel (nejsou chybou agenta, ale určují, kolik podů reálně vyrobíš).**
- **Linux bridge `cni0` má tvrdý strop 1 023 podů na node** (`failed to connect "veth…" to bridge cni0: exchange full`). Změřeno přesně: 1 023 běžících podů na každém plném node, zbytek visel v `ContainerCreating`.
  `kubelet max-pods` na to nestačí: s `4000` scheduler node naplnil až na strop a pody zůstaly viset. Platí pro každý cluster s bridge CNI (flannel v k3s), ne jen pro k3s.
- **Pod stojí ~10,6 MB RAM na node** (shim + tři `pause` procesy, dva kontejnery na pod), 16GB node unese ~1 300 podů; **control-plane s ~1 000 pody se udusil** (load 470, API `ServiceUnavailable`).
- Scheduler při dávce nasype pody na nejprázdnější node, ne rovnoměrně: dvakrát skončilo 2 300 podů na jednom node. Pomohl `max-pods: 900` na workerech (scheduler pak strop respektuje) a control-plane bez podů.

**Co pokus našel v produktu.**
- ✅ **Scheduler neznal `K8S_INVENTORY_ENABLED`** (nebyl v patchi dev ani prod, jen na `sencai-backend`). `clusterinventory.Enabled()` čte proměnnou v každém procesu a scheduler spouští synchronizaci nálezů zdroje
  „cluster“, takže pro cluster, který backend hlásil jako `fresh`, zapsal pokrytí „Cluster inventory is off“ (`cluster_inventory_disabled`) — v UI se to ukázalo jako varování „Vulnerability scanning“ přes funkční inventář.
  Opraveno v `orchestration@0f41682` (proměnná i na `scheduler`, dev i prod patch; na dev nasazeno `kubectl set env`, na produkci jen v gitu). **Ověřeno živě:** mezera zmizela z API i z UI, ale ne hned po nasazení — pětiminutové ticky `finding-sync-sources` hlásily `skipped` (batch pro tu hodinu už byl aplikovaný, `SourceRef` nese commit + hodinu), a mezera zmizela až při prvním ticku nové hodiny (07:00 UTC). Kdo to bude ověřovat, ať čeká na přelom hodiny.
- ⚠️ **„Last seen“ u řádku workloadu v UI stárne, i když agent každou minutu potvrzuje beze změny** (ukazovalo „54m ago“ u běžících podů): je to čas posledního commitu, ne posledního potvrzení. Hlavička okna
  („Complete as of 16s ago“) je správná. Neopraveno, kosmetické, ale může zmást.
- ℹ️ Panel „Vulnerability scanning“ jmenuje 7 obrazů jako „cannot be scanned“ (`image_registry_not_registered`: `registry.k8s.io/pause`, `rancher/*`, `sencai-k8s-agent`), zatímco karta inventáře píše „0 cannot be scanned“.
  Každá počítá něco jiného (digest v inventáři × registr připojený ke skeneru); v UI to z textu není poznat.

**UI ověřeno v prohlížeči** (dev, disposable persona): seznam clusterů (chip „Fresh“, 3 nody, 1 685 podů), detail (karta inventáře: 1 684 workloadů, 2 284 kontejnerů, 7 obrazů, 4 602 nálezů s hinty high 2 / medium 33 / low 4 567,
stav sedmi sekcí včetně „Argo CD: Not installed“) a okno „Browse inventory“ (záložky Issues, Workloads, Images, Namespaces, Nodes, Ingresses, RBAC, Argo CD; Workloads „Page 1 of 68 · 1684 rows“ s hledáním a filtrem příznaků).

**Jak to zopakovat.** (1) Dočasný k3s na testovacím Hetzneru se štítkem `sencai-test`, `--kubelet-arg=max-pods=900` a `--kube-controller-manager-arg=node-cidr-mask-size=20`; **nejvýš ~900 podů na worker**. (2) Dev je za VPN:
SSH reverzní tunel `-R 0.0.0.0:443:<dev ingress>:443` z vývojářského stroje a na Deploymentu agenta `hostAliases` pro `dev.sencai.space` na IP node s tunelem (agent připnutý `nodeSelector` na ten node).
(3) Disposable persona a organizace (`sencai-e2e/helpers/persona.ts`), registrační token přes `POST /k8s-agent-registration-tokens`, `helm install` s `inventory.enabled=true`. (4) Po testu `helm uninstall`,
smazání agenta, organizace i serverů u providera a kontrola, že projekt je prázdný (skill `cloud-live-test`).

## `imagePullPolicy: Always` — u pohyblivého tagu není volitelná (nález z 2026-08-09)

Výchozí `image.tag` je `dev-latest`, tedy **pohyblivý** tag. S `IfNotPresent`
si uzel nechá první stažený image navždy: nový build se nikdy nenasadí a
`kubectl rollout status` přitom hlásí **úspěch**. Nic tenhle rozpor
nezviditelní — jediný příznak je, že běžící kód není ten, který jsi vydal.

Není to teoretické. Stálo to ladicí session 2026-08-09 při ověřování
perzistence identity: pod běžel starý build a vypadalo to jako chyba v novém
kódu.

Hodnota je proto `Always` v obou artefaktech (`values.yaml` klíč
`image.pullPolicy`, flat manifest natvrdo). **Kdo si připne digest**
(`image.digest`, resp. `image: …@sha256:…` ve flat manifestu), může a má se
vrátit k `IfNotPresent` — u neměnné reference je to správně a ušetří registry
round-trip při startu každého podu.

### Obraz agenta je verzovaný a podepsaný release, `image.tag` je povinný (VULN-13, 2026-11-17)

Pod s clusterovým ClusterRole (a s `secretInjection` i zápisem do Secretů) musí spouštět build, který někdo vybral. Dřív měl chart výchozí `dev-latest` (pohyblivý tag, bez
podpisu, bez cesty zpět). Dnes: release pipeline `sencai-agent` (`.gitlab/ci/release.yml`) při každém release staví, pushuje a **podepisuje** `registry.gitlab.livesystems.cz/sencai/sencai-agent/sencai-k8s-agent:<verze>` stejným KMS klíčem
jako hostového agenta (ověření: `cosign verify --key cosign.pub`, `sencai-agent/RELEASE.md`), `image.tag` nemá výchozí hodnotu (`required` v `sencai-agent.image`, chart 0.9.0), flat
manifest nese neexistující placeholder, `image.pullPolicy` je `IfNotPresent` (neměnný tag). `image.digest` zůstává (`sha256:<64 hex>`, špatný tvar selže při renderu) a README doporučuje
tag i digest zároveň. Pohyblivý tag se dál vyrenderuje (throwaway cluster), s varováním v `NOTES.txt`; chce `pullPolicy: Always`.

Distribuce chartu: job `release-chart` v `.gitlab-ci.yml` tohoto repozitáře (ruční webová pipeline s `IMAGE_TAG` a `CHART_VERSION`) zabalí chart s tagem releasu doplněným jako výchozí a pošle ho do `oci://registry.gitlab.livesystems.cz/sencai/k8s-agent/helm/sencai-agent`.
**Chart není podepsaný** (KMS klíč lze použít jen z release pipeline repa `sencai-agent`, důvěra v GCP je vázaná na něj; přenést ji je lidský krok v GCP IAM).
Image `sencai-k8s-agent` i chart jsou zákaznické artefakty, ale leží v **soukromých** projektech GitLab registry (zákazník je bez přihlášení nestáhne); zda je zveřejnit (veřejný projekt), nebo hostovat jinde, čeká na rozhodnutí majitele. Chart neobsahuje binárku, spouští ten
podepsaný obraz, který si zákazník ověří sám. `helm lint` při `required` selže jen jako INFO, gate je `helm template` (viz Gotchas).

---

## Architektura repozitáře

```text
k8s-agent/
├── helm/sencai-agent/           # Helm chart (apiVersion v2, verze 0.8.0)
│   ├── Chart.yaml
│   ├── values.yaml              # veškerá konfigurace (image, replicaCount, sencai.*, rbac, secretInjection, networkPolicy, health, resources)
│   ├── ci/lint-values.yaml      # jen pro CI — placeholdery pro sencai.registrationToken/clusterName, viz „Tech stack → CI" níže
│   ├── ci/secret-injection-values.yaml  # jen pro CI — druhý render se zapnutou Secret Injection (jinak by se ten kód v CI nikdy nespustil)
│   ├── ci/inventory-values.yaml  # jen pro CI — render se zapnutým cluster inventory (rbac + argo)
│   ├── ci/golden/clusterrole-0.7.2.yaml  # ClusterRole z 0.7.2 bajt po bajtu; výchozí render se s ní diffuje
│   └── templates/
│       ├── _helpers.tpl         # sencai-agent.apiPort + sencai-agent.port (NetworkPolicy) + sencai-agent.secretInjectionNamespaces / secretInjectionAdmissionPolicy (validace opt-inu, fail-closed)
│       ├── deployment.yaml      # hlavní workload (Deployment, replicas: 1), securityContext hardening
│       ├── secret.yaml          # registrationToken Secret (b64enc, required)
│       ├── clusterrole.yaml     # read-only RBAC (SEC-259 narrowed verbs; nodes/pods/namespaces only)
│       ├── clusterrolebinding.yaml
│       ├── role.yaml            # namespace-scoped RBAC pro identity Secret (get/update/create, resourceNames-omezené)
│       ├── rolebinding.yaml
│       ├── inventory-clusterrole.yaml            # DRUHÁ ClusterRole (jen list), jen při inventory.enabled + rbac.create + sekci, která čtení potřebuje
│       ├── inventory-clusterrolebinding.yaml
│       ├── secretinjection-rbac.yaml             # Role+RoleBinding v KAŽDÉM opt-in namespace (get/create/update/delete na secrets)
│       ├── secretinjection-admissionpolicy.yaml  # ValidatingAdmissionPolicy — API server pustí SA agenta jen na Secrety, které vlastní
│       ├── serviceaccount.yaml
│       ├── configmap.yaml       # non-secret env (SENCAI_API_URL, SENCAI_CLUSTER_NAME, SENCAI_IDENTITY_SECRET_NAME, ...)
│       └── networkpolicy.yaml   # default-deny egress (SEC-265) — DNS + platform API + kube-apiserver
├── manifest/
│   ├── sencai-agent-deployment.yaml  # flat single-file alternativa (bez Helmu) — obsahuje i Role/RoleBinding a (od 2026-08-09) NetworkPolicy
│   ├── sencai-agent-secret-injection-rbac.yaml       # volitelné, per namespace přes sed (krok 3d v hlavičce deploymentu)
│   ├── sencai-agent-inventory-rbac.yaml              # volitelné, jednou (krok 3e): ClusterRole+binding cluster inventory, rbac blok zakomentovaný
│   └── sencai-agent-secret-injection-admission.yaml  # volitelné, jednou, Kubernetes 1.30+
├── .gitlab-ci.yml               # helm-lint job (helm lint + render gates + kubeconform, viz „Tech stack → CI") a ruční release-chart; sdílené šablony ze `sencai/ci-templates`
├── renovate.json                # Docker image tag tracking pro registry.gitlab.livesystems.cz/sencai/sencai-agent/sencai-k8s-agent (F4.SECOPS.03)
├── CHANGELOG.md
└── README.md
```

Žádný `go.mod`, `package.json` ani `Dockerfile` v tomto repu — nic se tu
nebuilduje, jen se aplikuje na cluster.

---

## Tech stack

| Vrstva | Technologie |
|--------|------------|
| Balení | Helm chart v2, chart verze `0.8.0`, appVersion `0.1.0` |
| Alternativa bez Helmu | Flat Kubernetes manifest (`kubectl apply -f`) |
| Workload | Kubernetes `Deployment` (`apps/v1`), `replicas: 1` — do 2026-08-08 `DaemonSet`, viz sekce „Workload: Deployment, ne DaemonSet" výše |
| RBAC | `ClusterRole` + `ClusterRoleBinding` (read-only na `nodes`/`pods`/`namespaces`, SEC-259 — `services`/`deployments`/`daemonsets` odstraněny 2026-08-08 jako nepoužívaná) **+** namespace-scoped `Role`+`RoleBinding` (get/update/create na jeden jménem omezený identity Secret, viz sekce „Perzistence identity agenta" výše) **+** jen při zapnuté Secret Injection `Role`+`RoleBinding` v každém opt-in namespace a `ValidatingAdmissionPolicy` (viz sekce „Secret Injection" níže) |
| Síťová izolace | `NetworkPolicy` (`networking.k8s.io/v1`) — default-deny egress: DNS (53, scoped na in-cluster resolvery + link-local) + platformní API (port odvozený z `sencai.apiUrl`) + kube-apiserver (443/6443) — SEC-265. Od 2026-08-09 i ve flat manifestu; každý port validovaný, prázdné seznamy render odmítne (chart 0.6.0). |
| Probes | `startupProbe` + `livenessProbe` `/healthz` a `readinessProbe` `/readyz` na portu `health` (8081) — agent je servíruje z `sencai-agent`'s `internal/k8s/health.go`. `startupProbe` (od 2026-10-26, chart 0.7.2) dává kontejneru až 5 minut na první odpověď, než se začne liveness; timeouty probes jsou 10 s (dřív 5 s) kvůli studenému startu vytížené VM |
| Image | `registry.gitlab.livesystems.cz/sencai/sencai-agent/sencai-k8s-agent:dev-latest` — buildovaný a publikovaný ze **sencai-agent** (`cmd/k8sagent/` + `Dockerfile.k8sagent`, ne odsud; jobs `publish-host-agent` a `publish-k8s-agent` v `sencai-agent/.gitlab-ci.yml` při push do `main`; verzované podepsané tagy při release) |
| `imagePullPolicy` | `Always` v chartu i flat manifestu — **povinné, dokud je tag pohyblivý**, viz sekce „`imagePullPolicy: Always`" níže |
| CI | GitLab CI, `.gitlab-ci.yml` includuje z `sencai/ci-templates` jen `templates/base.yml` a `templates/security.yml` (gitleaks při push/MR, noční `gitleaks-history` a `trivy-fs`); žádný build image ani `npm`/`docker-image` šablona tu není. Vlastní job `helm-lint` (stage `test`, pravidlo `.rules-push-or-mr`: push do `dev`/`main`/`master` a merge requesty, ne plánované pipeline; runner `sencai-p620`, image `bash:5.2`, helm v3.14.0 a kubeconform v0.6.7 se stahují za běhu) dělá: `helm lint` s `ci/lint-values.yaml`; `helm template` (render gate); kontrolu, že chart bez `image.tag` odmítne vyrenderovat (VULN-13); render gate Secret Injection (`ci/secret-injection-values.yaml`) a traffic switch (`ci/traffic-values.yaml`) včetně sady `must_fail` (špatné hodnoty musí render odmítnout); `scripts/check-inventory.sh` (render gate inventáře a parita chart/manifest) a `scripts/validate-manifests.sh` (kubeconform nad `manifest/*.yaml`, offline). ⚠️ **`helm lint` sám o sobě neselhává na chybách renderu** (viz Gotchas) — skutečnou bránu tvoří právě kroky `helm template`; `ci/lint-values.yaml` dodává placeholdery jen pro `sencai.registrationToken`/`sencai.clusterName` (jediná dvě pole bez bezpečného defaultu), zbytek jsou reálné defaulty z `values.yaml`. Ruční job `release-chart` (jen webová pipeline s proměnnými `IMAGE_TAG` a `CHART_VERSION`) chart zabalí a pushne jako OCI do registry projektu, viz „Obraz agenta je verzovaný a podepsaný release". |

---

## Konvence

- **Žádný zdrojový kód se sem nepřidává.** Pokud potřebuješ změnit chování
  agenta (heartbeat logiku, metriky, retry/backoff), jdi do `sencai-agent`,
  ne sem.
- **Helm chart a flat manifest se udržují ručně paralelně** — neexistuje
  generátor, který by je syncoval. Při každé změně:
  - RBAC verbs → uprav `templates/clusterrole.yaml` **i** ClusterRole blok
    ve flat manifestu; totéž pro `templates/role.yaml`+`rolebinding.yaml`
    **i** Role/RoleBinding blok ve flat manifestu.
  - Security context / seccomp / capabilities → uprav `templates/deployment.yaml`
    **i** pod spec ve flat manifestu.
  - NetworkPolicy → **oba** artefakty ji už mají (flat manifest ji dostal
    2026-08-09). Chart si port platformního API odvozuje z `sencai.apiUrl`
    (`_helpers.tpl`), flat manifest ho má natvrdo — změna povolených portů
    tedy patří do obou, a hlavička flat manifestu musí dál operátorovi
    říkat, ať ho srovná se svým `SENCAI_API_URL`.
  - Probes / health → uprav `templates/deployment.yaml` **i** container spec
    ve flat manifestu, a drž `SENCAI_HEALTH_ADDR` v obou ConfigMapách na
    stejném portu, na který probes míří.
  - Cluster inventory → ConfigMap klíče `SENCAI_INVENTORY_*` v `templates/configmap.yaml` **i** ve flat ConfigMapě (stejné off
    hodnoty), role v `templates/inventory-clusterrole.yaml` **i** `manifest/sencai-agent-inventory-rbac.yaml`; validace v
    `_helpers.tpl` zrcadlí `parseInventoryConfig` v `sencai-agent`. Drift chytá `scripts/check-inventory.sh`.
  - Secret Injection → Role v `templates/secretinjection-rbac.yaml` **i**
    `manifest/sencai-agent-secret-injection-rbac.yaml`, policy v
    `templates/secretinjection-admissionpolicy.yaml` **i**
    `manifest/sencai-agent-secret-injection-admission.yaml`. Navíc dvě
    závislosti MIMO toto repo: pravidla v `_helpers.tpl` kopírují
    `parseSecretInjectionConfig` v `sencai-agent`, a jména labelů/anotací
    v policy jsou vlastnický kontrakt z `sencai-agent/internal/k8s/secretinject.go`
    („do not rename"). Změna na jedné straně bez druhé = RBAC, které agent
    nikdy nepoužije, nebo policy, která mu zakáže vlastní zápisy.
- **Verzování:** bump `helm/sencai-agent/Chart.yaml` pole `version` při každé
  user-facing změně chartu; `appVersion` bump jen když trackuje novou verzi
  `sencai-agent` binárky/image.
- **CHANGELOG.md** — Keep a Changelog formát, sekce `## [Unreleased]`, entries
  tagované interními ticket ID (SEC-259, SEC-264, SEC-265, F2.AGT.10) —
  konzistentní s číslováním v `ai-context-staging/security/SECURITY-BACKLOG.md`
  a `ai-context-staging/phase-2/PHASE-2-PLAN.md`. (Tenhle řádek do 2026-08-09
  odkazoval na repo-root `SECURITY-AUDIT.md`; ten soubor **neexistuje** —
  byl sloučen do `SECURITY-BACKLOG.md` 2026-07-09 a smazán, a ten byl
  2026-07-29 přesunut do `ai-context-staging/security/`. Ověřeno `find`em,
  ne z poznámek.)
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
- Default-deny egress `NetworkPolicy` — DNS (53, jen na in-cluster resolvery
  + link-local NodeLocal DNSCache) + platformní API (port odvozený
  z `sencai.apiUrl`) + kube-apiserver (443/6443) — SEC-265.
  `policyTypes` obsahuje **jen** `Egress`: ingress default-deny by zablokoval
  kubeletí probes (chodí z node IP) a označil pod NotReady způsobem, který
  vypadá jako chyba aplikace.

### ⚠️ V NetworkPolicy je vynechané pole NEJŠIRŠÍ pravidlo, ne nejužší

Nejdůležitější věc, kterou o tomhle souboru vědět. Chybějící `to` znamená
**každý cíl**, chybějící `ports` **každý port**, a `NetworkPolicyPort` bez
`port` **každý port na tom protokolu**. Prázdný seznam v `values.yaml` tedy
nevyrenderuje menší policy ani neplatný manifest — vyrenderuje **větší**.

Chart 0.5.0 na to doplatil: prázdný `networkPolicy.kubeApiServer.ports` dal
pravidlo bez `to` i bez `ports`, tedy allow-all-egress — přesný opak SEC-265,
v objektu, který má přesně tomuhle bránit. **Nic to nezachytí:** `helm lint`
projde, API server manifest přijme a uloží jako `{}` (ověřeno
`--dry-run=server` proti živému GKE), pod zůstane `Running`, metriky zelené.
Jediný rozdíl je, že kompromitovaný kontejner má volný egress.

Proto od chartu 0.6.0 **každý port prochází `sencai-agent.port` helperem**
(celé číslo 1–65535, jinak render `fail`ne), prázdné `kubeApiServer.ports`
render odmítne (vypnout pravidlo jde přes `kubeApiServer.enabled: false`), a
`extraEgressRules` se kontrolují na pravidlo bez `to` i bez `ports`. Při
jakékoliv úpravě té šablony: **nikdy nesmí vzniknout cesta, kudy prázdný
vstup projde do renderu.** Pravidlo se komentuje celé, ne vyprazdňuje.

Totéž platí pro DNS: `to` u něj **není** kosmetika. Bez něj je port 53
otevřený na libovolný cíl, což je z cluster-privilegovaného podu funkční
exfiltrační kanál (data v labelech dotazů na cizí autoritativní server, ve
flow logu k nerozeznání od běžného překládání jmen). `namespaceSelector: {}`
+ `ipBlock: 169.254.0.0/16` pokrývá CoreDNS i NodeLocal DNSCache, a ani jeden
z těch peerů nemůže být externí resolver — selector vybírá jen pody tohoto
clusteru, link-local je neroutovatelný mimo link.
- ClusterRole verby zúžené — `pods` nemá `get`, jen `list`/`watch` — SEC-259. ⚠️ Chybějící `get` NEZNAMENÁ, že agent plné
  specy nevidí: `list` vrací celé objekty Podu včetně `env`, `args`, volumes a anotací. Co z toho neodchází, je věcí kódu agenta
  (allowlist projekce, viz sekce „Cluster inventory“); `services`/`deployments`/
  `daemonsets` odstraněny úplně 2026-08-08 (nepoužívaná — viz sekce
  „Perzistence identity agenta" výše)
- Registration token v Kubernetes Secret, nikdy v ConfigMap
- Identita agenta (`agentId`+`connectionToken`) v samostatném Kubernetes
  Secretu, přístupném jen přes namespace-scoped `Role` omezenou na jeho
  jméno (`resourceNames`) — nikdy `ClusterRole`, nikdy `patch`

Při jakékoliv budoucí úpravě RBAC nebo security contextu zvaž, zda nález
nekoliduje s `ai-context-staging/security/SECURITY-BACKLOG.md` (archivovaný,
read-only) — tento chart je jedním z míst, kde už bylo několik nálezů
(SEC-259/264/265) opraveno.

---

## Gotchas

| Problém | Příčina | Řešení |
|---------|---------|--------|
| Agent nemůže dosáhnout na Kubernetes API server po zapnutí NetworkPolicy | **Opraveno v chartu 0.5.0** — do té doby policy povolovala jen DNS+443, takže na každém clusteru s apiserverem na 6443 (kubeadm/k3s/Talos) agent neměl co reportovat. Dnes se to může stát jen po zúžení `networkPolicy.kubeApiServer.cidrs` | Zjistit reálný endpoint (`kubectl get endpoints kubernetes -n default` — endpoint IP:port, ne ClusterIP; většina CNI vyhodnocuje egress až po DNAT) a doplnit ho do `kubeApiServer.cidrs`, nebo seznam vyprázdnit |
| Agent nedosáhne na platformní API na jiném portu než 443 | Chart port odvozuje z `sencai.apiUrl` (`_helpers.tpl`), takže tohle je problém jen ve **flat manifestu**, kde je port natvrdo — přesně případ Sencai's vlastního in-cluster nasazení (`http://sencai-backend.sencai.svc.cluster.local:8080`) | Ve flat manifestu srovnat egress pravidlo „Sencai platform API" se svým `SENCAI_API_URL` (krok 3b v hlavičce souboru) |
| Heartbeat se nikdy nedostane do stavu `connected` v dashboardu | Chybí nebo je špatně nastavené `sencai.apiUrl` / `sencai.registrationToken`. `sencai.organisationId` je **volitelné** — a když je nastavené na cizí organizaci, je samo příčinou odmítnuté registrace (backend vrací 400) | Nejdřív `kubectl get pods -n sencai-system`: pod `Running`, ale ne `1/1 READY` znamená, že to agent o sobě ví. Důvod ale **`kubectl describe pod` neukáže** — kubelet dává do události jen stavový kód probe (`HTTP probe failed with statuscode: <kód>`), tělo odpovědi z ní záměrně vynechává (upstream `pkg/probe/http/http.go`, komentář odkazující na kubernetes/kubernetes#99425; chování upstream Kubernetes, z tohohle repa neověřitelné) — a úspěšná probe událost negeneruje vůbec. Tělo přečti přímo z endpointu: `kubectl port-forward -n sencai-system pod/<pod> 8081:8081` + `curl -s localhost:8081/readyz` (`kubectl exec` nejde, image je `FROM scratch` bez shellu). Do 2026-08-09 tenhle řádek tvrdil opak. Pak zkontrolovat obě povinné hodnoty a egress port |
| Pod po nasazení nových manifestů CrashLoopBackOffuje na probes | Probes míří na `/healthz`/`/readyz`, které existují až v image z `sencai-agent`'s `cmd/k8sagent` od 2026-08-09 — starší image ten port neposlouchá | Nasadit aktuální image, nebo `health.enabled: false` (chart) / smazat oba probe bloky (flat manifest) |
| `helm template`/`upgrade` selže na „networkPolicy.kubeApiServer.ports is empty" | **Záměrné od chartu 0.6.0.** Prázdný seznam portů dřív vyrenderoval pravidlo bez `to` i bez `ports` = allow-all-egress (viz sekce „V NetworkPolicy je vynechané pole NEJŠIRŠÍ pravidlo" výše) | Vyplnit porty, které control plane skutečně poslouchá, nebo `networkPolicy.kubeApiServer.enabled: false` pro záměrné vynechání pravidla. **Nikdy neobcházet vyprázdněním jiného seznamu** — stejný guard hlídá i `apiPort`, `dnsPort` a `extraEgressRules` |
| DNS přestalo fungovat po upgradu na chart 0.6.0 | DNS pravidlo se zúžilo z „port 53 kamkoliv" na in-cluster pody + link-local (`169.254.0.0/16`). CoreDNS/kube-dns i standardní NodeLocal DNSCache fungují beze změny | Přidat `/32` do `networkPolicy.dnsCidrs`: kube-dns ClusterIP (NodeLocal DNSCache v ClusterIP režimu — cíl se nikdy nedatuje na pod), nebo upstream resolver mimo cluster. **Nikdy `0.0.0.0/0`** — to je přesně ta exfiltrační díra, kterou zúžení zavřelo |
| Změna v Helm chartu se neprojeví ve flat manifestu (nebo naopak) | Oba soubory jsou hand-maintained, žádný generátor je nedrží v syncu | Ručně zrcadlit změnu v obou (viz sekce Konvence výše) |
| `helm-lint` v CI projde, ale nasazení selže na produkčním clusteru | `helm lint` neověřuje kompatibilitu s konkrétní verzí Kubernetes API ani chování konkrétní CNI — tahle mezera **zůstává**. Co ale **od 2026-09-01 už neplatí**: dřív `helm lint` vůbec neselhávalo na chybách renderu (ověřeno 2026-08-09 na helm v3.19.4 i znovu 2026-09-01 na CI-pinutém v3.14.0: `required`/`fail` v šabloně projdou jako `[INFO]`, `0 chart(s) failed`), a CI job na to reálně narazil — `helm-lint` byla brána, která by nikdy nezachytila přesně tu SEC-265 regresi (allow-all egress z prázdného `kubeApiServer.ports`), kterou existuje proto, aby zachytila | Job `helm-lint` dnes obsahuje samostatný krok „Helm template (render gate)" (`helm template ./helm/sencai-agent -f ./helm/sencai-agent/ci/lint-values.yaml`), který na `required`/`fail` **skutečně** selže — ověřeno simulací té samé SEC-265 regrese (prázdný `kubeApiServer.ports`) proti nezměněnému chartu, exit 1. Lokálně totéž: pustit `helm template` (ne jen `lint`) a **přečíst vyrenderovaný výstup**, pak `kubectl apply --dry-run=client` proti reálnému clusteru (schéma se stahuje ze serveru, bez clusteru validace neproběhne). Ověřit proti compatibility matrix v README (K8s 1.24+, NetworkPolicy-enforcing CNI) |
| Agent po restartu zjevně zaregistroval nový cluster / vidíš duplicitu ve fleet přehledu i po nasazení této verze | `Role`/`RoleBinding` chybí nebo je aplikovaný v jiném namespace, než ve kterém pod skutečně běží — `SaveIdentity` selže na RBAC-forbidden, zaloguje to a spadne zpátky na "zaregistruj se znovu" | Zkontrolovat, že `sencai.namespace`/`SENCAI_NAMESPACE` sedí s namespace, ve kterém pod fakticky běží, a že `rbac.create: true` (default) — `kubectl get role,rolebinding -n <namespace>` musí ukázat `<release>-sencai-agent-identity` |
| `sencai-agent-identity` Secret existuje, ale agent se přesto pořád registruje od nuly | Secret obsahuje jen jeden z klíčů `agentId`/`connectionToken` (částečný/poškozený zápis) — `LoadIdentity` to záměrně považuje za "žádná identita", ne za chybu | `kubectl get secret <name> -n <namespace> -o yaml` — pokud chybí jeden klíč, smazat Secret a nechat agenta zaregistrovat se znovu |
| `rollout` proběhl „úspěšně", ale pod běží pořád starý kód | `imagePullPolicy: IfNotPresent` u pohyblivého tagu `dev-latest` — uzel si nechá první stažený image navždy a rollout to nijak neohlásí (viz sekce „`imagePullPolicy: Always`" výše) | Vrátit `image.pullPolicy: Always` (default v obou artefaktech). Ověřit, co uzel skutečně běží: `kubectl get pod -o jsonpath='{.status.containerStatuses[*].imageID}'` — `imageID` je digest, `image` jen tag a ten o skutečném obsahu nic neřekne |

---

## Kam jinam se podívat

- **`sencai-agent`** — Go zdrojový kód agenta; `cmd/k8sagent/` je ta binárka
  publikovaná jako image, který tento chart nasazuje (`sencai-k8s-agent`,
  jiná binárka/image než hlavní host-fleet `sencai-agent`), vlastní README/CLAUDE.md
- **`agent-gateway`** — C2 brána pro **host-fleet** agenty (jiná cesta než
  Kubernetes clustery, nezaměňovat)
- Root `CLAUDE.md` (`/home/lenovo/Desktop/Sencai/code/CLAUDE.md`) — celkový
  přehled monorepa, Fleet/Agent/Ops loop sekce
