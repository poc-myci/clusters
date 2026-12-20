#!/usr/bin/env bash
# usage: mesh.sh ENVIRONMENT - installs Istio in ambient mode. Run it before argocd.sh. Safe to repeat
#
# An app is in the mesh only when its namespace says so. See docs/service-mesh.md in the repo delivery.
set -euo pipefail
cd "$(dirname "$0")"
environment=$1
ISTIO=1.32.2
# The version that this Istio is tested with. The API server needs these kinds before Istio starts.
GATEWAY_API=v1.6.1 GATEWAY_API_SHA256=24d931f22abd8e40c973264319ead7cfa09d0fb7716b7ab1ee2ff174cb063a73

# Where the node keeps its network plugins. Istio has a setting for k3d too, but that names an old folder of k3s. No pod
# can start after that, and another Helm upgrade does not repair it.
platform=
case $(kubectl get nodes -o jsonpath='{.items[0].status.nodeInfo.kubeletVersion}') in *+k3s*) platform=k3s ;; esac

crds=$(mktemp)
trap 'rm -f "$crds"' EXIT
curl -sSfL --retry 3 -o "$crds" "https://github.com/kubernetes-sigs/gateway-api/releases/download/$GATEWAY_API/standard-install.yaml"
echo "$GATEWAY_API_SHA256  $crds" | sha256sum --check --quiet
kubectl apply --server-side -f "$crds" >/dev/null

install() { # install RELEASE CHART [OPTION...]
  helm upgrade --install "$1" "$2" --repo https://blob.istio.io/istio-release/charts --version "$ISTIO" \
    --namespace istio-system --create-namespace --wait --timeout 5m "${@:3}" >/dev/null
  echo "installed $1"
}
install istio-base base
# Each environment has a trust domain of its own, so an identity of one means nothing in another.
install istiod istiod --set profile=ambient --set "meshConfig.trustDomain=$environment.poc-myci"
install istio-cni cni --set profile=ambient --set "global.platform=$platform"
install ztunnel ztunnel --set "trustDomain=$environment.poc-myci"
sed "s/@ENVIRONMENT@/$environment/g" mesh.yaml | kubectl apply -f -
if ! kubectl get secret -n ingress certificate >/dev/null 2>&1; then # nobody signs it, so browsers warn about it
  work=$(mktemp -d)
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 365 -subj "/CN=$environment.localhost" \
    -addext "subjectAltName=DNS:*.$environment.localhost" -keyout "$work/key" -out "$work/certificate" 2>/dev/null
  kubectl create secret tls certificate -n ingress --key "$work/key" --cert "$work/certificate"
  rm -r "$work"
fi
kubectl apply -f prometheus.yaml
kubectl wait -n waypoint --for=condition=Programmed gateway/waypoint --timeout=180s
kubectl wait -n ingress --for=condition=Programmed gateway/ingress --timeout=180s
kubectl rollout status -n monitoring deployment/prometheus --timeout=180s
