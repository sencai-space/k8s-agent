{{/*
sencai-agent.image — the image reference the agent container runs.

`image.digest` (optional, default empty) pins the container by content:
the reference becomes `<repository>@sha256:<64 hex>` and `image.tag` is
no longer used to pull. A digest is the only reference that cannot move
under you, and it is the supported way to pin today because no versioned
(semver) tag is published for sencai-k8s-agent — only the moving
`dev-latest` / `prod-latest` and per-commit `dev-*` / `prod-<commit sha>`
tags exist (sencai-agent's ci.yml). A malformed digest is refused at
render time rather than left for the kubelet to reject as an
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
{{- printf "%s:%s" .Values.image.repository (toString .Values.image.tag) -}}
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
