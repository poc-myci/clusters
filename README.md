# clusters

What a cluster of the [delivery platform](https://github.com/poc-myci/delivery) admits, and how it runs apps. `delivery` checks, signs and promotes an app. This repo checks those signatures, and does not trust that `delivery` did its work.

| Path | Purpose |
| --- | --- |
| `policy.yaml` | Which images an environment admits, and which settings a pod may have |
| `analysis.yaml` | Runs an app's tests against a new version, before users reach it. The files in [`gitops`](https://github.com/poc-myci/gitops) name it |
| `argocd-app.yaml` | One app in one environment: where it may deploy, and which kinds |
| `argocd-values.yaml` | The settings of Argo CD |
| `setup.sh` | Installs the policy and makes the namespaces |
| `argocd.sh` | Installs Argo CD, which runs what `gitops` says, and Argo Rollouts, which lets users reach a new version only after its tests |
| `test.sh` | Tries good and bad images and settings in a prod cluster |
| `up.sh`, `down.sh`, `local.sh` | Start and delete a local cluster |

The workflow `cluster` runs `setup.sh`, `argocd.sh` and `test.sh` in a temporary cluster, on every pull request and every night.

## Run an environment on your machine

You need Docker, [k3d](https://k3d.io), kubectl and Helm. Each environment gets a cluster and a kubeconfig of its own, so your other clusters stay as they are.

```sh
export REPORTER_KEY=~/reporter.pem # the private key of the GitHub App poc-myci-reporter
./up.sh dev sample-app hostile-app second-app # safe to repeat
export KUBECONFIG=~/.local/state/poc-myci/dev.kubeconfig
kubectl get applications -n argocd
kubectl port-forward -n sample-app-dev service/sample-app 8080
./down.sh dev # deletes the cluster and its data
```

Argo CD looks for changes in `gitops` about every 30 seconds. It reports each result as a commit status there, and a release waits for that. So the cluster of an environment has to run while an app is released to it.

## Change a cluster

A merge changes no cluster. After it, run `up.sh` again for dev, then staging, then prod, and check each before the next.

Some changes need `delivery` too, because `src/gitops.ts` there writes each app's Kubernetes YAML. Change the clusters first, and move `stable` in `delivery` after that. [The plan](https://github.com/poc-myci/delivery/blob/main/docs/split-clusters.md) says how this could become simpler.

The policy trusts images by the name and branch of `release.yml` in `delivery`. Renaming that file stops every release.
