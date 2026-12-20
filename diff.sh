#!/usr/bin/env bash
# usage: diff.sh OLD_CHART NEW_CHART - what a change of the chart does to each app that runs now, as Markdown
set -euo pipefail
work=$(mktemp -d)
git clone -q --depth 1 https://github.com/poc-myci/gitops.git "$work/gitops"
changed=0
for record in "$work"/gitops/releases/*/*.yaml; do
  app=$(basename "$record" .yaml) environment=$(basename "$(dirname "$record")")
  for side in old new; do
    chart=$1; [ $side = old ] || chart=$2
    [ ! -d "$chart" ] || helm template "$app" "$chart" --namespace "$app-$environment" --values "$record" > "$work/$side"
    [ -e "$work/$side" ] || : > "$work/$side"
  done
  if ! difference=$(diff -U3 --label "$environment/$app before" --label "$environment/$app after" "$work/old" "$work/new"); then
    changed=1
    printf '### %s in %s\n\n```diff\n%s\n```\n\n' "$app" "$environment" "$difference"
  fi
done
[ $changed = 1 ] || echo "The chart still makes the same objects for every app."
