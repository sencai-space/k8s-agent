#!/usr/bin/env bash
# scripts/check.sh — the one pass/fail verification for this repo.
# Used by developers, agents and CI (job `check`).
# Contract: run from a fresh clone, no cluster or database required, non-zero on any failure.
# This repo has no Go code, only the Helm chart (helm/sencai-agent) and the flat manifests (manifest/):
#   --quick  helm lint + render gates of the chart, shellcheck of scripts/ (under 2 min)
#   default  quick plus chart/manifest parity (scripts/check-inventory.sh) and kubeconform of manifest/
#            (the last one downloads Kubernetes schemas, so it needs internet and either kubeconform or docker)
# Needs: bash, helm 3 (CI pins v3.14.0), python3 with PyYAML (check-inventory.sh installs it on demand).
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

MODE="${1:-full}"            # full | --quick
case "$MODE" in full|--quick) ;; *) echo "usage: scripts/check.sh [--quick]" >&2; exit 2 ;; esac
fail() { echo "check.sh: FAIL — $*" >&2; exit 1; }
step() { echo "== $*"; }

command -v helm >/dev/null 2>&1 || fail "helm is not installed (CI job image installs it; locally: https://helm.sh/docs/intro/install)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
chart=./helm/sencai-agent

step "helm lint"
helm lint "$chart" -f "$chart/ci/lint-values.yaml"

step "helm template (render gate)"
helm template ci "$chart" -f "$chart/ci/lint-values.yaml" > /dev/null

step "helm template: image.tag is required (VULN-13)"
if helm template ci "$chart" --set sencai.registrationToken=x --set sencai.clusterName=y > "$tmp/notag.out" 2>&1; then
  fail "the chart rendered without image.tag"
fi
grep -q "image.tag is required" "$tmp/notag.out" || fail "refusal without image.tag has a different message"

must_fail() {  # usage: must_fail <base values args> -- <extra helm args>
  local base="$1"; shift
  # shellcheck disable=SC2086
  if helm template ci "$chart" $base "$@" > /dev/null 2>&1; then
    fail "render accepted what it must refuse: $*"
  fi
}

step "helm template: Secret Injection on"
base="-f $chart/ci/lint-values.yaml -f $chart/ci/secret-injection-values.yaml"
vap="--api-versions admissionregistration.k8s.io/v1/ValidatingAdmissionPolicy"
# shellcheck disable=SC2086
helm template ci "$chart" $base $vap > "$tmp/si.yaml"
test "$(grep -c '^kind: Role$' "$tmp/si.yaml")" -ge 3 || fail "fewer than 3 Roles with Secret Injection on"
grep -q '^kind: ValidatingAdmissionPolicy$' "$tmp/si.yaml" || fail "no ValidatingAdmissionPolicy"
grep -q 'SENCAI_SECRET_INJECTION_NAMESPACES: "app-a,app-b"' "$tmp/si.yaml" || fail "namespaces missing in ConfigMap"
must_fail "$base" --set 'secretInjection.namespaces[0]=kube-system'
must_fail "$base" --set 'secretInjection.namespaces[0]=sencai-system'
must_fail "$base" --set 'secretInjection.namespaces[0]=app-a'
must_fail "$base" --set 'secretInjection.namespaces[0]=Not_A_Namespace'
must_fail "$base" --set secretInjection.enabled=false
must_fail "$base" --set-string secretInjection.enabled=true
must_fail "$base" --set secretInjection.admissionPolicy.mode=required
must_fail "$base" --set secretInjection.admissionPolicy.mode=sometimes
must_fail "$base" --set 'secretInjection.namespaces[0]=ns-a' --set 'secretInjection.namespaces[1]=ns-a'
must_fail "$base" --set 'secretInjection.namespaces={}'
# one over the 50-entry cap the backend enforces on the capability list the agent reports
over=(); for i in $(seq 1 51); do over+=(--set "secretInjection.namespaces[$((i-1))]=ns-$i"); done
must_fail "$base" "${over[@]}"

step "helm template: traffic switching on"
base="-f $chart/ci/lint-values.yaml -f $chart/ci/traffic-values.yaml"
# shellcheck disable=SC2086
helm template ci "$chart" $base > "$tmp/traffic.yaml"
grep -q 'SENCAI_TRAFFIC_ALLOW: "blog/TraefikService/site,shop/TraefikService/api,shop/TraefikService/web"' "$tmp/traffic.yaml" || fail "traffic allow list not rendered"
grep -q 'resourceNames: \["api","web"\]' "$tmp/traffic.yaml" || fail "resourceNames api,web missing"
grep -q 'resourceNames: \["site"\]' "$tmp/traffic.yaml" || fail "resourceNames site missing"
helm template ci "$chart" -f "$chart/ci/lint-values.yaml" > "$tmp/default.yaml"
! grep -q 'traefikservices' "$tmp/default.yaml" || fail "traefikservices granted without trafficSwitch"
# no ClusterRole may grant traefikservices, and the verbs stay get/update
# (the earlier `! grep -B3 -A6 ... | grep -E ...` pipeline could never fail under errexit and matched neighbouring rules)
python3 -c 'import yaml' 2>/dev/null || python3 -m pip install --quiet --user pyyaml
python3 - "$tmp/traffic.yaml" <<'PY' || fail "traefikservices granted wider than get/update, or by a ClusterRole"
import sys, yaml
bad = []
for d in yaml.safe_load_all(open(sys.argv[1])):
    if not d or d.get("kind") not in ("Role", "ClusterRole"):
        continue
    for r in d.get("rules", []):
        if "traefikservices" in r.get("resources", []):
            if d["kind"] == "ClusterRole" or not set(r["verbs"]) <= {"get", "update"}:
                bad.append((d["kind"], d["metadata"]["name"], r["verbs"]))
if bad:
    print(bad); sys.exit(1)
PY
must_fail "$base" --set 'trafficSwitch.objects[0].namespace=kube-system'
must_fail "$base" --set 'trafficSwitch.objects[0].namespace=sencai-system'
must_fail "$base" --set 'trafficSwitch.objects[0].name=Not_A_Name'
must_fail "$base" --set trafficSwitch.enabled=false
must_fail "$base" --set-string trafficSwitch.enabled=true
must_fail "$base" --set 'trafficSwitch.objects={}'
must_fail "$base" --set 'trafficSwitch.objects[3].namespace=shop' --set 'trafficSwitch.objects[3].name=api'

step "helm template: registration token from the values or from an existing Secret"
base="--set sencai.clusterName=ci --set image.tag=v0.0.0-ci"
# renders with $base plus the given args into $tmp/token.yaml, then prints the token env var's secretKeyRef as "name key"
token_ref() {
  # shellcheck disable=SC2086
  helm template ci "$chart" $base "$@" > "$tmp/token.yaml" || fail "render failed: $*"
  grep -A4 'name: SENCAI_REGISTRATION_TOKEN$' "$tmp/token.yaml" | awk '$1 == "name:" { n = $2 } $1 == "key:" { k = $2 } END { print n, k }'
}
own_secret='^  name: ci-sencai-agent-secret$'
test "$(token_ref --set sencai.registrationToken=tok)" = "ci-sencai-agent-secret registrationToken" || fail "token in values: wrong secretKeyRef"
grep -q "$own_secret" "$tmp/token.yaml" || fail "token in values: the chart's Secret is missing"
grep -q '^  registrationToken: dG9r$' "$tmp/token.yaml" || fail "token in values: the Secret does not hold the token"
test "$(token_ref --set sencai.existingSecret=my-token)" = '"my-token" "registrationToken"' || fail "existingSecret: wrong secretKeyRef"
! grep -q '^kind: Secret$' "$tmp/token.yaml" || fail "existingSecret: a Secret is still rendered"
test "$(token_ref --set sencai.existingSecret=my-token --set sencai.existingSecretKey=token)" = '"my-token" "token"' || fail "existingSecretKey is not used"
# --reuse-values from a chart without the new keys leaves them unset
test "$(token_ref --set sencai.existingSecret=my-token --set sencai.existingSecretKey=null)" = '"my-token" "registrationToken"' || fail "existingSecret without the key value: wrong default key"
# shellcheck disable=SC2086
if helm template ci "$chart" $base --set sencai.existingSecret=my-token --set sencai.registrationToken=tok > "$tmp/both.out" 2>&1; then
  fail "the chart accepted both existingSecret and registrationToken"
fi
grep -q "are both set: use exactly one" "$tmp/both.out" || fail "refusal of both values has a different message"
# shellcheck disable=SC2086
if helm template ci "$chart" $base > "$tmp/neither.out" 2>&1; then
  fail "the chart rendered with no registration token at all"
fi
grep -q "sencai.registrationToken is required" "$tmp/neither.out" || fail "refusal without a token has a different message"

if command -v shellcheck >/dev/null 2>&1; then
  step "shellcheck scripts/"
  git ls-files 'scripts/*.sh' | xargs -r shellcheck -S warning
else
  echo "== shellcheck skipped (not installed)"
fi

if [ "$MODE" != "--quick" ]; then
  step "chart/manifest parity (check-inventory.sh)"
  bash scripts/check-inventory.sh
  step "kubeconform of manifest/"
  bash scripts/validate-manifests.sh
fi
echo "check.sh: OK ($MODE)"
