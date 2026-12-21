# clusters

What a cluster of the [delivery platform](https://github.com/poc-myci/delivery) admits, and how it runs apps. `delivery` checks, signs and promotes an app. This repo checks those signatures, and does not trust that `delivery` did its work.

| Path | Purpose |
| --- | --- |
| `policy.yaml` | Which images an environment admits, and which settings a pod may have. See [below](#what-a-signature-covers) |
| `chart/` | Turns a release record from [`gitops`](https://github.com/poc-myci/gitops) into what the cluster runs. `values.schema.json` is the format of the record |
| `chart-versions` | Which version of the chart each environment uses |
| `analysis.yaml` | What a new version has to pass: the app's own tests before users reach it, and then few errors for a part of the users. The chart names both |
| `prometheus.yaml` | Counts the answers that users and apps get, for the second of these |
| `cluster-apps/` | The apps of one environment: a namespace for each, its chart and its record, where it may deploy, and which kinds |
| `argocd-apps.yaml` | Lets Argo CD fill in `cluster-apps/` from the registry in `delivery`, so a new app appears by itself |
| `argocd-values.yaml`, `argo-rollouts-values.yaml` | The settings of Argo CD and Argo Rollouts |
| `setup.sh` | Installs the policy |
| `mesh.sh`, `mesh.yaml` | Installs Istio, which splits traffic, proves which app calls, and lets users in. See the [plan](https://github.com/poc-myci/delivery/blob/main/docs/service-mesh.md) |
| `argocd.sh` | Installs Argo CD, which runs what `gitops` says, and Argo Rollouts, which lets users reach a new version only after its tests |
| `test.sh` | Tries good and bad images and settings in a prod cluster |
| `test-releases.sh` | Releases small apps in a temporary cluster. Bad releases must not reach users |
| `diff.sh` | Shows what a change of the chart does to each app |
| `up.sh`, `down.sh`, `local.sh` | Start and delete a local cluster |

The workflow `cluster` runs both tests in temporary clusters, on every pull request and every night. On a pull request it also shows the result of `diff.sh`.

## Run an environment on your machine

You need Docker, [k3d](https://k3d.io), kubectl and Helm. Each environment gets a cluster and a kubeconfig of its own, so your other clusters stay as they are.

```sh
export REPORTER_KEY=~/reporter.pem # the private key of the GitHub App poc-myci-reporter
./up.sh dev # safe to repeat
export KUBECONFIG=~/.local/state/poc-myci/dev.kubeconfig
kubectl get applications -n argocd
kubectl port-forward -n ingress service/ingress-istio 8443:443 # then open https://sample-app.dev.localhost:8443
./down.sh dev # deletes the cluster and its data
```

The browser warns about the certificate, because `mesh.sh` made it and nobody signed it. A port-forward to the Service of an app goes around the mesh. It shows no canary, and checks no caller.

Argo CD looks for changes in `gitops` about every 30 seconds. It reports each result as a commit status there, and a release waits for that. So the cluster of an environment has to run while an app is released to it.

The mesh gives every workload a certificate that lasts a day, and renews it on a timer. A machine that sleeps longer than that wakes with certificates that have run out, and calls fail with `certificate expired`. Restart the mesh's own parts:

```sh
kubectl rollout restart -n istio-system daemonset/ztunnel
kubectl rollout restart -n waypoint deployment/waypoint
kubectl rollout restart -n ingress deployment/ingress-istio
```

## Which branches

Prod admits only images from a push to `main` or to a `release/` branch. GitHub itself signs the branch and the event in the provenance of the image, so the cluster does not have to trust `delivery` for it. Dev and staging admit images from every branch.

## What a signature covers

`delivery` signs each promotion, with the image, the app's environment variables and the command of its tests. The cluster compares a pod with that signature, so the GitOps repo cannot change them either. The number of replicas and the resources are signed too, but not compared, because they cannot run code.

The image policy can see a pod or the content of a signature, but not both. So the pod carries the signed promotion in the annotation `delivery/promotion`. The policy compares its SHA-256 with the digest of the promotion that the controller verified, and then trusts what it says.

## Who may call an app

An app names its callers in `delivery.yaml`, and `delivery` signs them with the release. Pods take only encrypted traffic that comes through the waypoint, which knows the caller by the account of its pod. An app without a list is closed.

The GitOps repo cannot change the list. The image policy can read a signature only together with an image, so the chart also writes a ReplicaSet `callers` that never has a pod. The policy `settings` compares its list with the signature, and `signed-callers` compares the list for Istio with that ReplicaSet.

## Change a cluster

A merge changes no cluster. After it, run `up.sh` again for dev, then staging, then prod, and check each before the next.

A change of `chart/` or `cluster-apps/` needs one more step, because each environment names the commit that it takes them from:

1. Merge the change. Use a merge commit, so that the commit stays in `main`.
2. Put that commit in `chart-versions` for dev, in a second pull request. Run `up.sh` for dev, and release `sample-app`.
3. Do the same for staging, and then for prod.

The record is a contract with `delivery`, which writes it. The chart refuses a field or a version that it does not know. So a new version of the record goes to the chart first, in every environment, and to `delivery` after that. The tests of `delivery` give its records to the chart on `main` here.

The policy trusts images by the name and branch of `release.yml` in `delivery`. Renaming that file stops every release.
