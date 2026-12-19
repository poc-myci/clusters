#!/usr/bin/env bash
# usage: argocd.sh ENVIRONMENT APP... - makes the current cluster run what the GitOps repo says. Needs setup.sh first
set -euo pipefail
cd "$(dirname "$0")"
environment=$1
shift
helm upgrade --install argocd oci://ghcr.io/argoproj/argo-helm/argo-cd --version 10.20.12 \
  --wait --timeout 10m --create-namespace --namespace argocd --values argocd-values.yaml
for app in "$@"; do
  sed "s/@APP@/$app/g; s/@ENVIRONMENT@/$environment/g" argocd-app.yaml | kubectl apply -f -
done
