#!/usr/bin/env bash
# usage: setup.sh ENVIRONMENT APP... - makes the current cluster admit only what was promoted to ENVIRONMENT
set -euo pipefail
cd "$(dirname "$0")"
environment=$1
shift
# Only once: the controller edits its own webhooks, and Helm refuses to change them again after that.
helm status policy-controller --namespace cosign-system >/dev/null 2>&1 ||
  helm install policy-controller oci://ghcr.io/sigstore/helm-charts/policy-controller --version 0.10.8 \
    --wait --create-namespace --namespace cosign-system
sed "s/@ENVIRONMENT@/$environment/" policy.yaml | kubectl apply -f -
for app in "$@"; do
  kubectl apply -f - <<YAML
apiVersion: v1
kind: Namespace
metadata:
  name: $app-$environment
  labels:
    delivery/app: $app
    policy.sigstore.dev/include: "true"
    pod-security.kubernetes.io/enforce: baseline
YAML
done
