#!/usr/bin/env bash
# usage: argocd.sh ENVIRONMENT - makes the current cluster run what the GitOps repo says. Needs setup.sh and mesh.sh first
#
# CHART_REVISION is the commit of this repo to take the chart from. The default is in chart-versions.
# REPORTER_KEY is the file with the private key of the GitHub App poc-myci-reporter. Without it, the cluster reports nothing.
set -euo pipefail
cd "$(dirname "$0")"
environment=$1
chart=${CHART_REVISION:-$(awk -v environment="$environment" '$1 == environment { print $2 }' chart-versions)}
[[ $chart =~ ^[0-9a-f]{40}$ ]] || { echo "chart-versions names no commit for $environment" >&2; exit 1; }
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
if [ -n "${REPORTER_KEY:-}" ]; then
  kubectl create secret generic argocd-notifications-secret -n argocd --from-file=github-privateKey="$REPORTER_KEY" --dry-run=client -o yaml | kubectl apply -f -
elif ! kubectl get secret -n argocd argocd-notifications-secret >/dev/null 2>&1; then
  echo "REPORTER_KEY is not set, so releases cannot see what happens in this cluster." >&2
  kubectl create secret generic argocd-notifications-secret -n argocd
fi
helm upgrade --install argocd oci://ghcr.io/argoproj/argo-helm/argo-cd --version 10.20.12 \
  --wait --timeout 10m --create-namespace --namespace argocd --values argocd-values.yaml
helm upgrade --install argo-rollouts oci://ghcr.io/argoproj/argo-helm/argo-rollouts --version 2.44.1 \
  --wait --timeout 10m --create-namespace --namespace argo-rollouts --values argo-rollouts-values.yaml
# How often a step of a canary looks at the errors, every 10 seconds: for 4 minutes in prod, and for 30 seconds elsewhere.
measurements=${CANARY_MEASUREMENTS:-$([ "$environment" = prod ] && echo 25 || echo 4)}
sed "s/@CANARY_MEASUREMENTS@/$measurements/" analysis.yaml | kubectl apply -f -
sed "s/@ENVIRONMENT@/$environment/g; s/@CHART@/$chart/g" argocd-apps.yaml | kubectl apply -f -
