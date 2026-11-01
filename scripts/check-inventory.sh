#!/usr/bin/env bash
# Render-time checks of the cluster inventory (chart 0.8.0): what the chart renders by default, what it renders with
# the inventory on, what it refuses, and that the flat manifest says the same as the chart.
#
# `helm lint` does not fail on a template error (see CLAUDE.md, Gotchas) and a chart/manifest drift fails nothing at
# all, so this script is the gate. CI runs it (.github/workflows/ci.yml); run it locally the same way:
#
#   scripts/check-inventory.sh                                            # with a helm 3 on PATH
#   HELM="docker run --rm -v $PWD:/w:ro -w /w alpine/helm:3.14.0" scripts/check-inventory.sh   # the CI helm, no install
#
# Needs bash, python3 with PyYAML (installed on demand) and helm 3.
set -euo pipefail
cd "$(dirname "$0")/.."

HELM=${HELM:-helm}
chart=./helm/sencai-agent
base="-f $chart/ci/lint-values.yaml"
inv="$base -f $chart/ci/inventory-values.yaml"
tmp=$(mktemp -d)
legacy=""
trap 'rm -rf "$tmp" "$legacy"' EXIT

python3 -c 'import yaml' 2>/dev/null || python3 -m pip install --quiet --user pyyaml

fail() { echo "::error::$*"; exit 1; }
render() { $HELM template ci $chart "$@"; }

# must_fail: the render has to REFUSE this input. A guard that stops failing is the regression this script exists for,
# and `helm template` exiting 0 would hide it.
must_fail() {
  if render "$@" > /dev/null 2>&1; then fail "render accepted what it must refuse: $*"; fi
}
must_pass() {
  render "$@" > /dev/null 2> "$tmp/err" || { cat "$tmp/err"; fail "render refused what it must accept: $*"; }
}

# --- 1. Default values: exactly what 0.7.2 rendered, plus the keys that say "off" ------------------------------------
render $base > "$tmp/default.yaml"
if grep -q 'sencai-agent-inventory' "$tmp/default.yaml"; then fail "the default render contains the inventory ClusterRole or binding"; fi
render $base --show-only templates/clusterrole.yaml > "$tmp/clusterrole.yaml"
diff -u "$chart/ci/golden/clusterrole-0.7.2.yaml" "$tmp/clusterrole.yaml" \
  || fail "the default ClusterRole is not byte-identical to the one chart 0.7.2 rendered (ci/golden/clusterrole-0.7.2.yaml)"
grep -q 'SENCAI_INVENTORY_ENABLED: "false"' "$tmp/default.yaml" || fail "default render: SENCAI_INVENTORY_ENABLED is not \"false\""
if grep -q 'GOMEMLIMIT' "$tmp/default.yaml"; then fail "default render sets GOMEMLIMIT"; fi
grep -A3 'limits:' "$tmp/default.yaml" | grep -q 'memory: 128Mi' || fail "default render: the container memory limit is not 128Mi"

# --- 2. Inventory on -----------------------------------------------------------------------------------------------------
render $inv > "$tmp/on.yaml"
grep -q 'SENCAI_INVENTORY_ENABLED: "true"' "$tmp/on.yaml" || fail "inventory on: SENCAI_INVENTORY_ENABLED is not \"true\""
grep -q 'SENCAI_INVENTORY_SECTIONS: "nodes,namespaces,networkPolicies,workloads,ingresses,rbac,argo"' "$tmp/on.yaml" \
  || fail "inventory on: SENCAI_INVENTORY_SECTIONS is not the canonical list"
grep -q 'name: ci-sencai-agent-inventory' "$tmp/on.yaml" || fail "inventory on: no inventory ClusterRole"
grep -q 'name: GOMEMLIMIT' "$tmp/on.yaml" || fail "inventory on: GOMEMLIMIT is not set"
grep -A3 'limits:' "$tmp/on.yaml" | grep -q 'memory: 256Mi' || fail "inventory on: the container memory limit is not 256Mi"
render $inv --show-only templates/inventory-clusterrole.yaml > "$tmp/on-clusterrole.yaml"
render $inv --show-only templates/inventory-clusterrolebinding.yaml > "$tmp/on-binding.yaml"
grep -q '^kind: ClusterRole$' "$tmp/on-clusterrole.yaml" || fail "inventory on: the inventory role is not a ClusterRole"
# The role must be `list` and nothing else, and name none of the kinds the agent must never read.
if grep -E 'verbs:' "$tmp/on-clusterrole.yaml" | grep -v '^[[:space:]]*verbs: \["list"\]$'; then fail "the inventory ClusterRole grants a verb other than list"; fi
if grep -E '"(secrets|configmaps|serviceaccounts|replicasets|jobs|deployments|statefulsets|daemonsets|services|\*)"' "$tmp/on-clusterrole.yaml"; then
  fail "the inventory ClusterRole names a kind the agent must never read"
fi
# Only the sections that need a read get a rule: nodes, namespaces and workloads alone render no inventory role at all.
render $base --set inventory.enabled=true --set inventory.sections.networkPolicies=false --set inventory.sections.ingresses=false > "$tmp/core-only.yaml"
if grep -q 'sencai-agent-inventory' "$tmp/core-only.yaml"; then fail "nodes, namespaces and workloads need no inventory ClusterRole"; fi
# rbac.create=false: the operator grants the reads; the chart renders no inventory role or binding.
render $inv --set rbac.create=false > "$tmp/norbac.yaml"
if grep -q 'sencai-agent-inventory' "$tmp/norbac.yaml"; then fail "rbac.create=false still renders the inventory ClusterRole or binding"; fi
grep -q 'SENCAI_INVENTORY_ENABLED: "true"' "$tmp/norbac.yaml" || fail "rbac.create=false: the inventory must still be switched on in the ConfigMap"
# A section is a rule only when it is on.
render $base --set inventory.enabled=true > "$tmp/defaultsections.yaml"
render $base --set inventory.enabled=true --show-only templates/inventory-clusterrole.yaml > "$tmp/defaultsections-role.yaml"
if grep -q 'clusterrolebindings' "$tmp/defaultsections-role.yaml"; then fail "rbac is off by default but its rule was rendered"; fi
grep -q '"networkpolicies"' "$tmp/defaultsections-role.yaml" && grep -q '"ingresses"' "$tmp/defaultsections-role.yaml" \
  || fail "the default sections must render the network policy and ingress rules"
render $inv --show-only templates/inventory-clusterrole.yaml --set inventory.sections.rbac=false > "$tmp/no-rbac-role.yaml"
if grep -q 'clusterrolebindings' "$tmp/no-rbac-role.yaml"; then fail "sections.rbac=false still renders the RBAC rule"; fi
grep -q 'clusterrolebindings' "$tmp/on-clusterrole.yaml" || fail "sections.rbac=true must render the RBAC rule"
# Argo CD: a rule only with sections.argo, list only, and not by default.
grep -q '"argoproj.io"' "$tmp/on-clusterrole.yaml" && grep -q '"applications"' "$tmp/on-clusterrole.yaml" || fail "sections.argo=true must render the applications rule"
if grep -q 'argoproj.io' "$tmp/defaultsections-role.yaml"; then fail "argo is off by default but its rule was rendered"; fi
render $inv --show-only templates/inventory-clusterrole.yaml --set inventory.sections.argo=false > "$tmp/no-argo-role.yaml"
if grep -q 'argoproj.io' "$tmp/no-argo-role.yaml"; then fail "sections.argo=false still renders the applications rule"; fi
# Argo alone is enough for the role to exist, and it holds that one rule.
render $base --set inventory.enabled=true --set inventory.sections.argo=true --set inventory.sections.networkPolicies=false --set inventory.sections.ingresses=false \
  --show-only templates/inventory-clusterrole.yaml > "$tmp/argo-only-role.yaml"
grep -q '"applications"' "$tmp/argo-only-role.yaml" || fail "sections.argo alone must render the inventory role"
if grep -q -e 'networkpolicies' -e 'ingresses' -e 'clusterroles' "$tmp/argo-only-role.yaml"; then fail "sections.argo alone rendered a rule of another section"; fi
# SENCAI_INVENTORY_SECTIONS is never empty, whatever the values: the agent reads set-but-empty as a configuration error.
for f in default on core-only norbac defaultsections; do
  if grep -q 'SENCAI_INVENTORY_SECTIONS: ""' "$tmp/$f.yaml"; then fail "$f: SENCAI_INVENTORY_SECTIONS is empty"; fi
done

# --- 3. Accepted and refused input ---------------------------------------------------------------------------------------
must_pass $base --set inventory.enabled=true --set inventory.intervalSeconds=60
must_pass $base --set inventory.enabled=true --set inventory.intervalSeconds=86400
must_pass $base --set inventory.enabled=true --set inventory.dryRun=print
must_pass $base --set inventory.enabled=true --set inventory.dryRun=summary
must_pass $base --set inventory.enabled=true --set 'inventory.namespaces.allow[0]=team-*' --set 'inventory.namespaces.deny[0]=kube-system'
# switched off with every section off still renders (and renders a non-empty section list, checked above)
must_pass $base --set inventory.sections.nodes=false --set inventory.sections.namespaces=false --set inventory.sections.workloads=false \
  --set inventory.sections.networkPolicies=false --set inventory.sections.ingresses=false
must_fail $base --set-string inventory.enabled=true
must_fail $base --set inventory.enabled=true --set inventory.intervalSeconds=30
must_fail $base --set inventory.enabled=true --set inventory.intervalSeconds=86401
must_fail $base --set inventory.enabled=true --set inventory.intervalSeconds=abc
must_fail $base --set inventory.enabled=true --set inventory.intervalSeconds=0
must_fail $base --set inventory.intervalSeconds=30                   # validated while off as well
must_fail $base --set inventory.enabled=true --set inventory.dryRun=loud
must_fail $base --set inventory.enabled=true --set 'inventory.namespaces.allow[0]=Bad_Name'
must_fail $base --set inventory.enabled=true --set 'inventory.namespaces.allow[0]=a*b'
must_fail $base --set inventory.enabled=true --set 'inventory.namespaces.deny[0]=*'
must_fail $base --set inventory.enabled=true --set 'inventory.namespaces.deny[0]=Team-*'
must_fail $base --set inventory.enabled=true --set 'inventory.namespaces.allow[0]=a' --set 'inventory.namespaces.allow[1]=a'
must_fail $base --set inventory.enabled=true --set 'inventory.namespaces.deny[0]=-bad'
must_fail $base --set inventory.enabled=true --set inventory.namespaces.allow=team-a
must_fail $base --set inventory.enabled=true --set 'inventory.sections.bogus=true'
must_fail $base --set inventory.enabled=true --set-string inventory.sections.rbac=true
must_fail $base --set inventory.enabled=true \
  --set inventory.sections.nodes=false --set inventory.sections.namespaces=false --set inventory.sections.workloads=false \
  --set inventory.sections.networkPolicies=false --set inventory.sections.ingresses=false --set inventory.sections.rbac=false --set inventory.sections.argo=false
many=""
for i in $(seq 1 51); do many="$many --set inventory.namespaces.deny[$((i - 1))]=ns$i"; done
must_fail $base --set inventory.enabled=true $many

# --- 3b. A release installed before chart 0.8.0 and upgraded with --reuse-values --------------------------------------------
# `helm upgrade --reuse-values` replaces the new chart's values.yaml with the OLD release's values, so such a release has no
# `inventory` key at all, and `--reuse-values --set inventory.enabled=true` leaves it as just {enabled: true}. Both must
# render, with the same "off" defaults and with sane, consistent memory limits (a GOMEMLIMIT above the container limit is
# an OOM kill, not a garbage collection).
mem_limit() { grep -A3 'limits:' "$1" | grep 'memory:' | head -1 | sed 's/.*memory: *//'; }
render $base --set inventory=null > "$tmp/reuse-off.yaml" 2> "$tmp/err" || { cat "$tmp/err"; fail "no inventory key (an old release upgraded with --reuse-values) does not render"; }
diff -u "$tmp/default.yaml" "$tmp/reuse-off.yaml" || fail "no inventory key renders differently from the default off values"
grep -q 'SENCAI_INVENTORY_ENABLED: "false"' "$tmp/reuse-off.yaml" || fail "no inventory key: SENCAI_INVENTORY_ENABLED is not \"false\""
if grep -q 'SENCAI_INVENTORY_SECTIONS: ""' "$tmp/reuse-off.yaml"; then fail "no inventory key: SENCAI_INVENTORY_SECTIONS is empty"; fi
if grep -q 'GOMEMLIMIT' "$tmp/reuse-off.yaml"; then fail "no inventory key: GOMEMLIMIT is set"; fi
[ "$(mem_limit "$tmp/reuse-off.yaml")" = "128Mi" ] || fail "no inventory key: the container memory limit is not 128Mi"

legacy=$(mktemp -d "$PWD/.legacy-chart.XXXXXX") # inside the repository: HELM may be a container that sees only this directory
cp -r "$chart" "$legacy/sencai-agent"
python3 - "$legacy/sencai-agent/values.yaml" <<'PY'
import re, sys
path = sys.argv[1]
out, skip = [], False
for line in open(path, encoding="utf-8").read().split("\n"):
    if re.match(r"^inventory:", line):
        skip = True
        continue
    if skip and re.match(r"^\S", line):
        skip = False
    if not skip:
        out.append(line)
open(path, "w", encoding="utf-8").write("\n".join(out))
PY
if grep -q '^inventory' "$legacy/sencai-agent/values.yaml"; then fail "could not strip the inventory block from the scratch copy of values.yaml"; fi
lchart="./${legacy#"$PWD"/}/sencai-agent"
$HELM template ci "$lchart" -f $chart/ci/lint-values.yaml > "$tmp/legacy-off.yaml" 2> "$tmp/err" || { cat "$tmp/err"; fail "a values.yaml without an inventory block does not render"; }
grep -q 'SENCAI_INVENTORY_ENABLED: "false"' "$tmp/legacy-off.yaml" || fail "values without an inventory block: SENCAI_INVENTORY_ENABLED is not \"false\""
# the natural way to turn it on: --reuse-values --set inventory.enabled=true; inventory is then only {enabled: true}
$HELM template ci "$lchart" -f $chart/ci/lint-values.yaml --set inventory.enabled=true > "$tmp/legacy-on.yaml" 2> "$tmp/err" \
  || { cat "$tmp/err"; fail "inventory.enabled=true on top of values without an inventory block does not render"; }
grep -q 'SENCAI_INVENTORY_ENABLED: "true"' "$tmp/legacy-on.yaml" || fail "values without an inventory block, enabled: SENCAI_INVENTORY_ENABLED is not \"true\""
grep -q 'SENCAI_INVENTORY_SECTIONS: "nodes,namespaces,networkPolicies,workloads,ingresses"' "$tmp/legacy-on.yaml" \
  || fail "values without an inventory block, enabled: the default sections are not nodes,namespaces,networkPolicies,workloads,ingresses"
grep -q 'name: GOMEMLIMIT' "$tmp/legacy-on.yaml" || fail "values without an inventory block, enabled: GOMEMLIMIT is not set"
grep -A1 'name: GOMEMLIMIT' "$tmp/legacy-on.yaml" | grep -q 'value: "200MiB"' || fail "values without an inventory block, enabled: GOMEMLIMIT is not 200MiB"
[ "$(mem_limit "$tmp/legacy-on.yaml")" = "256Mi" ] || fail "values without an inventory block, enabled: the container memory limit is not 256Mi (GOMEMLIMIT 200MiB above a smaller limit is an OOM kill)"
grep -A3 'requests:' "$tmp/legacy-on.yaml" | grep -q 'memory: 96Mi' || fail "values without an inventory block, enabled: the memory request is not 96Mi"
grep -q 'name: ci-sencai-agent-inventory' "$tmp/legacy-on.yaml" || fail "values without an inventory block, enabled: no inventory ClusterRole"
# a value the operator does set still wins over the built-in default
$HELM template ci "$lchart" -f $chart/ci/lint-values.yaml --set inventory.enabled=true --set inventory.resources.limits.memory=512Mi --set inventory.goMemLimit=400MiB > "$tmp/legacy-custom.yaml" 2> "$tmp/err" \
  || { cat "$tmp/err"; fail "a partial inventory block with its own resources does not render"; }
[ "$(mem_limit "$tmp/legacy-custom.yaml")" = "512Mi" ] || fail "inventory.resources.limits.memory=512Mi was not applied"
grep -A1 'name: GOMEMLIMIT' "$tmp/legacy-custom.yaml" | grep -q 'value: "400MiB"' || fail "inventory.goMemLimit=400MiB was not applied"

# --- 4. The flat manifest says the same as the chart -----------------------------------------------------------------------
render $inv --set inventory.sections.rbac=false --set inventory.sections.argo=false > "$tmp/on-default-sections.yaml"
python3 - "$tmp/default.yaml" "$tmp/on-default-sections.yaml" "$tmp/on.yaml" manifest/sencai-agent-deployment.yaml manifest/sencai-agent-inventory-rbac.yaml <<'PY'
import re, sys
import yaml

default_render, on_default_sections, on_all, flat_deployment, flat_rbac = sys.argv[1:6]


def docs(path, transform=lambda text: text):
    with open(path, encoding="utf-8") as fh:
        return [d for d in yaml.safe_load_all(transform(fh.read())) if d]


def find(documents, kind, name):
    for d in documents:
        if d.get("kind") == kind and d.get("metadata", {}).get("name") == name:
            return d
    sys.exit("::error::%s %s not found" % (kind, name))


def rules(role):
    out = set()
    for r in role.get("rules") or []:
        out.add((tuple(sorted(r.get("apiGroups", []))), tuple(sorted(r.get("resources", []))), tuple(sorted(r.get("verbs", [])))))
    return out


def uncomment_opt_in(text):
    """Remove the leading '# ' of every line between '# >>> OPT-IN' and '# <<< OPT-IN' (the commented rule blocks)."""
    out, inside = [], False
    for line in text.split("\n"):
        stripped = line.lstrip()
        if stripped.startswith("# >>> OPT-IN"):
            inside = True
        elif stripped.startswith("# <<< OPT-IN"):
            inside = False
        elif inside and stripped.startswith("# ") and not stripped.startswith("# >>>"):
            # a rule line is '# - apiGroups...' or '#   resources...'; prose between the markers is '# Text'
            if re.match(r"# (- |  )[A-Za-z]", stripped):
                line = line.replace("# ", "", 1)
        out.append(line)
    return "\n".join(out)


problems = []

# 4a. The six SENCAI_INVENTORY_* keys exist in both ConfigMaps with the same off defaults.
chart_cm = find(docs(default_render), "ConfigMap", "ci-sencai-agent-config")["data"]
flat_cm = find(docs(flat_deployment), "ConfigMap", "sencai-agent-config")["data"]
chart_inv = {k: v for k, v in chart_cm.items() if k.startswith("SENCAI_INVENTORY_")}
flat_inv = {k: v for k, v in flat_cm.items() if k.startswith("SENCAI_INVENTORY_")}
expected = {"SENCAI_INVENTORY_ENABLED", "SENCAI_INVENTORY_INTERVAL", "SENCAI_INVENTORY_SECTIONS",
            "SENCAI_INVENTORY_NAMESPACES_ALLOW", "SENCAI_INVENTORY_NAMESPACES_DENY", "SENCAI_INVENTORY_DRY_RUN"}
if set(chart_inv) != expected:
    problems.append("chart ConfigMap has SENCAI_INVENTORY_* keys %s, want %s" % (sorted(chart_inv), sorted(expected)))
if set(flat_inv) != expected:
    problems.append("flat ConfigMap has SENCAI_INVENTORY_* keys %s, want %s" % (sorted(flat_inv), sorted(expected)))
if chart_inv != flat_inv:
    problems.append("the SENCAI_INVENTORY_* defaults differ: chart %s, flat %s" % (chart_inv, flat_inv))
if chart_inv.get("SENCAI_INVENTORY_ENABLED") != "false" or not chart_inv.get("SENCAI_INVENTORY_SECTIONS"):
    problems.append("the off defaults must be ENABLED=false and a non-empty SECTIONS: %s" % chart_inv)

# 4b. The agent's own ClusterRole is the same in both artefacts (this repo's rule: RBAC verbs change in both).
chart_role = rules(find(docs(default_render), "ClusterRole", "ci-sencai-agent"))
flat_role = rules(find(docs(flat_deployment), "ClusterRole", "sencai-agent"))
if chart_role != flat_role:
    problems.append("the agent ClusterRole differs: chart-only %s, flat-only %s" % (sorted(chart_role - flat_role), sorted(flat_role - chart_role)))

# 4c. Every rule of the chart's inventory ClusterRole is in the flat file, and the reverse. The flat file ships the rbac
# (and argo) blocks commented out, so its ACTIVE rules are the default sections and the sections after the OPT-IN
# blocks are uncommented are all of them.
chart_default = rules(find(docs(on_default_sections), "ClusterRole", "ci-sencai-agent-inventory"))
chart_all = rules(find(docs(on_all), "ClusterRole", "ci-sencai-agent-inventory"))
flat_active = rules(find(docs(flat_rbac), "ClusterRole", "sencai-agent-inventory"))
flat_all = rules(find(docs(flat_rbac, uncomment_opt_in), "ClusterRole", "sencai-agent-inventory"))
if chart_default != flat_active:
    problems.append("default-section rules differ: chart-only %s, flat-only %s" % (sorted(chart_default - flat_active), sorted(flat_active - chart_default)))
if chart_all != flat_all:
    problems.append("all-section rules differ: chart-only %s, flat-only %s" % (sorted(chart_all - flat_all), sorted(flat_all - chart_all)))
for label, rs in (("chart", chart_all), ("flat", flat_all)):
    for groups, resources, verbs in rs:
        if verbs != ("list",):
            problems.append("%s inventory rule %s %s has verbs %s, want list only" % (label, groups, resources, verbs))
        if "*" in groups or "*" in resources or "secrets" in resources:
            problems.append("%s inventory rule %s %s names a kind the agent must never read" % (label, groups, resources))
if not chart_all or not flat_all:
    problems.append("an inventory role without rules would make the comparison vacuous")

# 4d. The binding binds that role to the agent's ServiceAccount in both.
for label, binding in (("chart", find(docs(on_all), "ClusterRoleBinding", "ci-sencai-agent-inventory")),
                       ("flat", find(docs(flat_rbac), "ClusterRoleBinding", "sencai-agent-inventory"))):
    subject = binding["subjects"][0]
    if binding["roleRef"]["kind"] != "ClusterRole" or subject["kind"] != "ServiceAccount" or subject["name"] != "sencai-agent" or subject["namespace"] != "sencai-system":
        problems.append("%s inventory binding is %s" % (label, binding))

if problems:
    for p in problems:
        print("::error::" + p)
    sys.exit(1)
print("chart and flat manifest agree: %d default-section rules, %d with every section" % (len(chart_default), len(chart_all)))
PY

echo "inventory checks passed"
