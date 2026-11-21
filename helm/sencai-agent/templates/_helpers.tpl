{{/*
sencai-agent.image — the image reference the agent container runs.

`image.tag` is required (a released, signed version of sencai-k8s-agent such as v0.3.9, see the README,
"Pinning the image"); there is no default, so nobody runs a build nobody chose. `image.digest` (optional, default empty)
pins the container by content as well: the reference becomes `<repository>@sha256:<64 hex>` and `image.tag` is no longer
used to pull. A malformed digest is refused at render time rather than left for the kubelet to reject as an
InvalidImageName on every pod start.
*/}}
{{- define "sencai-agent.image" -}}
{{- if .Values.image.digest -}}
{{- $digest := toString .Values.image.digest -}}
{{- if not (regexMatch "^sha256:[a-f0-9]{64}$" $digest) -}}
{{- fail (printf "image.digest must look like sha256:<64 lowercase hex characters>, got %q" $digest) -}}
{{- end -}}
{{- printf "%s@%s" .Values.image.repository $digest -}}
{{- else -}}
{{- $tag := required "image.tag is required: set it to a released, signed version of sencai-k8s-agent (for example --set image.tag=v0.3.9, verify it with cosign first, see the README: Pinning the image)" .Values.image.tag -}}
{{- printf "%s:%s" .Values.image.repository (toString $tag) -}}
{{- end -}}
{{- end -}}

{{/*
sencai-agent.apiPort — the TCP port the agent will actually connect to
when it calls the Sencai platform API, derived from sencai.apiUrl.

Why derived and not a fixed 443: the chart's NetworkPolicy has to allow
exactly the port the agent is configured to use, and that is NOT always
443. Sencai's own in-cluster deployment points the agent at
http://sencai-backend.sencai.svc.cluster.local:8080; any self-hosted
install behind a non-standard port has the same problem. A hardcoded 443
turns "I changed sencai.apiUrl" into "the agent silently cannot reach the
backend", with a NetworkPolicy — the one object nobody suspects — as the
cause.

networkPolicy.apiPort overrides the derivation for the case the URL
cannot express: an egress path where the port on the wire differs from
the port in the URL (an in-cluster proxy/sidecar, for instance).
*/}}
{{- define "sencai-agent.apiPort" -}}
{{- if .Values.networkPolicy.apiPort -}}
{{- .Values.networkPolicy.apiPort -}}
{{- else -}}
{{- $url := .Values.sencai.apiUrl | default "" -}}
{{- $parsed := urlParse $url -}}
{{- $scheme := $parsed.scheme | default "" -}}
{{- $host := $parsed.host | default "" -}}
{{- if or (eq $host "") (and (ne $scheme "http") (ne $scheme "https")) -}}
{{- fail (printf "sencai.apiUrl must be an absolute http:// or https:// URL (got %q) — the NetworkPolicy derives the agent's egress port from it, and the agent itself refuses to start without it" $url) -}}
{{- end -}}
{{- if regexMatch ":[0-9]+$" $host -}}
{{- regexFind "[0-9]+$" $host -}}
{{- else if eq $scheme "http" -}}
80
{{- else -}}
443
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
sencai-agent.port — validate one NetworkPolicy egress port and emit it as a
bare integer. Takes (dict "value" <v> "where" "<values path, for the error>").

This exists because of how Kubernetes reads an ABSENT port, not a wrong one.
NetworkPolicyPort.port is optional, and "not provided" means "every port on
this protocol" — so a value that renders as blank, nil or non-numeric does
not produce a rejected manifest, it produces a WIDER policy than the one
written down. `port: ""` in values.yaml becomes `port:` on the wire, which
the API server accepts and reads as all-ports-to-every-destination on a rule
that has no `to`. That is the same class of inversion as an empty port list
(see networkpolicy.yaml), and it is invisible in review: the rendered YAML
looks like a port rule, it just has nothing after the colon.

So: anything this helper cannot prove is a real port in 1..65535 fails the
render. A refused install is recoverable; a NetworkPolicy that silently says
"allow everything" is not, because nothing downstream ever reports it.
*/}}
{{- define "sencai-agent.port" -}}
{{- $raw := .value -}}
{{- $where := .where -}}
{{- $s := printf "%v" $raw | trim -}}
{{- if not (regexMatch "^[0-9]+$" $s) -}}
{{- fail (printf "%s must be a port number between 1 and 65535, got %q. Refusing to render: Kubernetes treats a NetworkPolicyPort with no usable `port` as EVERY port on that protocol, so this would widen the policy instead of failing." $where $raw) -}}
{{- end -}}
{{- $n := atoi $s -}}
{{- if or (lt $n 1) (gt $n 65535) -}}
{{- fail (printf "%s must be a port number between 1 and 65535, got %q." $where $raw) -}}
{{- end -}}
{{- $n -}}
{{- end -}}

{{/*
sencai-agent.secretInjectionNamespaces — validate secretInjection.enabled and
secretInjection.namespaces, and emit the namespaces sorted and comma-joined
when the feature is on. Emits the empty string when it is off.

These are the rules sencai-agent's parseSecretInjectionConfig applies to
SENCAI_SECRET_INJECTION_ENABLED / SENCAI_SECRET_INJECTION_NAMESPACES, checked
here as well because the two halves fail differently. The agent never crashes
on a bad value — it turns the feature off and reports a config error on its
heartbeat, which is right for a running cluster. The chart can do better at
install time: refuse the render, before a Role is granted in a namespace the
agent would then refuse to use (or, for kube-*, before the grant exists at
all). Keep the two lists of rules identical; a rule only one side enforces is
a namespace that renders RBAC the agent will never exercise, or the reverse.

  - enabled is a real boolean. "true" in quotes is a string and is refused,
    not coerced, so a typo cannot silently mean either value;
  - namespaces is a YAML list of DNS-1123 labels (≤63 chars, lower-case
    alphanumerics and '-'); blank entries are skipped, as the agent skips
    them;
  - never kube-*, never the agent's own namespace (sencai.namespace): kube-*
    belongs to the cluster, and the agent's own namespace holds its identity
    Secret, one bad command away from being overwritten;
  - no duplicates, at most 50 (each entry costs the agent five API calls per
    capability refresh);
  - enabled with no namespaces, or namespaces without enabled, is refused
    rather than guessing which half was meant.
*/}}
{{- define "sencai-agent.secretInjectionNamespaces" -}}
{{- $si := .Values.secretInjection | default dict -}}
{{- $enabled := $si.enabled | default false -}}
{{- if not (kindIs "bool" $enabled) -}}
{{- fail (printf "secretInjection.enabled must be true or false (a YAML boolean, not a string), got %v" $enabled) -}}
{{- end -}}
{{- $raw := $si.namespaces | default list -}}
{{- if not (kindIs "slice" $raw) -}}
{{- fail (printf "secretInjection.namespaces must be a YAML list of namespace names, got %v" $raw) -}}
{{- end -}}
{{- $own := .Values.sencai.namespace | default "sencai-system" -}}
{{- $seen := dict -}}
{{- $out := list -}}
{{- range $entry := $raw -}}
{{- if not (kindIs "string" $entry) -}}
{{- fail (printf "secretInjection.namespaces entries must be namespace names, got %v" $entry) -}}
{{- end -}}
{{- $ns := trim $entry -}}
{{- if ne $ns "" -}}
{{- if or (gt (len $ns) 63) (not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" $ns)) -}}
{{- fail (printf "secretInjection.namespaces entry %q is not a valid namespace name (DNS-1123 label: at most 63 lower-case alphanumerics or '-', starting and ending with an alphanumeric)" $ns) -}}
{{- end -}}
{{- if or (hasPrefix "kube-" $ns) (eq $ns $own) -}}
{{- fail (printf "secretInjection.namespaces entry %q is refused: kube-* namespaces and the agent's own namespace (%s) never receive injected Secrets" $ns $own) -}}
{{- end -}}
{{- if hasKey $seen $ns -}}
{{- fail (printf "secretInjection.namespaces lists %q more than once" $ns) -}}
{{- end -}}
{{- $_ := set $seen $ns true -}}
{{- $out = append $out $ns -}}
{{- end -}}
{{- end -}}
{{- if gt (len $out) 50 -}}
{{- fail (printf "secretInjection.namespaces lists %d namespaces; the limit is 50" (len $out)) -}}
{{- end -}}
{{- if and $enabled (eq (len $out) 0) -}}
{{- fail "secretInjection.enabled is true but secretInjection.namespaces names no namespace — nothing could ever be injected" -}}
{{- end -}}
{{- if and (not $enabled) (gt (len $out) 0) -}}
{{- fail "secretInjection.namespaces is set but secretInjection.enabled is not true — set enabled: true, or empty the list" -}}
{{- end -}}
{{- if $enabled -}}
{{- sortAlpha $out | join "," -}}
{{- end -}}
{{- end -}}

{{/*
sencai-agent.secretInjectionAdmissionPolicy — emits "true" when the
ValidatingAdmissionPolicy for Secret Injection should be rendered, the empty
string otherwise. secretInjection.admissionPolicy.mode:

  auto      render it when the cluster serves
            admissionregistration.k8s.io/v1 ValidatingAdmissionPolicy
            (Kubernetes 1.30+), silently skip it otherwise;
  required  render it, and refuse the install on a cluster without that API —
            for operators who would rather not run the feature at all than
            run it without the API-server-side check;
  off       never render it.

Capabilities come from discovery on `helm install`/`upgrade`. `helm template`
has no cluster, so `auto` renders nothing there unless you pass
--api-versions admissionregistration.k8s.io/v1/ValidatingAdmissionPolicy.
*/}}
{{- define "sencai-agent.secretInjectionAdmissionPolicy" -}}
{{- $si := .Values.secretInjection | default dict -}}
{{- $ap := $si.admissionPolicy | default dict -}}
{{- $mode := $ap.mode | default "auto" -}}
{{- if not (has $mode (list "auto" "required" "off")) -}}
{{- fail (printf "secretInjection.admissionPolicy.mode must be one of auto, required, off — got %v" $mode) -}}
{{- end -}}
{{- $served := .Capabilities.APIVersions.Has "admissionregistration.k8s.io/v1/ValidatingAdmissionPolicy" -}}
{{- if include "sencai-agent.secretInjectionNamespaces" . -}}
{{- if and (eq $mode "required") (not $served) -}}
{{- fail "secretInjection.admissionPolicy.mode is required, but this cluster does not serve admissionregistration.k8s.io/v1 ValidatingAdmissionPolicy (Kubernetes 1.30+). Upgrade the cluster, or set mode: auto to run Secret Injection without the API-server-side ownership check" -}}
{{- end -}}
{{- if and (ne $mode "off") $served -}}
true
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
sencai-agent.inventoryEnabled — validate inventory.enabled and emit "true" when the
cluster inventory is on, the empty string when it is off. A real boolean is
required: the string "true" is refused, not coerced, the same rule as
secretInjection.enabled, so a quoted value cannot silently mean either.
*/}}
{{- define "sencai-agent.inventoryEnabled" -}}
{{- $inv := .Values.inventory | default dict -}}
{{- $enabled := $inv.enabled | default false -}}
{{- if not (kindIs "bool" $enabled) -}}
{{- fail (printf "inventory.enabled must be true or false (a YAML boolean, not a string), got %v" $enabled) -}}
{{- end -}}
{{- if $enabled -}}true{{- end -}}
{{- end -}}

{{/*
sencai-agent.inventoryInterval — inventory.intervalSeconds as a bare integer,
60..86400 (sencai-agent's SENCAI_INVENTORY_INTERVAL has the same range). Anything
else fails the render: the agent would turn the feature off with a configuration
error, which is right for a running cluster but a worse place to learn it than
`helm install`.
*/}}
{{- define "sencai-agent.inventoryInterval" -}}
{{- $inv := .Values.inventory | default dict -}}
{{- $raw := 900 -}}
{{- if hasKey $inv "intervalSeconds" -}}
{{- $raw = $inv.intervalSeconds -}}
{{- end -}}
{{- $s := printf "%v" $raw | trim -}}
{{- if not (regexMatch "^[0-9]+$" $s) -}}
{{- fail (printf "inventory.intervalSeconds must be a whole number of seconds between 60 and 86400, got %q" $raw) -}}
{{- end -}}
{{- $n := atoi $s -}}
{{- if or (lt $n 60) (gt $n 86400) -}}
{{- fail (printf "inventory.intervalSeconds must be between 60 and 86400, got %d" $n) -}}
{{- end -}}
{{- $n -}}
{{- end -}}

{{/*
sencai-agent.inventoryDryRun — inventory.dryRun: "" (off), summary or print.
*/}}
{{- define "sencai-agent.inventoryDryRun" -}}
{{- $inv := .Values.inventory | default dict -}}
{{- $mode := $inv.dryRun | default "" -}}
{{- if not (kindIs "string" $mode) -}}
{{- fail (printf "inventory.dryRun must be \"\", summary or print, got %v" $mode) -}}
{{- end -}}
{{- if not (has $mode (list "" "summary" "print")) -}}
{{- fail (printf "inventory.dryRun must be \"\", summary or print, got %q" $mode) -}}
{{- end -}}
{{- $mode -}}
{{- end -}}

{{/*
sencai-agent.inventorySections — the sections to collect, comma-joined in the
canonical order (nodes, namespaces, networkPolicies, workloads, ingresses, rbac,
argo), which is the order the agent sorts, hashes and reports them in. Writing
them in that order here is what lets the flat manifest and this chart be compared
as equal strings.

Every sections.* must be a real boolean. With the inventory on, at least one must
be true. With it off nothing is collected, but the key is still rendered and must
NEVER be empty: sencai-agent treats SENCAI_INVENTORY_SECTIONS set to the empty
string as a configuration error, so an off inventory with every section switched
off falls back to the default list, which an off agent ignores.
*/}}
{{- define "sencai-agent.inventorySections" -}}
{{- $inv := .Values.inventory | default dict -}}
{{- $sections := $inv.sections | default dict -}}
{{- $names := list "nodes" "namespaces" "networkPolicies" "workloads" "ingresses" "rbac" "argo" -}}
{{- $defaults := dict "nodes" true "namespaces" true "networkPolicies" true "workloads" true "ingresses" true "rbac" false "argo" false -}}
{{- range $key, $_ := $sections -}}
{{- if not (has $key $names) -}}
{{- fail (printf "inventory.sections.%s is not a section; the sections are %s" $key (join ", " $names)) -}}
{{- end -}}
{{- end -}}
{{- $out := list -}}
{{- range $name := $names -}}
{{- $v := get $defaults $name -}}
{{- if hasKey $sections $name -}}
{{- $v = get $sections $name -}}
{{- end -}}
{{- if not (kindIs "bool" $v) -}}
{{- fail (printf "inventory.sections.%s must be true or false (a YAML boolean), got %v" $name $v) -}}
{{- end -}}
{{- if $v -}}
{{- $out = append $out $name -}}
{{- end -}}
{{- end -}}
{{- if eq (len $out) 0 -}}
{{- if include "sencai-agent.inventoryEnabled" . -}}
{{- fail "inventory.enabled is true but every inventory.sections.* is false - nothing would be collected. Switch a section on, or set enabled: false" -}}
{{- end -}}
{{- $out = list "nodes" "namespaces" "networkPolicies" "workloads" "ingresses" -}}
{{- end -}}
{{- join "," $out -}}
{{- end -}}

{{/*
sencai-agent.inventoryNamespaces — validate one of inventory.namespaces.allow /
inventory.namespaces.deny and emit it sorted and comma-joined. Takes
(dict "list" <the value> "where" "<values path, for the error>").

The grammar is the agent's (SENCAI_INVENTORY_NAMESPACES_*): an entry is an exact
namespace name (a DNS-1123 label, at most 63 characters) or a prefix of lower-case
alphanumerics and '-', starting with an alphanumeric, followed by ONE final `*`
(at most 62 characters before the `*`). At most 50 entries, no duplicates. Blank
entries are skipped, as the agent skips them. A bad entry fails the render rather
than turning the inventory off on the running agent with a configuration error.
*/}}
{{- define "sencai-agent.inventoryNamespaces" -}}
{{- $raw := .list | default list -}}
{{- $where := .where -}}
{{- if not (kindIs "slice" $raw) -}}
{{- fail (printf "%s must be a YAML list of namespace names, got %v" $where $raw) -}}
{{- end -}}
{{- $seen := dict -}}
{{- $out := list -}}
{{- range $entry := $raw -}}
{{- if not (kindIs "string" $entry) -}}
{{- fail (printf "%s entries must be namespace names or prefixes ending in *, got %v" $where $entry) -}}
{{- end -}}
{{- $ns := trim $entry -}}
{{- if ne $ns "" -}}
{{- if or (gt (len $ns) 63) (not (regexMatch "^([a-z0-9]([-a-z0-9]*[a-z0-9])?|[a-z0-9][-a-z0-9]*\\*)$" $ns)) -}}
{{- fail (printf "%s entry %q is not a namespace name or a prefix glob (a DNS-1123 label, or lower-case alphanumerics and '-' followed by a single final *)" $where $ns) -}}
{{- end -}}
{{- if hasKey $seen $ns -}}
{{- fail (printf "%s lists %q more than once" $where $ns) -}}
{{- end -}}
{{- $_ := set $seen $ns true -}}
{{- $out = append $out $ns -}}
{{- end -}}
{{- end -}}
{{- if gt (len $out) 50 -}}
{{- fail (printf "%s lists %d entries; the limit is 50" $where (len $out)) -}}
{{- end -}}
{{- sortAlpha $out | join "," -}}
{{- end -}}

{{/*
sencai-agent.inventoryResources — the container resources: .Values.resources, with the
inventory defaults (256Mi/96Mi) and then inventory.resources laid over them while the
inventory is on. The plain agent keeps its 128Mi; a listing of a big cluster does not fit
in that. The defaults live HERE, not only in values.yaml: `helm upgrade --reuse-values`
replaces the chart's values.yaml with the old release's values, so a release installed
before chart 0.8.0 has no inventory block, and `--reuse-values --set inventory.enabled=true`
leaves inventory as just {enabled: true}. Without the defaults here such a release would get
GOMEMLIMIT=200MiB on a container that kept its 128Mi limit - a soft limit above the hard one,
which is an OOM kill rather than a garbage collection.
*/}}
{{- define "sencai-agent.inventoryResources" -}}
{{- if include "sencai-agent.inventoryEnabled" . -}}
{{- $inv := .Values.inventory | default dict -}}
{{- $defaults := dict "limits" (dict "cpu" "200m" "memory" "256Mi") "requests" (dict "cpu" "50m" "memory" "96Mi") -}}
{{- toYaml (mergeOverwrite (deepCopy .Values.resources) $defaults (deepCopy ($inv.resources | default dict))) -}}
{{- else -}}
{{- toYaml .Values.resources -}}
{{- end -}}
{{- end -}}

{{/*
sencai-agent.inventoryGoMemLimit — GOMEMLIMIT while the inventory is on: inventory.goMemLimit,
200MiB when it is absent (see inventoryResources for why the default is not left to values.yaml).
*/}}
{{- define "sencai-agent.inventoryGoMemLimit" -}}
{{- $inv := .Values.inventory | default dict -}}
{{- $inv.goMemLimit | default "200MiB" -}}
{{- end -}}

{{/*
sencai-agent.inventoryExtraRBAC — "true" when the inventory is on AND at least one switched-on section needs a
read beyond clusterrole.yaml (network policies, ingresses, RBAC, Argo CD), the empty string otherwise. nodes, namespaces
and workloads need none. The one place that says it: inventory-clusterrole.yaml, its binding and NOTES.txt all
ask here, so a section cannot get a ClusterRole in one of them and not in another.
*/}}
{{- define "sencai-agent.inventoryExtraRBAC" -}}
{{- if include "sencai-agent.inventoryEnabled" . -}}
{{- $sections := splitList "," (include "sencai-agent.inventorySections" .) -}}
{{- if or (has "networkPolicies" $sections) (has "ingresses" $sections) (has "rbac" $sections) (has "argo" $sections) -}}true{{- end -}}
{{- end -}}
{{- end -}}

{{/*
sencai-agent.trafficAllow — validate trafficSwitch.enabled and trafficSwitch.objects and emit the allowlist the
agent reads as SENCAI_TRAFFIC_ALLOW: "namespace/TraefikService/name" entries, sorted and comma-joined, when the
feature is on; the empty string when it is off.

These are the rules sencai-agent's parseTrafficConfig applies, checked here too so a bad value fails at install time
before a Role is granted: every object is a TraefikService named by namespace and name (DNS-1123), never in kube-*
or the agent's own namespace, no duplicates, at most 50; enabled without objects (or the reverse) is refused.
*/}}
{{- define "sencai-agent.trafficAllow" -}}
{{- $t := .Values.trafficSwitch | default dict -}}
{{- $enabled := $t.enabled | default false -}}
{{- if not (kindIs "bool" $enabled) -}}
{{- fail (printf "trafficSwitch.enabled must be true or false (a YAML boolean, not a string), got %v" $enabled) -}}
{{- end -}}
{{- $raw := $t.objects | default list -}}
{{- if not (kindIs "slice" $raw) -}}
{{- fail (printf "trafficSwitch.objects must be a YAML list of {namespace, name}, got %v" $raw) -}}
{{- end -}}
{{- $own := .Values.sencai.namespace | default "sencai-system" -}}
{{- $seen := dict -}}
{{- $out := list -}}
{{- range $o := $raw -}}
{{- if not (kindIs "map" $o) -}}
{{- fail (printf "trafficSwitch.objects entries must be {namespace, name}, got %v" $o) -}}
{{- end -}}
{{- $ns := trim ($o.namespace | default "") -}}
{{- $name := trim ($o.name | default "") -}}
{{- if or (not (regexMatch "^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$" $ns)) (not (regexMatch "^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$" $name)) -}}
{{- fail (printf "trafficSwitch.objects entry %v/%v is not a valid namespace and TraefikService name (DNS-1123 labels)" $ns $name) -}}
{{- end -}}
{{- if or (hasPrefix "kube-" $ns) (eq $ns $own) -}}
{{- fail (printf "trafficSwitch.objects entry %s/%s is refused: kube-* namespaces and the agent's own namespace (%s) are never traffic targets" $ns $name $own) -}}
{{- end -}}
{{- $key := printf "%s/TraefikService/%s" $ns $name -}}
{{- if hasKey $seen $key -}}
{{- fail (printf "trafficSwitch.objects lists %s more than once" $key) -}}
{{- end -}}
{{- $_ := set $seen $key true -}}
{{- $out = append $out $key -}}
{{- end -}}
{{- if gt (len $out) 50 -}}
{{- fail (printf "trafficSwitch.objects lists %d objects; the limit is 50" (len $out)) -}}
{{- end -}}
{{- if and $enabled (eq (len $out) 0) -}}
{{- fail "trafficSwitch.enabled is true but trafficSwitch.objects names no object — nothing could ever be switched" -}}
{{- end -}}
{{- if and (not $enabled) (gt (len $out) 0) -}}
{{- fail "trafficSwitch.objects is set but trafficSwitch.enabled is not true — set enabled: true, or empty the list" -}}
{{- end -}}
{{- if $enabled -}}
{{- sortAlpha $out | join "," -}}
{{- end -}}
{{- end -}}

{{/*
sencai-agent.trafficAdmissionPolicy — emits "true" when the ValidatingAdmissionPolicy that limits what this agent may change
on a TraefikService should be rendered, the empty string otherwise (CLOUD-36 review M4). trafficSwitch.admissionPolicy.mode:
auto (render when the cluster serves admissionregistration.k8s.io/v1 ValidatingAdmissionPolicy), required (refuse the install
without it) or off. `helm template` has no cluster: pass --api-versions admissionregistration.k8s.io/v1/ValidatingAdmissionPolicy.
*/}}
{{- define "sencai-agent.trafficAdmissionPolicy" -}}
{{- $ts := .Values.trafficSwitch | default dict -}}
{{- $ap := $ts.admissionPolicy | default dict -}}
{{- $mode := $ap.mode | default "auto" -}}
{{- if not (has $mode (list "auto" "required" "off")) -}}
{{- fail (printf "trafficSwitch.admissionPolicy.mode must be one of auto, required, off — got %v" $mode) -}}
{{- end -}}
{{- $served := .Capabilities.APIVersions.Has "admissionregistration.k8s.io/v1/ValidatingAdmissionPolicy" -}}
{{- if include "sencai-agent.trafficAllow" . -}}
{{- if and (eq $mode "required") (not $served) -}}
{{- fail "trafficSwitch.admissionPolicy.mode is required, but this cluster does not serve admissionregistration.k8s.io/v1 ValidatingAdmissionPolicy (Kubernetes 1.30+)" -}}
{{- end -}}
{{- if and (ne $mode "off") $served -}}
true
{{- end -}}
{{- end -}}
{{- end -}}
