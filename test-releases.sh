#!/usr/bin/env bash
# Releases small apps in the current cluster, after "setup.sh prod" and "argocd.sh prod". Good releases have to reach
# users, and bad ones must not. The chart comes from this folder, and the image is the one that sample-app has in prod.
set -euo pipefail
cd "$(dirname "$0")"
logs=$(mktemp -d)
kubectl delete clusterimagepolicy settings # nobody signed the tests and the settings of these small apps. test.sh tries this policy
image=$(curl -sSf https://raw.githubusercontent.com/poc-myci/gitops/main/releases/prod/sample-app.yaml | sed -n 's/^image: //p')

# A Git server for the chart and for a GitOps repo per app, so that the apps cannot disturb each other.
server=$(kubectl get deployment -n argocd argocd-repo-server -o jsonpath='{.spec.template.spec.containers[0].image}') # it has Git
kubectl create deployment git --image="$server" -- bash -c 'mkdir -p /tmp/r && exec git daemon --reuseaddr --export-all --base-path=/tmp/r /tmp/r'
kubectl expose deployment git --port=9418
kubectl rollout status deployment/git --timeout=120s
push() { # push REPO - commits a tar of files from stdin, and prints the commit
  kubectl exec -i deployment/git -- bash -c 'set -e; export HOME=/tmp; mkdir -p "/tmp/r/$0"; cd "/tmp/r/$0"; [ -d .git ] || git init -q -b main
    tar x; git add -A; git -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m test; git rev-parse HEAD' "$1"
}
chart=$(tar c chart | push clusters.git)
kubectl delete application cluster-apps -n argocd --ignore-not-found # only the apps of this test

record() { # record NUMBER FIRST [TESTS] [PATH] - a release of $app, whose commit is the number 40 times
  printf 'version: 1\napp: %s\nenvironment: prod\nimage: %s\ncommit: "%s"\nrun: https://github.com/poc-myci/test\nport: 8080\npath: %s\nfirst: %s\n' \
    "$app" "$image" "$(printf "%.0s$1" {1..40})" "${4:-/health}" "$2"
  [ -z "${3:-}" ] || jq -nr --arg run "$3" '"postDeploy: " + ({run: $run, timeoutMinutes: 1} | tojson)'
}
settings() { echo 'branch: main
startedBy: test
replicas: 2
resources: { cpu: 10m, memory: 64Mi }
env: { GREETING: "a \"b\" {{args.url}}" }
promotion: "{\"payload\":\"a\\\"b\"}"'; }
write() { # write - puts the record from stdin in the app's GitOps repo
  local folder; folder=$(mktemp -d)
  mkdir -p "$folder/releases/prod"; cat > "$folder/releases/prod/$app.yaml"
  tar c -C "$folder" releases | push "$app.git"
  kubectl annotate application "$app" -n argocd argocd.argoproj.io/refresh=normal --overwrite >/dev/null 2>&1 || true
}
# A pod of the mesh that keeps calling an app, as a user would. "seen" counts its answers since the last "forget".
call() {
  kubectl create namespace client-prod --dry-run=client -o yaml | kubectl label --local -f - istio.io/dataplane-mode=ambient -o yaml | kubectl apply -f -
  kubectl create serviceaccount client -n client-prod
  kubectl run client -n client-prod --image=curlimages/curl:8.11.1 --overrides='{"spec":{"serviceAccountName":"client"}}' --command -- \
    sh -c "while :; do curl -s -m 5 -o /dev/null -w '%{http_code}\n' http://$app.$app-prod:8080/ >> /tmp/seen; sleep 0.1; done"
  kubectl wait -n client-prod --for=condition=Ready pod/client --timeout=120s
}
forget() { kubectl exec -n client-prod client -- sh -c ': > /tmp/seen'; }
seen() { kubectl exec -n client-prod client -- sh -c "grep -c $* /tmp/seen || true"; } # seen CODE, or seen -v CODE for all others
create() { # tells Argo CD about the app, as cluster-apps/ does. It runs the image of sample-app
  helm template apps cluster-apps --set "environment=prod,apps[0].app=$app,apps[0].environments={prod},clusters=git://git.default.svc/clusters.git,gitops=git://git.default.svc/$app.git" \
    --set-string "revision=$chart" | sed 's|^\( *delivery/app:\).*|\1 sample-app|' | kubectl apply -f -
}
users() { # the number of the release that users reach
  local hash; hash=$(kubectl get service "$app" -n "$app-prod" -o json | jq -r '.spec.selector["rollouts-pod-template-hash"]')
  kubectl get pods -n "$app-prod" -l "rollouts-pod-template-hash=$hash" -o json | jq -r '[.items[].metadata.annotations["delivery/commit"][0:1]] | unique | join(",")'
}
release() { # release WHAT RESULT USERS - the record comes from stdin
  local commit phase
  commit=$(write)
  phase=$(timeout 480 bash -c 'until kubectl get application "$0" -n argocd -o json | jq -er --arg commit "$1" "select(.status.operationState.syncResult.revisions[1] == \$commit) | .status.operationState.phase | select(IN(\"Succeeded\", \"Failed\", \"Error\"))"; do sleep 2; done' "$app" "$commit") || phase="no result"
  check "$1" "$2, users on $3" "$phase, users on $(users)"
}
check() { if [ "$2" = "$3" ]; then echo "ok    $app: $1: $3"; else echo "FAIL  $app: $1: $3, expected $2"; touch "$logs/failed"; fi; }

good='x="a b"; test "$x" = '"'a b'"' || exit 1
wget -qO- "$APP_URL/?name={{args.url}}" | grep Hello'

updates() {
  release "the first version" Succeeded 1 < <(record 1 true "$good")
  release "a new version, with settings" Succeeded 2 < <(record 2 false "$good" | sed 's/^version: 1/version: 2/'; settings)
  release "a version without tests" Succeeded 3 < <(record 3 false)
  write < <(record 4 false; echo "command: [sh]") >/dev/null
  timeout 120 bash -c 'until kubectl get application "$0" -n argocd -o json | jq -e ".status.conditions[]? | select(.type == \"ComparisonError\" and (.message | contains(\"additional properties\")))" >/dev/null; do sleep 2; done' "$app" && result=refused || result="not refused"
  check "a record with an unknown field" "refused, users on 3" "$result, users on $(users)"
}
failing() {
  release "the first version" Succeeded 1 < <(record 1 true "$good")
  release "tests that fail" Failed 1 < <(record 2 false "sleep 3; false")
  release "back to the good version" Succeeded 1 < <(record 1 true "$good")
  release "tests that fail, with more replicas" Failed 1 < <(record 3 false "sleep 3; false" | sed 's/^version: 1/version: 2/'; settings)
}
slow() {
  release "the first version" Succeeded 1 < <(record 1 true)
  release "tests that take too long" Failed 1 < <(record 2 false "sleep 90")
}
unready() {
  release "the first version" Succeeded 1 < <(record 1 true)
  release "a version that never gets ready" Failed 1 < <(record 2 false "" /nope)
}
# These answer users with an error, but not the tests of the app, which ask for something else.
errors() {
  local code='import{Server}from"node:http";const e=Server.prototype.emit;Server.prototype.emit=function(n,q,s){if(n==="request"&&q.url==="/"){s.writeHead(500).end();return(true)}return(e.apply(this,arguments))}'
  settings | sed '/^env:/d'
  jq -nr --arg code "$(jq -rn --arg code "$code" '$code | @uri')" '"env: " + ({NODE_OPTIONS: "--import=data:text/javascript,\($code)"} | tojson)'
}
open() { record "$1" "$2" "$good_tests" | sed 's/^version: 1/version: 3/'; access client; } # a good release that the client may call
canary() {
  local bad good runs
  release "the first version" Succeeded 1 < <(open 1 true)
  call >/dev/null
  forget
  release "a new version, while users are there" Succeeded 2 < <(open 2 false)
  check "what these users saw" "only good answers" "$([ "$(seen 200)" -gt 50 ] && [ "$(seen -v 200)" = 0 ] && echo "only good answers" || sort_seen)"
  forget
  release "a version that fails only for users" Failed 2 < <(record 3 false "$good_tests" | sed 's/^version: 1/version: 3/'; errors; echo "access: { public: false, callers: [client] }")
  bad=$(seen 500) good=$(seen 200)
  check "how many users saw it" "a few" "$([ "$bad" -gt 0 ] && [ "$good" -gt "$bad" ] && echo "a few" || echo "$bad of $((bad + good))")"
  release "back to the good version" Succeeded 2 < <(open 2 false)
  runs=$(kubectl get analysisruns -n "$app-prod" --no-headers | wc -l)
  release "a rollback to the version before" Succeeded 1 < <(open 1 true)
  check "a rollback waits for nothing" "0 more analysis runs" "$(($(kubectl get analysisruns -n "$app-prod" --no-headers | wc -l) - runs)) more analysis runs"
}
# Who may call an app
access() {
  settings | sed '/^env:/d'; echo "access: { public: false, callers: [$1] }"
}
asks() { # asks CALLER URL - the answer that a caller gets
  kubectl exec -n "$1-prod" caller -- curl -s -m 5 -o /dev/null -w '%{http_code}' "$2" 2>/dev/null || true
}
callers() {
  local caller pod
  for caller in friend stranger; do
    kubectl create namespace $caller-prod --dry-run=client -o yaml | kubectl label --local -f - istio.io/dataplane-mode=ambient -o yaml | kubectl apply -f -
    kubectl create serviceaccount $caller -n $caller-prod
    kubectl run caller -n $caller-prod --image=curlimages/curl:8.11.1 --overrides="{\"spec\":{\"serviceAccountName\":\"$caller\"}}" --command -- sleep infinity
    kubectl wait -n $caller-prod --for=condition=Ready pod/caller --timeout=120s
  done >/dev/null
  release "the first version, for a friend" Succeeded 1 < <(record 1 true "$good_tests" | sed 's/^version: 1/version: 3/'; access friend)
  check "who reaches it" "friend 200, stranger 403" "friend $(asks friend "http://$app.$app-prod:8080/"), stranger $(asks stranger "http://$app.$app-prod:8080/")"
  check "who reaches a new version directly" "friend 403, stranger 403" "friend $(asks friend "http://$app-preview.$app-prod:8080/"), stranger $(asks stranger "http://$app-preview.$app-prod:8080/")"
  pod=$(kubectl get pods -n "$app-prod" -l "app=$app" -o jsonpath='{.items[0].status.podIP}')
  check "who reaches its pod directly" "friend 000, stranger 000" "friend $(asks friend "http://$pod:8080/"), stranger $(asks stranger "http://$pod:8080/")"
  check "who reaches an app without a list" "friend 403" "friend $(until kubectl get service updates -n updates-prod >/dev/null 2>&1; do sleep 1; done; asks friend http://updates.updates-prod:8080/)"
  release "a new version, for somebody else" Succeeded 2 < <(record 2 false "$good_tests" | sed 's/^version: 1/version: 3/'; access stranger)
  check "who reaches that one" "friend 403, stranger 200" "friend $(asks friend "http://$app.$app-prod:8080/"), stranger $(asks stranger "http://$app.$app-prod:8080/")"
}
sort_seen() { kubectl exec -n client-prod client -- sh -c 'sort /tmp/seen | uniq -c' | paste -sd' '; }
first() { release "a first version with tests that fail" Failed 1 < <(record 1 true "false"); }
empty() {
  kubectl wait -n argocd --for=jsonpath='{.status.sync.status}'=Synced "application/$app" --timeout=120s >/dev/null && result=synced || result="not synced"
  check "an app without a release" "synced, 0 objects" "$result, $(kubectl get application "$app" -n argocd -o json | jq '.status.resources // [] | length') objects"
}

good_tests=$good
for app in updates failing slow unready canary callers first empty; do
  tar c -T /dev/null | push "$app.git" >/dev/null
  create >/dev/null
  # "|| touch" because a case that stops early has to fail too.
  ("$app" || touch "$logs/failed") > "$logs/$app" 2>&1 &
done
wait
cat "$logs"/{updates,failing,slow,unready,canary,callers,first,empty}
[ "$(grep -h '^ok ' "$logs"/* | wc -l)" = 29 ] && [ ! -e "$logs/failed" ]
