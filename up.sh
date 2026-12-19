#!/usr/bin/env bash
# usage: up.sh ENVIRONMENT APP... - starts a local cluster that runs what the GitOps repo says about ENVIRONMENT. Safe to repeat
#
# k3s runs in Docker, through k3d, because a machine can hold only one k3s of its own.
set -euo pipefail
cd "$(dirname "$0")"
source ./local.sh "${1:-}"
[ $# -ge 2 ] || { echo "usage: up.sh ENVIRONMENT APP..." >&2; exit 1; }

K3S=rancher/k3s:v1.35.5-k3s1@sha256:2074403abe1bded11ef3dde09d457e13be8e0b64c218b1c4f8269b4565cfbc65

if k3d cluster get "$cluster" >/dev/null 2>&1; then
  k3d cluster start "$cluster" --wait
else
  # The API answers on this machine only. Nothing else is published: use kubectl port-forward.
  k3d cluster create "$cluster" --image "$K3S" --api-port "127.0.0.1:$port" --no-lb --wait --timeout 180s \
    --k3s-arg '--disable=traefik,servicelb,metrics-server@server:0' \
    --kubeconfig-update-default=false --kubeconfig-switch-context=false
fi
mkdir -p "$(dirname "$KUBECONFIG")"
(umask 077 && k3d kubeconfig get "$cluster" > "$KUBECONFIG")
kubectl wait --for=condition=Ready node --all --timeout=120s

./setup.sh "$@" # first, so that nothing is deployed before the image policy exists
./argocd.sh "$@"
echo "up: export KUBECONFIG=$KUBECONFIG"
