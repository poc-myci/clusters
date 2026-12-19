#!/usr/bin/env bash
# usage: down.sh ENVIRONMENT - deletes the local cluster that up.sh made, with all its data
set -euo pipefail
cd "$(dirname "$0")"
source ./local.sh "${1:-}"
k3d cluster delete "$cluster"
rm -f "$KUBECONFIG"
