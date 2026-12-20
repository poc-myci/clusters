#!/usr/bin/env bash
# Checks what the current cluster admits, after "setup.sh prod" and "argocd.sh prod". It uses the
# real images of the proof of concept, and what the GitOps repo says about them.
set -uo pipefail
cd "$(dirname "$0")"
failed=0

rollout() { # ENVIRONMENT APP - what the chart makes of the release in the GitOps repo
  curl -sSf "https://raw.githubusercontent.com/poc-myci/gitops/main/releases/$1/$2.yaml" | helm template "$2" chart --namespace "$2-$1" --values - | kubectl create --dry-run=client -o json -f - | jq -ce '(.items[]? // .) | select(.kind == "Rollout")'
}
pod() { rollout "$1" "$2" | jq -c '{apiVersion: "v1", kind: "Pod", metadata: (.spec.template.metadata + {name: "admission-test"}), spec: .spec.template.spec}'; }
image() { pod "$1" "$2" | jq -r '.spec.containers[0].image'; }
by_tag() { # the digest of a tag, since the cluster refuses tags anyway
  local token
  token=$(curl -sSf "https://ghcr.io/token?scope=repository:poc-myci/$1:pull&service=ghcr.io" | jq -r .token)
  echo "ghcr.io/poc-myci/$1@$(curl -sSfI -H "Authorization: Bearer $token" \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
    "https://ghcr.io/v2/poc-myci/$1/manifests/$2" | tr -d '\r' | awk 'tolower($1) == "docker-content-digest:" { print $2 }')"
}

expect() { # expect admitted|refused WHY NAMESPACE POD [TEXT THAT THE REFUSAL MUST HAVE]
  local output result
  if ! jq -e '.spec.containers[0].image | test("@sha256:[0-9a-f]{64}$")' >/dev/null 2>&1 <<<"$4"; then echo "FAIL  $2: no pod with a digest"; failed=1; return; fi
  if output=$(kubectl create --dry-run=server -n "$3" -f - <<<"$4" 2>&1); then result=admitted; else result=refused; fi
  if [ "$result" = "$1" ] && grep -qF -- "${5:-}" <<<"$output"; then echo "ok    $result: $2"; else echo "FAIL  $result, expected $1: $2"; echo "$output" | cut -c1-900; failed=1; fi
}

app=$(pod prod sample-app)
tests=$(sed 's/@CANARY_MEASUREMENTS@/1/' analysis.yaml | kubectl create --dry-run=client -o json -f - | jq -sc --argjson rollout "$(rollout prod sample-app)" '
  (.[] | .items[]? // . | select(.metadata.name == "post-deploy"))
  | ([.spec.args[] | {name, value: (.value // "")}] + [$rollout.spec.strategy.canary.steps[].analysis // empty | select(.templates[0].templateName == "post-deploy").args[]] | map({key: .name, value}) | from_entries) as $args
  | .spec.metrics[0].provider.job.spec.template | {apiVersion: "v1", kind: "Pod", metadata: (.metadata + {name: "admission-test"}), spec}
  | walk(if type == "string" then reduce ($args | to_entries[]) as {$key, $value} (.; split("{{args.\($key)}}") | join($value)) else . end)')
in_hostile_app() { jq -c --arg image "$1" '.spec.serviceAccountName = "hostile-app" | .spec.containers[0].image = $image' <<<"$app"; }
# Kubernetes looks for the account of a pod before it asks any policy. Argo CD may not have made these yet, or never will.
for account in sample-app-prod/sample-app sample-app-prod/sample-app-tests hostile-app-prod/hostile-app; do
  kubectl create serviceaccount "${account#*/}" -n "${account%/*}" 2>/dev/null || true
done
expect admitted "the app that was promoted to prod" sample-app-prod "$app"
expect admitted "the tests of a new version" sample-app-prod "$tests"

# Which images
expect refused "that image in another app's namespace" hostile-app-prod "$(in_hostile_app "$(jq -r '.spec.containers[0].image' <<<"$app")")" "only images of its own app"
expect refused "a released image that was promoted to dev only" hostile-app-prod "$(in_hostile_app "$(image dev hostile-app)")" "failed policy: promoted"
expect refused "an unsigned image" hostile-app-prod "$(in_hostile_app "$(by_tag hostile-app unsigned)")" "failed policy: released"
expect refused "an image that the app's own workflow signed" hostile-app-prod "$(in_hostile_app "$(by_tag hostile-app own-signature)")" "failed policy: released"

# What the GitOps repo says about a good image
refuse() { # refuse WHY POD CHANGE TEXT
  local changed
  changed=$(jq -c "$3" <<<"$2") || { echo "FAIL  $1: the change is not valid"; failed=1; return; }
  expect refused "$1" sample-app-prod "$changed" "$4"
}
code='{exec: {command: ["true"]}}'
refuse "another command" "$app" '.spec.containers[0].command = ["sleep", "1"]' "own command"
refuse "other arguments" "$app" '.spec.containers[0].args = ["1"]' "own command"
refuse "another command in an init container" "$app" '.spec.initContainers = [.spec.containers[0] | del(.readinessProbe) | .name = "init" | .command = ["true"]]' "own command"
refuse "tests without an end" "$tests" 'del(.spec.activeDeadlineSeconds)' "own command"
refuse "a command after the start" "$app" ".spec.containers[0].lifecycle.postStart = $code" "hooks are not allowed"
refuse "a command before the stop" "$app" ".spec.containers[0].lifecycle.preStop = $code" "hooks are not allowed"
refuse "a command in a liveness probe" "$app" ".spec.containers[0].livenessProbe = $code" "hooks are not allowed"
refuse "a command in a startup probe" "$app" ".spec.containers[0].startupProbe = $code" "hooks are not allowed"
refuse "a command in a readiness probe" "$app" ".spec.containers[0].readinessProbe = $code" "hooks are not allowed"
refuse "a hook in the tests" "$tests" ".spec.containers[0].lifecycle.postStart = $code" "hooks are not allowed"
refuse "an environment variable" "$app" '.spec.containers[0].env = [{name: "NODE_OPTIONS", value: "--inspect"}]' "failed policy: settings"
refuse "the variable of the tests in the app" "$app" '.spec.containers[0].env = [{name: "APP_URL", value: "x"}]' "failed policy: settings"
refuse "another variable in the tests" "$tests" '.spec.containers[0].env += [{name: "NODE_OPTIONS", value: "--inspect"}]' "failed policy: settings"
refuse "a variable from a secret in the tests" "$tests" '.spec.containers[0].env = [{name: "APP_URL", valueFrom: {secretKeyRef: {name: "a", key: "b"}}}]' "environment variables"
refuse "a promotion that nobody signed" "$app" '.metadata.annotations["delivery/promotion"] |= (fromjson | .payload |= (@base64d | fromjson | .predicate.deploy.env = {A: "b"} | tojson | @base64) | tojson) | .spec.containers[0].env = [{name: "A", value: "b"}]' "failed policy: settings"
refuse "the promotion to another environment" "$app" ".metadata.annotations[\"delivery/promotion\"] = $(pod staging sample-app | jq -c '.metadata.annotations["delivery/promotion"]')" "failed policy: settings"
refuse "other tests than the signed ones" "$tests" '.spec.containers[0].command[-1] = "true"' "failed policy: settings"
refuse "tests without their promotion" "$tests" 'del(.metadata.annotations)' "failed policy: settings"
if jq -e '.spec.containers[0].env' >/dev/null <<<"$app"; then refuse "an app without its settings" "$app" 'del(.spec.containers[0].env)' "failed policy: settings"; fi
refuse "an app without its promotion" "$app" 'del(.metadata.annotations["delivery/promotion"], .spec.containers[0].env)' "failed policy: settings"
refuse "the account of the tests, for the app" "$app" '.spec.serviceAccountName = "sample-app-tests"' "account of its app"
refuse "the account of the app, for the tests" "$tests" '.spec.serviceAccountName = "sample-app"' "account of its app"
refuse "no account" "$app" 'del(.spec.serviceAccountName)' "account of its app"
refuse "variables from a secret" "$app" '.spec.containers[0].envFrom = [{secretRef: {name: "a"}}]' "environment variables"
refuse "another working directory" "$app" '.spec.containers[0].workingDir = "/tmp"' "working directory"
refuse "a mounted secret" "$app" '.spec.volumes = [{name: "a", secret: {secretName: "a"}}] | .spec.containers[0].volumeMounts = [{name: "a", mountPath: "/a"}]' "volumes are not allowed"
refuse "a service account token" "$app" '.spec.automountServiceAccountToken = true' "service account token"
refuse "a service account token that nobody asked for" "$app" 'del(.spec.automountServiceAccountToken)' "service account token"
refuse "root, for the pod" "$app" '.spec.securityContext.runAsUser = 0' "which user"
refuse "root, for the container" "$app" '.spec.containers[0].securityContext.runAsUser = 0' "which user"
refuse "the root group" "$app" '.spec.containers[0].securityContext.runAsGroup = 0' "which user"
refuse "an image that may run as root" "$app" 'del(.spec.containers[0].securityContext.runAsNonRoot)' "runAsNonRoot"
refuse "a container that allows root" "$app" '.spec.containers[0].securityContext.runAsNonRoot = false' "runAsNonRoot"
refuse "an init container that may run as root" "$app" '.spec.initContainers = [.spec.containers[0] | del(.readinessProbe, .securityContext) | .name = "init"]' "runAsNonRoot"
refuse "tests that may run as root" "$tests" 'del(.spec.containers[0].securityContext)' "runAsNonRoot"

# Who may call an app. The release in prod says nothing about it yet, or it does: take what the chart makes of it
made=$(curl -sSf https://raw.githubusercontent.com/poc-myci/gitops/main/releases/prod/sample-app.yaml |
  sed 's/^version: 2$/version: 3\naccess: { public: false, callers: [] }/' |
  helm template sample-app chart --namespace sample-app-prod --values - | kubectl create --dry-run=client -o json -f - | jq -sc '[.[] | .items[]? // .]')
list=$(jq -c '.[] | select(.kind == "ReplicaSet") | .metadata.name = "callers-test"' <<<"$made")
says() { jq -c --arg callers "$1" '.spec.template.metadata.annotations["delivery/callers"] = $callers' <<<"$list"; }
replicaset() { # replicaset admitted|refused WHY REPLICASET
  local output result
  if output=$(kubectl create --dry-run=server -f - <<<"$3" 2>&1); then result=admitted; else result=refused; fi
  if [ "$result" = "$1" ] && { [ "$1" = admitted ] || grep -qF "failed policy: settings" <<<"$output"; }; then echo "ok    $result: $2"; else echo "FAIL  $result, expected $1: $2"; echo "$output" | cut -c1-900; failed=1; fi
}
replicaset admitted "the callers that were signed" "$list"
replicaset refused "callers that nobody signed" "$(says prod.poc-myci/ns/hostile-app-prod/sa/hostile-app)"
replicaset refused "the signed callers, with pods" "$(jq -c '.spec.replicas = 1' <<<"$list")"
replicaset refused "callers without a promotion" "$(jq -c 'del(.spec.template.metadata.annotations["delivery/promotion"])' <<<"$list")"
refuse "an app that says who may call it" "$app" '.metadata.annotations["delivery/callers"] = ""' "failed policy: settings"
policy='{"apiVersion":"security.istio.io/v1","kind":"AuthorizationPolicy","metadata":{"name":"NAME","namespace":"sample-app-prod"},"spec":{"action":"ALLOW","rules":[{"from":[{"source":{"principals":["prod.poc-myci/ns/hostile-app-prod/sa/hostile-app"]}}]}]}}'
for name in callers another; do
  if output=$(kubectl create --dry-run=server -f - <<<"${policy/NAME/$name}" 2>&1) || ! grep -qE "(signed|known)-callers" <<<"$output"; then echo "FAIL  a policy \"$name\" with callers that nobody signed: $output"; failed=1; else echo "ok    refused: a policy \"$name\" with callers that nobody signed"; fi
done
exit $failed
