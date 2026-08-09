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
