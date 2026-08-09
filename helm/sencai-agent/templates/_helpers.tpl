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
