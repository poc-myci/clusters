#!/usr/bin/env bash
# usage: setup.sh ENVIRONMENT APP... - makes the current cluster admit only what was promoted to ENVIRONMENT
set -euo pipefail
cd "$(dirname "$0")"
environment=$1
shift
helm upgrade policy-controller oci://ghcr.io/sigstore/helm-charts/policy-controller --version 0.10.8 \
  --install --wait --create-namespace --namespace cosign-system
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
