`clusterrole-0.7.2.yaml` is the ClusterRole that chart 0.7.2 rendered with `ci/lint-values.yaml` (release name `ci`),
committed byte for byte. `scripts/check-inventory.sh` renders the CURRENT chart with default values and diffs that
ClusterRole against this file: the cluster inventory (chart 0.8.0) adds a second ClusterRole when it is switched on and
must never change this one. If you change this ClusterRole on purpose, update the file in the same commit and say why in
the CHANGELOG.
