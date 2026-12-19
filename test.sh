#!/usr/bin/env bash
# Checks what the current cluster admits, after "setup.sh prod sample-app hostile-app". It uses the
# real images of the proof of concept, and what the GitOps repo says about them.
set -uo pipefail
failed=0

gitops() { curl -sSf "https://raw.githubusercontent.com/poc-myci/gitops/main/environments/$1/$2.yaml"; }
image() { gitops "$1" "$2" | grep -oE 'ghcr\.io/[^ ]+@sha256:[0-9a-f]{64}' | head -n 1; } # the tests after a deploy use the same image
by_tag() { # the digest of a tag, since the cluster refuses tags anyway
  local token
  token=$(curl -sSf "https://ghcr.io/token?scope=repository:poc-myci/$1:pull&service=ghcr.io" | jq -r .token)
  echo "ghcr.io/poc-myci/$1@$(curl -sSfI -H "Authorization: Bearer $token" \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
    "https://ghcr.io/v2/poc-myci/$1/manifests/$2" | tr -d '\r' | awk 'tolower($1) == "docker-content-digest:" { print $2 }')"
}

expect() { # expect admitted|refused WHY NAMESPACE IMAGE [TEXT THAT THE REFUSAL MUST HAVE]
  local output result
  if [[ ! "$4" =~ @sha256:[0-9a-f]{64}$ ]]; then echo "FAIL  $2: no digest found"; failed=1; return; fi
  if output=$(kubectl run admission-test --restart=Never --dry-run=server -n "$3" --image="$4" 2>&1); then result=admitted; else result=refused; fi
  if [ "$result" = "$1" ] && grep -qF -- "${5:-}" <<<"$output"; then echo "ok    $result: $2"; else echo "FAIL  $result, expected $1: $2"; echo "$output" | cut -c1-900; failed=1; fi
}

good=$(image prod sample-app)
expect admitted "the image that was promoted to prod" sample-app-prod "$good"
expect refused "that image in another app's namespace" hostile-app-prod "$good" own-image
expect refused "a released image that was promoted to dev only" hostile-app-prod "$(image dev hostile-app)" "failed policy: promoted"
expect refused "an unsigned image" hostile-app-prod "$(by_tag hostile-app unsigned)" "failed policy: released"
expect refused "an image that the app's own workflow signed" hostile-app-prod "$(by_tag hostile-app own-signature)" "failed policy: released"
if output=$(kubectl run admission-test --restart=Never --dry-run=server -n sample-app-prod --image="$good" --command -- sleep 1 2>&1); then
  echo "FAIL  admitted, expected refused: a good image with another command"; failed=1
elif grep -qF "own command" <<<"$output"; then echo "ok    refused: a good image with another command"
else echo "FAIL  refused for another reason: a good image with another command"; echo "$output" | cut -c1-900; failed=1; fi
exit $failed
