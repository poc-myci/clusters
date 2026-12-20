#!/usr/bin/env bash
# usage: setup.sh ENVIRONMENT - makes the current cluster admit only what was promoted to ENVIRONMENT
set -euo pipefail
cd "$(dirname "$0")"
environment=$1
branches='.+' events='push|workflow_dispatch' # a person can release any branch
[ "$environment" != prod ] || branches='main|release/.+' events=push # protected in every app
# Only once: the controller edits its own webhooks, and Helm refuses to change them again after that.
helm status policy-controller --namespace cosign-system >/dev/null 2>&1 ||
  helm install policy-controller oci://ghcr.io/sigstore/helm-charts/policy-controller --version 0.10.8 \
    --wait --create-namespace --namespace cosign-system
# The controller's webhook can take a moment to answer after Helm calls it ready.
for attempt in {1..30}; do
  sed "s/@ENVIRONMENT@/$environment/g; s#@BRANCHES@#$branches#; s#@EVENTS@#$events#" policy.yaml | kubectl apply -f - && break
  [ "$attempt" -lt 30 ] || { echo "The image policy could not be applied." >&2; exit 1; }
  sleep 2
done
