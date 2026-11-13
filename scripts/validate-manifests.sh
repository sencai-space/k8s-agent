#!/usr/bin/env bash
# Validates the flat manifests in manifest/ against the Kubernetes OpenAPI schemas with kubeconform, offline (no cluster
# needed). Until 2026-11-13 the CI step "Validate manifests" only printed the file names and could never fail.
#
# What it catches: invalid YAML, a missing apiVersion/kind, a field that does not exist or has the wrong type
# (-strict also rejects unknown fields), a wrong enum value. What it does not catch: whether the cluster admits the
# object (RBAC, admission, quota), and chart/manifest drift (scripts/check-inventory.sh does that).
#
#   scripts/validate-manifests.sh                    # kubeconform on PATH, else the pinned docker image
#   KUBE_VERSION=1.31.0 scripts/validate-manifests.sh
#   DOCKER_RUN_ARGS="--network host" scripts/validate-manifests.sh   # when the default docker bridge has no internet
#
# kubeconform downloads the schemas of the Kubernetes version from raw.githubusercontent.com, so it needs internet.
#
# Needs bash and either kubeconform or docker.
set -euo pipefail
cd "$(dirname "$0")/.."

KUBE_VERSION=${KUBE_VERSION:-1.30.0}
IMAGE=ghcr.io/yannh/kubeconform:v0.6.7
files=$(find manifest -name '*.yaml' | sort)
[ -n "$files" ] || { echo "::error::no manifest/*.yaml found"; exit 1; }

# A schema that is not found must fail the run (no -ignore-missing-schemas): every kind in manifest/ is a built-in
# one, and a custom resource added later has to bring its own schema on purpose.
args=(-strict -summary -kubernetes-version "$KUBE_VERSION")

if command -v kubeconform >/dev/null 2>&1; then
  # shellcheck disable=SC2086
  kubeconform "${args[@]}" $files
else
  # shellcheck disable=SC2086
  docker run --rm ${DOCKER_RUN_ARGS:-} -v "$PWD:/w:ro" -w /w "$IMAGE" "${args[@]}" $files
fi
