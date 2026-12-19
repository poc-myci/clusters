# Sourced by up.sh and down.sh, with the environment. Says which local cluster they may touch.
case $1 in
  dev) port=6551 ;;
  staging) port=6552 ;;
  prod) port=6553 ;;
  *) echo "the environment must be dev, staging or prod" >&2; exit 1 ;;
esac
cluster=poc-myci-$1
# Always a file of its own, never ~/.kube/config: that one may point at somebody's real cluster.
export KUBECONFIG=${XDG_STATE_HOME:-$HOME/.local/state}/poc-myci/$1.kubeconfig
